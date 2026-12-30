"""Generate community-update.json from two local, matching Community builds."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import tempfile


REPOSITORY = "https://github.com/xuan15361519051-bit/xx-link"
CHANNEL = "community-stable"
MAX_ARTIFACT_BYTES = 512 * 1024 * 1024
PROFILE = {
    "edition": "community", "appName": "XXLinkCommunity", "authBaseUrl": "",
    "updateBaseUrl": REPOSITORY, "sourceUrl": REPOSITORY, "updateChannel": CHANNEL,
}


def unique_fields(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError("Duplicate JSON field in build manifest")
    return fields


def read_manifest(path):
    record = json.loads(path.read_text(encoding="utf-8-sig"), object_pairs_hook=unique_fields)
    if (not isinstance(record, dict) or record.get("autoUpdate") is not True
            or any(record.get(k) != v for k, v in PROFILE.items())):
        raise ValueError(f"{path.name}: expected the public Community update profile")
    version = record.get("version")
    revision = record.get("sourceRevision")
    if not isinstance(version, str) or not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version):
        raise ValueError(f"{path.name}: expected a three-part numeric version")
    if any(int(part) > 2**63 - 1 for part in version.split(".")):
        raise ValueError(f"{path.name}: version component exceeds the client integer range")
    if not isinstance(revision, str) or not re.fullmatch(r"[a-f0-9]{40}", revision):
        raise ValueError(f"{path.name}: expected a clean commit ID")
    if type(record.get("buildNumber")) is not int or not isinstance(record.get("artifacts"), dict):
        raise ValueError(f"{path.name}: invalid build number or artifacts")
    return record


def check_artifact(path, record, suffix):
    name = f"XXLinkCommunity-{record['version']}-{suffix}"
    expected = record["artifacts"].get(name)
    if not isinstance(expected, str) or not re.fullmatch(r"[a-f0-9]{64}", expected):
        raise ValueError(f"{path.name}: missing or invalid SHA-256 for {name}")
    with path.with_name(name).open("rb") as stream:
        size = os.fstat(stream.fileno()).st_size
        if not 0 < size <= MAX_ARTIFACT_BYTES:
            raise ValueError(f"{name}: expected a nonempty file up to 512 MiB")
        digest = hashlib.file_digest(stream, "sha256").hexdigest()
    if digest != expected:
        raise ValueError(f"{name}: SHA-256 mismatch")
    return {"name": name, "size": size, "sha256": digest}


def generate(windows, android, output, notes=""):
    if len(notes) > 2048:
        raise ValueError("Release notes must not exceed 2048 characters")
    win = read_manifest(windows)
    apk = read_manifest(android)
    if any(win[k] != apk[k] for k in ("version", "sourceRevision")):
        raise ValueError("Windows and Android must use the same version and commit")
    build = win["buildNumber"]
    if not 1 <= build <= 999 or apk["buildNumber"] != build + 2000:
        raise ValueError("Expected Windows build 1..999 and Android versionCode 2000 + build")
    if output.suffix.lower() != ".json" or output.resolve() in (windows.resolve(), android.resolve()):
        raise ValueError("Use a separate JSON output file")
    result = {
        "schema": 1, "edition": "community", "channel": CHANNEL,
        "version": win["version"], "build_number": build, "release_notes": notes,
        "artifacts": {
            "windows-x64": check_artifact(windows, win, "windows-x64-setup.exe"),
            "android-arm64-v8a": check_artifact(android, apk, "arm64-v8a-release.apk"),
        },
    }
    data = (json.dumps(result, ensure_ascii=False, indent=2) + "\n").encode("utf-8")
    if len(data) > 32 * 1024:
        raise ValueError("Update descriptor exceeds 32 KiB")
    # Leave the previous release descriptor intact on any validation or write failure.
    temp = tempfile.NamedTemporaryFile(dir=output.parent, delete=False)
    try:
        with temp:
            temp.write(data)
        Path(temp.name).replace(output)
    finally:
        Path(temp.name).unlink(missing_ok=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--windows", required=True, type=Path)
    parser.add_argument("--android", required=True, type=Path)
    parser.add_argument("--output", required=True, type=Path)
    parser.add_argument("--notes", default="")
    args = parser.parse_args()
    try:
        generate(args.windows, args.android, args.output, args.notes)
    except (ValueError, OSError) as exc:
        parser.error(str(exc))
