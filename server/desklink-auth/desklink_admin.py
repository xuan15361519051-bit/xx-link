#!/usr/bin/env python3
"""Manual CLI administration tool for DeskLink private account & device registry."""

from __future__ import annotations

import argparse
import base64
from contextlib import closing
from datetime import datetime, timezone
import getpass
import hashlib
import json
import os
from pathlib import Path
import sqlite3
import sys
import tempfile

_HERE = Path(__file__).resolve().parent
if str(_HERE) not in sys.path:
    sys.path.insert(0, str(_HERE))

from desklink_auth_server import (  # noqa: E402
    AuthStore,
    DEFAULT_DB_PATH,
    RELEASE_CHUNK_SIZE,
    _ACCESS_KEY_ENC_PREFIX,
    _validate_release_filename,
    decrypt_device_access_key,
    encrypt_device_access_key,
    resolve_access_key_secret,
)


def _read_password(password_stdin: bool, prompt_label: str = "Password") -> str:
    if password_stdin:
        pw = sys.stdin.readline().rstrip("\r\n")
        if not pw:
            raise ValueError("Password read from stdin is empty")
        return pw

    pw1 = getpass.getpass(f"{prompt_label}: ")
    if not pw1:
        raise ValueError("Password must not be empty")
    pw2 = getpass.getpass(f"Confirm {prompt_label.lower()}: ")
    if pw1 != pw2:
        raise ValueError("Passwords do not match")
    return pw1


def _fmt_ts(epoch: int) -> str:
    if not epoch:
        return "-"
    return datetime.fromtimestamp(epoch, tz=timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")


def _validate_ed25519_key(key: str) -> None:
    clean = key.strip()
    if not clean:
        raise ValueError("Server key must not be empty")
    try:
        decoded = base64.b64decode(clean.encode("ascii"), validate=True)
    except (ValueError, UnicodeEncodeError) as exc:
        raise ValueError("Server key must be valid Base64") from exc
    if len(decoded) != 32:
        raise ValueError(f"Server key must decode to 32 bytes (Ed25519 public key), got {len(decoded)}")


def _compute_file_sha256_and_size(file_path: Path) -> tuple[str, int]:
    if not file_path.is_file():
        raise ValueError(f"Release artifact not found: '{file_path}'")
    digest = hashlib.sha256()
    total_size = 0
    with file_path.open("rb") as fh:
        while True:
            chunk = fh.read(RELEASE_CHUNK_SIZE)
            if not chunk:
                break
            digest.update(chunk)
            total_size += len(chunk)
    return digest.hexdigest(), total_size


def _copy_release_artifact_safely(src_path: Path, dest_dir: Path) -> Path:
    filename = _validate_release_filename(src_path.name)
    resolved_dest_dir = dest_dir.resolve()
    resolved_dest_dir.mkdir(parents=True, exist_ok=True)
    dest_path = (resolved_dest_dir / filename).resolve()
    if dest_path.parent != resolved_dest_dir or not dest_path.is_relative_to(resolved_dest_dir):
        raise ValueError("Destination release path escapes target directory")
    if src_path.resolve() == dest_path:
        return dest_path

    tmp_path: Path | None = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="wb",
            dir=resolved_dest_dir,
            prefix=f".tmp-{filename}-",
            delete=False,
        ) as tmp_fh:
            tmp_path = Path(tmp_fh.name)
            with src_path.open("rb") as src_fh:
                while True:
                    chunk = src_fh.read(RELEASE_CHUNK_SIZE)
                    if not chunk:
                        break
                    tmp_fh.write(chunk)
            tmp_fh.flush()
            os.fsync(tmp_fh.fileno())
        try:
            os.chmod(tmp_path, 0o644)
        except OSError:
            pass
        os.replace(tmp_path, dest_path)
        tmp_path = None
        return dest_path
    finally:
        if tmp_path is not None and tmp_path.exists():
            try:
                tmp_path.unlink()
            except OSError:
                pass


def _migrate_access_keys(db_path: Path, secret_file: str | None, apply: bool) -> None:
    secret = resolve_access_key_secret(secret_file=secret_file)
    if not secret or not secret.strip():
        raise ValueError("A device access key secret is required for migration")
    # Bypass AuthStore's schema initialization so preview never creates or repairs a database.
    uri = db_path.resolve().as_uri() + ("?mode=rw" if apply else "?mode=ro")
    with closing(sqlite3.connect(uri, uri=True)) as db, db:
        db.execute("BEGIN IMMEDIATE" if apply else "BEGIN")
        rows = db.execute("SELECT id, device_access_key FROM users").fetchall()
        pending = 0
        for user_id, stored in rows:
            if not stored or not stored.strip():
                raise ValueError("Empty device access key. Run the compatible server schema upgrade first.")
            if stored.startswith(_ACCESS_KEY_ENC_PREFIX):
                decrypt_device_access_key(stored, secret)
                continue
            if stored.startswith("enc:"):
                raise ValueError("Unsupported device access key format")
            pending += 1
            if apply:
                db.execute(
                    "UPDATE users SET device_access_key = ? WHERE id = ?",
                    (encrypt_device_access_key(stored, secret), user_id),
                )
                saved = db.execute("SELECT device_access_key FROM users WHERE id = ?", (user_id,)).fetchone()
                if not saved or decrypt_device_access_key(saved[0], secret) != stored:
                    raise ValueError("Device access key migration verification failed")
    print(f"Checked {len(rows)} account(s), {'encrypted' if apply else 'would encrypt'} {pending}.")


def build_parser() -> argparse.ArgumentParser:
    db_parent = argparse.ArgumentParser(add_help=False)
    db_parent.add_argument(
        "--db",
        default=argparse.SUPPRESS,
        help="Path to SQLite database (default: DESKLINK_AUTH_DB or desklink_auth.db)",
    )

    parser = argparse.ArgumentParser(
        description="DeskLink Auth & Device Registry Admin CLI",
    )
    parser.add_argument(
        "--db",
        default=os.environ.get("DESKLINK_AUTH_DB", str(DEFAULT_DB_PATH)),
        help="Path to SQLite database (default: DESKLINK_AUTH_DB or desklink_auth.db)",
    )
    parser.add_argument(
        "--access-key-secret-file",
        help="Device access key secret file (default: DESKLINK_ACCESS_KEY_SECRET_FILE)",
    )

    sub = parser.add_subparsers(dest="command", required=True)

    p_migrate = sub.add_parser(
        "migrate-access-keys", parents=[db_parent], help="Verify existing keys and preview plaintext encryption"
    )
    p_migrate.add_argument("--apply", action="store_true", help="Encrypt plaintext keys in one transaction")

    p_init = sub.add_parser("init-admin", parents=[db_parent], help="Create initial admin user")
    p_init.add_argument("--username", required=True, help="Admin username")
    p_init.add_argument(
        "--password-stdin",
        action="store_true",
        help="Read password from stdin (for automation/tests)",
    )

    p_add = sub.add_parser("add-user", parents=[db_parent], help="Add a new account")
    p_add.add_argument("username", help="Username")
    p_add.add_argument("--role", choices=("user", "admin"), default="user", help="Account role")
    p_add.add_argument(
        "--password-stdin",
        action="store_true",
        help="Read password from stdin (for automation/tests)",
    )

    p_reset = sub.add_parser(
        "reset-password",
        parents=[db_parent],
        help="Reset a user's password and revoke all active sessions",
    )
    p_reset.add_argument("username", help="Username")
    p_reset.add_argument(
        "--password-stdin",
        action="store_true",
        help="Read new password from stdin (for automation/tests)",
    )

    p_disable = sub.add_parser(
        "disable-user",
        parents=[db_parent],
        help="Disable user login and revoke all active sessions",
    )
    p_disable.add_argument("username", help="Username")
    p_disable.add_argument(
        "--release-devices",
        action="store_true",
        help="Delete all bound devices for this user so hardware can be rebound",
    )

    p_enable = sub.add_parser("enable-user", parents=[db_parent], help="Re-enable a disabled user")
    p_enable.add_argument("username", help="Username")

    p_list_users = sub.add_parser("list-users", parents=[db_parent], help="List all users")
    p_list_users.add_argument("--json", action="store_true", help="Output JSON")

    p_cfg = sub.add_parser(
        "set-server-config",
        parents=[db_parent],
        help="Update distributed hbbs/hbbr server configuration",
    )
    p_cfg.add_argument("--id-server", required=True, help="hbbs ID server host[:port]")
    p_cfg.add_argument(
        "--relay-server",
        required=True,
        help="hbbr relay server host[:port] (pass empty string \"\" to let hbbs assign relay)",
    )
    p_cfg.add_argument("--key", required=True, help="32-byte Base64 Ed25519 hbbs public key")
    p_cfg.add_argument("--api-server", default="", help="Optional API server URL (default: \"\")")
    p_cfg.add_argument(
        "--allow-nonstandard-key",
        action="store_true",
        help="Skip strict 32-byte Base64 check on --key",
    )

    p_list_dev = sub.add_parser("list-devices", parents=[db_parent], help="List bound devices")
    p_list_dev.add_argument("--username", default=None, help="Filter by owner username")
    p_list_dev.add_argument("--json", action="store_true", help="Output JSON")

    p_unbind = sub.add_parser("unbind-device", parents=[db_parent], help="Unbind a device by peer_id")
    p_unbind.add_argument("peer_id", help="Device peer_id")

    p_pub_rel = sub.add_parser("publish-release", parents=[db_parent], help="Publish or update an app release")
    p_pub_rel.add_argument("--platform", required=True, choices=("windows", "android"), help="Target platform")
    p_pub_rel.add_argument("--arch", required=True, choices=("x64", "arm64-v8a"), help="Target architecture")
    p_pub_rel.add_argument("--channel", default="stable", help="Release channel (default: stable)")
    p_pub_rel.add_argument("--version", required=True, help="3-part semantic version (e.g. 1.5.4)")
    p_pub_rel.add_argument("--build-number", type=int, default=0, help="Integer build number (default: 0)")
    p_pub_rel.add_argument("--file", required=True, help="Path to local release artifact (.exe/.apk)")
    p_pub_rel.add_argument(
        "--download-url",
        default=None,
        help="Override download URL (default: /releases/<filename>)",
    )
    p_pub_rel.add_argument("--notes", default=None, help="Release notes text")
    p_pub_rel.add_argument("--notes-file", default=None, help="UTF-8 file containing release notes")
    p_pub_rel.add_argument("--mandatory", action="store_true", help="Mark release as mandatory update")
    p_pub_rel.add_argument(
        "--min-supported-version",
        default="",
        help="Minimum supported version semver (optional)",
    )
    p_pub_rel.add_argument(
        "--copy-to-releases-dir",
        default=None,
        help="Safely copy artifact atomically into this releases directory",
    )

    p_list_rel = sub.add_parser("list-releases", parents=[db_parent], help="List published app releases")
    p_list_rel.add_argument("--json", action="store_true", help="Output JSON")

    p_del_rel = sub.add_parser("delete-release", parents=[db_parent], help="Delete a published app release")
    p_del_rel.add_argument("--platform", required=True, choices=("windows", "android"), help="Target platform")
    p_del_rel.add_argument("--arch", required=True, choices=("x64", "arm64-v8a"), help="Target architecture")
    p_del_rel.add_argument("--channel", default="stable", help="Release channel (default: stable)")

    return parser


def main(argv: list[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    store = None
    try:
        if args.command == "migrate-access-keys":
            _migrate_access_keys(Path(args.db), args.access_key_secret_file, args.apply)
            return 0

        store = AuthStore(db_path=args.db, access_key_secret_file=args.access_key_secret_file)
        if args.command == "init-admin":
            pw = _read_password(args.password_stdin, "Admin password")
            user = store.create_user(args.username, pw, role="admin")
            print(f"Created admin user '{user['username']}' (id={user['id']}).")
            return 0

        if args.command == "add-user":
            pw = _read_password(args.password_stdin, "Password")
            user = store.create_user(args.username, pw, role=args.role)
            print(f"Created {user['role']} user '{user['username']}' (id={user['id']}).")
            return 0

        if args.command == "reset-password":
            pw = _read_password(args.password_stdin, "New password")
            revoked = store.reset_password(args.username, pw)
            print(f"Password reset for '{args.username}'; revoked {revoked} session(s).")
            return 0

        if args.command == "disable-user":
            revoked = store.set_user_active(
                args.username,
                False,
                release_devices=args.release_devices,
            )
            if args.release_devices:
                print(
                    f"Disabled '{args.username}'; revoked {revoked} session(s) and released bound devices."
                )
            else:
                print(f"Disabled '{args.username}'; revoked {revoked} session(s).")
            return 0

        if args.command == "enable-user":
            store.set_user_active(args.username, True)
            print(f"Enabled '{args.username}'.")
            return 0

        if args.command == "list-users":
            users = store.list_users()
            if args.json:
                print(json.dumps({"users": users}, ensure_ascii=False, indent=2))
                return 0
            if not users:
                print("No users found.")
                return 0
            print(f"{'ID':<4} {'USERNAME':<24} {'ROLE':<8} {'ACTIVE':<8} {'CREATED'}")
            for u in users:
                print(
                    f"{u['id']:<4} {u['username']:<24} {u['role']:<8} "
                    f"{'yes' if u['is_active'] else 'no':<8} {_fmt_ts(u['created_at'])}"
                )
            return 0

        if args.command == "set-server-config":
            if not args.allow_nonstandard_key:
                _validate_ed25519_key(args.key)
            cfg = store.set_server_config(
                id_server=args.id_server,
                relay_server=args.relay_server,
                key=args.key,
                api_server=args.api_server,
            )
            print(json.dumps(cfg, ensure_ascii=False, indent=2))
            return 0

        if args.command == "list-devices":
            devices = store.admin_list_devices(username=args.username)
            if args.json:
                print(json.dumps({"devices": devices}, ensure_ascii=False, indent=2))
                return 0
            if not devices:
                print("No bound devices found.")
                return 0
            print(
                f"{'PEER_ID':<16} {'OWNER':<16} {'ALIAS':<20} {'HOSTNAME':<18} "
                f"{'OS':<8} {'ONLINE':<7} {'UNATTENDED':<10} {'LAST_SEEN'}"
            )
            for d in devices:
                print(
                    f"{d['peer_id']:<16} {d['username']:<16} {d['alias']:<20} {d['hostname']:<18} "
                    f"{d['os']:<8} {'yes' if d['online'] else 'no':<7} "
                    f"{'yes' if d['unattended_enabled'] else 'no':<10} {_fmt_ts(d['last_seen_at'])}"
                )
            return 0

        if args.command == "unbind-device":
            removed = store.admin_unbind_device(args.peer_id)
            if not removed:
                print(f"Device '{args.peer_id}' not found.", file=sys.stderr)
                return 1
            print(f"Unbound device '{args.peer_id}'.")
            return 0

        if args.command == "publish-release":
            if args.notes is not None and args.notes_file is not None:
                raise ValueError("Specify at most one of --notes or --notes-file")
            file_path = Path(args.file)
            sha256_hex, file_size = _compute_file_sha256_and_size(file_path)
            if args.notes_file is not None:
                notes_path = Path(args.notes_file)
                if not notes_path.is_file():
                    raise ValueError(f"Release notes file not found: '{notes_path}'")
                release_notes = notes_path.read_text(encoding="utf-8")
            else:
                release_notes = args.notes if args.notes is not None else ""

            if args.download_url is None:
                clean_name = _validate_release_filename(file_path.name)
                download_url = f"/releases/{clean_name}"
            else:
                download_url = args.download_url

            if args.copy_to_releases_dir:
                _copy_release_artifact_safely(file_path, Path(args.copy_to_releases_dir))

            release = store.publish_release(
                platform=args.platform,
                arch=args.arch,
                channel=args.channel,
                version=args.version,
                build_number=args.build_number,
                download_url=download_url,
                sha256=sha256_hex,
                file_size=file_size,
                release_notes=release_notes,
                mandatory=args.mandatory,
                min_supported_version=args.min_supported_version,
            )
            print(json.dumps(release, ensure_ascii=False, indent=2))
            return 0

        if args.command == "list-releases":
            releases = store.list_releases()
            if args.json:
                print(json.dumps({"releases": releases}, ensure_ascii=False, indent=2))
                return 0
            if not releases:
                print("No releases found.")
                return 0
            print(
                f"{'PLATFORM':<10} {'ARCH':<12} {'CHANNEL':<10} {'VERSION':<10} "
                f"{'BUILD':<7} {'SIZE':<12} {'MANDATORY':<10} {'PUBLISHED':<24} {'DOWNLOAD_URL'}"
            )
            for rel in releases:
                print(
                    f"{rel['platform']:<10} {rel['arch']:<12} {rel['channel']:<10} {rel['version']:<10} "
                    f"{rel['build_number']:<7} {rel['file_size']:<12} "
                    f"{'yes' if rel['mandatory'] else 'no':<10} "
                    f"{_fmt_ts(rel['published_at']):<24} {rel['download_url']}"
                )
            return 0

        if args.command == "delete-release":
            removed = store.delete_release(
                platform=args.platform,
                arch=args.arch,
                channel=args.channel,
            )
            if not removed:
                print(
                    f"Release '{args.platform}/{args.arch}/{args.channel}' not found.",
                    file=sys.stderr,
                )
                return 1
            print(f"Deleted release '{args.platform}/{args.arch}/{args.channel}'.")
            return 0

        parser.error(f"Unknown command: {args.command}")
        return 2
    except (ValueError, KeyError, OSError, RuntimeError, sqlite3.Error) as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 1
    finally:
        if store is not None:
            store.close()


if __name__ == "__main__":
    sys.exit(main())
