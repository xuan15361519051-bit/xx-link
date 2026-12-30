"""Register verified official releases with CDN or legacy direct downloads."""
import argparse
import http.client
import importlib.util
import inspect
import json
from pathlib import Path
import shlex
from urllib.parse import urlsplit


spec = importlib.util.spec_from_file_location("publisher", Path(__file__).with_name("publish-cos.py"))
publisher = importlib.util.module_from_spec(spec)
spec.loader.exec_module(publisher)
from verify_release import official_profile, verify_release
verify_cdn = publisher.verify_cdn


def release_plan(verified, notes, cdn, *, direct_path=None, platform="all", mandatory=False):
    version = verified["version"]
    files, rows = [], []
    for kind, (_, remote) in publisher.TARGETS.items():
        target, arch = ("android", "arm64-v8a") if kind == "android" else ("windows", "x64")
        if platform not in ("all", target):
            continue
        artifact = verified["artifacts"][kind]
        if direct_path is not None:
            if kind == "portable":
                continue
            download = "/releases/" + artifact["name"]
            key = (direct_path.rstrip("/") + download).lstrip("/")
        else:
            key = remote.format(version)
            download = f"https://{cdn}/{key}"
        files.append((key, artifact["size"], artifact["sha256"]))
        if kind != "portable":
            rows.append(dict(platform=target, arch=arch, channel="stable", version=version,
                             build_number=verified["builds"][target], download_url=download,
                             sha256=artifact["sha256"], file_size=artifact["size"], release_notes=notes,
                             mandatory=int(mandatory), min_supported_version=""))
    return files, rows


def check_updates(rows, update_base):
    import time
    from urllib.parse import urlencode, urlsplit
    endpoint = urlsplit(update_base)
    for row in rows:
        offset = 2000 if row["platform"] == "android" else 0
        probes = [("1.5.4", 72 + offset), ("1.5.5", 73 + offset), ("1.5.6", 74 + offset),
                  ("1.6.0", 75 + offset), ("1.6.1", 76 + offset), ("1.6.2", 77 + offset),
                  ("1.6.3", 78 + offset),
                  (row["version"], row["build_number"])]
        for version, build in probes:
            expected = ((tuple(map(int, version.split("."))), build)
                        < (tuple(map(int, row["version"].split("."))), row["build_number"]))
            params = {k: row[k] for k in ("platform", "arch", "channel")}
            params.update(current_version=version, current_build=build)
            for attempt in range(3):
                conn = http.client.HTTPSConnection(endpoint.netloc, timeout=12)
                try:
                    conn.request("GET", endpoint.path.rstrip("/") + "/api/v1/updates/latest?" + urlencode(params))
                    with conn.getresponse() as response:
                        if response.status != 200:
                            raise RuntimeError(f"Check failed: HTTP {response.status}")
                        data = json.load(response)
                    break
                except (OSError, http.client.HTTPException):
                    if attempt == 2:
                        raise
                    time.sleep(1.5)
                finally:
                    conn.close()
            latest = data.get("latest") or {}
            if (data.get("has_update") is not expected or data.get("current_version") != version
                    or data.get("current_build") != build
                    or any(latest.get(k) != v for k, v in row.items() if k != "release_notes")):
                raise RuntimeError(f"Unexpected update response for {params}")


def register(files, rows, publish, db, cdn=None, update_base=None):
    import sqlite3
    import time

    for key, size, digest in files:
        verify_cdn(key, size, digest, cdn)
        print("CDN GET + Range OK", key, size, digest, flush=True)
    if not publish:
        check_updates(rows, update_base)
        return

    columns = tuple(rows[0]) + ("published_at",)
    where = "platform=:platform AND arch=:arch AND channel=:channel"
    query = "SELECT " + ",".join(columns) + " FROM app_releases WHERE " + where
    insert = ("INSERT INTO app_releases (" + ",".join(columns) + ") VALUES ("
              + ",".join(":" + column for column in columns) + ")")
    conn = sqlite3.connect(f"file:{db}?mode=rw", uri=True, timeout=15)
    conn.row_factory = sqlite3.Row

    def read():
        return [dict(record) if (record := conn.execute(query, r).fetchone()) else None for r in rows]

    def replace(records):
        for row, record in zip(rows, records):
            conn.execute("DELETE FROM app_releases WHERE " + where, row)
            if record is not None:
                conn.execute(insert, record)

    try:
        with conn:
            conn.execute("BEGIN IMMEDIATE")
            previous = read()
            planned = []
            for old, row in zip(previous, rows):
                if old and all(old[k] == v for k, v in row.items() if k != "release_notes"):
                    planned.append(old)
                    continue
                if old and old["download_url"] == row["download_url"] and old["sha256"] != row["sha256"]:
                    raise RuntimeError("Refusing to replace the content of an immutable download")
                if old and row["platform"] == "android" and row["build_number"] <= old["build_number"]:
                    raise RuntimeError("Android versionCode must increase")
                if old and ((tuple(map(int, old["version"].split("."))), old["build_number"])
                            >= (tuple(map(int, row["version"].split("."))), row["build_number"])):
                    raise RuntimeError("Refusing to downgrade or replace an existing release")
                planned.append(dict(row, published_at=int(time.time())))
            if planned != previous:
                replace(planned)
        try:
            check_updates(rows, update_base)
        except BaseException:
            if planned != previous:
                with conn:
                    conn.execute("BEGIN IMMEDIATE")
                    if read() != planned:
                        raise RuntimeError("Channel changed during verification, refused to roll back")
                    replace(previous)
                print("Restored previous stable entries", flush=True)
            raise
    finally:
        conn.close()


def stage_direct(directory, name, size, digest):
    """Receive a direct download without replacing any previously published file."""
    import hashlib
    import os
    from pathlib import Path
    import shutil
    import sys
    import tempfile

    target = Path(directory) / name
    target.parent.mkdir(mode=0o755, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=directory, prefix=".upload-") as temp:
        shutil.copyfileobj(sys.stdin.buffer, temp)
        temp.flush()
        temp.seek(0)
        if os.fstat(temp.fileno()).st_size != size or hashlib.file_digest(temp, "sha256").hexdigest() != digest:
            raise RuntimeError("Uploaded file failed verification")
        os.fchmod(temp.fileno(), 0o644)
        try:
            os.link(temp.name, target)
        except FileExistsError:
            with target.open("rb") as current:
                if hashlib.file_digest(current, "sha256").hexdigest() != digest:
                    raise RuntimeError("Refusing to replace an existing direct download")


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    notes = parser.add_mutually_exclusive_group()
    notes.add_argument("--notes", default="")
    notes.add_argument("--notes-file", type=Path)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--publish", action="store_true")
    mode.add_argument("--verify-only", action="store_true")
    mode.add_argument("--dry-run", action="store_true")
    parser.add_argument("--direct", action="store_true", help="Use the legacy service download directory")
    parser.add_argument("--skip-upload", action="store_true")
    parser.add_argument("--mandatory", action="store_true")
    parser.add_argument("--platform", choices=("windows", "android", "all"), default="all")
    parser.add_argument("--windows-build", type=int)
    parser.add_argument("--android-build", type=int)
    parser.add_argument("--base-url")
    args = parser.parse_args(argv)
    if not args.direct and (args.skip_upload or args.mandatory or args.platform != "all"):
        parser.error("Only direct downloads support --skip-upload, --mandatory or platform selection")
    verified = verify_release(args.version, read_only=args.verify_only, platform=args.platform)
    for platform, override in (("windows", args.windows_build), ("android", args.android_build)):
        if override is not None and platform in verified["builds"] and override != verified["builds"][platform]:
            parser.error(f"Unexpected {platform} build number")
    update_base = official_profile(publisher.ROOT)["updateBaseUrl"].rstrip("/")
    if args.base_url is not None and args.base_url.rstrip("/") != update_base:
        parser.error("The update URL must match the official profile")
    endpoint = urlsplit(update_base)
    cdn = endpoint.netloc if args.direct else publisher.cdn_host()
    files, rows = release_plan(
        verified, args.notes_file.read_text(encoding="utf-8-sig") if args.notes_file else args.notes,
        cdn, direct_path=endpoint.path if args.direct else None,
        platform=args.platform, mandatory=args.mandatory,
    )
    if args.dry_run:
        print("Dry run, local checks passed", json.dumps(verified["builds"]))
        return
    user = publisher.setting("SERVICE_USER", r"[a-zA-Z_][a-zA-Z0-9_-]*")
    db = publisher.remote_path("DB") if args.publish else None
    if args.direct and args.publish and not args.skip_upload:
        directory = publisher.remote_path("DIR")
        for key, size, digest in files:
            name = key.rsplit("/", 1)[1]
            platform = "android" if name.endswith(".apk") else "windows"
            path = publisher.ROOT / "dist" / platform / name
            code = inspect.getsource(stage_direct) + f"\nstage_direct({directory!r}, {name!r}, {size}, {digest!r})"
            publisher.ssh(shlex.join(["python3", "-I", "-c", code]), path.read_bytes(), timeout=1800)
    code = "import hashlib, http.client, json\n"
    code += "".join(inspect.getsource(f) for f in (publisher.verify_cdn, check_updates, register))
    code += f"\nregister({files!r}, {rows!r}, {args.publish!r}, {db!r}, {cdn!r}, {update_base!r})\n"
    print(publisher.ssh(f"runuser -u {user} -- python3 -I -", code.encode(), timeout=900))
    print("Stable checks passed", json.dumps(rows, ensure_ascii=False))


if __name__ == "__main__":
    main()
