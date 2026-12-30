#!/usr/bin/env python3
"""DeskLink private account and device registry HTTPS/HTTP service.

Pure Python 3.11+ standard library only (zero third-party dependencies).
"""

from __future__ import annotations

import argparse
import base64
from concurrent.futures import ThreadPoolExecutor
import hashlib
import hmac
from http import HTTPStatus
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import ipaddress
import json
import logging
import os
from pathlib import Path
import re
import secrets
import signal
import sqlite3
import ssl
import sys
import threading
import time
from typing import Any
from urllib.parse import parse_qs, unquote, urlsplit

APP_VERSION = "2.0.0"
SCHEMA_VERSION = "1"
DEFAULT_HOST = "127.0.0.1"
DEFAULT_PORT = 18443
DEFAULT_DB_PATH = Path("desklink_auth.db")
DEFAULT_SESSION_TTL_SECONDS = 30 * 24 * 3600
ONLINE_WINDOW_SECONDS = 90
MAX_REQUEST_BODY_BYTES = 256 * 1024
MAX_WALLPAPER_DECODED_BYTES = 128 * 1024
MAX_WALLPAPER_B64_CHARS = 180_000
DEFAULT_LOGIN_RATE_LIMIT_MAX_FAILURES = 10
DEFAULT_LOGIN_RATE_LIMIT_MAX_IP_FAILURES = 30
DEFAULT_LOGIN_RATE_LIMIT_WINDOW_SECONDS = 300
DEFAULT_SESSION_PRUNE_INTERVAL_SECONDS = 600
DEFAULT_HEARTBEAT_WRITE_THROTTLE_SECONDS = 15
DEFAULT_SERVER_WORKERS = 32
MAX_PASSWORD_LENGTH = 256
MAX_DEVICE_FIELD_LENGTH = 128
MAX_DEVICES_PER_USER = 64
_MAX_TRACKED_LOGIN_RATE_KEYS = 4096
_MAX_TRACKED_LOGIN_IP_KEYS = 4096
_ACCESS_KEY_ENC_PREFIX = "enc:v1:"

SUPPORTED_RELEASE_PLATFORMS = frozenset({"windows", "android"})
SUPPORTED_RELEASE_ARCHES = frozenset({"x64", "arm64-v8a"})
SUPPORTED_RELEASE_EXTENSIONS = frozenset({".exe", ".apk"})
_RELEASE_CONTENT_TYPES: dict[str, str] = {
    ".exe": "application/octet-stream",
    ".apk": "application/vnd.android.package-archive",
}
RELEASE_CHUNK_SIZE = 64 * 1024
_SEMVER_RE = re.compile(r"(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)\.(0|[1-9][0-9]*)")
_CHANNEL_RE = re.compile(r"[A-Za-z0-9-]+")
_SHA256_RE = re.compile(r"[0-9a-f]{64}")
_HTTP_RANGE_RE = re.compile(r"^([0-9]*)-([0-9]*)$")

SCRYPT_N = 16384
SCRYPT_R = 8
SCRYPT_P = 1
SCRYPT_DKLEN = 32
SCRYPT_MAXMEM = 64 * 1024 * 1024
_SCRYPT_SEMAPHORE = threading.BoundedSemaphore(4)

DEFAULT_SERVER_CONFIG: dict[str, str] = {
    "id_server": "",
    "relay_server": "",
    "key": "",
    "api_server": "",
}

DISABLED_REGISTRATION_PATHS = frozenset(
    {
        "/register",
        "/api/register",
        "/api/v1/auth/register",
        "/api/v1/register",
    }
)

logger = logging.getLogger("desklink.auth")


def hash_password(password: str) -> str:
    """Hash a password using scrypt with a per-user 16-byte random salt."""
    if not isinstance(password, str) or not password:
        raise ValueError("Password must be a non-empty string")
    salt = secrets.token_bytes(16)
    with _SCRYPT_SEMAPHORE:
        dk = hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt,
            n=SCRYPT_N,
            r=SCRYPT_R,
            p=SCRYPT_P,
            maxmem=SCRYPT_MAXMEM,
            dklen=SCRYPT_DKLEN,
        )
    salt_b64 = base64.b64encode(salt).decode("ascii")
    dk_b64 = base64.b64encode(dk).decode("ascii")
    return f"scrypt${SCRYPT_N}${SCRYPT_R}${SCRYPT_P}${salt_b64}${dk_b64}"


def verify_password(password: str, stored_hash: str) -> bool:
    """Verify a plaintext password against a stored scrypt digest."""
    if not isinstance(password, str) or not password or not isinstance(stored_hash, str):
        return False
    parts = stored_hash.split("$")
    if len(parts) != 6 or parts[0] != "scrypt":
        return False
    try:
        n = int(parts[1])
        r = int(parts[2])
        p = int(parts[3])
        salt = base64.b64decode(parts[4].encode("ascii"), validate=True)
        expected_dk = base64.b64decode(parts[5].encode("ascii"), validate=True)
    except (ValueError, TypeError):
        return False
    if n <= 1 or r <= 0 or p <= 0 or not salt or not expected_dk:
        return False
    with _SCRYPT_SEMAPHORE:
        actual_dk = hashlib.scrypt(
            password.encode("utf-8"),
            salt=salt,
            n=n,
            r=r,
            p=p,
            maxmem=SCRYPT_MAXMEM,
            dklen=len(expected_dk),
        )
    return hmac.compare_digest(actual_dk, expected_dk)


# Constant-time dummy digest evaluated when username does not exist.
_DUMMY_PASSWORD_HASH = hash_password("desklink-dummy-timing-guard")


def hash_token(raw_token: str) -> str:
    """Compute SHA-256 hex digest of a bearer session token."""
    return hashlib.sha256(raw_token.encode("utf-8")).hexdigest()


def generate_token() -> str:
    """Generate a high-entropy URL-safe session token."""
    return secrets.token_urlsafe(32)


def generate_device_access_key() -> str:
    """Generate a per-account URL-safe key used for same-account remote auth."""
    return secrets.token_urlsafe(24)


def _normalize_access_key_secret(secret: bytes | str | None) -> bytes | None:
    if secret is None:
        return None
    raw = secret.encode("utf-8") if isinstance(secret, str) else bytes(secret)
    return raw if raw else None


def _load_access_key_secret_file(secret_file: str | Path) -> bytes:
    path = Path(secret_file)
    data = path.read_text(encoding="utf-8").strip().encode("utf-8")
    if not data:
        raise ValueError(f"Access key secret file '{path}' is empty")
    return data


def resolve_access_key_secret(
    secret: bytes | str | None = None, secret_file: str | Path | None = None
) -> bytes | None:
    if secret is None:
        if secret_file is None:
            secret_file = os.environ.get("DESKLINK_ACCESS_KEY_SECRET_FILE") or None
        if secret_file is not None:
            secret = _load_access_key_secret_file(secret_file)
        else:
            secret = os.environ.get("DESKLINK_ACCESS_KEY_SECRET")
    resolved = _normalize_access_key_secret(secret)
    required = os.environ.get("DESKLINK_REQUIRE_ACCESS_KEY_SECRET", "").strip().lower()
    if required not in ("", "0", "false", "no", "1", "true", "yes"):
        raise ValueError("Invalid DESKLINK_REQUIRE_ACCESS_KEY_SECRET setting")
    if required in ("1", "true", "yes") and (not resolved or not resolved.strip()):
        raise ValueError("Set DESKLINK_ACCESS_KEY_SECRET_FILE or DESKLINK_ACCESS_KEY_SECRET")
    return resolved


def _access_key_subkeys(master_secret: bytes, nonce: bytes) -> tuple[bytes, bytes]:
    enc_key = hmac.new(master_secret, b"desklink:access-key:enc:v1:" + nonce, hashlib.sha256).digest()
    mac_key = hmac.new(master_secret, b"desklink:access-key:mac:v1:" + nonce, hashlib.sha256).digest()
    return enc_key, mac_key


def _ctr_hmac_sha256_xor(enc_key: bytes, nonce: bytes, data: bytes) -> bytes:
    out = bytearray(len(data))
    offset = 0
    counter = 0
    while offset < len(data):
        block = hmac.new(enc_key, nonce + counter.to_bytes(4, "big"), hashlib.sha256).digest()
        chunk_len = min(len(block), len(data) - offset)
        for i in range(chunk_len):
            out[offset + i] = data[offset + i] ^ block[i]
        offset += chunk_len
        counter += 1
    return bytes(out)


def encrypt_device_access_key(plaintext: str, master_secret: bytes | None) -> str:
    if not plaintext or not master_secret:
        return plaintext
    nonce = secrets.token_bytes(16)
    enc_key, mac_key = _access_key_subkeys(master_secret, nonce)
    ciphertext = _ctr_hmac_sha256_xor(enc_key, nonce, plaintext.encode("utf-8"))
    tag = hmac.new(mac_key, b"enc:v1:" + nonce + ciphertext, hashlib.sha256).digest()
    return _ACCESS_KEY_ENC_PREFIX + base64.b64encode(nonce + ciphertext + tag).decode("ascii")


def decrypt_device_access_key(stored_value: str, master_secret: bytes | None) -> str:
    cleaned = (stored_value or "").strip()
    if not cleaned:
        return ""
    if not cleaned.startswith(_ACCESS_KEY_ENC_PREFIX):
        return cleaned
    if not master_secret:
        raise RuntimeError(
            "Encrypted device_access_key encountered but DESKLINK_ACCESS_KEY_SECRET is not configured"
        )
    encoded = cleaned[len(_ACCESS_KEY_ENC_PREFIX) :]
    raw = base64.b64decode(encoded.encode("ascii"), validate=True)
    if len(raw) < 48:
        raise ValueError("Invalid encrypted device_access_key payload")
    nonce = raw[:16]
    ciphertext = raw[16:-32]
    tag = raw[-32:]
    enc_key, mac_key = _access_key_subkeys(master_secret, nonce)
    expected_tag = hmac.new(mac_key, b"enc:v1:" + nonce + ciphertext, hashlib.sha256).digest()
    if not hmac.compare_digest(tag, expected_tag):
        raise ValueError("device_access_key authentication tag mismatch")
    return _ctr_hmac_sha256_xor(enc_key, nonce, ciphertext).decode("utf-8")


def _is_loopback_host(host: str) -> bool:
    cleaned = (host or "").strip().strip("[]").lower()
    if cleaned == "localhost":
        return True
    try:
        return ipaddress.ip_address(cleaned).is_loopback
    except ValueError:
        return False


def validate_username(username: str) -> str:
    if not isinstance(username, str):
        raise ValueError("Username must be a string")
    cleaned = username.strip()
    if not cleaned or len(cleaned) > 64:
        raise ValueError("Username must be 1-64 characters")
    if any(ch.isspace() for ch in cleaned):
        raise ValueError("Username must not contain whitespace")
    return cleaned


def _now_epoch() -> int:
    return int(time.time())


_TAILSCALE_CGNAT_NETWORK = ipaddress.IPv4Network("100.64.0.0/10")


def _validate_tailscale_ip(raw: Any) -> str:
    if not isinstance(raw, str):
        raise ValueError("tailscale_ip 必须为字符串")
    cleaned = raw.strip()
    if not cleaned:
        return ""
    try:
        addr = ipaddress.IPv4Address(cleaned)
    except ipaddress.AddressValueError as exc:
        raise ValueError("tailscale_ip 必须为有效的 Tailscale 100.64.0.0/10 IPv4 地址") from exc
    if addr not in _TAILSCALE_CGNAT_NETWORK:
        raise ValueError("tailscale_ip 必须位于 100.64.0.0/10 网段")
    return str(addr)


def _validate_wallpaper_b64(raw: Any) -> str:
    if not isinstance(raw, str):
        raise ValueError("wallpaper_b64 必须为字符串")
    cleaned = raw.strip()
    if not cleaned:
        return ""
    if len(cleaned) > MAX_WALLPAPER_B64_CHARS:
        raise ValueError("wallpaper_b64 编码长度超出限制")
    try:
        decoded = base64.b64decode(cleaned.encode("ascii"), validate=True)
    except (ValueError, UnicodeEncodeError) as exc:
        raise ValueError("wallpaper_b64 必须为合法的 Base64 字符串") from exc
    if len(decoded) > MAX_WALLPAPER_DECODED_BYTES:
        raise ValueError("wallpaper_b64 解码体积超出 128KB 限制")
    is_jpeg = decoded.startswith(b"\xff\xd8\xff")
    is_png = decoded.startswith(b"\x89PNG\r\n\x1a\n")
    is_webp = len(decoded) >= 12 and decoded[:4] == b"RIFF" and decoded[8:12] == b"WEBP"
    if not (is_jpeg or is_png or is_webp):
        raise ValueError("wallpaper_b64 仅支持 JPEG、PNG 或 WebP 图像")
    return base64.b64encode(decoded).decode("ascii")


def _wallpaper_revision(data: str) -> str:
    return hashlib.sha256(data.encode("ascii")).hexdigest() if data else ""


def _compact_device(device: dict[str, Any]) -> None:
    data = device.pop("wallpaper_b64", "")
    if data:
        device["wallpaper_rev"] = _wallpaper_revision(data)


def _serialize_device(row: sqlite3.Row, now: int) -> dict[str, Any]:
    last_seen_at = int(row["last_seen_at"] or 0)
    online = bool(last_seen_at > 0 and (now - last_seen_at) <= ONLINE_WINDOW_SECONDS)
    return {
        "peer_id": str(row["peer_id"]),
        "hostname": str(row["hostname"] or ""),
        "alias": str(row["alias"] or ""),
        "os": str(row["os"]),
        "online": online,
        "last_seen_at": last_seen_at,
        "unattended_enabled": bool(row["unattended_enabled"]),
        "bound_at": int(row["bound_at"]),
        "tailscale_ip": str(row["tailscale_ip"] or ""),
        "wallpaper_b64": str(row["wallpaper_b64"] or ""),
    }


def _serialize_server_config(row: sqlite3.Row, include_updated_at: bool = False) -> dict[str, Any]:
    payload: dict[str, Any] = {
        "id_server": str(row["id_server"] if row["id_server"] is not None else ""),
        "relay_server": str(row["relay_server"] if row["relay_server"] is not None else ""),
        "key": str(row["key"] if row["key"] is not None else ""),
        "api_server": str(row["api_server"] if row["api_server"] is not None else ""),
    }
    if include_updated_at:
        payload["updated_at"] = int(row["updated_at"])
    return payload


def parse_semver(v: str) -> tuple[int, int, int]:
    """Parse strict 3-part semantic version string into (major, minor, patch)."""
    if not isinstance(v, str):
        raise ValueError("Version must be a string")
    cleaned = v.strip()
    match = _SEMVER_RE.fullmatch(cleaned)
    if match is None:
        raise ValueError(f"Invalid 3-part semver: {v!r}")
    return (int(match.group(1)), int(match.group(2)), int(match.group(3)))


def is_newer_release(
    latest_version: str,
    latest_build: int,
    current_version: str,
    current_build: int,
) -> bool:
    """Return True when latest (version, build) is strictly newer than current."""
    latest_tuple = parse_semver(latest_version)
    current_tuple = parse_semver(current_version)
    if latest_tuple != current_tuple:
        return latest_tuple > current_tuple
    if latest_build > 0 and current_build >= 0:
        return latest_build > current_build
    return False


def _validate_release_platform(platform: Any) -> str:
    if not isinstance(platform, str):
        raise ValueError("platform must be a string")
    cleaned = platform.strip().lower()
    if cleaned not in SUPPORTED_RELEASE_PLATFORMS:
        raise ValueError("platform must be 'windows' or 'android'")
    return cleaned


def _validate_release_arch(arch: Any) -> str:
    if not isinstance(arch, str):
        raise ValueError("arch must be a string")
    cleaned = arch.strip().lower()
    if cleaned not in SUPPORTED_RELEASE_ARCHES:
        raise ValueError("arch must be 'x64' or 'arm64-v8a'")
    return cleaned


def _validate_release_channel(channel: Any) -> str:
    if not isinstance(channel, str):
        raise ValueError("channel must be a string")
    cleaned = channel.strip()
    if not cleaned or len(cleaned) > 64 or _CHANNEL_RE.fullmatch(cleaned) is None:
        raise ValueError("channel must be non-empty alphanumeric/'-' (max 64 chars)")
    return cleaned


def _validate_release_sha256(sha256: Any) -> str:
    if not isinstance(sha256, str):
        raise ValueError("sha256 must be a string")
    cleaned = sha256.strip().lower()
    if _SHA256_RE.fullmatch(cleaned) is None:
        raise ValueError("sha256 must be a 64-character hex string")
    return cleaned


def _validate_release_download_url(download_url: Any) -> str:
    if not isinstance(download_url, str):
        raise ValueError("download_url must be a string")
    cleaned = download_url.strip()
    if not cleaned or any(ch.isspace() or ord(ch) < 32 for ch in cleaned):
        raise ValueError("download_url must be a non-empty URL without whitespace")
    if cleaned.startswith("/"):
        if cleaned.startswith("//"):
            raise ValueError("download_url must not start with '//'")
        return cleaned
    parsed = urlsplit(cleaned)
    scheme = parsed.scheme.lower()
    host = (parsed.hostname or "").lower()
    if parsed.username is not None or parsed.password is not None:
        raise ValueError("download_url must not contain credentials")
    if scheme == "https":
        if not host:
            raise ValueError("https download_url must include a host")
        return cleaned
    if scheme == "http" and host in {"127.0.0.1", "localhost", "::1"}:
        return cleaned
    raise ValueError(
        "download_url must start with https://, http://127.0.0.1, http://localhost, http://[::1], or /"
    )


def _validate_release_filename(raw_segment: str) -> str:
    if not raw_segment or "/" in raw_segment or "\\" in raw_segment:
        raise ValueError("Invalid release filename")
    decoded = unquote(raw_segment)
    if (
        not decoded
        or "/" in decoded
        or "\\" in decoded
        or "\x00" in decoded
        or ".." in decoded
        or decoded.startswith(".")
        or Path(decoded).name != decoded
    ):
        raise ValueError("Invalid release filename")
    if Path(decoded).suffix.lower() not in SUPPORTED_RELEASE_EXTENSIONS:
        raise ValueError("Unsupported release file extension")
    return decoded


def _parse_single_http_range(range_header: str, file_size: int) -> tuple[str, int, int]:
    cleaned = range_header.strip()
    if not cleaned.lower().startswith("bytes="):
        return ("none", 0, 0)
    spec = cleaned[6:].strip()
    if "," in spec:
        return ("none", 0, 0)
    if file_size <= 0:
        return ("unsatisfiable", 0, 0)
    match = _HTTP_RANGE_RE.fullmatch(spec)
    if match is None:
        return ("unsatisfiable", 0, 0)
    start_str, end_str = match.group(1), match.group(2)
    if not start_str and not end_str:
        return ("unsatisfiable", 0, 0)
    if not start_str:
        suffix_len = int(end_str)
        if suffix_len <= 0:
            return ("unsatisfiable", 0, 0)
        start = max(0, file_size - suffix_len)
        end = file_size - 1
        return ("range", start, end)
    start = int(start_str)
    if start >= file_size:
        return ("unsatisfiable", 0, 0)
    if not end_str:
        return ("range", start, file_size - 1)
    end = int(end_str)
    if end < start:
        return ("unsatisfiable", 0, 0)
    return ("range", start, min(end, file_size - 1))


def _serialize_release(row: sqlite3.Row) -> dict[str, Any]:
    return {
        "platform": str(row["platform"]),
        "arch": str(row["arch"]),
        "channel": str(row["channel"]),
        "version": str(row["version"]),
        "build_number": int(row["build_number"]),
        "download_url": str(row["download_url"]),
        "sha256": str(row["sha256"]),
        "file_size": int(row["file_size"]),
        "release_notes": str(row["release_notes"] or ""),
        "mandatory": bool(row["mandatory"]),
        "min_supported_version": str(row["min_supported_version"] or ""),
        "published_at": int(row["published_at"]),
    }


class AuthStore:
    """Thread-safe SQLite WAL persistence store for DeskLink auth and device registry."""

    def __init__(
        self,
        db_path: str | Path = DEFAULT_DB_PATH,
        session_ttl_seconds: int = DEFAULT_SESSION_TTL_SECONDS,
        login_rate_limit_max_failures: int = DEFAULT_LOGIN_RATE_LIMIT_MAX_FAILURES,
        login_rate_limit_window_seconds: int = DEFAULT_LOGIN_RATE_LIMIT_WINDOW_SECONDS,
        login_rate_limit_max_ip_failures: int = DEFAULT_LOGIN_RATE_LIMIT_MAX_IP_FAILURES,
        session_prune_interval_seconds: int = DEFAULT_SESSION_PRUNE_INTERVAL_SECONDS,
        heartbeat_write_throttle_seconds: int = DEFAULT_HEARTBEAT_WRITE_THROTTLE_SECONDS,
        access_key_secret: bytes | str | None = None,
        access_key_secret_file: str | Path | None = None,
    ) -> None:
        self._access_key_secret = resolve_access_key_secret(access_key_secret, access_key_secret_file)
        self.db_path = Path(db_path)
        if str(self.db_path) != ":memory:":
            self.db_path.parent.mkdir(parents=True, exist_ok=True)
        self.session_ttl_seconds = max(60, int(session_ttl_seconds))
        self.login_rate_limit_max_failures = max(0, int(login_rate_limit_max_failures))
        self.login_rate_limit_max_ip_failures = max(0, int(login_rate_limit_max_ip_failures))
        self.login_rate_limit_window_seconds = max(1, int(login_rate_limit_window_seconds))
        self.session_prune_interval_seconds = max(0, int(session_prune_interval_seconds))
        self.heartbeat_write_throttle_seconds = max(0, int(heartbeat_write_throttle_seconds))
        self._login_rate_lock = threading.Lock()
        self._failed_logins: dict[tuple[str, str], list[int]] = {}
        self._failed_logins_by_ip: dict[str, list[int]] = {}
        self._last_session_prune_at = 0
        self._lock = threading.RLock()
        self._conn = sqlite3.connect(
            str(self.db_path),
            timeout=15.0,
            check_same_thread=False,
            isolation_level=None,
        )
        self._conn.row_factory = sqlite3.Row
        self._closed = False
        try:
            self._init_schema_and_seed()
        except Exception:
            self._conn.close()
            raise
        if self._access_key_secret is None:
            logger.warning("Device access keys use legacy plaintext storage. Configure DESKLINK_ACCESS_KEY_SECRET_FILE.")

    def close(self) -> None:
        with self._lock:
            if self._closed:
                return
            try:
                self._conn.execute("PRAGMA wal_checkpoint(TRUNCATE)")
            except sqlite3.Error:
                pass
            self._conn.close()
            self._closed = True

    def _begin_immediate(self) -> None:
        self._conn.execute("BEGIN IMMEDIATE")

    def _rollback_quietly(self) -> None:
        try:
            self._conn.execute("ROLLBACK")
        except sqlite3.Error:
            pass

    def _encode_access_key(self, plaintext: str) -> str:
        return encrypt_device_access_key(plaintext, self._access_key_secret)

    def _decode_access_key(self, stored_value: str) -> str:
        return decrypt_device_access_key(stored_value, self._access_key_secret)

    def _new_encoded_access_key(self) -> str:
        return self._encode_access_key(generate_device_access_key())

    def _init_schema_and_seed(self) -> None:
        with self._lock:
            self._conn.execute("PRAGMA journal_mode = WAL")
            self._conn.execute("PRAGMA synchronous = NORMAL")
            self._conn.execute("PRAGMA foreign_keys = ON")
            self._conn.execute("PRAGMA busy_timeout = 5000")

            self._begin_immediate()
            try:
                self._conn.execute(
                    """
                    CREATE TABLE IF NOT EXISTS schema_meta (
                        key TEXT PRIMARY KEY,
                        value TEXT NOT NULL
                    )
                    """
                )
                self._conn.execute(
                    """
                    CREATE TABLE IF NOT EXISTS users (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        username TEXT NOT NULL UNIQUE,
                        password_hash TEXT NOT NULL,
                        role TEXT NOT NULL DEFAULT 'user',
                        is_active INTEGER NOT NULL DEFAULT 1,
                        created_at INTEGER NOT NULL,
                        updated_at INTEGER NOT NULL,
                        device_access_key TEXT NOT NULL DEFAULT ''
                    )
                    """
                )
                user_cols = {
                    str(col["name"])
                    for col in self._conn.execute("PRAGMA table_info(users)").fetchall()
                }
                if "device_access_key" not in user_cols:
                    self._conn.execute(
                        "ALTER TABLE users ADD COLUMN device_access_key TEXT NOT NULL DEFAULT ''"
                    )
                # Refuse a missing or mismatched key before a CLI operation can mix formats or secrets.
                encrypted = self._conn.execute(
                    "SELECT device_access_key FROM users WHERE device_access_key GLOB 'enc:v1:*' LIMIT 1"
                ).fetchone()
                if encrypted is not None:
                    self._decode_access_key(encrypted["device_access_key"])
                missing_key_rows = self._conn.execute(
                    "SELECT id FROM users WHERE COALESCE(device_access_key, '') = ''"
                ).fetchall()
                if missing_key_rows:
                    now_migration = _now_epoch()
                    for row in missing_key_rows:
                        self._conn.execute(
                            "UPDATE users SET device_access_key = ?, updated_at = ? WHERE id = ?",
                            (self._new_encoded_access_key(), now_migration, int(row["id"])),
                        )
                self._conn.execute(
                    """
                    CREATE TABLE IF NOT EXISTS sessions (
                        id INTEGER PRIMARY KEY AUTOINCREMENT,
                        token_hash TEXT NOT NULL UNIQUE,
                        user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                        client_platform TEXT NOT NULL DEFAULT '',
                        client_device_id TEXT NOT NULL DEFAULT '',
                        client_uuid TEXT NOT NULL DEFAULT '',
                        created_at INTEGER NOT NULL,
                        expires_at INTEGER NOT NULL,
                        revoked INTEGER NOT NULL DEFAULT 0,
                        last_used_at INTEGER NOT NULL
                    )
                    """
                )
                self._conn.execute(
                    """
                    CREATE INDEX IF NOT EXISTS idx_sessions_user_revoked
                    ON sessions(user_id, revoked)
                    """
                )
                self._conn.execute(
                    """
                    CREATE TABLE IF NOT EXISTS devices (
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
                        tailscale_ip TEXT NOT NULL DEFAULT '',
                        wallpaper_b64 TEXT NOT NULL DEFAULT ''
                    )
                    """
                )
                device_cols = {
                    str(col["name"])
                    for col in self._conn.execute("PRAGMA table_info(devices)").fetchall()
                }
                if "tailscale_ip" not in device_cols:
                    self._conn.execute(
                        "ALTER TABLE devices ADD COLUMN tailscale_ip TEXT NOT NULL DEFAULT ''"
                    )
                if "wallpaper_b64" not in device_cols:
                    self._conn.execute(
                        "ALTER TABLE devices ADD COLUMN wallpaper_b64 TEXT NOT NULL DEFAULT ''"
                    )
                self._conn.execute(
                    """
                    CREATE INDEX IF NOT EXISTS idx_devices_user
                    ON devices(user_id)
                    """
                )
                self._conn.execute(
                    """
                    CREATE TABLE IF NOT EXISTS server_config (
                        id INTEGER PRIMARY KEY CHECK (id = 1),
                        id_server TEXT NOT NULL,
                        relay_server TEXT NOT NULL,
                        key TEXT NOT NULL,
                        api_server TEXT NOT NULL DEFAULT '',
                        updated_at INTEGER NOT NULL
                    )
                    """
                )
                self._conn.execute(
                    """
                    CREATE TABLE IF NOT EXISTS app_releases (
                        platform TEXT NOT NULL,
                        arch TEXT NOT NULL,
                        channel TEXT NOT NULL DEFAULT 'stable',
                        version TEXT NOT NULL,
                        build_number INTEGER NOT NULL DEFAULT 0,
                        download_url TEXT NOT NULL,
                        sha256 TEXT NOT NULL,
                        file_size INTEGER NOT NULL,
                        release_notes TEXT NOT NULL DEFAULT '',
                        mandatory INTEGER NOT NULL DEFAULT 0,
                        min_supported_version TEXT NOT NULL DEFAULT '',
                        published_at INTEGER NOT NULL,
                        PRIMARY KEY (platform, arch, channel)
                    )
                    """
                )

                self._conn.execute(
                    "INSERT OR IGNORE INTO schema_meta (key, value) VALUES ('schema_version', ?)",
                    (SCHEMA_VERSION,),
                )

                count_row = self._conn.execute("SELECT COUNT(*) AS c FROM server_config").fetchone()
                if count_row is not None and int(count_row["c"]) == 0:
                    now = _now_epoch()
                    self._conn.execute(
                        """
                        INSERT INTO server_config (id, id_server, relay_server, key, api_server, updated_at)
                        VALUES (1, ?, ?, ?, ?, ?)
                        """,
                        (
                            DEFAULT_SERVER_CONFIG["id_server"],
                            DEFAULT_SERVER_CONFIG["relay_server"],
                            DEFAULT_SERVER_CONFIG["key"],
                            DEFAULT_SERVER_CONFIG["api_server"],
                            now,
                        ),
                    )
                self._conn.execute("COMMIT")
            except Exception:
                self._rollback_quietly()
                raise

    # ------------------------------------------------------------------
    # Admin / User management
    # ------------------------------------------------------------------

    def create_user(self, username: str, password: str, role: str = "user") -> dict[str, Any]:
        clean_user = validate_username(username)
        if role not in ("user", "admin"):
            raise ValueError("Role must be 'user' or 'admin'")
        pw_hash = hash_password(password)
        access_key = self._new_encoded_access_key()
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                cur = self._conn.execute(
                    """
                    INSERT INTO users (
                        username, password_hash, role, is_active,
                        created_at, updated_at, device_access_key
                    )
                    VALUES (?, ?, ?, 1, ?, ?, ?)
                    """,
                    (clean_user, pw_hash, role, now, now, access_key),
                )
                user_id = int(cur.lastrowid)
                self._conn.execute("COMMIT")
            except sqlite3.IntegrityError as exc:
                self._rollback_quietly()
                raise ValueError(f"User '{clean_user}' already exists") from exc
            except Exception:
                self._rollback_quietly()
                raise
        return {
            "id": user_id,
            "username": clean_user,
            "role": role,
            "is_active": True,
            "created_at": now,
        }

    def reset_password(self, username: str, new_password: str) -> int:
        clean_user = validate_username(username)
        pw_hash = hash_password(new_password)
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                row = self._conn.execute(
                    "SELECT id FROM users WHERE username = ?",
                    (clean_user,),
                ).fetchone()
                if row is None:
                    self._rollback_quietly()
                    raise KeyError(f"User '{clean_user}' not found")
                user_id = int(row["id"])
                new_access_key = self._new_encoded_access_key()
                self._conn.execute(
                    "UPDATE users SET password_hash = ?, device_access_key = ?, updated_at = ? WHERE id = ?",
                    (pw_hash, new_access_key, now, user_id),
                )
                cur = self._conn.execute(
                    "UPDATE sessions SET revoked = 1 WHERE user_id = ? AND revoked = 0",
                    (user_id,),
                )
                revoked_count = cur.rowcount
                self._conn.execute("COMMIT")
                return int(revoked_count)
            except Exception:
                self._rollback_quietly()
                raise

    def set_user_active(
        self,
        username: str,
        active: bool,
        *,
        release_devices: bool = False,
    ) -> int:
        clean_user = validate_username(username)
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                row = self._conn.execute(
                    "SELECT id FROM users WHERE username = ?",
                    (clean_user,),
                ).fetchone()
                if row is None:
                    self._rollback_quietly()
                    raise KeyError(f"User '{clean_user}' not found")
                user_id = int(row["id"])
                revoked_count = 0
                if active:
                    self._conn.execute(
                        "UPDATE users SET is_active = 1, updated_at = ? WHERE id = ?",
                        (now, user_id),
                    )
                else:
                    self._conn.execute(
                        "UPDATE users SET is_active = 0, device_access_key = ?, updated_at = ? WHERE id = ?",
                        (self._new_encoded_access_key(), now, user_id),
                    )
                    if release_devices:
                        self._conn.execute(
                            "DELETE FROM devices WHERE user_id = ?",
                            (user_id,),
                        )
                    cur = self._conn.execute(
                        "UPDATE sessions SET revoked = 1 WHERE user_id = ? AND revoked = 0",
                        (user_id,),
                    )
                    revoked_count = int(cur.rowcount)
                self._conn.execute("COMMIT")
                return revoked_count
            except Exception:
                self._rollback_quietly()
                raise

    def list_users(self) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT id, username, role, is_active, created_at, updated_at
                FROM users
                ORDER BY id ASC
                """
            ).fetchall()
        return [
            {
                "id": int(r["id"]),
                "username": str(r["username"]),
                "role": str(r["role"]),
                "is_active": bool(r["is_active"]),
                "created_at": int(r["created_at"]),
                "updated_at": int(r["updated_at"]),
            }
            for r in rows
        ]

    # ------------------------------------------------------------------
    # Server config
    # ------------------------------------------------------------------

    def get_server_config(self, include_updated_at: bool = False) -> dict[str, Any]:
        with self._lock:
            row = self._conn.execute(
                "SELECT id_server, relay_server, key, api_server, updated_at FROM server_config WHERE id = 1"
            ).fetchone()
        if row is None:
            raise RuntimeError("server_config row is missing")
        return _serialize_server_config(row, include_updated_at=include_updated_at)

    def set_server_config(
        self,
        id_server: str,
        relay_server: str,
        key: str,
        api_server: str = "",
    ) -> dict[str, Any]:
        clean_id = id_server.strip()
        clean_relay = relay_server.strip()
        clean_key = key.strip()
        clean_api = api_server.strip()
        if not clean_id:
            raise ValueError("id_server must not be empty")
        if not clean_key:
            raise ValueError("key must not be empty")
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                self._conn.execute(
                    """
                    INSERT INTO server_config (id, id_server, relay_server, key, api_server, updated_at)
                    VALUES (1, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET
                        id_server = excluded.id_server,
                        relay_server = excluded.relay_server,
                        key = excluded.key,
                        api_server = excluded.api_server,
                        updated_at = excluded.updated_at
                    """,
                    (clean_id, clean_relay, clean_key, clean_api, now),
                )
                row = self._conn.execute(
                    "SELECT id_server, relay_server, key, api_server, updated_at FROM server_config WHERE id = 1"
                ).fetchone()
                self._conn.execute("COMMIT")
            except Exception:
                self._rollback_quietly()
                raise
        if row is None:
            raise RuntimeError("server_config row is missing after upsert")
        return _serialize_server_config(row, include_updated_at=True)

    # ------------------------------------------------------------------
    # App releases
    # ------------------------------------------------------------------

    def publish_release(
        self,
        platform: str,
        arch: str,
        channel: str,
        version: str,
        build_number: int,
        download_url: str,
        sha256: str,
        file_size: int,
        release_notes: str = "",
        mandatory: bool = False,
        min_supported_version: str = "",
        published_at: int | None = None,
    ) -> dict[str, Any]:
        clean_platform = _validate_release_platform(platform)
        clean_arch = _validate_release_arch(arch)
        clean_channel = _validate_release_channel(channel)
        major, minor, patch = parse_semver(version)
        clean_version = f"{major}.{minor}.{patch}"
        if isinstance(build_number, bool) or not isinstance(build_number, int) or build_number < 0:
            raise ValueError("build_number must be an integer >= 0")
        clean_url = _validate_release_download_url(download_url)
        clean_sha256 = _validate_release_sha256(sha256)
        if isinstance(file_size, bool) or not isinstance(file_size, int) or file_size <= 0:
            raise ValueError("file_size must be an integer > 0")
        if not isinstance(release_notes, str):
            raise ValueError("release_notes must be a string")
        if not isinstance(min_supported_version, str):
            raise ValueError("min_supported_version must be a string")
        clean_min_supported = min_supported_version.strip()
        if clean_min_supported:
            min_major, min_minor, min_patch = parse_semver(clean_min_supported)
            clean_min_supported = f"{min_major}.{min_minor}.{min_patch}"
        if published_at is None:
            clean_published_at = _now_epoch()
        elif isinstance(published_at, bool) or not isinstance(published_at, int) or published_at < 0:
            raise ValueError("published_at must be an integer >= 0")
        else:
            clean_published_at = published_at

        with self._lock:
            self._begin_immediate()
            try:
                self._conn.execute(
                    """
                    INSERT INTO app_releases (
                        platform, arch, channel, version, build_number,
                        download_url, sha256, file_size, release_notes,
                        mandatory, min_supported_version, published_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(platform, arch, channel) DO UPDATE SET
                        version = excluded.version,
                        build_number = excluded.build_number,
                        download_url = excluded.download_url,
                        sha256 = excluded.sha256,
                        file_size = excluded.file_size,
                        release_notes = excluded.release_notes,
                        mandatory = excluded.mandatory,
                        min_supported_version = excluded.min_supported_version,
                        published_at = excluded.published_at
                    """,
                    (
                        clean_platform,
                        clean_arch,
                        clean_channel,
                        clean_version,
                        build_number,
                        clean_url,
                        clean_sha256,
                        file_size,
                        release_notes,
                        1 if mandatory else 0,
                        clean_min_supported,
                        clean_published_at,
                    ),
                )
                row = self._conn.execute(
                    """
                    SELECT
                        platform, arch, channel, version, build_number,
                        download_url, sha256, file_size, release_notes,
                        mandatory, min_supported_version, published_at
                    FROM app_releases
                    WHERE platform = ? AND arch = ? AND channel = ?
                    """,
                    (clean_platform, clean_arch, clean_channel),
                ).fetchone()
                self._conn.execute("COMMIT")
            except Exception:
                self._rollback_quietly()
                raise
        if row is None:
            raise RuntimeError("app_releases row is missing after upsert")
        return _serialize_release(row)

    def get_latest_release(
        self,
        platform: str,
        arch: str,
        channel: str = "stable",
    ) -> dict[str, Any] | None:
        clean_platform = _validate_release_platform(platform)
        clean_arch = _validate_release_arch(arch)
        clean_channel = _validate_release_channel(channel)
        with self._lock:
            row = self._conn.execute(
                """
                SELECT
                    platform, arch, channel, version, build_number,
                    download_url, sha256, file_size, release_notes,
                    mandatory, min_supported_version, published_at
                FROM app_releases
                WHERE platform = ? AND arch = ? AND channel = ?
                """,
                (clean_platform, clean_arch, clean_channel),
            ).fetchone()
        return _serialize_release(row) if row is not None else None

    def list_releases(self) -> list[dict[str, Any]]:
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT
                    platform, arch, channel, version, build_number,
                    download_url, sha256, file_size, release_notes,
                    mandatory, min_supported_version, published_at
                FROM app_releases
                ORDER BY platform ASC, arch ASC, channel ASC
                """
            ).fetchall()
        return [_serialize_release(r) for r in rows]

    def delete_release(
        self,
        platform: str,
        arch: str,
        channel: str = "stable",
    ) -> bool:
        clean_platform = _validate_release_platform(platform)
        clean_arch = _validate_release_arch(arch)
        clean_channel = _validate_release_channel(channel)
        with self._lock:
            self._begin_immediate()
            try:
                cur = self._conn.execute(
                    "DELETE FROM app_releases WHERE platform = ? AND arch = ? AND channel = ?",
                    (clean_platform, clean_arch, clean_channel),
                )
                self._conn.execute("COMMIT")
                return cur.rowcount > 0
            except Exception:
                self._rollback_quietly()
                raise

    # ------------------------------------------------------------------
    # Authentication & sessions
    # ------------------------------------------------------------------

    def _login_rate_key(self, client_ip: str, username: str) -> tuple[str, str]:
        ip = (client_ip or "").strip() or "unknown"
        return (ip, username.strip().lower())

    def _is_bucket_limited(
        self,
        buckets: dict[Any, list[int]],
        key: Any,
        cutoff: int,
        limit: int,
    ) -> bool:
        if limit <= 0:
            return False
        entries = buckets.get(key)
        if not entries:
            return False
        fresh = [ts for ts in entries if ts > cutoff]
        if fresh:
            buckets[key] = fresh
        else:
            buckets.pop(key, None)
        return len(fresh) >= limit

    def _record_bucket_failure(
        self,
        buckets: dict[Any, list[int]],
        key: Any,
        now: int,
        cutoff: int,
        max_keys: int,
    ) -> None:
        if len(buckets) >= max_keys and key not in buckets:
            stale_keys = [k for k, vals in buckets.items() if not any(ts > cutoff for ts in vals)]
            for k in stale_keys:
                buckets.pop(k, None)
            if len(buckets) >= max_keys:
                oldest_key = min(buckets, key=lambda k: buckets[k][-1])
                buckets.pop(oldest_key, None)
        entries = buckets.get(key)
        fresh = [ts for ts in entries if ts > cutoff] if entries else []
        fresh.append(now)
        buckets[key] = fresh

    def _is_login_rate_limited(self, client_ip: str, username: str, now: int) -> bool:
        if self.login_rate_limit_max_failures <= 0:
            return False
        key = self._login_rate_key(client_ip, username)
        ip = key[0]
        cutoff = now - self.login_rate_limit_window_seconds
        with self._login_rate_lock:
            user_limited = self._is_bucket_limited(
                self._failed_logins, key, cutoff, self.login_rate_limit_max_failures
            )
            ip_limited = self._is_bucket_limited(
                self._failed_logins_by_ip, ip, cutoff, self.login_rate_limit_max_ip_failures
            )
            return user_limited or ip_limited

    def _record_failed_login(self, client_ip: str, username: str, now: int) -> None:
        if self.login_rate_limit_max_failures <= 0:
            return
        key = self._login_rate_key(client_ip, username)
        ip = key[0]
        cutoff = now - self.login_rate_limit_window_seconds
        with self._login_rate_lock:
            self._record_bucket_failure(
                self._failed_logins, key, now, cutoff, _MAX_TRACKED_LOGIN_RATE_KEYS
            )
            if self.login_rate_limit_max_ip_failures > 0:
                self._record_bucket_failure(
                    self._failed_logins_by_ip, ip, now, cutoff, _MAX_TRACKED_LOGIN_IP_KEYS
                )

    def _clear_failed_logins(self, client_ip: str, username: str) -> None:
        key = self._login_rate_key(client_ip, username)
        with self._login_rate_lock:
            self._failed_logins.pop(key, None)

    def _should_prune_sessions(self, now: int) -> bool:
        if self._last_session_prune_at <= 0:
            return True
        return (now - self._last_session_prune_at) >= self.session_prune_interval_seconds

    def _prune_sessions_in_tx(self, now: int) -> int:
        cur = self._conn.execute(
            "DELETE FROM sessions WHERE revoked != 0 OR expires_at <= ?",
            (now,),
        )
        self._last_session_prune_at = now
        return int(cur.rowcount)

    def prune_expired_sessions(self, *, force: bool = False, now: int | None = None) -> int:
        current = _now_epoch() if now is None else int(now)
        with self._lock:
            if not force and not self._should_prune_sessions(current):
                return 0
            self._begin_immediate()
            try:
                deleted = self._prune_sessions_in_tx(current)
                self._conn.execute("COMMIT")
                return deleted
            except Exception:
                self._rollback_quietly()
                raise

    def login(
        self,
        username: str,
        password: str,
        client_platform: str = "",
        client_device_id: str = "",
        client_uuid: str = "",
        client_ip: str = "",
    ) -> tuple[int, dict[str, Any]]:
        clean_user = username.strip()
        if not clean_user or not password:
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "请输入用户名和密码"},
            )
        if len(password) > MAX_PASSWORD_LENGTH:
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "密码长度超出限制"},
            )

        now = _now_epoch()
        if self._is_login_rate_limited(client_ip, clean_user, now):
            return (
                HTTPStatus.TOO_MANY_REQUESTS,
                {"error": "TOO_MANY_REQUESTS", "message": "登录尝试过于频繁，请稍后再试"},
            )

        with self._lock:
            user_row = self._conn.execute(
                "SELECT id, username, password_hash, is_active, device_access_key FROM users WHERE username = ?",
                (clean_user,),
            ).fetchone()

        if user_row is None:
            verify_password(password, _DUMMY_PASSWORD_HASH)
            self._record_failed_login(client_ip, clean_user, now)
            return (
                HTTPStatus.UNAUTHORIZED,
                {"error": "INVALID_CREDENTIALS", "message": "用户名或密码错误"},
            )

        if not bool(user_row["is_active"]):
            verify_password(password, _DUMMY_PASSWORD_HASH)
            self._record_failed_login(client_ip, clean_user, now)
            return (
                HTTPStatus.FORBIDDEN,
                {"error": "USER_DISABLED", "message": "该账号已被管理员禁用"},
            )

        if not verify_password(password, str(user_row["password_hash"])):
            self._record_failed_login(client_ip, clean_user, now)
            return (
                HTTPStatus.UNAUTHORIZED,
                {"error": "INVALID_CREDENTIALS", "message": "用户名或密码错误"},
            )

        self._clear_failed_logins(client_ip, clean_user)
        raw_token = generate_token()
        token_digest = hash_token(raw_token)
        now = _now_epoch()
        expires_at = now + self.session_ttl_seconds
        user_id = int(user_row["id"])
        stored_access_key = str(user_row["device_access_key"] or "").strip()
        access_key = self._decode_access_key(stored_access_key) if stored_access_key else ""

        with self._lock:
            self._begin_immediate()
            try:
                if self._should_prune_sessions(now):
                    self._prune_sessions_in_tx(now)
                if not access_key:
                    access_key = generate_device_access_key()
                    self._conn.execute(
                        "UPDATE users SET device_access_key = ?, updated_at = ? WHERE id = ?",
                        (self._encode_access_key(access_key), now, user_id),
                    )
                self._conn.execute(
                    """
                    INSERT INTO sessions (
                        token_hash, user_id, client_platform, client_device_id,
                        client_uuid, created_at, expires_at, revoked, last_used_at
                    )
                    VALUES (?, ?, ?, ?, ?, ?, ?, 0, ?)
                    """,
                    (
                        token_digest,
                        user_id,
                        client_platform[:64],
                        client_device_id[:128],
                        client_uuid[:128],
                        now,
                        expires_at,
                        now,
                    ),
                )
                cfg_row = self._conn.execute(
                    "SELECT id_server, relay_server, key, api_server, updated_at FROM server_config WHERE id = 1"
                ).fetchone()
                self._conn.execute("COMMIT")
            except Exception:
                self._rollback_quietly()
                raise

        if cfg_row is None:
            raise RuntimeError("server_config row is missing")
        return (
            HTTPStatus.OK,
            {
                "access_token": raw_token,
                "user": {
                    "id": user_id,
                    "username": str(user_row["username"]),
                },
                "server_config": _serialize_server_config(cfg_row, include_updated_at=False),
                "device_access_key": access_key,
            },
        )

    def authenticate_bearer(self, raw_token: str) -> tuple[int | None, dict[str, Any] | None, dict[str, Any] | None]:
        if not raw_token:
            return (
                HTTPStatus.UNAUTHORIZED,
                {"error": "UNAUTHORIZED", "message": "未登录或登录凭据缺失"},
                None,
            )
        token_digest = hash_token(raw_token)
        now = _now_epoch()
        with self._lock:
            row = self._conn.execute(
                """
                SELECT
                    s.id AS session_id,
                    s.expires_at AS expires_at,
                    s.revoked AS revoked,
                    s.last_used_at AS last_used_at,
                    u.id AS user_id,
                    u.username AS username,
                    u.role AS role,
                    u.is_active AS is_active
                FROM sessions s
                JOIN users u ON u.id = s.user_id
                WHERE s.token_hash = ?
                """,
                (token_digest,),
            ).fetchone()

            if row is None:
                return (
                    HTTPStatus.UNAUTHORIZED,
                    {"error": "UNAUTHORIZED", "message": "登录已失效，请重新登录"},
                    None,
                )
            if int(row["revoked"]) != 0 or int(row["expires_at"]) <= now:
                return (
                    HTTPStatus.UNAUTHORIZED,
                    {"error": "TOKEN_REVOKED", "message": "登录已失效或已被注销"},
                    None,
                )
            if not bool(row["is_active"]):
                return (
                    HTTPStatus.FORBIDDEN,
                    {"error": "USER_DISABLED", "message": "该账号已被管理员禁用"},
                    None,
                )
            need_touch = (now - int(row["last_used_at"])) >= 300
            need_prune = self._should_prune_sessions(now)
            if need_touch or need_prune:
                self._begin_immediate()
                try:
                    if need_touch:
                        self._conn.execute(
                            "UPDATE sessions SET last_used_at = ? WHERE id = ?",
                            (now, int(row["session_id"])),
                        )
                    if need_prune:
                        self._prune_sessions_in_tx(now)
                    self._conn.execute("COMMIT")
                except Exception:
                    self._rollback_quietly()
                    raise

        return (
            None,
            None,
            {
                "id": int(row["user_id"]),
                "username": str(row["username"]),
                "role": str(row["role"]),
            },
        )

    def logout(self, raw_token: str) -> None:
        token_digest = hash_token(raw_token)
        with self._lock:
            self._begin_immediate()
            try:
                self._conn.execute(
                    "UPDATE sessions SET revoked = 1 WHERE token_hash = ?",
                    (token_digest,),
                )
                self._conn.execute("COMMIT")
            except Exception:
                self._rollback_quietly()
                raise

    # ------------------------------------------------------------------
    # Devices & Bootstrap
    # ------------------------------------------------------------------

    def list_devices_for_user(self, user_id: int) -> list[dict[str, Any]]:
        now = _now_epoch()
        with self._lock:
            rows = self._conn.execute(
                """
                SELECT peer_id, hostname, alias, os, unattended_enabled, last_seen_at, bound_at, tailscale_ip, wallpaper_b64
                FROM devices
                WHERE user_id = ?
                ORDER BY bound_at DESC, id DESC
                """,
                (user_id,),
            ).fetchall()
        return [_serialize_device(r, now) for r in rows]

    def device_wallpapers(self, user_id: int, revisions: dict[str, str]) -> dict[str, str]:
        placeholders = ",".join("?" for _ in revisions)
        with self._lock:
            rows = self._conn.execute(
                "SELECT peer_id, wallpaper_b64 FROM devices "
                f"WHERE user_id = ? AND peer_id IN ({placeholders})",
                (user_id, *revisions),
            ).fetchall()
        images = {}
        for row in rows:
            peer_id = str(row["peer_id"])
            data = str(row["wallpaper_b64"] or "")
            if data and revisions.get(peer_id) == _wallpaper_revision(data):
                images[peer_id] = data
        return images

    def admin_list_devices(self, username: str | None = None) -> list[dict[str, Any]]:
        now = _now_epoch()
        with self._lock:
            if username:
                rows = self._conn.execute(
                    """
                    SELECT d.*, u.username
                    FROM devices d
                    JOIN users u ON u.id = d.user_id
                    WHERE u.username = ?
                    ORDER BY d.bound_at DESC, d.id DESC
                    """,
                    (username.strip(),),
                ).fetchall()
            else:
                rows = self._conn.execute(
                    """
                    SELECT d.*, u.username
                    FROM devices d
                    JOIN users u ON u.id = d.user_id
                    ORDER BY d.bound_at DESC, d.id DESC
                    """
                ).fetchall()
        result: list[dict[str, Any]] = []
        for r in rows:
            item = _serialize_device(r, now)
            item["username"] = str(r["username"])
            item["device_uuid"] = str(r["device_uuid"])
            result.append(item)
        return result

    def admin_unbind_device(self, peer_id: str) -> bool:
        clean_peer = peer_id.strip()
        if not clean_peer:
            return False
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                row = self._conn.execute(
                    "SELECT id, user_id FROM devices WHERE peer_id = ?",
                    (clean_peer,),
                ).fetchone()
                if row is None:
                    self._rollback_quietly()
                    return False
                self._conn.execute(
                    "DELETE FROM devices WHERE id = ?",
                    (int(row["id"]),),
                )
                self._conn.execute(
                    "UPDATE users SET device_access_key = ?, updated_at = ? WHERE id = ?",
                    (self._new_encoded_access_key(), now, int(row["user_id"])),
                )
                self._conn.execute("COMMIT")
                return True
            except Exception:
                self._rollback_quietly()
                raise

    def get_bootstrap(self, user: dict[str, Any]) -> dict[str, Any]:
        now = _now_epoch()
        user_id = int(user["id"])
        with self._lock:
            cfg_row = self._conn.execute(
                "SELECT id_server, relay_server, key, api_server, updated_at FROM server_config WHERE id = 1"
            ).fetchone()
            device_rows = self._conn.execute(
                """
                SELECT peer_id, hostname, alias, os, unattended_enabled, last_seen_at, bound_at, tailscale_ip, wallpaper_b64
                FROM devices
                WHERE user_id = ?
                ORDER BY bound_at DESC, id DESC
                """,
                (user_id,),
            ).fetchall()
            user_row = self._conn.execute(
                "SELECT device_access_key FROM users WHERE id = ?",
                (user_id,),
            ).fetchone()
            stored_access_key = str(user_row["device_access_key"] or "").strip() if user_row else ""
            access_key = self._decode_access_key(stored_access_key) if stored_access_key else ""
            if not access_key and user_row is not None:
                access_key = generate_device_access_key()
                self._begin_immediate()
                try:
                    self._conn.execute(
                        "UPDATE users SET device_access_key = ?, updated_at = ? WHERE id = ?",
                        (self._encode_access_key(access_key), now, user_id),
                    )
                    self._conn.execute("COMMIT")
                except Exception:
                    self._rollback_quietly()
                    raise
        if cfg_row is None:
            raise RuntimeError("server_config row is missing")
        return {
            "user": {
                "id": user_id,
                "username": str(user["username"]),
            },
            "server_config": _serialize_server_config(cfg_row, include_updated_at=False),
            "devices": [_serialize_device(r, now) for r in device_rows],
            "device_access_key": access_key,
        }

    def bind_device(
        self,
        user_id: int,
        peer_id: str,
        device_uuid: str,
        hostname: str = "",
        os_name: str = "",
        alias: str = "",
        unattended_enabled: bool = False,
        tailscale_ip: str | None = None,
        wallpaper_b64: str | None = None,
    ) -> tuple[int, dict[str, Any]]:
        clean_peer = peer_id.strip()
        clean_uuid = device_uuid.strip()
        clean_os = os_name.strip().lower()
        clean_hostname = hostname.strip()
        clean_alias = alias.strip()

        if not clean_peer or not clean_uuid:
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "peer_id 和 device_uuid 不能为空"},
            )
        if (
            len(clean_peer) > MAX_DEVICE_FIELD_LENGTH
            or len(clean_uuid) > MAX_DEVICE_FIELD_LENGTH
            or len(clean_hostname) > MAX_DEVICE_FIELD_LENGTH
            or len(clean_alias) > MAX_DEVICE_FIELD_LENGTH
        ):
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "设备字段长度超出 128 字符限制"},
            )
        if clean_os != "windows":
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_DEVICE_OS", "message": "仅支持绑定 Windows 被控端设备"},
            )
        clean_tailscale_ip: str | None = None
        if tailscale_ip is not None:
            try:
                clean_tailscale_ip = _validate_tailscale_ip(tailscale_ip)
            except ValueError as exc:
                return (
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": str(exc)},
                )
        clean_wallpaper_b64: str | None = None
        if wallpaper_b64 is not None:
            try:
                clean_wallpaper_b64 = _validate_wallpaper_b64(wallpaper_b64)
            except ValueError as exc:
                return (
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": str(exc)},
                )

        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                rows = self._conn.execute(
                    """
                    SELECT * FROM devices
                    WHERE peer_id = ? OR device_uuid = ?
                    """,
                    (clean_peer, clean_uuid),
                ).fetchall()

                for r in rows:
                    if int(r["user_id"]) != user_id:
                        self._rollback_quietly()
                        return (
                            HTTPStatus.CONFLICT,
                            {
                                "error": "DEVICE_OWNED_BY_OTHER_ACCOUNT",
                                "message": "该设备已绑定至其他账号，无法占用",
                            },
                        )

                if len(rows) > 1:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.CONFLICT,
                        {
                            "error": "DEVICE_CONFLICT",
                            "message": "设备标识与名下另一台已绑定设备冲突",
                        },
                    )

                if len(rows) == 1:
                    existing = rows[0]
                    existing_alias = str(existing["alias"] or "")
                    final_alias = clean_alias if clean_alias else existing_alias
                    final_tailscale_ip = (
                        clean_tailscale_ip
                        if clean_tailscale_ip is not None
                        else str(existing["tailscale_ip"] or "")
                    )
                    final_wallpaper_b64 = (
                        clean_wallpaper_b64
                        if clean_wallpaper_b64 is not None
                        else str(existing["wallpaper_b64"] or "")
                    )
                    self._conn.execute(
                        """
                        UPDATE devices
                        SET peer_id = ?,
                            device_uuid = ?,
                            hostname = ?,
                            alias = ?,
                            os = ?,
                            unattended_enabled = ?,
                            tailscale_ip = ?,
                            wallpaper_b64 = ?,
                            last_seen_at = ?,
                            updated_at = ?
                        WHERE id = ?
                        """,
                        (
                            clean_peer,
                            clean_uuid,
                            clean_hostname,
                            final_alias,
                            clean_os,
                            1 if unattended_enabled else 0,
                            final_tailscale_ip,
                            final_wallpaper_b64,
                            now,
                            now,
                            int(existing["id"]),
                        ),
                    )
                    device_id = int(existing["id"])
                else:
                    count_row = self._conn.execute(
                        "SELECT COUNT(*) AS c FROM devices WHERE user_id = ?",
                        (user_id,),
                    ).fetchone()
                    if count_row is not None and int(count_row["c"]) >= MAX_DEVICES_PER_USER:
                        self._rollback_quietly()
                        return (
                            HTTPStatus.CONFLICT,
                            {
                                "error": "DEVICE_LIMIT_EXCEEDED",
                                "message": f"单账号最多绑定 {MAX_DEVICES_PER_USER} 台设备",
                            },
                        )
                    final_tailscale_ip = clean_tailscale_ip if clean_tailscale_ip is not None else ""
                    final_wallpaper_b64 = clean_wallpaper_b64 if clean_wallpaper_b64 is not None else ""
                    cur = self._conn.execute(
                        """
                        INSERT INTO devices (
                            user_id, peer_id, device_uuid, hostname, alias, os,
                            unattended_enabled, tailscale_ip, wallpaper_b64, last_seen_at, bound_at, updated_at
                        )
                        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                        """,
                        (
                            user_id,
                            clean_peer,
                            clean_uuid,
                            clean_hostname,
                            clean_alias,
                            clean_os,
                            1 if unattended_enabled else 0,
                            final_tailscale_ip,
                            final_wallpaper_b64,
                            now,
                            now,
                            now,
                        ),
                    )
                    device_id = int(cur.lastrowid)

                updated_row = self._conn.execute(
                    """
                    SELECT peer_id, hostname, alias, os, unattended_enabled, last_seen_at, bound_at, tailscale_ip, wallpaper_b64
                    FROM devices
                    WHERE id = ?
                    """,
                    (device_id,),
                ).fetchone()
                self._conn.execute("COMMIT")
            except Exception:
                self._rollback_quietly()
                raise

        if updated_row is None:
            raise RuntimeError("device row is missing after upsert")
        return (
            HTTPStatus.OK,
            {
                "ok": True,
                "device": _serialize_device(updated_row, now),
            },
        )

    def unbind_device(self, user_id: int, peer_id: str) -> tuple[int, dict[str, Any]]:
        clean_peer = peer_id.strip()
        if not clean_peer:
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "peer_id 不能为空"},
            )
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                row = self._conn.execute(
                    "SELECT id, user_id FROM devices WHERE peer_id = ?",
                    (clean_peer,),
                ).fetchone()
                if row is None:
                    self._conn.execute("COMMIT")
                    return (HTTPStatus.OK, {"ok": True, "deleted": False})
                if int(row["user_id"]) != user_id:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.FORBIDDEN,
                        {"error": "FORBIDDEN", "message": "无权解绑其他账号的设备"},
                    )
                self._conn.execute(
                    "DELETE FROM devices WHERE id = ? AND user_id = ?",
                    (int(row["id"]), user_id),
                )
                self._conn.execute(
                    "UPDATE users SET device_access_key = ?, updated_at = ? WHERE id = ?",
                    (self._new_encoded_access_key(), now, user_id),
                )
                self._conn.execute("COMMIT")
                return (HTTPStatus.OK, {"ok": True, "deleted": True})
            except Exception:
                self._rollback_quietly()
                raise

    def update_device_alias(self, user_id: int, peer_id: str, alias: str) -> tuple[int, dict[str, Any]]:
        clean_peer = peer_id.strip()
        clean_alias = alias.strip()[:128]
        if not clean_peer:
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "peer_id 不能为空"},
            )
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                row = self._conn.execute(
                    "SELECT id, user_id FROM devices WHERE peer_id = ?",
                    (clean_peer,),
                ).fetchone()
                if row is None:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.NOT_FOUND,
                        {"error": "DEVICE_NOT_FOUND", "message": "设备不存在或未绑定"},
                    )
                if int(row["user_id"]) != user_id:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.FORBIDDEN,
                        {"error": "FORBIDDEN", "message": "无权修改其他账号设备的备注"},
                    )
                self._conn.execute(
                    "UPDATE devices SET alias = ?, updated_at = ? WHERE id = ?",
                    (clean_alias, now, int(row["id"])),
                )
                updated_row = self._conn.execute(
                    """
                    SELECT peer_id, hostname, alias, os, unattended_enabled, last_seen_at, bound_at, tailscale_ip, wallpaper_b64
                    FROM devices
                    WHERE id = ?
                    """,
                    (int(row["id"]),),
                ).fetchone()
                self._conn.execute("COMMIT")
            except Exception:
                self._rollback_quietly()
                raise
        if updated_row is None:
            raise RuntimeError("device row is missing after update")
        return (HTTPStatus.OK, {"ok": True, "device": _serialize_device(updated_row, now)})

    def heartbeat_device(
        self,
        user_id: int,
        peer_id: str,
        device_uuid: str,
        hostname: str | None = None,
        unattended_enabled: bool | None = None,
        tailscale_ip: str | None = None,
        os_name: str | None = None,
        wallpaper_b64: str | None = None,
    ) -> tuple[int, dict[str, Any]]:
        clean_peer = peer_id.strip()
        clean_uuid = device_uuid.strip()
        clean_hostname = hostname.strip() if isinstance(hostname, str) else None
        if not clean_peer or not clean_uuid:
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "peer_id 和 device_uuid 不能为空"},
            )
        if (
            len(clean_peer) > MAX_DEVICE_FIELD_LENGTH
            or len(clean_uuid) > MAX_DEVICE_FIELD_LENGTH
            or (clean_hostname is not None and len(clean_hostname) > MAX_DEVICE_FIELD_LENGTH)
        ):
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "设备字段长度超出 128 字符限制"},
            )
        clean_os: str | None = None
        if os_name is not None:
            stripped_os = os_name.strip().lower()
            if stripped_os:
                if stripped_os != "windows":
                    return (
                        HTTPStatus.BAD_REQUEST,
                        {"error": "INVALID_DEVICE_OS", "message": "仅支持 Windows 被控端设备"},
                    )
                clean_os = stripped_os
        clean_tailscale_ip: str | None = None
        if tailscale_ip is not None:
            try:
                clean_tailscale_ip = _validate_tailscale_ip(tailscale_ip)
            except ValueError as exc:
                return (
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": str(exc)},
                )
        clean_wallpaper_b64: str | None = None
        if wallpaper_b64 is not None:
            try:
                clean_wallpaper_b64 = _validate_wallpaper_b64(wallpaper_b64)
            except ValueError as exc:
                return (
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": str(exc)},
                )
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                row = self._conn.execute(
                    "SELECT * FROM devices WHERE peer_id = ?",
                    (clean_peer,),
                ).fetchone()
                if row is None:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.NOT_FOUND,
                        {"error": "DEVICE_NOT_FOUND", "message": "设备未绑定"},
                    )
                if int(row["user_id"]) != user_id:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.FORBIDDEN,
                        {"error": "FORBIDDEN", "message": "无权上报其他账号设备心跳"},
                    )
                if str(row["device_uuid"]) != clean_uuid:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.CONFLICT,
                        {"error": "DEVICE_UUID_MISMATCH", "message": "设备 UUID 不匹配"},
                    )

                new_hostname = (
                    clean_hostname if clean_hostname is not None else str(row["hostname"] or "")
                )
                new_os = clean_os if clean_os is not None else str(row["os"])
                new_unattended = (
                    (1 if unattended_enabled else 0)
                    if isinstance(unattended_enabled, bool)
                    else int(row["unattended_enabled"])
                )
                new_tailscale_ip = (
                    clean_tailscale_ip
                    if clean_tailscale_ip is not None
                    else str(row["tailscale_ip"] or "")
                )
                existing_wallpaper_b64 = str(row["wallpaper_b64"] or "")
                new_wallpaper_b64 = (
                    clean_wallpaper_b64
                    if clean_wallpaper_b64 is not None
                    else existing_wallpaper_b64
                )
                prev_last_seen = int(row["last_seen_at"] or 0)
                metadata_unchanged = (
                    new_hostname == str(row["hostname"] or "")
                    and new_os == str(row["os"])
                    and new_unattended == int(row["unattended_enabled"])
                    and new_tailscale_ip == str(row["tailscale_ip"] or "")
                    and new_wallpaper_b64 == existing_wallpaper_b64
                )
                if (
                    metadata_unchanged
                    and self.heartbeat_write_throttle_seconds > 0
                    and prev_last_seen > 0
                    and 0 <= (now - prev_last_seen) < self.heartbeat_write_throttle_seconds
                ):
                    self._rollback_quietly()
                    return (HTTPStatus.OK, {"ok": True, "device": _serialize_device(row, now)})

                self._conn.execute(
                    """
                    UPDATE devices
                    SET hostname = ?,
                        os = ?,
                        unattended_enabled = ?,
                        tailscale_ip = ?,
                        wallpaper_b64 = ?,
                        last_seen_at = ?,
                        updated_at = ?
                    WHERE id = ?
                    """,
                    (
                        new_hostname,
                        new_os,
                        new_unattended,
                        new_tailscale_ip,
                        new_wallpaper_b64,
                        now,
                        now,
                        int(row["id"]),
                    ),
                )
                updated_row = self._conn.execute(
                    """
                    SELECT peer_id, hostname, alias, os, unattended_enabled, last_seen_at, bound_at, tailscale_ip, wallpaper_b64
                    FROM devices
                    WHERE id = ?
                    """,
                    (int(row["id"]),),
                ).fetchone()
                if updated_row is None:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.NOT_FOUND,
                        {"error": "DEVICE_NOT_FOUND", "message": "设备未绑定"},
                    )
                self._conn.execute("COMMIT")
            except Exception:
                self._rollback_quietly()
                raise
        return (HTTPStatus.OK, {"ok": True, "device": _serialize_device(updated_row, now)})

    def offline_device(
        self,
        user_id: int,
        peer_id: str,
        device_uuid: str = "",
    ) -> tuple[int, dict[str, Any]]:
        clean_peer = peer_id.strip()
        clean_uuid = device_uuid.strip()
        if not clean_peer:
            return (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "peer_id 不能为空"},
            )
        now = _now_epoch()
        with self._lock:
            self._begin_immediate()
            try:
                row = self._conn.execute(
                    "SELECT id, user_id, device_uuid FROM devices WHERE peer_id = ?",
                    (clean_peer,),
                ).fetchone()
                if row is None:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.NOT_FOUND,
                        {"error": "DEVICE_NOT_FOUND", "message": "设备未绑定"},
                    )
                if int(row["user_id"]) != user_id:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.FORBIDDEN,
                        {"error": "FORBIDDEN", "message": "无权下线其他账号设备"},
                    )
                if clean_uuid and str(row["device_uuid"]) != clean_uuid:
                    self._rollback_quietly()
                    return (
                        HTTPStatus.CONFLICT,
                        {"error": "DEVICE_UUID_MISMATCH", "message": "设备 UUID 不匹配"},
                    )
                self._conn.execute(
                    "UPDATE devices SET last_seen_at = 0, updated_at = ? WHERE id = ?",
                    (now, int(row["id"])),
                )
                self._conn.execute("COMMIT")
                return (HTTPStatus.OK, {"ok": True})
            except Exception:
                self._rollback_quietly()
                raise


class DeskLinkAuthHTTPServer(ThreadingHTTPServer):
    allow_reuse_address = True
    daemon_threads = True

    def __init__(
        self,
        server_address: tuple[str, int],
        store: AuthStore,
        ssl_context: ssl.SSLContext | None = None,
        releases_dir: str | Path | None = None,
        max_workers: int = DEFAULT_SERVER_WORKERS,
    ) -> None:
        self.store = store
        self.ssl_context = ssl_context
        self.releases_dir = Path(releases_dir).resolve() if releases_dir else None
        self._executor = ThreadPoolExecutor(
            max_workers=max(1, int(max_workers)),
            thread_name_prefix="desklink-http",
        )
        super().__init__(server_address, DeskLinkAuthHandler)

    def process_request(self, request: Any, client_address: Any) -> None:
        try:
            self._executor.submit(self.process_request_thread, request, client_address)
        except RuntimeError:
            self.shutdown_request(request)

    def server_close(self) -> None:
        super().server_close()
        self._executor.shutdown(wait=True, cancel_futures=True)

    def finish_request(self, request: Any, client_address: Any) -> None:
        if self.ssl_context is not None:
            try:
                request.settimeout(15.0)
                wrapped = self.ssl_context.wrap_socket(request, server_side=True)
            except (ssl.SSLError, OSError):
                try:
                    request.close()
                except OSError:
                    pass
                return
            try:
                super().finish_request(wrapped, client_address)
            finally:
                try:
                    wrapped.close()
                except OSError:
                    pass
            return
        try:
            request.settimeout(15.0)
        except OSError:
            pass
        super().finish_request(request, client_address)

    def handle_error(self, request: Any, client_address: Any) -> None:
        _, exc, _ = sys.exc_info()
        if isinstance(
            exc,
            (
                ConnectionResetError,
                ConnectionAbortedError,
                BrokenPipeError,
                TimeoutError,
                ssl.SSLEOFError,
                ssl.SSLZeroReturnError,
            ),
        ):
            logger.debug("Client connection closed (%s): %s", client_address[0], type(exc).__name__)
            return
        logger.warning("Unhandled request error from %s: %s", client_address[0], type(exc).__name__)


class DeskLinkAuthHandler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server: DeskLinkAuthHTTPServer
    _body_consumed: bool = False

    def version_string(self) -> str:
        return "DeskLinkAuth"

    def handle_one_request(self) -> None:
        self._body_consumed = False
        super().handle_one_request()

    def log_message(self, format: str, *args: Any) -> None:
        # Suppress default BaseHTTPRequestHandler stderr logging so secrets/headers
        # are never accidentally emitted; request metadata is logged via _log_access.
        return

    def _resolve_client_ip(self) -> str:
        peer_ip = str(self.client_address[0]) if self.client_address else ""
        if peer_ip in ("127.0.0.1", "::1"):
            forwarded = (self.headers.get("X-Real-IP") or "").strip()
            if forwarded:
                try:
                    return str(ipaddress.ip_address(forwarded))
                except ValueError:
                    pass
        return peer_ip or "unknown"

    def _log_access(self, status: int, path: str) -> None:
        logger.info("%s %s %s -> %d", self._resolve_client_ip(), self.command, path, status)

    def _clean_path(self) -> str:
        raw = urlsplit(self.path).path or "/"
        if raw != "/" and raw.endswith("/"):
            raw = raw.rstrip("/")
        return raw

    def _drain_small_body(self) -> bool:
        if self._body_consumed:
            return True
        if self.headers.get("Transfer-Encoding") is not None:
            return False
        cl_headers = self.headers.get_all("Content-Length") or []
        if len(cl_headers) > 1:
            return False
        raw_len = cl_headers[0] if cl_headers else None
        if raw_len is None:
            return True
        raw_len_clean = raw_len.strip()
        if not raw_len_clean.isascii() or not raw_len_clean.isdigit():
            return False
        length = int(raw_len_clean)
        if length > MAX_REQUEST_BODY_BYTES:
            return False
        if length > 0:
            remaining = length
            while remaining > 0:
                chunk = self.rfile.read(remaining)
                if not chunk:
                    return False
                remaining -= len(chunk)
        self._body_consumed = True
        return True

    def _send_json(
        self,
        status: int,
        payload: dict[str, Any],
        clean_path: str,
        *,
        close: bool = False,
    ) -> None:
        if not close and not self._body_consumed:
            if not self._drain_small_body():
                close = True
        body = json.dumps(payload, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
        if close:
            self.close_connection = True
        self.send_response(int(status))
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.send_header("Cache-Control", "no-store")
        self.send_header("X-Content-Type-Options", "nosniff")
        if close:
            self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(body)
        self.wfile.flush()
        self._log_access(int(status), clean_path)

    def _read_json_body(self) -> tuple[dict[str, Any] | None, tuple[int, dict[str, Any]] | None]:
        if self.headers.get("Transfer-Encoding") is not None:
            self.close_connection = True
            return None, (
                HTTPStatus.NOT_IMPLEMENTED,
                {"error": "UNSUPPORTED_TRANSFER_ENCODING", "message": "Transfer-Encoding is not supported"},
            )
        cl_headers = self.headers.get_all("Content-Length") or []
        if len(cl_headers) > 1:
            self.close_connection = True
            return None, (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_CONTENT_LENGTH", "message": "Multiple Content-Length headers are not allowed"},
            )
        raw_len = cl_headers[0] if cl_headers else None
        if raw_len is None:
            return {}, None
        raw_len_clean = raw_len.strip()
        if not raw_len_clean.isascii() or not raw_len_clean.isdigit():
            self.close_connection = True
            return None, (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_CONTENT_LENGTH", "message": "Invalid Content-Length header"},
            )
        length = int(raw_len_clean)
        if length > MAX_REQUEST_BODY_BYTES:
            self.close_connection = True
            return None, (
                HTTPStatus.REQUEST_ENTITY_TOO_LARGE,
                {"error": "PAYLOAD_TOO_LARGE", "message": "Request body exceeds 256KB limit"},
            )
        if length == 0:
            self._body_consumed = True
            return {}, None
        raw_bytes = self.rfile.read(length)
        if len(raw_bytes) != length:
            self.close_connection = True
            return None, (
                HTTPStatus.BAD_REQUEST,
                {"error": "INCOMPLETE_BODY", "message": "Request body is incomplete"},
            )
        self._body_consumed = True
        try:
            parsed = json.loads(raw_bytes.decode("utf-8"))
        except (UnicodeDecodeError, json.JSONDecodeError):
            return None, (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_JSON", "message": "请求体不是合法的 JSON"},
            )
        if not isinstance(parsed, dict):
            return None, (
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_JSON", "message": "JSON 请求体必须为对象"},
            )
        return parsed, None

    def _extract_bearer_token(self) -> str:
        auth = self.headers.get("Authorization", "")
        if not auth:
            return ""
        parts = auth.split(None, 1)
        if len(parts) != 2 or parts[0].lower() != "bearer":
            return ""
        return parts[1].strip()

    def _require_auth(self, clean_path: str) -> tuple[str, dict[str, Any]] | None:
        token = self._extract_bearer_token()
        err_status, err_payload, user = self.server.store.authenticate_bearer(token)
        if err_status is not None or user is None:
            self._send_json(
                err_status if err_status is not None else HTTPStatus.UNAUTHORIZED,
                err_payload
                if err_payload is not None
                else {"error": "UNAUTHORIZED", "message": "未登录或登录凭据缺失"},
                clean_path,
            )
            return None
        return token, user

    def _reject_if_registration(self, clean_path: str) -> bool:
        if clean_path in DISABLED_REGISTRATION_PATHS:
            self._send_json(
                HTTPStatus.NOT_FOUND,
                {"error": "NOT_FOUND", "message": "Registration is disabled"},
                clean_path,
            )
            return True
        return False

    def _handle_updates_latest(self, clean_path: str) -> None:
        params = parse_qs(urlsplit(self.path).query, keep_blank_values=True)
        raw_platform = (params.get("platform") or [""])[0]
        raw_arch = (params.get("arch") or [""])[0]
        raw_channel = (params.get("channel") or ["stable"])[0]
        raw_version = (params.get("current_version") or ["0.0.0"])[0]
        raw_build_list = params.get("current_build")

        try:
            platform = _validate_release_platform(raw_platform)
            arch = _validate_release_arch(raw_arch)
            channel = _validate_release_channel(raw_channel)
            cur_major, cur_minor, cur_patch = parse_semver(raw_version)
            current_version = f"{cur_major}.{cur_minor}.{cur_patch}"
            if raw_build_list is None:
                current_build = 0
            else:
                build_str = raw_build_list[0].strip()
                if not build_str:
                    raise ValueError("current_build must be an integer >= 0")
                current_build = int(build_str)
                if current_build < 0:
                    raise ValueError("current_build must be an integer >= 0")
        except ValueError as exc:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": str(exc)},
                clean_path,
            )
            return

        latest = self.server.store.get_latest_release(platform, arch, channel)
        has_update = False
        if latest is not None:
            has_update = is_newer_release(
                latest["version"],
                int(latest["build_number"]),
                current_version,
                current_build,
            )
            min_supported = str(latest.get("min_supported_version") or "").strip()
            if min_supported:
                try:
                    min_ver_tuple = parse_semver(min_supported)
                except ValueError:
                    min_ver_tuple = None
                if min_ver_tuple is not None and (cur_major, cur_minor, cur_patch) < min_ver_tuple:
                    latest = dict(latest)
                    latest["mandatory"] = True
                    if parse_semver(latest["version"]) >= min_ver_tuple:
                        has_update = True
        self._send_json(
            HTTPStatus.OK,
            {
                "has_update": has_update,
                "current_version": current_version,
                "current_build": current_build,
                "latest": latest,
            },
            clean_path,
        )

    def _handle_release_download(self, raw_segment: str, clean_path: str) -> None:
        try:
            filename = _validate_release_filename(raw_segment)
        except ValueError as exc:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": str(exc)},
                clean_path,
            )
            return

        releases_dir = self.server.releases_dir
        if releases_dir is None:
            self._send_json(
                HTTPStatus.NOT_FOUND,
                {"error": "NOT_FOUND", "message": "Release file serving is not configured"},
                clean_path,
            )
            return

        root = releases_dir.resolve()
        candidate = (root / filename).resolve()
        if not candidate.is_relative_to(root) or candidate == root:
            self._send_json(
                HTTPStatus.BAD_REQUEST,
                {"error": "INVALID_REQUEST", "message": "Invalid release filename"},
                clean_path,
            )
            return
        if not candidate.is_file():
            self._send_json(
                HTTPStatus.NOT_FOUND,
                {"error": "NOT_FOUND", "message": "Release artifact not found"},
                clean_path,
            )
            return

        if not self._drain_small_body():
            self.close_connection = True

        file_size = candidate.stat().st_size
        range_header = self.headers.get("Range")
        range_kind = "none"
        start = 0
        end = file_size - 1
        if range_header is not None:
            range_kind, start, end = _parse_single_http_range(range_header, file_size)
            if range_kind == "unsatisfiable":
                self.send_response(int(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE))
                self.send_header("Content-Range", f"bytes */{file_size}")
                self.send_header("Accept-Ranges", "bytes")
                self.send_header("Cache-Control", "no-store")
                self.send_header("Content-Length", "0")
                self.send_header("X-Content-Type-Options", "nosniff")
                if self.close_connection:
                    self.send_header("Connection", "close")
                self.end_headers()
                self._log_access(int(HTTPStatus.REQUESTED_RANGE_NOT_SATISFIABLE), clean_path)
                return

        content_type = _RELEASE_CONTENT_TYPES.get(
            candidate.suffix.lower(),
            "application/octet-stream",
        )
        if range_kind == "range":
            status = HTTPStatus.PARTIAL_CONTENT
            content_length = end - start + 1
        else:
            status = HTTPStatus.OK
            start = 0
            content_length = file_size

        self.send_response(int(status))
        self.send_header("Content-Type", content_type)
        self.send_header("Content-Length", str(content_length))
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Cache-Control", "public, max-age=3600")
        self.send_header("X-Content-Type-Options", "nosniff")
        if range_kind == "range":
            self.send_header("Content-Range", f"bytes {start}-{end}/{file_size}")
        if self.close_connection:
            self.send_header("Connection", "close")
        self.end_headers()

        with candidate.open("rb") as fh:
            if start > 0:
                fh.seek(start)
            remaining = content_length
            while remaining > 0:
                chunk = fh.read(min(RELEASE_CHUNK_SIZE, remaining))
                if not chunk:
                    break
                self.wfile.write(chunk)
                remaining -= len(chunk)
        self.wfile.flush()
        self._log_access(int(status), clean_path)

    def do_GET(self) -> None:
        clean_path = self._clean_path()
        if self._reject_if_registration(clean_path):
            return

        if clean_path == "/api/v1/health":
            self._send_json(HTTPStatus.OK, {"ok": True, "version": APP_VERSION}, clean_path)
            return

        if clean_path == "/api/v1/updates/latest":
            self._handle_updates_latest(clean_path)
            return

        raw_path = urlsplit(self.path).path or "/"
        for prefix in ("/api/v1/releases/", "/releases/"):
            if raw_path.startswith(prefix):
                self._handle_release_download(raw_path[len(prefix) :], clean_path)
                return

        if clean_path == "/api/v1/bootstrap":
            auth_res = self._require_auth(clean_path)
            if auth_res is None:
                return
            _, user = auth_res
            bootstrap = self.server.store.get_bootstrap(user)
            if self.headers.get("X-DeskLink-Wallpapers") == "revisions":
                for device in bootstrap["devices"]:
                    _compact_device(device)
            self._send_json(HTTPStatus.OK, bootstrap, clean_path)
            return

        if clean_path == "/api/v1/config":
            if self._require_auth(clean_path) is None:
                return
            self._send_json(
                HTTPStatus.OK,
                self.server.store.get_server_config(include_updated_at=True),
                clean_path,
            )
            return

        if clean_path == "/api/v1/devices":
            auth_res = self._require_auth(clean_path)
            if auth_res is None:
                return
            _, user = auth_res
            devices = self.server.store.list_devices_for_user(int(user["id"]))
            if self.headers.get("X-DeskLink-Wallpapers") == "revisions":
                for device in devices:
                    _compact_device(device)
            self._send_json(HTTPStatus.OK, {"devices": devices}, clean_path)
            return

        self._send_json(
            HTTPStatus.NOT_FOUND,
            {"error": "NOT_FOUND", "message": "Endpoint not found"},
            clean_path,
        )

    def do_POST(self) -> None:
        clean_path = self._clean_path()
        if self._reject_if_registration(clean_path):
            return

        if clean_path == "/api/v1/auth/login":
            body, err = self._read_json_body()
            if err is not None:
                self._send_json(err[0], err[1], clean_path, close=True)
                return
            if body is None:
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_JSON", "message": "请求体不是合法的 JSON"},
                    clean_path,
                    close=True,
                )
                return
            username = body.get("username")
            password = body.get("password")
            if not isinstance(username, str) or not isinstance(password, str):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "username 和 password 必须为字符串"},
                    clean_path,
                )
                return
            status, payload = self.server.store.login(
                username=username,
                password=password,
                client_platform=str(body.get("client_platform") or ""),
                client_device_id=str(body.get("client_device_id") or ""),
                client_uuid=str(body.get("client_uuid") or ""),
                client_ip=self._resolve_client_ip(),
            )
            self._send_json(status, payload, clean_path)
            return

        if clean_path == "/api/v1/auth/logout":
            auth_res = self._require_auth(clean_path)
            if auth_res is None:
                return
            token, _ = auth_res
            self.server.store.logout(token)
            self._send_json(HTTPStatus.OK, {"ok": True}, clean_path)
            return

        if clean_path == "/api/v1/devices/wallpapers":
            auth_res = self._require_auth(clean_path)
            if auth_res is None:
                return
            _, user = auth_res
            body, err = self._read_json_body()
            if err is not None:
                self._send_json(err[0], err[1], clean_path, close=True)
                return
            revisions = (body or {}).get("revisions")
            if (
                not isinstance(revisions, dict)
                or not 1 <= len(revisions) <= 8
                or any(
                    not 1 <= len(peer_id) <= 128
                    or not isinstance(revision, str)
                    or not re.fullmatch(r"[0-9a-f]{64}", revision)
                    for peer_id, revision in revisions.items()
                )
            ):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "壁纸请求须包含 1 至 8 台设备及有效指纹"},
                    clean_path,
                )
                return
            images = self.server.store.device_wallpapers(int(user["id"]), revisions)
            self._send_json(HTTPStatus.OK, {"wallpapers": images}, clean_path)
            return

        if clean_path == "/api/v1/devices/bind":
            auth_res = self._require_auth(clean_path)
            if auth_res is None:
                return
            _, user = auth_res
            body, err = self._read_json_body()
            if err is not None:
                self._send_json(err[0], err[1], clean_path, close=True)
                return
            if body is None:
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_JSON", "message": "请求体不是合法的 JSON"},
                    clean_path,
                    close=True,
                )
                return
            peer_id = body.get("peer_id")
            device_uuid = body.get("device_uuid")
            os_name = body.get("os")
            if (
                not isinstance(peer_id, str)
                or not isinstance(device_uuid, str)
                or not isinstance(os_name, str)
            ):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "peer_id、device_uuid 和 os 必须为字符串"},
                    clean_path,
                )
                return
            hostname = body.get("hostname", "")
            alias = body.get("alias", "")
            unattended = body.get("unattended_enabled", False)
            if not isinstance(hostname, str) or not isinstance(alias, str) or not isinstance(unattended, bool):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "设备参数类型不正确"},
                    clean_path,
                )
                return
            tailscale_ip: str | None = None
            if "tailscale_ip" in body:
                try:
                    tailscale_ip = _validate_tailscale_ip(body["tailscale_ip"])
                except ValueError as exc:
                    self._send_json(
                        HTTPStatus.BAD_REQUEST,
                        {"error": "INVALID_REQUEST", "message": str(exc)},
                        clean_path,
                    )
                    return
            wallpaper_b64: str | None = None
            if "wallpaper_b64" in body:
                try:
                    wallpaper_b64 = _validate_wallpaper_b64(body["wallpaper_b64"])
                except ValueError as exc:
                    self._send_json(
                        HTTPStatus.BAD_REQUEST,
                        {"error": "INVALID_REQUEST", "message": str(exc)},
                        clean_path,
                    )
                    return
            status, payload = self.server.store.bind_device(
                user_id=int(user["id"]),
                peer_id=peer_id,
                device_uuid=device_uuid,
                hostname=hostname,
                os_name=os_name,
                alias=alias,
                unattended_enabled=unattended,
                tailscale_ip=tailscale_ip,
                wallpaper_b64=wallpaper_b64,
            )
            self._send_json(status, payload, clean_path)
            return

        if clean_path == "/api/v1/devices/unbind":
            auth_res = self._require_auth(clean_path)
            if auth_res is None:
                return
            _, user = auth_res
            body, err = self._read_json_body()
            if err is not None:
                self._send_json(err[0], err[1], clean_path, close=True)
                return
            if body is None:
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_JSON", "message": "请求体不是合法的 JSON"},
                    clean_path,
                    close=True,
                )
                return
            peer_id = body.get("peer_id")
            if not isinstance(peer_id, str):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "peer_id 必须为字符串"},
                    clean_path,
                )
                return
            status, payload = self.server.store.unbind_device(int(user["id"]), peer_id)
            self._send_json(status, payload, clean_path)
            return

        if clean_path == "/api/v1/devices/heartbeat":
            auth_res = self._require_auth(clean_path)
            if auth_res is None:
                return
            _, user = auth_res
            body, err = self._read_json_body()
            if err is not None:
                self._send_json(err[0], err[1], clean_path, close=True)
                return
            if body is None:
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_JSON", "message": "请求体不是合法的 JSON"},
                    clean_path,
                    close=True,
                )
                return
            peer_id = body.get("peer_id")
            device_uuid = body.get("device_uuid")
            if not isinstance(peer_id, str) or not isinstance(device_uuid, str):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "peer_id 和 device_uuid 必须为字符串"},
                    clean_path,
                )
                return
            hostname = body.get("hostname")
            unattended = body.get("unattended_enabled")
            os_name = body.get("os")
            if hostname is not None and not isinstance(hostname, str):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "hostname 必须为字符串"},
                    clean_path,
                )
                return
            if os_name is not None and not isinstance(os_name, str):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "os 必须为字符串"},
                    clean_path,
                )
                return
            if unattended is not None and not isinstance(unattended, bool):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "unattended_enabled 必须为布尔值"},
                    clean_path,
                )
                return
            tailscale_ip: str | None = None
            if "tailscale_ip" in body:
                try:
                    tailscale_ip = _validate_tailscale_ip(body["tailscale_ip"])
                except ValueError as exc:
                    self._send_json(
                        HTTPStatus.BAD_REQUEST,
                        {"error": "INVALID_REQUEST", "message": str(exc)},
                        clean_path,
                    )
                    return
            wallpaper_b64: str | None = None
            if "wallpaper_b64" in body:
                try:
                    wallpaper_b64 = _validate_wallpaper_b64(body["wallpaper_b64"])
                except ValueError as exc:
                    self._send_json(
                        HTTPStatus.BAD_REQUEST,
                        {"error": "INVALID_REQUEST", "message": str(exc)},
                        clean_path,
                    )
                    return
            status, payload = self.server.store.heartbeat_device(
                user_id=int(user["id"]),
                peer_id=peer_id,
                device_uuid=device_uuid,
                hostname=hostname,
                unattended_enabled=unattended,
                tailscale_ip=tailscale_ip,
                os_name=os_name,
                wallpaper_b64=wallpaper_b64,
            )
            if (self.headers.get("X-DeskLink-Wallpapers") == "revisions"
                    and isinstance(payload.get("device"), dict)):
                _compact_device(payload["device"])
            self._send_json(status, payload, clean_path)
            return

        if clean_path == "/api/v1/devices/offline":
            auth_res = self._require_auth(clean_path)
            if auth_res is None:
                return
            _, user = auth_res
            body, err = self._read_json_body()
            if err is not None:
                self._send_json(err[0], err[1], clean_path, close=True)
                return
            if body is None:
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_JSON", "message": "请求体不是合法的 JSON"},
                    clean_path,
                    close=True,
                )
                return
            peer_id = body.get("peer_id")
            device_uuid = body.get("device_uuid", "")
            if not isinstance(peer_id, str) or not isinstance(device_uuid, str):
                self._send_json(
                    HTTPStatus.BAD_REQUEST,
                    {"error": "INVALID_REQUEST", "message": "peer_id 和 device_uuid 必须为字符串"},
                    clean_path,
                )
                return
            status, payload = self.server.store.offline_device(
                user_id=int(user["id"]),
                peer_id=peer_id,
                device_uuid=device_uuid,
            )
            self._send_json(status, payload, clean_path)
            return

        self._send_json(
            HTTPStatus.NOT_FOUND,
            {"error": "NOT_FOUND", "message": "Endpoint not found"},
            clean_path,
        )

    def do_PATCH(self) -> None:
        clean_path = self._clean_path()
        if self._reject_if_registration(clean_path):
            return

        prefix = "/api/v1/devices/"
        if clean_path.startswith(prefix):
            suffix = clean_path[len(prefix) :]
            if suffix and "/" not in suffix and suffix not in {"bind", "unbind", "heartbeat", "offline"}:
                auth_res = self._require_auth(clean_path)
                if auth_res is None:
                    return
                _, user = auth_res
                body, err = self._read_json_body()
                if err is not None:
                    self._send_json(err[0], err[1], clean_path, close=True)
                    return
                if body is None:
                    self._send_json(
                        HTTPStatus.BAD_REQUEST,
                        {"error": "INVALID_JSON", "message": "请求体不是合法的 JSON"},
                        clean_path,
                        close=True,
                    )
                    return
                alias = body.get("alias")
                if not isinstance(alias, str):
                    self._send_json(
                        HTTPStatus.BAD_REQUEST,
                        {"error": "INVALID_REQUEST", "message": "alias 必须为字符串"},
                        clean_path,
                    )
                    return
                peer_id = unquote(suffix)
                status, payload = self.server.store.update_device_alias(
                    user_id=int(user["id"]),
                    peer_id=peer_id,
                    alias=alias,
                )
                self._send_json(status, payload, clean_path)
                return

        self._send_json(
            HTTPStatus.NOT_FOUND,
            {"error": "NOT_FOUND", "message": "Endpoint not found"},
            clean_path,
        )

    def do_PUT(self) -> None:
        clean_path = self._clean_path()
        if self._reject_if_registration(clean_path):
            return
        self._send_json(
            HTTPStatus.NOT_FOUND,
            {"error": "NOT_FOUND", "message": "Endpoint not found"},
            clean_path,
        )

    def do_DELETE(self) -> None:
        clean_path = self._clean_path()
        if self._reject_if_registration(clean_path):
            return
        self._send_json(
            HTTPStatus.NOT_FOUND,
            {"error": "NOT_FOUND", "message": "Endpoint not found"},
            clean_path,
        )


def build_ssl_context(cert_path: Path, key_path: Path) -> ssl.SSLContext:
    ctx = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    ctx.minimum_version = ssl.TLSVersion.TLSv1_2
    ctx.load_cert_chain(certfile=str(cert_path), keyfile=str(key_path))
    return ctx


def create_server(
    host: str,
    port: int,
    db_path: str | Path,
    cert_path: str | Path | None = None,
    key_path: str | Path | None = None,
    allow_plain_http: bool = False,
    allow_non_loopback_plain_http: bool = False,
    session_ttl_seconds: int = DEFAULT_SESSION_TTL_SECONDS,
    login_rate_limit_max_failures: int = DEFAULT_LOGIN_RATE_LIMIT_MAX_FAILURES,
    login_rate_limit_window_seconds: int = DEFAULT_LOGIN_RATE_LIMIT_WINDOW_SECONDS,
    login_rate_limit_max_ip_failures: int = DEFAULT_LOGIN_RATE_LIMIT_MAX_IP_FAILURES,
    session_prune_interval_seconds: int = DEFAULT_SESSION_PRUNE_INTERVAL_SECONDS,
    heartbeat_write_throttle_seconds: int = DEFAULT_HEARTBEAT_WRITE_THROTTLE_SECONDS,
    releases_dir: str | Path | None = None,
    access_key_secret: bytes | str | None = None,
    access_key_secret_file: str | Path | None = None,
) -> DeskLinkAuthHTTPServer:
    if (cert_path is None) != (key_path is None):
        raise ValueError("Both --cert and --key must be provided together")
    if cert_path is None and not allow_plain_http:
        raise ValueError(
            "TLS certificate/key required (--cert and --key), or pass --allow-plain-http behind a TLS reverse proxy"
        )
    if (
        cert_path is None
        and allow_plain_http
        and not allow_non_loopback_plain_http
        and not _is_loopback_host(host)
    ):
        raise ValueError(
            f"Refusing plain HTTP on non-loopback host {host!r}; bind to loopback (127.0.0.1/::1/localhost) or configure TLS"
        )

    store = AuthStore(
        db_path=db_path,
        session_ttl_seconds=session_ttl_seconds,
        login_rate_limit_max_failures=login_rate_limit_max_failures,
        login_rate_limit_window_seconds=login_rate_limit_window_seconds,
        login_rate_limit_max_ip_failures=login_rate_limit_max_ip_failures,
        session_prune_interval_seconds=session_prune_interval_seconds,
        heartbeat_write_throttle_seconds=heartbeat_write_throttle_seconds,
        access_key_secret=access_key_secret,
        access_key_secret_file=access_key_secret_file,
    )
    if not store.get_server_config()["id_server"]:
        logger.warning("No ID server configured. Run desklink_admin.py set-server-config before client setup.")
    ssl_ctx = build_ssl_context(Path(cert_path), Path(key_path)) if cert_path and key_path else None
    httpd = DeskLinkAuthHTTPServer(
        (host, port),
        store,
        ssl_context=ssl_ctx,
        releases_dir=releases_dir,
    )
    return httpd


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(description="DeskLink Private Account & Device Registry Server")
    parser.add_argument(
        "--host",
        default=os.environ.get("DESKLINK_AUTH_HOST", DEFAULT_HOST),
        help="Bind host (default: 127.0.0.1)",
    )
    parser.add_argument(
        "--port",
        type=int,
        default=int(os.environ.get("DESKLINK_AUTH_PORT", str(DEFAULT_PORT))),
        help="Bind port (default: 18443)",
    )
    parser.add_argument(
        "--db",
        default=os.environ.get("DESKLINK_AUTH_DB", str(DEFAULT_DB_PATH)),
        help="SQLite database path (default: desklink_auth.db)",
    )
    parser.add_argument(
        "--cert",
        default=os.environ.get("DESKLINK_AUTH_CERT") or None,
        help="TLS certificate PEM path",
    )
    parser.add_argument(
        "--key",
        default=os.environ.get("DESKLINK_AUTH_KEY") or None,
        help="TLS private key PEM path",
    )
    parser.add_argument(
        "--allow-plain-http",
        action="store_true",
        default=os.environ.get("DESKLINK_AUTH_ALLOW_PLAIN_HTTP", "").lower() in ("1", "true", "yes"),
        help="Allow plain HTTP (use only behind loopback TLS reverse proxy such as Nginx)",
    )
    parser.add_argument(
        "--allow-non-loopback-plain-http",
        action="store_true",
        default=os.environ.get("DESKLINK_AUTH_ALLOW_NON_LOOPBACK_PLAIN_HTTP", "").lower() in ("1", "true", "yes"),
        help="Explicit opt-in to allow --allow-plain-http on non-loopback hosts",
    )
    parser.add_argument(
        "--session-ttl-days",
        type=int,
        default=int(os.environ.get("DESKLINK_AUTH_SESSION_TTL_DAYS", "30")),
        help="Session lifetime in days (default: 30)",
    )
    parser.add_argument(
        "--releases-dir",
        default=os.environ.get("DESKLINK_RELEASES_DIR") or None,
        help="Optional directory for serving release artifacts (.exe/.apk)",
    )
    parser.add_argument(
        "--access-key-secret-file",
        default=os.environ.get("DESKLINK_ACCESS_KEY_SECRET_FILE") or None,
        help="Optional file containing secret for encrypting device_access_key at rest",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    logging.basicConfig(
        level=logging.INFO,
        format="%(asctime)s [%(levelname)s] %(name)s: %(message)s",
    )
    args = parse_args(argv)
    try:
        server = create_server(
            host=args.host,
            port=args.port,
            db_path=args.db,
            cert_path=args.cert,
            key_path=args.key,
            allow_plain_http=args.allow_plain_http,
            allow_non_loopback_plain_http=args.allow_non_loopback_plain_http,
            session_ttl_seconds=max(1, args.session_ttl_days) * 86400,
            releases_dir=args.releases_dir,
            access_key_secret_file=args.access_key_secret_file,
        )
    except Exception as exc:
        logger.error("Failed to start server: %s", exc)
        return 1

    scheme = "https" if args.cert else "http"
    bound_host, bound_port = server.server_address[:2]
    logger.info(
        "DeskLink Auth Server v%s listening on %s://%s:%d (db=%s)",
        APP_VERSION,
        scheme,
        bound_host,
        bound_port,
        args.db,
    )

    def _shutdown_handler(signum: int, _frame: Any) -> None:
        logger.info("Received signal %s, shutting down...", signum)
        threading.Thread(target=server.shutdown, daemon=True).start()

    for sig in (signal.SIGINT, signal.SIGTERM):
        try:
            signal.signal(sig, _shutdown_handler)
        except (ValueError, OSError):
            pass

    try:
        server.serve_forever()
    finally:
        server.server_close()
        server.store.close()
    return 0


if __name__ == "__main__":
    sys.exit(main())
