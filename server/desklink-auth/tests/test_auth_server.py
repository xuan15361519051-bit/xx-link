#!/usr/bin/env python3
"""End-to-end automated tests for DeskLink auth server, admin CLI, and TLS cert gen."""

from __future__ import annotations

import base64
import contextlib
import hashlib
import http.client
import importlib.util
import io
import json
import logging
from pathlib import Path
import socket
import sqlite3
import ssl
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

_AUTH_DIR = Path(__file__).resolve().parents[1]
if str(_AUTH_DIR) not in sys.path:
    sys.path.insert(0, str(_AUTH_DIR))

import desklink_admin  # noqa: E402
import desklink_auth_server  # noqa: E402
import gen_dev_cert  # noqa: E402


class _RunningHTTPSServer:
    def __init__(
        self,
        db_path: Path,
        cert_path: Path,
        key_path: Path,
        host: str = "127.0.0.1",
        **server_kwargs,
    ) -> None:
        self.db_path = db_path
        self.cert_path = cert_path
        self.key_path = key_path
        self.host = host
        self.httpd = desklink_auth_server.create_server(
            host=host,
            port=0,
            db_path=db_path,
            cert_path=cert_path,
            key_path=key_path,
            **server_kwargs,
        )
        self.port = int(self.httpd.server_address[1])
        self._thread = threading.Thread(target=self.httpd.serve_forever, daemon=True)

    def __enter__(self) -> "_RunningHTTPSServer":
        self._thread.start()
        return self

    def __exit__(self, exc_type, exc, tb) -> None:
        self.httpd.shutdown()
        self.httpd.server_close()
        self.httpd.store.close()
        self._thread.join(timeout=5.0)


def _https_request(
    host: str,
    port: int,
    cert_path: Path,
    method: str,
    path: str,
    body: dict | None = None,
    token: str | None = None,
    extra_headers: dict[str, str] | None = None,
) -> tuple[int, dict]:
    ctx = ssl.create_default_context(cafile=str(cert_path))
    conn = http.client.HTTPSConnection(host, port, context=ctx, timeout=10.0)
    try:
        headers: dict[str, str] = {}
        payload_bytes: bytes | None = None
        if body is not None:
            payload_bytes = json.dumps(body).encode("utf-8")
            headers["Content-Type"] = "application/json"
        if token is not None:
            headers["Authorization"] = f"Bearer {token}"
        if extra_headers:
            headers.update(extra_headers)
        conn.request(method, path, body=payload_bytes, headers=headers)
        resp = conn.getresponse()
        raw = resp.read().decode("utf-8")
        return resp.status, json.loads(raw) if raw else {}
    finally:
        conn.close()


def _https_raw_request(
    host: str,
    port: int,
    cert_path: Path,
    method: str,
    path: str,
    extra_headers: dict[str, str] | None = None,
) -> tuple[int, dict[str, str], bytes]:
    ctx = ssl.create_default_context(cafile=str(cert_path))
    conn = http.client.HTTPSConnection(host, port, context=ctx, timeout=10.0)
    try:
        headers = dict(extra_headers or {})
        conn.request(method, path, headers=headers)
        resp = conn.getresponse()
        resp_headers = {k.lower(): v for k, v in resp.getheaders()}
        return resp.status, resp_headers, resp.read()
    finally:
        conn.close()


def _run_admin(args: list[str], stdin_text: str | None = None) -> tuple[int, str]:
    out = io.StringIO()
    err = io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        if stdin_text is not None:
            with patch.object(sys, "stdin", io.StringIO(stdin_text)):
                code = desklink_admin.main(args)
        else:
            code = desklink_admin.main(args)
    return code, out.getvalue()


class DeskLinkAuthServerTests(unittest.TestCase):
    _cert_tmp: tempfile.TemporaryDirectory[str]
    cert_path: Path
    key_path: Path

    @classmethod
    def setUpClass(cls) -> None:
        cls._cert_tmp = tempfile.TemporaryDirectory()
        cert_dir = Path(cls._cert_tmp.name)
        cls.cert_path = cert_dir / "dev-cert.pem"
        cls.key_path = cert_dir / "dev-key.pem"
        rc = gen_dev_cert.main(["--cert", str(cls.cert_path), "--key", str(cls.key_path)])
        assert rc == 0

    @classmethod
    def tearDownClass(cls) -> None:
        cls._cert_tmp.cleanup()

    def setUp(self) -> None:
        self._tmp = tempfile.TemporaryDirectory()
        self.tmp_dir = Path(self._tmp.name)
        self.db_path = self.tmp_dir / "desklink_auth.db"

    def tearDown(self) -> None:
        self._tmp.cleanup()

    def test_requires_tls_unless_allow_plain_http(self) -> None:
        with self.assertRaises(ValueError):
            desklink_auth_server.create_server("127.0.0.1", 0, self.db_path)

    def test_https_health_login_bootstrap_config_logout_and_no_secret_logs(self) -> None:
        code, _ = _run_admin(
            ["--db", str(self.db_path), "init-admin", "--username", "admin", "--password-stdin"],
            "AdminPass#2026\n",
        )
        self.assertEqual(code, 0)
        code, _ = _run_admin(
            ["--db", str(self.db_path), "add-user", "alice", "--password-stdin"],
            "AliceSecret!99\n",
        )
        self.assertEqual(code, 0)

        log_buf = io.StringIO()
        handler = logging.StreamHandler(log_buf)
        auth_logger = logging.getLogger("desklink.auth")
        old_level = auth_logger.level
        auth_logger.setLevel(logging.INFO)
        auth_logger.addHandler(handler)
        try:
            with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv:
                # Health check works on both 127.0.0.1 and localhost SAN
                st, data = _https_request("127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/health")
                self.assertEqual(st, 200)
                self.assertEqual(data, {"ok": True, "version": "2.0.0"})

                st_lh, data_lh = _https_request("localhost", srv.port, self.cert_path, "GET", "/api/v1/health")
                self.assertEqual(st_lh, 200)
                self.assertEqual(data_lh["ok"], True)

                # Unauthenticated requests rejected
                for ep in ("/api/v1/bootstrap", "/api/v1/config", "/api/v1/devices"):
                    st_unauth, _ = _https_request("127.0.0.1", srv.port, self.cert_path, "GET", ep)
                    self.assertEqual(st_unauth, 401)

                # Invalid login -> 401
                st_bad, _ = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {"username": "alice", "password": "wrong-password"},
                )
                self.assertEqual(st_bad, 401)

                # Valid login -> 200
                st_ok, login_data = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {
                        "username": "alice",
                        "password": "AliceSecret!99",
                        "client_platform": "android",
                        "client_device_id": "mi15",
                        "client_uuid": "android-uuid-1",
                    },
                )
                self.assertEqual(st_ok, 200)
                token = login_data["access_token"]
                self.assertIsInstance(token, str)
                self.assertGreaterEqual(len(token), 32)
                self.assertIsInstance(login_data["user"]["id"], int)
                self.assertEqual(login_data["user"]["username"], "alice")
                self.assertEqual(
                    login_data["server_config"],
                    {
                        "id_server": "",
                        "relay_server": "",
                        "key": "",
                        "api_server": "",
                    },
                )

                # Persistent keep-alive HTTPS connection reuse across multiple requests
                ctx = ssl.create_default_context(cafile=str(self.cert_path))
                ka = http.client.HTTPSConnection("127.0.0.1", srv.port, context=ctx, timeout=10.0)
                try:
                    ka.request("GET", "/api/v1/bootstrap", headers={"Authorization": f"Bearer {token}"})
                    r_boot = ka.getresponse()
                    boot_data = json.loads(r_boot.read().decode("utf-8"))
                    self.assertEqual(r_boot.status, 200)
                    self.assertEqual(boot_data["user"], login_data["user"])
                    self.assertEqual(boot_data["server_config"], login_data["server_config"])
                    self.assertEqual(boot_data["devices"], [])

                    ka.request("GET", "/api/v1/config", headers={"Authorization": f"Bearer {token}"})
                    r_cfg = ka.getresponse()
                    cfg_data = json.loads(r_cfg.read().decode("utf-8"))
                    self.assertEqual(r_cfg.status, 200)
                    self.assertIsInstance(cfg_data["updated_at"], int)
                    self.assertEqual(cfg_data["id_server"], "")
                finally:
                    ka.close()

                # Logout revokes token
                st_out, out_data = _https_request(
                    "127.0.0.1", srv.port, self.cert_path, "POST", "/api/v1/auth/logout", token=token
                )
                self.assertEqual(st_out, 200)
                self.assertEqual(out_data, {"ok": True})

                st_after, _ = _https_request(
                    "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/bootstrap", token=token
                )
                self.assertEqual(st_after, 401)
        finally:
            auth_logger.removeHandler(handler)
            auth_logger.setLevel(old_level)

        # Ensure neither plaintext password nor raw token appears in logs or SQLite DB
        logs = log_buf.getvalue()
        self.assertNotIn("AliceSecret!99", logs)
        self.assertNotIn(token, logs)

        conn = sqlite3.connect(str(self.db_path))
        try:
            pw_hashes = [r[0] for r in conn.execute("SELECT password_hash FROM users").fetchall()]
            token_hashes = [r[0] for r in conn.execute("SELECT token_hash FROM sessions").fetchall()]
            self.assertTrue(all(h.startswith("scrypt$") for h in pw_hashes))
            self.assertNotIn("AliceSecret!99", "".join(pw_hashes))
            self.assertNotIn(token, token_hashes)
        finally:
            conn.close()

    def test_registration_endpoints_return_404(self) -> None:
        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv:
            for path in ("/register", "/api/register", "/api/v1/auth/register", "/api/v1/auth/register/"):
                for method in ("GET", "POST", "PUT", "PATCH", "DELETE"):
                    st, _ = _https_request(
                        "127.0.0.1",
                        srv.port,
                        self.cert_path,
                        method,
                        path,
                        {"username": "hacker", "password": "pw"} if method in ("POST", "PUT", "PATCH") else None,
                    )
                    self.assertEqual(st, 404, f"Expected 404 for {method} {path}")

    def test_restart_persistence_and_explicit_empty_relay(self) -> None:
        code, _ = _run_admin(
            ["--db", str(self.db_path), "add-user", "alice", "--password-stdin"],
            "PersistPass#1\n",
        )
        self.assertEqual(code, 0)
        custom_key = base64.b64encode(bytes(range(32))).decode("ascii")
        code, _ = _run_admin(
            [
                "--db",
                str(self.db_path),
                "set-server-config",
                "--id-server",
                "hbbs.example.internal",
                "--relay-server",
                "",
                "--key",
                custom_key,
                "--api-server",
                "",
            ]
        )
        self.assertEqual(code, 0)

        # Run instance #1, log in, bind device
        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv1:
            st, login1 = _https_request(
                "127.0.0.1",
                srv1.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "alice", "password": "PersistPass#1"},
            )
            self.assertEqual(st, 200)
            token1 = login1["access_token"]
            self.assertEqual(login1["server_config"]["relay_server"], "")
            self.assertIs(type(login1["server_config"]["relay_server"]), str)

            st_bind, bind_resp = _https_request(
                "127.0.0.1",
                srv1.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "555666777",
                    "device_uuid": "uuid-persist-win",
                    "hostname": "DEV-WORKSTATION",
                    "os": "windows",
                    "alias": "主力开发机",
                    "unattended_enabled": True,
                },
                token=token1,
            )
            self.assertEqual(st_bind, 200)
            self.assertEqual(bind_resp["device"]["peer_id"], "555666777")

        # Re-open same DB in instance #2 (simulating service restart / upgrade)
        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv2:
            st_boot, boot2 = _https_request(
                "127.0.0.1", srv2.port, self.cert_path, "GET", "/api/v1/bootstrap", token=token1
            )
            self.assertEqual(st_boot, 200)
            self.assertEqual(boot2["user"]["username"], "alice")
            # Server config must NOT be reset back to default seed
            self.assertEqual(boot2["server_config"]["id_server"], "hbbs.example.internal")
            self.assertEqual(boot2["server_config"]["relay_server"], "")
            self.assertEqual(boot2["server_config"]["api_server"], "")
            self.assertEqual(len(boot2["devices"]), 1)
            self.assertEqual(boot2["devices"][0]["alias"], "主力开发机")
            self.assertTrue(boot2["devices"][0]["unattended_enabled"])

            st_cfg, cfg2 = _https_request(
                "127.0.0.1", srv2.port, self.cert_path, "GET", "/api/v1/config", token=token1
            )
            self.assertEqual(st_cfg, 200)
            self.assertEqual(cfg2["relay_server"], "")

    def test_disabled_user_revocation_enable_and_password_reset(self) -> None:
        code, _ = _run_admin(
            ["--db", str(self.db_path), "add-user", "bob", "--password-stdin"],
            "BobPass#1\n",
        )
        self.assertEqual(code, 0)
        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv:
            st, d1 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "bob", "password": "BobPass#1"},
            )
            self.assertEqual(st, 200)
            tok1 = d1["access_token"]

            # Disable user -> existing token immediately revoked + login returns 403
            code, _ = _run_admin(["--db", str(self.db_path), "disable-user", "bob"])
            self.assertEqual(code, 0)
            st_tok1, _ = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=tok1
            )
            self.assertEqual(st_tok1, 401)
            st_disabled_login, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "bob", "password": "BobPass#1"},
            )
            self.assertEqual(st_disabled_login, 403)

            # Re-enable -> login succeeds again
            code, _ = _run_admin(["--db", str(self.db_path), "enable-user", "bob"])
            self.assertEqual(code, 0)
            st2, d2 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "bob", "password": "BobPass#1"},
            )
            self.assertEqual(st2, 200)
            tok2 = d2["access_token"]

            # Reset password -> revokes tok2, rejects old password, accepts new password
            code, _ = _run_admin(
                ["--db", str(self.db_path), "reset-password", "bob", "--password-stdin"],
                "BobPass#2\n",
            )
            self.assertEqual(code, 0)
            st_tok2, _ = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=tok2
            )
            self.assertEqual(st_tok2, 401)
            st_old, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "bob", "password": "BobPass#1"},
            )
            self.assertEqual(st_old, 401)
            st_new, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "bob", "password": "BobPass#2"},
            )
            self.assertEqual(st_new, 200)

    def test_idempotent_bind_409_hijack_protection_heartbeat_offline_unbind_and_admin_cli(self) -> None:
        code, _ = _run_admin(
            ["--db", str(self.db_path), "add-user", "alice", "--password-stdin"],
            "AlicePass#1\n",
        )
        self.assertEqual(code, 0)
        code, _ = _run_admin(
            ["--db", str(self.db_path), "add-user", "bob", "--password-stdin"],
            "BobPass#1\n",
        )
        self.assertEqual(code, 0)

        code_lu, out_lu = _run_admin(["--db", str(self.db_path), "list-users", "--json"])
        self.assertEqual(code_lu, 0)
        users_json = json.loads(out_lu)["users"]
        self.assertEqual([u["username"] for u in users_json], ["alice", "bob"])

        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv:
            _, alice_login = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "alice", "password": "AlicePass#1"},
            )
            _, bob_login = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "bob", "password": "BobPass#1"},
            )
            alice_tok = alice_login["access_token"]
            bob_tok = bob_login["access_token"]

            # Non-Windows bind rejected
            st_android, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "111222333",
                    "device_uuid": "android-uuid",
                    "hostname": "Xiaomi15",
                    "os": "android",
                    "alias": "Phone",
                    "unattended_enabled": False,
                },
                token=alice_tok,
            )
            self.assertEqual(st_android, 400)

            # Alice binds Windows host
            st_b1, b1 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-uuid-1",
                    "hostname": "WIN-HOST-1",
                    "os": "Windows",
                    "alias": "公司开发机",
                    "unattended_enabled": True,
                },
                token=alice_tok,
            )
            self.assertEqual(st_b1, 200)
            self.assertEqual(b1["device"]["os"], "windows")
            self.assertTrue(b1["device"]["online"])
            self.assertEqual(b1["device"]["alias"], "公司开发机")

            # Idempotent re-bind by Alice with empty alias preserves existing non-empty alias
            st_b2, b2 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-uuid-1",
                    "hostname": "WIN-HOST-1-RENAMED",
                    "os": "windows",
                    "alias": "",
                    "unattended_enabled": False,
                },
                token=alice_tok,
            )
            self.assertEqual(st_b2, 200)
            self.assertEqual(b2["device"]["alias"], "公司开发机")
            self.assertEqual(b2["device"]["hostname"], "WIN-HOST-1-RENAMED")
            self.assertFalse(b2["device"]["unattended_enabled"])

            st_list, list_data = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=alice_tok
            )
            self.assertEqual(st_list, 200)
            self.assertEqual(len(list_data["devices"]), 1)

            # Bob cannot hijack by peer_id
            st_409_peer, err_peer = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "100200300",
                    "device_uuid": "bob-other-uuid",
                    "hostname": "BOB-PC",
                    "os": "windows",
                    "alias": "Hijack1",
                    "unattended_enabled": False,
                },
                token=bob_tok,
            )
            self.assertEqual(st_409_peer, 409)
            self.assertEqual(err_peer["error"], "DEVICE_OWNED_BY_OTHER_ACCOUNT")
            self.assertEqual(err_peer["message"], "该设备已绑定至其他账号，无法占用")

            # Bob cannot hijack by device_uuid even with different peer_id
            st_409_uuid, err_uuid = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "999888777",
                    "device_uuid": "win-uuid-1",
                    "hostname": "BOB-PC",
                    "os": "windows",
                    "alias": "Hijack2",
                    "unattended_enabled": False,
                },
                token=bob_tok,
            )
            self.assertEqual(st_409_uuid, 409)
            self.assertEqual(err_uuid["error"], "DEVICE_OWNED_BY_OTHER_ACCOUNT")

            # Bob cannot rename or unbind Alice's device
            st_bob_patch, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "PATCH",
                "/api/v1/devices/100200300",
                {"alias": "hacked"},
                token=bob_tok,
            )
            self.assertEqual(st_bob_patch, 403)
            st_bob_unbind, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/unbind",
                {"peer_id": "100200300"},
                token=bob_tok,
            )
            self.assertEqual(st_bob_unbind, 403)

            # Alice updates alias via PATCH
            st_patch, patch_data = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "PATCH",
                "/api/v1/devices/100200300",
                {"alias": "家里台式机"},
                token=alice_tok,
            )
            self.assertEqual(st_patch, 200)
            self.assertEqual(patch_data["device"]["alias"], "家里台式机")

            # Simulate stale last_seen_at > 90s -> online=False, then heartbeat restores online=True
            srv.httpd.store._conn.execute(
                "UPDATE devices SET last_seen_at = ? WHERE peer_id = ?",
                (int(time.time()) - 95, "100200300"),
            )
            _, stale_list = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=alice_tok
            )
            self.assertFalse(stale_list["devices"][0]["online"])

            st_hb, hb_data = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/heartbeat",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-uuid-1",
                    "hostname": "WIN-HOST-1-LIVE",
                    "unattended_enabled": True,
                },
                token=alice_tok,
            )
            self.assertEqual(st_hb, 200)
            self.assertTrue(hb_data["device"]["online"])
            self.assertEqual(hb_data["device"]["hostname"], "WIN-HOST-1-LIVE")
            self.assertTrue(hb_data["device"]["unattended_enabled"])

            # Offline marks last_seen_at = 0 -> online = False
            st_off, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/offline",
                {"peer_id": "100200300", "device_uuid": "win-uuid-1"},
                token=alice_tok,
            )
            self.assertEqual(st_off, 200)
            _, off_list = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=alice_tok
            )
            self.assertEqual(off_list["devices"][0]["last_seen_at"], 0)
            self.assertFalse(off_list["devices"][0]["online"])

            # Alice unbinds -> removed, and now Bob can bind it cleanly
            st_unbind, unbind_data = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/unbind",
                {"peer_id": "100200300"},
                token=alice_tok,
            )
            self.assertEqual(st_unbind, 200)
            self.assertTrue(unbind_data["deleted"])

            _, after_unbind = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=alice_tok
            )
            self.assertEqual(after_unbind["devices"], [])

            st_bob_bind, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-uuid-1",
                    "hostname": "WIN-HOST-1",
                    "os": "windows",
                    "alias": "Bob主机",
                    "unattended_enabled": False,
                },
                token=bob_tok,
            )
            self.assertEqual(st_bob_bind, 200)

        # Admin CLI list-devices & unbind-device
        code_ld, out_ld = _run_admin(["--db", str(self.db_path), "list-devices", "--json"])
        self.assertEqual(code_ld, 0)
        devs = json.loads(out_ld)["devices"]
        self.assertEqual(len(devs), 1)
        self.assertEqual(devs[0]["username"], "bob")

        code_ud, _ = _run_admin(["--db", str(self.db_path), "unbind-device", "100200300"])
        self.assertEqual(code_ud, 0)
        code_ld2, out_ld2 = _run_admin(["--db", str(self.db_path), "list-devices", "--json"])
        self.assertEqual(code_ld2, 0)
        self.assertEqual(json.loads(out_ld2)["devices"], [])

    def test_tailscale_ip_migration_validation_bind_and_heartbeat(self) -> None:
        # Legacy DB without tailscale_ip column migrates cleanly on startup.
        legacy_conn = sqlite3.connect(str(self.db_path))
        try:
            legacy_conn.executescript(
                """
                CREATE TABLE users (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    username TEXT NOT NULL UNIQUE,
                    password_hash TEXT NOT NULL,
                    role TEXT NOT NULL DEFAULT 'user',
                    is_active INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE devices (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                    peer_id TEXT NOT NULL UNIQUE,
                    device_uuid TEXT NOT NULL UNIQUE,
                    hostname TEXT NOT NULL DEFAULT '',
                    alias TEXT NOT NULL DEFAULT '',
                    os TEXT NOT NULL,
                    unattended_enabled INTEGER NOT NULL DEFAULT 0,
                    last_seen_at INTEGER NOT NULL DEFAULT 0,
                    bound_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                INSERT INTO users (username, password_hash, role, is_active, created_at, updated_at)
                VALUES ('alice', 'scrypt$16384$8$1$YQ==$YQ==', 'user', 1, 100, 100);
                INSERT INTO devices (
                    user_id, peer_id, device_uuid, hostname, alias, os,
                    unattended_enabled, last_seen_at, bound_at, updated_at
                )
                VALUES (1, '777888999', 'legacy-uuid', 'LEGACY-HOST', 'Legacy', 'windows', 1, 100, 100, 100);
                """
            )
            legacy_conn.commit()
        finally:
            legacy_conn.close()

        code, _ = _run_admin(
            ["--db", str(self.db_path), "reset-password", "alice", "--password-stdin"],
            "AliceTailscale#1\n",
        )
        self.assertEqual(code, 0)

        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv:
            cols = {
                row[1]
                for row in srv.httpd.store._conn.execute("PRAGMA table_info(devices)").fetchall()
            }
            self.assertIn("tailscale_ip", cols)

            st_login, login_data = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "alice", "password": "AliceTailscale#1"},
            )
            self.assertEqual(st_login, 200)
            token = login_data["access_token"]

            st_boot, boot = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/bootstrap", token=token
            )
            self.assertEqual(st_boot, 200)
            self.assertEqual(boot["devices"][0]["tailscale_ip"], "")

            # Invalid tailscale_ip values return 400 INVALID_REQUEST on bind and heartbeat.
            for bad in ("192.168.1.10", "100.63.255.255", "100.128.0.0", "fd7a:115c::1", "bad-ip", 123):
                st_bad_bind, err_bind = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/bind",
                    {
                        "peer_id": "100200300",
                        "device_uuid": "win-ts-1",
                        "hostname": "TS-HOST",
                        "os": "windows",
                        "tailscale_ip": bad,
                    },
                    token=token,
                )
                self.assertEqual(st_bad_bind, 400, f"expected 400 for bind tailscale_ip={bad!r}")
                self.assertEqual(err_bind["error"], "INVALID_REQUEST")

            # Bind with valid Tailscale CGNAT IP.
            st_b1, b1 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-ts-1",
                    "hostname": "TS-HOST",
                    "os": "windows",
                    "tailscale_ip": " 100.64.12.34 ",
                },
                token=token,
            )
            self.assertEqual(st_b1, 200)
            self.assertEqual(b1["device"]["tailscale_ip"], "100.64.12.34")

            # Omitting tailscale_ip on bind preserves existing IP.
            st_b2, b2 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-ts-1",
                    "hostname": "TS-HOST-2",
                    "os": "windows",
                },
                token=token,
            )
            self.assertEqual(st_b2, 200)
            self.assertEqual(b2["device"]["tailscale_ip"], "100.64.12.34")

            # Omitting tailscale_ip on heartbeat preserves existing IP.
            st_hb1, hb1 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/heartbeat",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-ts-1",
                },
                token=token,
            )
            self.assertEqual(st_hb1, 200)
            self.assertEqual(hb1["device"]["tailscale_ip"], "100.64.12.34")

            # Invalid tailscale_ip on heartbeat returns 400 INVALID_REQUEST and does not overwrite.
            st_bad_hb, err_hb = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/heartbeat",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-ts-1",
                    "tailscale_ip": "10.0.0.5",
                },
                token=token,
            )
            self.assertEqual(st_bad_hb, 400)
            self.assertEqual(err_hb["error"], "INVALID_REQUEST")

            # Valid tailscale_ip update on heartbeat updates the stored IP.
            st_hb2, hb2 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/heartbeat",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-ts-1",
                    "tailscale_ip": "100.127.255.254",
                },
                token=token,
            )
            self.assertEqual(st_hb2, 200)
            self.assertEqual(hb2["device"]["tailscale_ip"], "100.127.255.254")

            # Explicit "" on heartbeat clears tailscale_ip.
            st_hb3, hb3 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/heartbeat",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-ts-1",
                    "tailscale_ip": "",
                },
                token=token,
            )
            self.assertEqual(st_hb3, 200)
            self.assertEqual(hb3["device"]["tailscale_ip"], "")

            # Re-set via heartbeat then clear via explicit "" on bind.
            _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/heartbeat",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-ts-1",
                    "tailscale_ip": "100.100.100.100",
                },
                token=token,
            )
            st_b3, b3 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {
                    "peer_id": "100200300",
                    "device_uuid": "win-ts-1",
                    "os": "windows",
                    "tailscale_ip": "",
                },
                token=token,
            )
            self.assertEqual(st_b3, 200)
            self.assertEqual(b3["device"]["tailscale_ip"], "")

            _, list_resp = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=token
            )
            by_peer = {d["peer_id"]: d for d in list_resp["devices"]}
            self.assertEqual(by_peer["100200300"]["tailscale_ip"], "")
            self.assertEqual(by_peer["777888999"]["tailscale_ip"], "")

    def test_account_device_access_key_lifecycle_and_migration(self) -> None:
        db_path = self.db_path.parent / "auth_access_key.db"
        # Simulate pre-existing production DB without users.device_access_key
        raw_conn = sqlite3.connect(str(db_path))
        try:
            raw_conn.executescript(
                """
                CREATE TABLE users (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    username TEXT NOT NULL UNIQUE,
                    password_hash TEXT NOT NULL,
                    role TEXT NOT NULL DEFAULT 'user',
                    is_active INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE devices (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    user_id INTEGER NOT NULL,
                    peer_id TEXT NOT NULL UNIQUE,
                    device_uuid TEXT NOT NULL UNIQUE,
                    hostname TEXT NOT NULL DEFAULT '',
                    alias TEXT NOT NULL DEFAULT '',
                    os TEXT NOT NULL,
                    unattended_enabled INTEGER NOT NULL DEFAULT 0,
                    last_seen_at INTEGER NOT NULL DEFAULT 0,
                    bound_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                """
            )
            legacy_hash = desklink_auth_server.hash_password("legacy-pass-1")
            raw_conn.execute(
                """
                INSERT INTO users (username, password_hash, role, is_active, created_at, updated_at)
                VALUES (?, ?, 'user', 1, 1000, 1000)
                """,
                ("legacy_owner", legacy_hash),
            )
            user_id = raw_conn.execute(
                "SELECT id FROM users WHERE username = 'legacy_owner'"
            ).fetchone()[0]
            raw_conn.execute(
                """
                INSERT INTO devices (
                    user_id, peer_id, device_uuid, hostname, alias, os,
                    unattended_enabled, last_seen_at, bound_at, updated_at
                )
                VALUES (?, '112233445', 'win-legacy-1', 'LEGACY-PC', '', 'windows', 1, 1000, 1000, 1000)
                """,
                (user_id,),
            )
            raw_conn.commit()
        finally:
            raw_conn.close()

        store = desklink_auth_server.AuthStore(db_path=db_path)
        store.create_user("alice", "AlicePass#1")
        store.create_user("bob", "BobPass#2")
        listed_users = store.list_users()
        listed_devices = store.admin_list_devices()
        for entry in listed_users:
            self.assertNotIn("device_access_key", entry)
        for entry in listed_devices:
            self.assertNotIn("device_access_key", entry)
        store.close()

        with _RunningHTTPSServer(db_path, self.cert_path, self.key_path) as srv:
            st_l, legacy_login = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "legacy_owner", "password": "legacy-pass-1"},
            )
            self.assertEqual(st_l, 200)
            legacy_key = legacy_login["device_access_key"]
            self.assertGreaterEqual(len(legacy_key), 24)
            self.assertLessEqual(len(legacy_key), 100)

            st_lb, legacy_boot = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/bootstrap",
                token=legacy_login["access_token"],
            )
            self.assertEqual(st_lb, 200)
            self.assertEqual(legacy_boot["device_access_key"], legacy_key)
            self.assertEqual(legacy_boot["devices"][0]["peer_id"], "112233445")

            st_a, alice_login = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "alice", "password": "AlicePass#1"},
            )
            st_b, bob_login = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "bob", "password": "BobPass#2"},
            )
            self.assertEqual(st_a, 200)
            self.assertEqual(st_b, 200)
            self.assertNotEqual(alice_login["device_access_key"], bob_login["device_access_key"])
            self.assertNotEqual(alice_login["device_access_key"], legacy_key)

        # Resetting password rotates device_access_key cleanly
        store2 = desklink_auth_server.AuthStore(db_path=db_path)
        revoked = store2.reset_password("alice", "AlicePass#2")
        self.assertGreaterEqual(revoked, 1)
        store2.close()

        with _RunningHTTPSServer(db_path, self.cert_path, self.key_path) as srv:
            st_a2, alice_login2 = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "alice", "password": "AlicePass#2"},
            )
            self.assertEqual(st_a2, 200)
            self.assertNotEqual(alice_login2["device_access_key"], alice_login["device_access_key"])

    def test_login_rate_limit_429_and_reset_on_success(self) -> None:
        code, _ = _run_admin(
            ["--db", str(self.db_path), "add-user", "alice", "--password-stdin"],
            "AliceRate#1\n",
        )
        self.assertEqual(code, 0)
        code, _ = _run_admin(
            ["--db", str(self.db_path), "add-user", "bob", "--password-stdin"],
            "BobRate#1\n",
        )
        self.assertEqual(code, 0)

        fake_now = [1_770_000_000]

        with patch.object(desklink_auth_server, "_now_epoch", side_effect=lambda: fake_now[0]):
            with _RunningHTTPSServer(
                self.db_path,
                self.cert_path,
                self.key_path,
                login_rate_limit_max_failures=3,
                login_rate_limit_window_seconds=300,
            ) as srv:
                # 2 failures followed by a successful login resets the counter.
                for _ in range(2):
                    st, _ = _https_request(
                        "127.0.0.1",
                        srv.port,
                        self.cert_path,
                        "POST",
                        "/api/v1/auth/login",
                        {"username": "alice", "password": "wrong"},
                    )
                    self.assertEqual(st, 401)

                st_reset, _ = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {"username": "alice", "password": "AliceRate#1"},
                )
                self.assertEqual(st_reset, 200)

                # 3 consecutive failures hit the limit -> 4th attempt returns 429.
                for _ in range(3):
                    st, _ = _https_request(
                        "127.0.0.1",
                        srv.port,
                        self.cert_path,
                        "POST",
                        "/api/v1/auth/login",
                        {"username": "alice", "password": "wrong"},
                    )
                    self.assertEqual(st, 401)

                st_429, err_429 = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {"username": "alice", "password": "AliceRate#1"},
                )
                self.assertEqual(st_429, 429)
                self.assertEqual(err_429["error"], "TOO_MANY_REQUESTS")
                self.assertEqual(err_429["message"], "登录尝试过于频繁，请稍后再试")

                # Different username and different proxied client IP remain unaffected.
                st_bob, _ = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {"username": "bob", "password": "BobRate#1"},
                )
                self.assertEqual(st_bob, 200)

                st_other_ip, _ = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {"username": "alice", "password": "AliceRate#1"},
                    extra_headers={"X-Real-IP": "203.0.113.55"},
                )
                self.assertEqual(st_other_ip, 200)

                # After the rate-limit window elapses, login succeeds again.
                fake_now[0] += 300
                st_after_window, _ = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {"username": "alice", "password": "AliceRate#1"},
                )
                self.assertEqual(st_after_window, 200)

    def test_throttled_session_pruning_and_heartbeat_write_skip(self) -> None:
        code, _ = _run_admin(
            ["--db", str(self.db_path), "add-user", "alice", "--password-stdin"],
            "AlicePrune#1\n",
        )
        self.assertEqual(code, 0)

        fake_now = [1_770_100_000]

        with patch.object(desklink_auth_server, "_now_epoch", side_effect=lambda: fake_now[0]):
            with _RunningHTTPSServer(
                self.db_path,
                self.cert_path,
                self.key_path,
                session_prune_interval_seconds=600,
                heartbeat_write_throttle_seconds=15,
            ) as srv:
                store = srv.httpd.store
                st_login, login_data = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {"username": "alice", "password": "AlicePrune#1"},
                )
                self.assertEqual(st_login, 200)
                active_token = login_data["access_token"]
                user_id = int(login_data["user"]["id"])

                # Seed one expired and one revoked session row.
                with store._lock:
                    store._conn.execute(
                        """
                        INSERT INTO sessions (
                            token_hash, user_id, client_platform, client_device_id,
                            client_uuid, created_at, expires_at, revoked, last_used_at
                        )
                        VALUES (?, ?, 'android', 'old-1', 'u1', ?, ?, 0, ?)
                        """,
                        ("expired-hash-1", user_id, fake_now[0] - 1000, fake_now[0] - 10, fake_now[0] - 1000),
                    )
                    store._conn.execute(
                        """
                        INSERT INTO sessions (
                            token_hash, user_id, client_platform, client_device_id,
                            client_uuid, created_at, expires_at, revoked, last_used_at
                        )
                        VALUES (?, ?, 'android', 'old-2', 'u2', ?, ?, 1, ?)
                        """,
                        ("revoked-hash-1", user_id, fake_now[0] - 500, fake_now[0] + 3600, fake_now[0] - 500),
                    )

                # Within 600s throttle interval, authenticate_bearer does not prune yet.
                fake_now[0] += 100
                st_dev1, _ = _https_request(
                    "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=active_token
                )
                self.assertEqual(st_dev1, 200)
                remaining_before = {
                    r[0] for r in store._conn.execute("SELECT token_hash FROM sessions").fetchall()
                }
                self.assertIn("expired-hash-1", remaining_before)
                self.assertIn("revoked-hash-1", remaining_before)

                # Once 600s elapse, throttled pruning deletes expired & revoked rows while preserving active.
                fake_now[0] += 500
                st_dev2, _ = _https_request(
                    "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/devices", token=active_token
                )
                self.assertEqual(st_dev2, 200)
                remaining_after = {
                    r[0] for r in store._conn.execute("SELECT token_hash FROM sessions").fetchall()
                }
                self.assertNotIn("expired-hash-1", remaining_after)
                self.assertNotIn("revoked-hash-1", remaining_after)
                self.assertIn(desklink_auth_server.hash_token(active_token), remaining_after)

                # Bind device, then verify unchanged heartbeat <15s skips SQLite UPDATE.
                st_bind, bind_data = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/bind",
                    {
                        "peer_id": "200300400",
                        "device_uuid": "win-throttle-1",
                        "hostname": "WIN-FAST",
                        "os": "windows",
                        "unattended_enabled": True,
                        "tailscale_ip": "100.88.1.2",
                    },
                    token=active_token,
                )
                self.assertEqual(st_bind, 200)
                bound_seen_at = bind_data["device"]["last_seen_at"]

                fake_now[0] += 5
                changes_before = store._conn.total_changes
                st_hb_skip, hb_skip = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/heartbeat",
                    {
                        "peer_id": "200300400",
                        "device_uuid": "win-throttle-1",
                        "hostname": "WIN-FAST",
                        "os": "windows",
                        "unattended_enabled": True,
                        "tailscale_ip": "100.88.1.2",
                    },
                    token=active_token,
                )
                self.assertEqual(st_hb_skip, 200)
                self.assertTrue(hb_skip["device"]["online"])
                self.assertEqual(hb_skip["device"]["last_seen_at"], bound_seen_at)
                self.assertEqual(store._conn.total_changes, changes_before)

                # Metadata change within <15s still writes immediately.
                fake_now[0] += 2
                st_hb_meta, hb_meta = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/heartbeat",
                    {
                        "peer_id": "200300400",
                        "device_uuid": "win-throttle-1",
                        "hostname": "WIN-FAST-2",
                        "unattended_enabled": True,
                        "tailscale_ip": "100.88.1.2",
                    },
                    token=active_token,
                )
                self.assertEqual(st_hb_meta, 200)
                self.assertEqual(hb_meta["device"]["hostname"], "WIN-FAST-2")
                self.assertEqual(hb_meta["device"]["last_seen_at"], fake_now[0])
                self.assertGreater(store._conn.total_changes, changes_before)

                # Unchanged heartbeat after >=15s writes updated last_seen_at.
                fake_now[0] += 15
                changes_before_aged = store._conn.total_changes
                st_hb_aged, hb_aged = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/heartbeat",
                    {
                        "peer_id": "200300400",
                        "device_uuid": "win-throttle-1",
                        "hostname": "WIN-FAST-2",
                        "unattended_enabled": True,
                        "tailscale_ip": "100.88.1.2",
                    },
                    token=active_token,
                )
                self.assertEqual(st_hb_aged, 200)
                self.assertEqual(hb_aged["device"]["last_seen_at"], fake_now[0])
                self.assertGreater(store._conn.total_changes, changes_before_aged)

    def test_wallpaper_migration_validation_bind_heartbeat_and_throttle_bypass(self) -> None:
        # Legacy DB without wallpaper_b64 column migrates cleanly and preserves data.
        legacy_conn = sqlite3.connect(str(self.db_path))
        try:
            legacy_conn.executescript(
                """
                CREATE TABLE users (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    username TEXT NOT NULL UNIQUE,
                    password_hash TEXT NOT NULL,
                    role TEXT NOT NULL DEFAULT 'user',
                    is_active INTEGER NOT NULL DEFAULT 1,
                    created_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL
                );
                CREATE TABLE devices (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                    peer_id TEXT NOT NULL UNIQUE,
                    device_uuid TEXT NOT NULL UNIQUE,
                    hostname TEXT NOT NULL DEFAULT '',
                    alias TEXT NOT NULL DEFAULT '',
                    os TEXT NOT NULL,
                    unattended_enabled INTEGER NOT NULL DEFAULT 0,
                    last_seen_at INTEGER NOT NULL DEFAULT 0,
                    bound_at INTEGER NOT NULL,
                    updated_at INTEGER NOT NULL,
                    tailscale_ip TEXT NOT NULL DEFAULT ''
                );
                INSERT INTO users (username, password_hash, role, is_active, created_at, updated_at)
                VALUES ('alice', 'scrypt$16384$8$1$YQ==$YQ==', 'user', 1, 100, 100);
                INSERT INTO devices (
                    user_id, peer_id, device_uuid, hostname, alias, os,
                    unattended_enabled, last_seen_at, bound_at, updated_at, tailscale_ip
                )
                VALUES (1, '777888999', 'legacy-wp-uuid', 'LEGACY-WP', 'Legacy', 'windows', 1, 100, 100, 100, '100.64.0.9');
                """
            )
            legacy_conn.commit()
        finally:
            legacy_conn.close()

        code, _ = _run_admin(
            ["--db", str(self.db_path), "reset-password", "alice", "--password-stdin"],
            "AliceWallpaper#1\n",
        )
        self.assertEqual(code, 0)

        jpeg_bytes = b"\xff\xd8\xff\xe0" + (b"\x11\x22\x33" * 20)
        png_bytes = b"\x89PNG\r\n\x1a\n" + (b"\x00\x01\x02" * 20)
        webp_bytes = b"RIFF\x24\x00\x00\x00WEBP" + (b"\xaa\xbb\xcc" * 10)
        large_jpeg_bytes = b"\xff\xd8\xff\xe0" + (b"\x55" * (90 * 1024))  # > 64KB body

        jpeg_b64 = base64.b64encode(jpeg_bytes).decode("ascii")
        png_b64 = base64.b64encode(png_bytes).decode("ascii")
        webp_b64 = base64.b64encode(webp_bytes).decode("ascii")
        large_jpeg_b64 = base64.b64encode(large_jpeg_bytes).decode("ascii")
        oversized_decoded_b64 = base64.b64encode(
            b"\xff\xd8\xff\xe0" + (b"\x00" * (128 * 1024))
        ).decode("ascii")
        oversized_chars = "A" * 180_001

        # Direct validator checks
        self.assertEqual(desklink_auth_server._validate_wallpaper_b64("   \n\t "), "")
        self.assertEqual(desklink_auth_server._validate_wallpaper_b64(f"  {jpeg_b64} \n"), jpeg_b64)
        self.assertEqual(desklink_auth_server._validate_wallpaper_b64(png_b64), png_b64)
        self.assertEqual(desklink_auth_server._validate_wallpaper_b64(webp_b64), webp_b64)
        for bad_val in (
            123,
            None,
            "not-valid-base64!!!",
            base64.b64encode(b"plain-text-not-image").decode("ascii"),
            base64.b64encode(b"RIFF\x00\x00\x00\x00AVI ").decode("ascii"),
            oversized_decoded_b64,
            oversized_chars,
        ):
            with self.assertRaises(ValueError):
                desklink_auth_server._validate_wallpaper_b64(bad_val)

        fake_now = [1_770_200_000]
        with patch.object(desklink_auth_server, "_now_epoch", side_effect=lambda: fake_now[0]):
            with _RunningHTTPSServer(
                self.db_path,
                self.cert_path,
                self.key_path,
                heartbeat_write_throttle_seconds=15,
            ) as srv:
                store = srv.httpd.store
                cols = {
                    row[1]
                    for row in store._conn.execute("PRAGMA table_info(devices)").fetchall()
                }
                self.assertIn("wallpaper_b64", cols)

                st_login, login_data = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/auth/login",
                    {"username": "alice", "password": "AliceWallpaper#1"},
                )
                self.assertEqual(st_login, 200)
                token = login_data["access_token"]

                st_boot, boot = _https_request(
                    "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/bootstrap", token=token
                )
                self.assertEqual(st_boot, 200)
                self.assertEqual(boot["devices"][0]["wallpaper_b64"], "")
                self.assertEqual(boot["devices"][0]["tailscale_ip"], "100.64.0.9")

                # Invalid wallpaper_b64 returns 400 on bind and heartbeat.
                for bad in (123, None, "bad!b64", base64.b64encode(b"not-img").decode("ascii"), oversized_decoded_b64):
                    st_bad_b, err_b = _https_request(
                        "127.0.0.1",
                        srv.port,
                        self.cert_path,
                        "POST",
                        "/api/v1/devices/bind",
                        {
                            "peer_id": "300400500",
                            "device_uuid": "win-wp-1",
                            "hostname": "WP-HOST",
                            "os": "windows",
                            "wallpaper_b64": bad,
                        },
                        token=token,
                    )
                    self.assertEqual(st_bad_b, 400)
                    self.assertEqual(err_b["error"], "INVALID_REQUEST")

                # Bind with >64KB JSON body (90KB JPEG) succeeds.
                st_b1, b1 = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/bind",
                    {
                        "peer_id": "300400500",
                        "device_uuid": "win-wp-1",
                        "hostname": "WP-HOST",
                        "os": "windows",
                        "wallpaper_b64": f" {large_jpeg_b64} ",
                    },
                    token=token,
                )
                self.assertEqual(st_b1, 200)
                self.assertEqual(b1["device"]["wallpaper_b64"], large_jpeg_b64)

                revision = hashlib.sha256(large_jpeg_b64.encode("ascii")).hexdigest()
                for path in ("/api/v1/devices", "/api/v1/bootstrap"):
                    status, summary = _https_request(
                        "127.0.0.1", srv.port, self.cert_path, "GET", path, token=token,
                        extra_headers={"X-DeskLink-Wallpapers": "revisions"},
                    )
                    self.assertEqual(status, 200)
                    device = next(d for d in summary["devices"] if d["peer_id"] == "300400500")
                    self.assertNotIn("wallpaper_b64", device)
                    self.assertEqual(device["wallpaper_rev"], revision)
                for rev, expected in ((revision, {"300400500": large_jpeg_b64}), ("0" * 64, {})):
                    status, images = _https_request(
                        "127.0.0.1", srv.port, self.cert_path, "POST",
                        "/api/v1/devices/wallpapers",
                        {"revisions": {"300400500": rev, "other-peer": rev}}, token=token,
                    )
                    self.assertEqual((status, images["wallpapers"]), (200, expected))
                self.assertEqual(srv.httpd.store.device_wallpapers(-1, {"300400500": revision}), {})
                status, _ = _https_request(
                    "127.0.0.1", srv.port, self.cert_path, "POST", "/api/v1/devices/wallpapers",
                    {"revisions": {str(i): revision for i in range(9)}}, token=token,
                )
                self.assertEqual(status, 400)

                # Omitting wallpaper_b64 on re-bind preserves existing wallpaper.
                st_b2, b2 = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/bind",
                    {
                        "peer_id": "300400500",
                        "device_uuid": "win-wp-1",
                        "hostname": "WP-HOST",
                        "os": "windows",
                    },
                    token=token,
                )
                self.assertEqual(st_b2, 200)
                self.assertEqual(b2["device"]["wallpaper_b64"], large_jpeg_b64)

                # Unchanged heartbeat within 15s (both omitting or matching wallpaper) skips DB write.
                fake_now[0] += 3
                changes_before = store._conn.total_changes
                st_hb_skip, hb_skip = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/heartbeat",
                    {
                        "peer_id": "300400500",
                        "device_uuid": "win-wp-1",
                        "hostname": "WP-HOST",
                    },
                    token=token,
                )
                self.assertEqual(st_hb_skip, 200)
                self.assertEqual(hb_skip["device"]["wallpaper_b64"], large_jpeg_b64)
                self.assertEqual(store._conn.total_changes, changes_before)

                # Changed wallpaper_b64 within throttle window bypasses throttle & writes immediately!
                fake_now[0] += 2
                st_hb_png, hb_png = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/heartbeat",
                    {
                        "peer_id": "300400500",
                        "device_uuid": "win-wp-1",
                        "hostname": "WP-HOST",
                        "wallpaper_b64": png_b64,
                    },
                    token=token,
                )
                self.assertEqual(st_hb_png, 200)
                self.assertEqual(hb_png["device"]["wallpaper_b64"], png_b64)
                self.assertEqual(hb_png["device"]["last_seen_at"], fake_now[0])
                self.assertGreater(store._conn.total_changes, changes_before)

                # Invalid wallpaper on heartbeat returns 400 and preserves PNG.
                st_bad_hb, err_hb = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/heartbeat",
                    {
                        "peer_id": "300400500",
                        "device_uuid": "win-wp-1",
                        "wallpaper_b64": "not-valid-base64!!!",
                    },
                    token=token,
                )
                self.assertEqual(st_bad_hb, 400)
                self.assertEqual(err_hb["error"], "INVALID_REQUEST")

                # Explicit empty string clears wallpaper_b64 immediately.
                fake_now[0] += 1
                st_hb_clear, hb_clear = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/heartbeat",
                    {
                        "peer_id": "300400500",
                        "device_uuid": "win-wp-1",
                        "wallpaper_b64": "",
                    },
                    token=token,
                )
                self.assertEqual(st_hb_clear, 200)
                self.assertEqual(hb_clear["device"]["wallpaper_b64"], "")

                # WebP accepted on bind.
                st_b3, b3 = _https_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "POST",
                    "/api/v1/devices/bind",
                    {
                        "peer_id": "300400500",
                        "device_uuid": "win-wp-1",
                        "os": "windows",
                        "wallpaper_b64": webp_b64,
                    },
                    token=token,
                )
                self.assertEqual(st_b3, 200)
                self.assertEqual(b3["device"]["wallpaper_b64"], webp_b64)

    def test_parse_semver_and_is_newer_release(self) -> None:
        self.assertEqual(desklink_auth_server.parse_semver("0.0.0"), (0, 0, 0))
        self.assertEqual(desklink_auth_server.parse_semver(" 1.5.4 "), (1, 5, 4))
        self.assertEqual(desklink_auth_server.parse_semver("10.20.30"), (10, 20, 30))

        for bad in ("", "1.5", "1.5.4.1", "v1.5.4", "1.5.4-beta", "01.2.3", "-1.0.0", "a.b.c", 123):
            with self.assertRaises(ValueError, msg=f"Expected ValueError for {bad!r}"):
                desklink_auth_server.parse_semver(bad)  # type: ignore[arg-type]

        # Semver comparisons
        self.assertTrue(desklink_auth_server.is_newer_release("2.0.0", 1, "1.9.9", 999))
        self.assertTrue(desklink_auth_server.is_newer_release("1.6.0", 0, "1.5.9", 500))
        self.assertTrue(desklink_auth_server.is_newer_release("1.5.4", 72, "1.5.3", 71))
        self.assertFalse(desklink_auth_server.is_newer_release("1.5.3", 999, "1.5.4", 72))

        # Equal semver build_number tie-breaker
        self.assertTrue(desklink_auth_server.is_newer_release("1.5.4", 72, "1.5.4", 71))
        self.assertTrue(desklink_auth_server.is_newer_release("1.5.4", 72, "1.5.4", 0))
        self.assertFalse(desklink_auth_server.is_newer_release("1.5.4", 72, "1.5.4", 72))
        self.assertFalse(desklink_auth_server.is_newer_release("1.5.4", 71, "1.5.4", 72))
        self.assertFalse(desklink_auth_server.is_newer_release("1.5.4", 0, "1.5.4", 0))
        self.assertFalse(desklink_auth_server.is_newer_release("1.5.4", 0, "1.5.4", 71))

    def test_updates_latest_endpoint_validation_empty_and_version_comparison(self) -> None:
        valid_sha = "A" * 64
        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv:
            # Empty releases -> 200 with has_update=False, latest=None, Cache-Control: no-store
            st_empty, hdrs_empty, raw_empty = _https_raw_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64",
            )
            self.assertEqual(st_empty, 200)
            self.assertEqual(hdrs_empty.get("cache-control"), "no-store")
            self.assertEqual(
                json.loads(raw_empty.decode("utf-8")),
                {
                    "has_update": False,
                    "current_version": "0.0.0",
                    "current_build": 0,
                    "latest": None,
                },
            )

            # Invalid query parameters return 400 INVALID_REQUEST
            for bad_query in (
                "/api/v1/updates/latest",
                "/api/v1/updates/latest?platform=linux&arch=x64",
                "/api/v1/updates/latest?platform=windows&arch=arm64",
                "/api/v1/updates/latest?platform=windows&arch=x64&channel=bad_chan",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_version=bad",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_build=-1",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_build=abc",
            ):
                st_bad, err_bad = _https_request("127.0.0.1", srv.port, self.cert_path, "GET", bad_query)
                self.assertEqual(st_bad, 400, f"expected 400 for {bad_query}")
                self.assertEqual(err_bad["error"], "INVALID_REQUEST")

            # Direct store validation checks
            for bad_kwargs in (
                {"platform": "macos"},
                {"arch": "x86"},
                {"channel": "bad_channel"},
                {"version": "1.5"},
                {"build_number": -1},
                {"sha256": "zz" * 32},
                {"file_size": 0},
                {"download_url": "http://example.com/app.exe"},
                {"download_url": "//evil.com/app.exe"},
                {"download_url": "http://localhost.evil.com/app.exe"},
            ):
                kwargs = {
                    "platform": "windows",
                    "arch": "x64",
                    "channel": "stable",
                    "version": "1.5.4",
                    "build_number": 72,
                    "download_url": "/releases/DeskLink-1.5.4-windows-x64-setup.exe",
                    "sha256": valid_sha,
                    "file_size": 1024,
                }
                kwargs.update(bad_kwargs)
                with self.assertRaises(ValueError):
                    srv.httpd.store.publish_release(**kwargs)

            published = srv.httpd.store.publish_release(
                platform="windows",
                arch="x64",
                channel="stable",
                version="1.5.4",
                build_number=72,
                download_url="/releases/DeskLink-1.5.4-windows-x64-setup.exe",
                sha256=valid_sha,
                file_size=2048,
                release_notes="稳定性改进",
                mandatory=True,
                min_supported_version="1.5.0",
                published_at=1_770_000_123,
            )
            self.assertEqual(published["sha256"], "a" * 64)
            self.assertIs(published["mandatory"], True)

            # Older semver -> has_update=True
            st_old, resp_old = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_version=1.5.3&current_build=71",
            )
            self.assertEqual(st_old, 200)
            self.assertTrue(resp_old["has_update"])
            self.assertEqual(resp_old["current_version"], "1.5.3")
            self.assertEqual(resp_old["current_build"], 71)
            self.assertEqual(resp_old["latest"]["version"], "1.5.4")
            self.assertEqual(resp_old["latest"]["build_number"], 72)
            self.assertEqual(resp_old["latest"]["sha256"], "a" * 64)
            self.assertIs(resp_old["latest"]["mandatory"], True)

            # Same semver, lower build_number -> has_update=True
            st_same_ver, resp_same_ver = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_version=1.5.4&current_build=71",
            )
            self.assertEqual(st_same_ver, 200)
            self.assertTrue(resp_same_ver["has_update"])

            # Same semver and same build_number -> has_update=False, latest still populated
            st_cur, resp_cur = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_version=1.5.4&current_build=72",
            )
            self.assertEqual(st_cur, 200)
            self.assertFalse(resp_cur["has_update"])
            self.assertIsNotNone(resp_cur["latest"])

            # Different channel with no release -> has_update=False, latest=None
            st_beta, resp_beta = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64&channel=beta",
            )
            self.assertEqual(st_beta, 200)
            self.assertFalse(resp_beta["has_update"])
            self.assertIsNone(resp_beta["latest"])

    def test_release_file_serving_range_and_security(self) -> None:
        releases_dir = self.tmp_dir / "releases"
        releases_dir.mkdir(parents=True, exist_ok=True)
        exe_name = "DeskLink-1.5.4-windows-x64-setup.exe"
        apk_name = "DeskLink-1.5.4-arm64-v8a-release.apk"
        exe_payload = bytes((i % 251 for i in range(140_000)))  # > 64KB chunk size
        apk_payload = b"PK\x03\x04dummy-apk-payload"

        (releases_dir / exe_name).write_bytes(exe_payload)
        (releases_dir / apk_name).write_bytes(apk_payload)
        (releases_dir / "notes.txt").write_text("do not serve", encoding="utf-8")
        (releases_dir / ".hidden.exe").write_bytes(b"hidden")
        sub_dir = releases_dir / "sub"
        sub_dir.mkdir()
        (sub_dir / "nested.exe").write_bytes(b"nested")

        with _RunningHTTPSServer(
            self.db_path,
            self.cert_path,
            self.key_path,
            releases_dir=releases_dir,
        ) as srv:
            # Full download via both /releases/<file> and /api/v1/releases/<file>
            for route_prefix in ("/releases/", "/api/v1/releases/"):
                st, hdrs, body = _https_raw_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "GET",
                    f"{route_prefix}{exe_name}",
                )
                self.assertEqual(st, 200)
                self.assertEqual(body, exe_payload)
                self.assertEqual(hdrs.get("content-length"), str(len(exe_payload)))
                self.assertEqual(hdrs.get("accept-ranges"), "bytes")
                self.assertEqual(hdrs.get("cache-control"), "public, max-age=3600")
                self.assertEqual(hdrs.get("content-type"), "application/octet-stream")

            st_apk, hdrs_apk, body_apk = _https_raw_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                f"/releases/{apk_name}",
            )
            self.assertEqual(st_apk, 200)
            self.assertEqual(body_apk, apk_payload)
            self.assertEqual(hdrs_apk.get("content-type"), "application/vnd.android.package-archive")

            # Single HTTP Range -> 206 Partial Content
            st_r1, hdrs_r1, body_r1 = _https_raw_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                f"/releases/{exe_name}",
                extra_headers={"Range": "bytes=65536-65635"},
            )
            self.assertEqual(st_r1, 206)
            self.assertEqual(hdrs_r1.get("content-range"), f"bytes 65536-65635/{len(exe_payload)}")
            self.assertEqual(hdrs_r1.get("content-length"), "100")
            self.assertEqual(hdrs_r1.get("accept-ranges"), "bytes")
            self.assertEqual(hdrs_r1.get("cache-control"), "public, max-age=3600")
            self.assertEqual(body_r1, exe_payload[65536:65636])

            # Suffix range -> 206 Partial Content
            st_r2, hdrs_r2, body_r2 = _https_raw_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                f"/api/v1/releases/{exe_name}",
                extra_headers={"Range": "bytes=-128"},
            )
            self.assertEqual(st_r2, 206)
            self.assertEqual(
                hdrs_r2.get("content-range"),
                f"bytes {len(exe_payload) - 128}-{len(exe_payload) - 1}/{len(exe_payload)}",
            )
            self.assertEqual(body_r2, exe_payload[-128:])

            # Unsatisfiable ranges -> 416
            for bad_range in (
                f"bytes={len(exe_payload)}-",
                "bytes=500-100",
                "bytes=-0",
                "bytes=not-a-range",
            ):
                st_416, hdrs_416, _ = _https_raw_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "GET",
                    f"/releases/{exe_name}",
                    extra_headers={"Range": bad_range},
                )
                self.assertEqual(st_416, 416, f"expected 416 for {bad_range}")
                self.assertEqual(hdrs_416.get("content-range"), f"bytes */{len(exe_payload)}")

            # Reject traversal, hidden dotfiles, multi-segment paths, and non-.exe/.apk extensions
            for bad_path in (
                "/releases/notes.txt",
                "/api/v1/releases/notes.txt",
                "/releases/.hidden.exe",
                "/releases/../secret.exe",
                "/releases/%2e%2e%2fsecret.exe",
                "/releases/sub/nested.exe",
                "/releases/foo%5cbar.exe",
                "/releases/bad..name.exe",
            ):
                st_rej, _, _ = _https_raw_request(
                    "127.0.0.1",
                    srv.port,
                    self.cert_path,
                    "GET",
                    bad_path,
                )
                self.assertEqual(st_rej, 400, f"expected 400 for {bad_path}")

            # Non-existent valid artifact -> 404
            st_404, _, _ = _https_raw_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/releases/DeskLink-9.9.9-windows-x64-setup.exe",
            )
            self.assertEqual(st_404, 404)

    def test_admin_cli_publish_list_and_delete_releases(self) -> None:
        staging_dir = self.tmp_dir / "staging"
        releases_dir = self.tmp_dir / "srv_releases"
        staging_dir.mkdir(parents=True, exist_ok=True)
        exe_src = staging_dir / "DeskLink-1.5.4-windows-x64-setup.exe"
        exe_bytes = b"MZ" + (b"\x42" * 8192)
        exe_src.write_bytes(exe_bytes)
        expected_sha = hashlib.sha256(exe_bytes).hexdigest()

        notes_file = staging_dir / "notes.txt"
        notes_text = "更新内容：\n1. 修复 P2P 连接\n2. 支持 \"一键更新\""
        notes_file.write_text(notes_text, encoding="utf-8")

        code_pub, out_pub = _run_admin(
            [
                "--db",
                str(self.db_path),
                "publish-release",
                "--platform",
                "windows",
                "--arch",
                "x64",
                "--channel",
                "stable",
                "--version",
                "1.5.4",
                "--build-number",
                "72",
                "--file",
                str(exe_src),
                "--notes-file",
                str(notes_file),
                "--mandatory",
                "--min-supported-version",
                "1.5.0",
                "--copy-to-releases-dir",
                str(releases_dir),
            ]
        )
        self.assertEqual(code_pub, 0)
        pub_json = json.loads(out_pub)
        self.assertEqual(pub_json["sha256"], expected_sha)
        self.assertEqual(pub_json["file_size"], len(exe_bytes))
        self.assertEqual(pub_json["download_url"], "/releases/DeskLink-1.5.4-windows-x64-setup.exe")
        self.assertEqual(pub_json["release_notes"], notes_text)
        self.assertIs(pub_json["mandatory"], True)
        self.assertEqual(pub_json["min_supported_version"], "1.5.0")

        copied_path = releases_dir / "DeskLink-1.5.4-windows-x64-setup.exe"
        self.assertTrue(copied_path.is_file())
        self.assertEqual(copied_path.read_bytes(), exe_bytes)

        # list-releases --json and human table
        code_list_json, out_list_json = _run_admin(
            ["--db", str(self.db_path), "list-releases", "--json"]
        )
        self.assertEqual(code_list_json, 0)
        listed = json.loads(out_list_json)["releases"]
        self.assertEqual(len(listed), 1)
        self.assertEqual(listed[0]["version"], "1.5.4")

        code_list_txt, out_list_txt = _run_admin(["--db", str(self.db_path), "list-releases"])
        self.assertEqual(code_list_txt, 0)
        self.assertIn("DeskLink-1.5.4-windows-x64-setup.exe", out_list_txt)

        # Verify served end-to-end via HTTP
        with _RunningHTTPSServer(
            self.db_path,
            self.cert_path,
            self.key_path,
            releases_dir=releases_dir,
        ) as srv:
            st_chk, chk = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_version=1.5.3&current_build=71",
            )
            self.assertEqual(st_chk, 200)
            self.assertTrue(chk["has_update"])
            self.assertEqual(chk["latest"]["sha256"], expected_sha)

            st_dl, _, dl_bytes = _https_raw_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                chk["latest"]["download_url"],
            )
            self.assertEqual(st_dl, 200)
            self.assertEqual(dl_bytes, exe_bytes)

        # delete-release succeeds first time, fails second time
        code_del1, _ = _run_admin(
            [
                "--db",
                str(self.db_path),
                "delete-release",
                "--platform",
                "windows",
                "--arch",
                "x64",
                "--channel",
                "stable",
            ]
        )
        self.assertEqual(code_del1, 0)

        code_del2, _ = _run_admin(
            [
                "--db",
                str(self.db_path),
                "delete-release",
                "--platform",
                "windows",
                "--arch",
                "x64",
                "--channel",
                "stable",
            ]
        )
        self.assertEqual(code_del2, 1)

        code_list_empty, out_list_empty = _run_admin(
            ["--db", str(self.db_path), "list-releases", "--json"]
        )
        self.assertEqual(code_list_empty, 0)
        self.assertEqual(json.loads(out_list_empty)["releases"], [])

    def test_secret_file_admin_and_server_preserve_sessions_during_explicit_migration(self) -> None:
        with contextlib.closing(desklink_auth_server.AuthStore(self.db_path, access_key_secret="")) as store:
            store.create_user("alice", "AliceEnc#1")
            _, login = store.login("alice", "AliceEnc#1")

        secret = self.tmp_dir / "access key.secret"
        secret.write_text("fixture-only-secret\n", encoding="utf-8")
        args = ["--db", str(self.db_path)]
        migrate = args + ["migrate-access-keys"]
        with patch.dict("os.environ", {"DESKLINK_ACCESS_KEY_SECRET_FILE": str(secret)}):
            self.assertEqual(_run_admin(args + ["add-user", "bob", "--password-stdin"], "BobEnc#1\n")[0], 0)
            self.assertEqual(_run_admin(migrate), (0, "Checked 2 account(s), would encrypt 1.\n"))
            with contextlib.closing(sqlite3.connect(self.db_path)) as db:
                rows = dict(db.execute("SELECT username, device_access_key FROM users"))
                self.assertEqual(rows["alice"], login["device_access_key"])
                self.assertTrue(rows["bob"].startswith("enc:v1:"))
                wrong = self.tmp_dir / "wrong.secret"
                wrong.write_text("different-secret", encoding="utf-8")
                self.assertEqual(_run_admin(["--access-key-secret-file", str(wrong)] + migrate + ["--apply"])[0], 1)
                self.assertEqual(dict(db.execute("SELECT username, device_access_key FROM users")), rows)
                self.assertEqual(_run_admin(migrate + ["--apply"]), (0, "Checked 2 account(s), encrypted 1.\n"))
                self.assertEqual(_run_admin(migrate + ["--apply"]), (0, "Checked 2 account(s), encrypted 0.\n"))
                after = dict(db.execute("SELECT username, device_access_key FROM users"))
                self.assertTrue(after["alice"].startswith("enc:v1:"))
                self.assertEqual(after["bob"], rows["bob"])
            with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv:
                status, boot = _https_request(
                    "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/bootstrap", token=login["access_token"]
                )
                self.assertEqual(status, 200)
                self.assertEqual(boot["device_access_key"], login["device_access_key"])

    def test_production_requires_secret_before_database_creation(self) -> None:
        env = {"DESKLINK_REQUIRE_ACCESS_KEY_SECRET": "1", "DESKLINK_ACCESS_KEY_SECRET_FILE": "",
               "DESKLINK_ACCESS_KEY_SECRET": ""}
        with patch.dict("os.environ", env):
            self.assertEqual(_run_admin(["--db", str(self.db_path), "list-users"])[0], 1)
            with self.assertRaisesRegex(ValueError, "DESKLINK_ACCESS_KEY_SECRET"):
                desklink_auth_server.create_server("127.0.0.1", 0, self.db_path, allow_plain_http=True)
            self.assertFalse(self.db_path.exists())

    def test_device_access_key_rotation_and_at_rest_encryption(self) -> None:
        secret_file = self.tmp_dir / "access_key.secret"
        secret_value = "test-master-secret-for-access-keys"
        secret_file.write_text(secret_value + "\n", encoding="utf-8")

        enc = desklink_auth_server.encrypt_device_access_key("plain-key-123", secret_value.encode("utf-8"))
        self.assertTrue(enc.startswith("enc:v1:"))
        self.assertNotIn("plain-key-123", enc)
        self.assertEqual(
            desklink_auth_server.decrypt_device_access_key(enc, secret_value.encode("utf-8")),
            "plain-key-123",
        )
        self.assertEqual(
            desklink_auth_server.decrypt_device_access_key("legacy-plain", secret_value.encode("utf-8")),
            "legacy-plain",
        )
        with self.assertRaises(RuntimeError):
            desklink_auth_server.decrypt_device_access_key(enc, None)
        tampered_raw = bytearray(base64.b64decode(enc[len("enc:v1:") :]))
        tampered_raw[-1] ^= 0x01
        tampered = "enc:v1:" + base64.b64encode(bytes(tampered_raw)).decode("ascii")
        with self.assertRaises(ValueError):
            desklink_auth_server.decrypt_device_access_key(tampered, secret_value.encode("utf-8"))

        # Legacy plaintext DB row remains readable even when encryption secret is enabled.
        plain_store = desklink_auth_server.AuthStore(db_path=self.db_path, access_key_secret="")
        plain_store.create_user("alice", "AliceEnc#1")
        plain_store.create_user("bob", "BobEnc#1")
        legacy_stored = plain_store._conn.execute(
            "SELECT device_access_key FROM users WHERE username = 'alice'"
        ).fetchone()[0]
        self.assertFalse(legacy_stored.startswith("enc:v1:"))
        plain_store.close()

        with _RunningHTTPSServer(
            self.db_path,
            self.cert_path,
            self.key_path,
            access_key_secret_file=secret_file,
        ) as srv:
            st, alice_login = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "alice", "password": "AliceEnc#1"},
            )
            self.assertEqual(st, 200)
            self.assertEqual(alice_login["device_access_key"], legacy_stored)
            alice_tok = alice_login["access_token"]

            st_b, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {"peer_id": "900100200", "device_uuid": "enc-uuid-1", "os": "windows"},
                token=alice_tok,
            )
            self.assertEqual(st_b, 200)

            # User unbind rotates & encrypts device_access_key.
            st_u, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/unbind",
                {"peer_id": "900100200"},
                token=alice_tok,
            )
            self.assertEqual(st_u, 200)
            stored_after_unbind = srv.httpd.store._conn.execute(
                "SELECT device_access_key FROM users WHERE username = 'alice'"
            ).fetchone()[0]
            self.assertTrue(stored_after_unbind.startswith("enc:v1:"))
            st_boot, boot_after_unbind = _https_request(
                "127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/bootstrap", token=alice_tok
            )
            self.assertEqual(st_boot, 200)
            key_after_unbind = boot_after_unbind["device_access_key"]
            self.assertNotEqual(key_after_unbind, legacy_stored)
            self.assertFalse(key_after_unbind.startswith("enc:v1:"))

            # Admin unbind rotates device_access_key.
            st_b2, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {"peer_id": "900100200", "device_uuid": "enc-uuid-1", "os": "windows"},
                token=alice_tok,
            )
            self.assertEqual(st_b2, 200)
            self.assertTrue(srv.httpd.store.admin_unbind_device("900100200"))
            key_after_admin_unbind = srv.httpd.store.get_bootstrap(
                {"id": alice_login["user"]["id"], "username": "alice"}
            )["device_access_key"]
            self.assertNotEqual(key_after_admin_unbind, key_after_unbind)

            # Disable rotates key and --release-devices frees hardware for rebind.
            st_b3, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {"peer_id": "900100200", "device_uuid": "enc-uuid-1", "os": "windows"},
                token=alice_tok,
            )
            self.assertEqual(st_b3, 200)
            with patch.dict("os.environ", {"DESKLINK_ACCESS_KEY_SECRET": secret_value}):
                code_dis, _ = _run_admin(["--db", str(self.db_path), "disable-user", "--release-devices", "alice"])
            self.assertEqual(code_dis, 0)
            stored_after_disable = srv.httpd.store._conn.execute(
                "SELECT device_access_key FROM users WHERE username = 'alice'"
            ).fetchone()[0]
            self.assertTrue(stored_after_disable.startswith("enc:v1:"))
            key_after_disable = srv.httpd.store.get_bootstrap(
                {"id": alice_login["user"]["id"], "username": "alice"}
            )["device_access_key"]
            self.assertNotEqual(key_after_disable, key_after_admin_unbind)
            self.assertEqual(srv.httpd.store.list_devices_for_user(alice_login["user"]["id"]), [])

            # Bob can rebind released hardware cleanly.
            _, bob_login = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/auth/login",
                {"username": "bob", "password": "BobEnc#1"},
            )
            st_bob_bind, _ = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "POST",
                "/api/v1/devices/bind",
                {"peer_id": "900100200", "device_uuid": "enc-uuid-1", "os": "windows"},
                token=bob_login["access_token"],
            )
            self.assertEqual(st_bob_bind, 200)

    def test_ip_rate_limit_eviction_disabled_oracle_and_password_cap(self) -> None:
        store = desklink_auth_server.AuthStore(
            db_path=self.db_path,
            login_rate_limit_max_failures=10,
            login_rate_limit_max_ip_failures=5,
            login_rate_limit_window_seconds=300,
        )
        try:
            store.create_user("admin", "AdminStrong#1", role="admin")
            store.create_user("disabled_u", "DisabledPass#1")
            store.set_user_active("disabled_u", False)

            # Password > 256 chars rejected without invoking scrypt.
            with patch.object(desklink_auth_server, "verify_password") as mock_verify:
                st_long, err_long = store.login("admin", "a" * 257, client_ip="198.51.100.1")
            self.assertEqual(st_long, 400)
            self.assertEqual(err_long["error"], "INVALID_REQUEST")
            mock_verify.assert_not_called()

            # Disabled user returns 403 USER_DISABLED for both right and wrong password with scrypt work.
            with patch.object(
                desklink_auth_server, "verify_password", wraps=desklink_auth_server.verify_password
            ) as spy_verify:
                st_d_right, err_d_right = store.login("disabled_u", "DisabledPass#1", client_ip="198.51.100.2")
                st_d_wrong, err_d_wrong = store.login("disabled_u", "wrong-pass", client_ip="198.51.100.2")
            self.assertEqual(st_d_right, 403)
            self.assertEqual(st_d_wrong, 403)
            self.assertEqual(err_d_right["error"], "USER_DISABLED")
            self.assertEqual(err_d_wrong["error"], "USER_DISABLED")
            self.assertEqual(spy_verify.call_count, 2)

            # Flooding dummy usernames beyond per-key map cap cannot bypass per-IP aggregate limit.
            with patch.object(desklink_auth_server, "_MAX_TRACKED_LOGIN_RATE_KEYS", 3):
                for i in range(5):
                    st_f, _ = store.login(f"dummy-{i}", "wrong", client_ip="203.0.113.9")
                    self.assertEqual(st_f, 401)
                self.assertLessEqual(len(store._failed_logins), 3)
                st_blocked, err_blocked = store.login("admin", "AdminStrong#1", client_ip="203.0.113.9")
                self.assertEqual(st_blocked, 429)
                self.assertEqual(err_blocked["error"], "TOO_MANY_REQUESTS")
        finally:
            store.close()

    def test_http_smuggling_guards_and_server_header(self) -> None:
        releases_dir = self.tmp_dir / "releases"
        releases_dir.mkdir(parents=True, exist_ok=True)
        (releases_dir / "DeskLink-1.6.1-windows-x64-setup.exe").write_bytes(b"MZ123456")

        def _raw_send(port: int, request_bytes: bytes) -> bytes:
            ctx = ssl.create_default_context(cafile=str(self.cert_path))
            with socket.create_connection(("127.0.0.1", port), timeout=5.0) as sock:
                with ctx.wrap_socket(sock, server_hostname="127.0.0.1") as tls:
                    tls.sendall(request_bytes)
                    chunks = []
                    while True:
                        data = tls.recv(4096)
                        if not data:
                            break
                        chunks.append(data)
                    return b"".join(chunks)

        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path, releases_dir=releases_dir) as srv:
            # Server header hides Python version.
            st, hdrs, _ = _https_raw_request("127.0.0.1", srv.port, self.cert_path, "GET", "/api/v1/health")
            self.assertEqual(st, 200)
            self.assertEqual(hdrs.get("server"), "DeskLinkAuth")
            self.assertNotIn("python", (hdrs.get("server") or "").lower())

            # Transfer-Encoding rejected with 501 + Connection: close.
            resp_te = _raw_send(
                srv.port,
                (
                    "POST /api/v1/auth/login HTTP/1.1\r\n"
                    "Host: 127.0.0.1\r\n"
                    "Transfer-Encoding: chunked\r\n"
                    "\r\n0\r\n\r\n"
                ).encode("ascii"),
            )
            self.assertTrue(resp_te.startswith(b"HTTP/1.1 501 "))
            self.assertIn(b"connection: close", resp_te.lower())

            # Duplicate Content-Length rejected with 400 + Connection: close.
            resp_dup = _raw_send(
                srv.port,
                (
                    "POST /api/v1/auth/login HTTP/1.1\r\n"
                    "Host: 127.0.0.1\r\n"
                    "Content-Length: 2\r\n"
                    "Content-Length: 2\r\n"
                    "\r\n{}"
                ).encode("ascii"),
            )
            self.assertTrue(resp_dup.startswith(b"HTTP/1.1 400 "))
            self.assertIn(b"connection: close", resp_dup.lower())

            # Truncated body returns 400 INCOMPLETE_BODY without marking body consumed.
            handler = desklink_auth_server.DeskLinkAuthHandler.__new__(
                desklink_auth_server.DeskLinkAuthHandler
            )
            handler._body_consumed = False
            handler.close_connection = False
            handler.rfile = io.BytesIO(b"{}")
            handler.headers = type(
                "_Hdr",
                (),
                {
                    "get": lambda _self, k, d=None: "50" if k == "Content-Length" else d,
                    "get_all": lambda _self, k: ["50"] if k == "Content-Length" else [],
                },
            )()
            body_res, body_err = handler._read_json_body()
            self.assertIsNone(body_res)
            self.assertIsNotNone(body_err)
            self.assertEqual(body_err[0], 400)
            self.assertEqual(body_err[1]["error"], "INCOMPLETE_BODY")
            self.assertTrue(handler.close_connection)
            self.assertFalse(handler._body_consumed)
            # Release download with Transfer-Encoding emits Connection: close.
            resp_dl = _raw_send(
                srv.port,
                (
                    "GET /releases/DeskLink-1.6.1-windows-x64-setup.exe HTTP/1.1\r\n"
                    "Host: 127.0.0.1\r\n"
                    "Transfer-Encoding: chunked\r\n"
                    "\r\n"
                ).encode("ascii"),
            )
            self.assertTrue(resp_dl.startswith(b"HTTP/1.1 200 "))
            self.assertIn(b"connection: close", resp_dl.lower())

    def test_min_supported_version_forces_mandatory_update(self) -> None:
        with _RunningHTTPSServer(self.db_path, self.cert_path, self.key_path) as srv:
            srv.httpd.store.publish_release(
                platform="windows",
                arch="x64",
                channel="stable",
                version="1.6.1",
                build_number=76,
                download_url="/releases/DeskLink-1.6.1-windows-x64-setup.exe",
                sha256="b" * 64,
                file_size=4096,
                mandatory=False,
                min_supported_version="1.5.5",
            )
            st_below, below = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_version=1.5.4&current_build=999",
            )
            self.assertEqual(st_below, 200)
            self.assertTrue(below["has_update"])
            self.assertIs(below["latest"]["mandatory"], True)

            st_at, at_min = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_version=1.5.5&current_build=73",
            )
            self.assertEqual(st_at, 200)
            self.assertTrue(at_min["has_update"])
            self.assertIs(at_min["latest"]["mandatory"], False)

            st_cur, cur = _https_request(
                "127.0.0.1",
                srv.port,
                self.cert_path,
                "GET",
                "/api/v1/updates/latest?platform=windows&arch=x64&current_version=1.6.1&current_build=76",
            )
            self.assertEqual(st_cur, 200)
            self.assertFalse(cur["has_update"])
            self.assertIs(cur["latest"]["mandatory"], False)

    def test_heartbeat_cross_process_delete_os_validation_and_device_quota(self) -> None:
        store = desklink_auth_server.AuthStore(db_path=self.db_path, heartbeat_write_throttle_seconds=0)
        try:
            user = store.create_user("quota_user", "QuotaPass#1")
            user_id = int(user["id"])

            # Field length limit enforced on bind and heartbeat.
            st_long_bind, _ = store.bind_device(user_id, "p" * 129, "uuid-long", os_name="windows")
            self.assertEqual(st_long_bind, 400)
            st_long_alias, _ = store.bind_device(user_id, "p-ok", "uuid-ok", os_name="windows", alias="a" * 129)
            self.assertEqual(st_long_alias, 400)

            # Bind MAX_DEVICES_PER_USER devices; 65th rejected, re-bind allowed.
            for i in range(desklink_auth_server.MAX_DEVICES_PER_USER):
                st_i, _ = store.bind_device(user_id, f"peer-{i}", f"uuid-{i}", os_name="windows")
                self.assertEqual(st_i, 200)
            st_over, err_over = store.bind_device(user_id, "peer-overflow", "uuid-overflow", os_name="windows")
            self.assertEqual(st_over, 409)
            self.assertEqual(err_over["error"], "DEVICE_LIMIT_EXCEEDED")
            st_rebind, _ = store.bind_device(user_id, "peer-0", "uuid-0", hostname="UPDATED", os_name="windows")
            self.assertEqual(st_rebind, 200)

            # Heartbeat rejects non-windows os and overlong hostname.
            st_bad_os, err_bad_os = store.heartbeat_device(user_id, "peer-0", "uuid-0", os_name="android")
            self.assertEqual(st_bad_os, 400)
            self.assertEqual(err_bad_os["error"], "INVALID_DEVICE_OS")
            st_long_hb, _ = store.heartbeat_device(user_id, "peer-0", "uuid-0", hostname="h" * 129)
            self.assertEqual(st_long_hb, 400)

            # Cross-process deletion before heartbeat transaction returns 404 cleanly.
            orig_begin = store._begin_immediate

            def _delete_then_begin() -> None:
                other = sqlite3.connect(str(self.db_path), timeout=5.0)
                try:
                    other.execute("DELETE FROM devices WHERE peer_id = ?", ("peer-0",))
                    other.commit()
                finally:
                    other.close()
                orig_begin()

            with patch.object(store, "_begin_immediate", side_effect=_delete_then_begin):
                st_gone, err_gone = store.heartbeat_device(user_id, "peer-0", "uuid-0")
            self.assertEqual(st_gone, 404)
            self.assertEqual(err_gone["error"], "DEVICE_NOT_FOUND")
        finally:
            store.close()

    def test_allow_plain_http_rejects_non_loopback(self) -> None:
        with self.assertRaises(ValueError):
            desklink_auth_server.create_server("0.0.0.0", 0, self.db_path, allow_plain_http=True)
        for loopback in ("127.0.0.1", "localhost"):
            srv = desklink_auth_server.create_server(loopback, 0, self.db_path, allow_plain_http=True)
            srv.server_close()
            srv.store.close()
        with patch.object(desklink_auth_server, "DeskLinkAuthHTTPServer") as mock_srv:
            desklink_auth_server.create_server(
                "0.0.0.0",
                0,
                self.db_path,
                allow_plain_http=True,
                allow_non_loopback_plain_http=True,
            )
            mock_srv.assert_called_once()
            mock_srv.call_args.args[1].close()

    def test_register_cdn_tuple_version_comparison(self) -> None:
        script_path = Path(__file__).resolve().parents[3] / "scripts" / "register-cdn.py"
        spec = importlib.util.spec_from_file_location("register_cdn", script_path)
        assert spec is not None and spec.loader is not None
        register_cdn = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(register_cdn)

        store = desklink_auth_server.AuthStore(db_path=self.db_path)
        store.publish_release(
            platform="windows",
            arch="x64",
            channel="stable",
            version="1.6.1",
            build_number=76,
            download_url="https://downloads.example.org/old.exe",
            sha256="a" * 64,
            file_size=1024,
        )
        store.close()

        def _row(ver: str, build: int) -> list[dict]:
            return [
                dict(
                    platform="windows",
                    arch="x64",
                    channel="stable",
                    version=ver,
                    build_number=build,
                    download_url=f"https://downloads.example.org/{ver}.exe",
                    sha256="c" * 64,
                    file_size=2048,
                    release_notes="notes",
                    mandatory=0,
                    min_supported_version="",
                )
            ]

        with (
            patch.object(register_cdn, "verify_cdn", create=True),
            patch.object(register_cdn, "check_updates"),
        ):
            # Reject downgrade and lower build on same version.
            with self.assertRaises(RuntimeError):
                register_cdn.register([], _row("1.6.0", 99), True, db=str(self.db_path))
            with self.assertRaises(RuntimeError):
                register_cdn.register([], _row("1.6.1", 75), True, db=str(self.db_path))
            # Allow same version with higher build (hotfix).
            register_cdn.register([], _row("1.6.1", 77), True, db=str(self.db_path))
            # Allow higher version with lower build (build reset).
            register_cdn.register([], _row("1.7.0", 1), True, db=str(self.db_path))


if __name__ == "__main__":
    unittest.main(verbosity=2)
