"""Measure uncompressed HTTP body sizes using a disposable local account."""

import base64
import http.client
import json
import secrets
import tempfile
import threading
from pathlib import Path

import desklink_auth_server as auth


def measure(server):
    store = server.store
    password = secrets.token_urlsafe(24)
    store.create_user("weather", password)
    status, login = store.login("weather", password)
    assert status == 200
    user_id = int(login["user"]["id"])

    def bind(index, kib, variant=0):
        # The fixture represents transfer size only, not a decodable screenshot.
        image = b"\xff\xd8\xff" + bytes([index + variant]) * (kib * 1024 - 3)
        status, _ = store.bind_device(
            user_id, str(100000000 + index), f"uuid-{index}", f"Office-{index:02}",
            "windows", wallpaper_b64=base64.b64encode(image).decode() if kib else "",
        )
        assert status == 200

    def request(compact, missing=None):
        headers = {"Authorization": "Bearer " + login["access_token"]}
        if compact:
            headers["X-DeskLink-Wallpapers"] = "revisions"
        body = None
        path = "/api/v1/devices"
        if missing:
            headers["Content-Type"] = "application/json"
            body = json.dumps({"revisions": missing}, separators=(",", ":")).encode()
            path += "/wallpapers"
        conn = http.client.HTTPConnection(*server.server_address, timeout=10)
        try:
            conn.request("POST" if missing else "GET", path, body=body, headers=headers)
            response = conn.getresponse()
            raw = response.read()
            assert response.status == 200
            return json.loads(raw), len(raw), len(body or b"")
        finally:
            conn.close()

    def fetch(previous):
        meta, size, upload = request(True)
        revisions = {
            d["peer_id"]: d["wallpaper_rev"] for d in meta["devices"] if "wallpaper_rev" in d
        }
        pending = [(k, v) for k, v in revisions.items() if previous.get(k) != v]
        for start in range(0, len(pending), 8):
            batch = dict(pending[start:start + 8])
            payload, length, sent = request(True, batch)
            assert payload["wallpapers"].keys() == batch.keys()
            size += length
            upload += sent
        return revisions, size, upload

    rows = []
    for kib in (0, 8, 32, 64):
        for index in range(20):
            bind(index, kib)
        original, baseline, _ = request(False)
        assert len(original["devices"]) == 20
        cache, cold, cold_up = fetch({})
        _, hit, _ = fetch(cache)
        if kib:
            bind(0, kib, 100)
        _, changed, changed_up = fetch(cache)
        rows.append(dict(
            devices=20, KiB=kib, baseline=baseline, cold=cold, cold_request=cold_up,
            warm=hit, changed=changed, changed_request=changed_up, reduction=round(baseline / hit, 2),
        ))
    return rows


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as tmp:
        server = auth.create_server("127.0.0.1", 0, Path(tmp) / "test.db", allow_plain_http=True)
        worker = threading.Thread(target=server.serve_forever, daemon=True)
        worker.start()
        try:
            print(json.dumps(measure(server), indent=2))
        finally:
            server.shutdown()
            server.server_close()
            server.store.close()
            worker.join()
