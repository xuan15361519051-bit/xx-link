#!/usr/bin/env python3
"""Generate a local development self-signed TLS certificate (pure Python stdlib).

Produces an RSA-2048 private key and X.509 v3 certificate with Subject Alternative
Names (SAN) for localhost, 127.0.0.1, and ::1 using zero external dependencies.
"""

from __future__ import annotations

import argparse
import base64
from datetime import datetime, timedelta, timezone
import hashlib
import ipaddress
from pathlib import Path
import secrets
import sys
from typing import Iterable

_SMALL_PRIMES = (
    3, 5, 7, 11, 13, 17, 19, 23, 29, 31, 37, 41, 43, 47, 53, 59, 61, 67, 71, 73,
    79, 83, 89, 97, 101, 103, 107, 109, 113, 127, 131, 137, 139, 149, 151, 157,
    163, 167, 173, 179, 181, 191, 193, 197, 199, 211, 223, 227, 229, 233, 239, 241, 251,
)

# SHA-256 DigestInfo DER prefix from RFC 8017 Section 9.2
_SHA256_DIGEST_INFO_PREFIX = bytes.fromhex("3031300d060960864801650304020105000420")


def _is_probable_prime(n: int, rounds: int = 24) -> bool:
    if n < 2:
        return False
    for p in _SMALL_PRIMES:
        if n % p == 0:
            return n == p
    d = n - 1
    s = 0
    while (d & 1) == 0:
        d >>= 1
        s += 1
    for _ in range(rounds):
        a = 2 + secrets.randbelow(n - 3)
        x = pow(a, d, n)
        if x == 1 or x == n - 1:
            continue
        for _ in range(s - 1):
            x = (x * x) % n
            if x == n - 1:
                break
        else:
            return False
    return True


def _generate_prime(bits: int) -> int:
    while True:
        cand = secrets.randbits(bits) | (1 << (bits - 1)) | (1 << (bits - 2)) | 1
        if _is_probable_prime(cand):
            return cand


def _generate_rsa_key(bits: int = 2048) -> tuple[int, int, int, int, int, int, int, int]:
    e = 65537
    half = bits // 2
    while True:
        p = _generate_prime(half)
        q = _generate_prime(bits - half)
        if p == q:
            continue
        if p < q:
            p, q = q, p
        phi = (p - 1) * (q - 1)
        if phi % e != 0:
            n = p * q
            if n.bit_length() == bits:
                d = pow(e, -1, phi)
                dp = d % (p - 1)
                dq = d % (q - 1)
                qinv = pow(q, -1, p)
                return n, e, d, p, q, dp, dq, qinv


def _der_len(length: int) -> bytes:
    if length < 0x80:
        return bytes([length])
    raw = length.to_bytes((length.bit_length() + 7) // 8, "big")
    return bytes([0x80 | len(raw)]) + raw


def _der_tlv(tag: int, payload: bytes) -> bytes:
    return bytes([tag]) + _der_len(len(payload)) + payload


def _der_int(value: int) -> bytes:
    if value == 0:
        return _der_tlv(0x02, b"\x00")
    raw = value.to_bytes((value.bit_length() + 7) // 8, "big")
    if raw[0] & 0x80:
        raw = b"\x00" + raw
    return _der_tlv(0x02, raw)


def _der_seq(*items: bytes) -> bytes:
    return _der_tlv(0x30, b"".join(items))


def _der_set(*items: bytes) -> bytes:
    return _der_tlv(0x31, b"".join(items))


def _der_oid(oid: str) -> bytes:
    parts = [int(x) for x in oid.split(".")]
    out = bytearray([parts[0] * 40 + parts[1]])
    for part in parts[2:]:
        if part == 0:
            out.append(0)
            continue
        chunks = []
        while part > 0:
            chunks.append(part & 0x7F)
            part >>= 7
        for i in range(len(chunks) - 1, -1, -1):
            b = chunks[i]
            if i > 0:
                b |= 0x80
            out.append(b)
    return _der_tlv(0x06, bytes(out))


def _der_bit_string(data: bytes, unused_bits: int = 0) -> bytes:
    return _der_tlv(0x03, bytes([unused_bits]) + data)


def _der_octet_string(data: bytes) -> bytes:
    return _der_tlv(0x04, data)


def _der_utf8(text: str) -> bytes:
    return _der_tlv(0x0C, text.encode("utf-8"))


def _der_utctime(dt: datetime) -> bytes:
    dt_utc = dt.astimezone(timezone.utc)
    return _der_tlv(0x17, dt_utc.strftime("%y%m%d%H%M%SZ").encode("ascii"))


def _wrap_pem(label: str, der_bytes: bytes) -> str:
    b64 = base64.encodebytes(der_bytes).decode("ascii")
    return f"-----BEGIN {label}-----\n{b64}-----END {label}-----\n"


def _sign_pkcs1_sha256(tbs_der: bytes, n: int, d: int) -> bytes:
    key_len = (n.bit_length() + 7) // 8
    digest = hashlib.sha256(tbs_der).digest()
    t = _SHA256_DIGEST_INFO_PREFIX + digest
    ps_len = key_len - len(t) - 3
    if ps_len < 8:
        raise ValueError("RSA key size too small for SHA-256 signature")
    em = b"\x00\x01" + (b"\xff" * ps_len) + b"\x00" + t
    m = int.from_bytes(em, "big")
    sig = pow(m, d, n)
    return sig.to_bytes(key_len, "big")


def generate_self_signed_cert(
    cert_path: str | Path,
    key_path: str | Path,
    common_name: str = "localhost",
    dns_names: Iterable[str] = ("localhost",),
    ip_addresses: Iterable[str] = ("127.0.0.1", "::1"),
    days: int = 825,
) -> tuple[Path, Path]:
    """Generate a self-signed RSA-2048 X.509 v3 cert and key PEM pair."""
    cert_file = Path(cert_path)
    key_file = Path(key_path)
    cert_file.parent.mkdir(parents=True, exist_ok=True)
    key_file.parent.mkdir(parents=True, exist_ok=True)

    n, e, d, p, q, dp, dq, qinv = _generate_rsa_key(2048)

    pkcs1_key_der = _der_seq(
        _der_int(0),
        _der_int(n),
        _der_int(e),
        _der_int(d),
        _der_int(p),
        _der_int(q),
        _der_int(dp),
        _der_int(dq),
        _der_int(qinv),
    )

    rsa_pub_der = _der_seq(_der_int(n), _der_int(e))
    spki = _der_seq(
        _der_seq(_der_oid("1.2.840.113549.1.1.1"), _der_tlv(0x05, b"")),
        _der_bit_string(rsa_pub_der),
    )

    sig_alg = _der_seq(_der_oid("1.2.840.113549.1.1.11"), _der_tlv(0x05, b""))
    name = _der_seq(_der_set(_der_seq(_der_oid("2.5.4.3"), _der_utf8(common_name))))

    now = datetime.now(timezone.utc) - timedelta(minutes=5)
    later = now + timedelta(days=max(1, int(days)))
    validity = _der_seq(_der_utctime(now), _der_utctime(later))

    serial = secrets.randbits(127) | 1

    san_items = []
    for dns in dns_names:
        clean_dns = dns.strip()
        if clean_dns:
            san_items.append(_der_tlv(0x82, clean_dns.encode("ascii")))
    for ip_str in ip_addresses:
        clean_ip = ip_str.strip()
        if clean_ip:
            ip_obj = ipaddress.ip_address(clean_ip)
            san_items.append(_der_tlv(0x87, ip_obj.packed))

    ext_basic_constraints = _der_seq(
        _der_oid("2.5.29.19"),
        _der_tlv(0x01, b"\xff"),
        _der_octet_string(_der_seq()),
    )
    # KeyUsage: digitalSignature (bit 0) + keyEncipherment (bit 2) -> 0b10100000 = 0xA0
    ext_key_usage = _der_seq(
        _der_oid("2.5.29.15"),
        _der_tlv(0x01, b"\xff"),
        _der_octet_string(_der_bit_string(b"\xa0", unused_bits=5)),
    )
    # ExtendedKeyUsage: id-kp-serverAuth (1.3.6.1.5.5.7.3.1)
    ext_eku = _der_seq(
        _der_oid("2.5.29.37"),
        _der_octet_string(_der_seq(_der_oid("1.3.6.1.5.5.7.3.1"))),
    )
    ext_san = _der_seq(
        _der_oid("2.5.29.17"),
        _der_octet_string(_der_seq(*san_items)),
    )

    extensions = _der_tlv(
        0xA3,
        _der_seq(ext_basic_constraints, ext_key_usage, ext_eku, ext_san),
    )

    tbs_cert = _der_seq(
        _der_tlv(0xA0, _der_int(2)),  # v3
        _der_int(serial),
        sig_alg,
        name,
        validity,
        name,
        spki,
        extensions,
    )

    signature = _sign_pkcs1_sha256(tbs_cert, n, d)
    cert_der = _der_seq(tbs_cert, sig_alg, _der_bit_string(signature))

    key_file.write_text(_wrap_pem("RSA PRIVATE KEY", pkcs1_key_der), encoding="utf-8")
    try:
        key_file.chmod(0o600)
    except OSError:
        pass
    cert_file.write_text(_wrap_pem("CERTIFICATE", cert_der), encoding="utf-8")
    return cert_file, key_file


def main(argv: list[str] | None = None) -> int:
    default_dir = Path(__file__).resolve().parent
    parser = argparse.ArgumentParser(
        description="Generate self-signed localhost/127.0.0.1 TLS cert for DeskLink Auth dev"
    )
    parser.add_argument(
        "--cert",
        default=str(default_dir / "dev-cert.pem"),
        help="Output certificate PEM path (default: server/desklink-auth/dev-cert.pem)",
    )
    parser.add_argument(
        "--key",
        default=str(default_dir / "dev-key.pem"),
        help="Output private key PEM path (default: server/desklink-auth/dev-key.pem)",
    )
    parser.add_argument("--days", type=int, default=825, help="Validity in days (default: 825)")
    parser.add_argument(
        "--san-dns",
        action="append",
        default=[],
        help="Additional SAN DNS name (localhost included by default)",
    )
    parser.add_argument(
        "--san-ip",
        action="append",
        default=[],
        help="Additional SAN IP address (127.0.0.1 and ::1 included by default)",
    )
    args = parser.parse_args(argv)

    dns_list = ["localhost", *args.san_dns]
    ip_list = ["127.0.0.1", "::1", *args.san_ip]
    cert_path, key_path = generate_self_signed_cert(
        cert_path=args.cert,
        key_path=args.key,
        dns_names=dns_list,
        ip_addresses=ip_list,
        days=args.days,
    )
    print(f"Generated dev certificate: {cert_path}")
    print(f"Generated dev private key: {key_path}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
