"""Publish immutable XX Link packages without changing the application update channel."""
import argparse
import hashlib
import http.client
import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

sys.path.insert(0, str(Path(__file__).resolve().parent))
from verify_release import ROOT, TARGETS, verify_release


def setting(name, pattern):
    value = os.environ.get("XX_RELEASE_" + name, "")
    if not value or not re.fullmatch(pattern, value) or ".." in value:
        raise ValueError("Missing or invalid XX_RELEASE_" + name)
    return value


def remote_path(name):
    return setting(name, r"/[a-zA-Z0-9_./-]+")


def cdn_host():
    return setting("CDN", r"[a-zA-Z0-9][a-zA-Z0-9.-]*\.[a-zA-Z]{2,}")


def ssh(command, data=None, timeout=240):
    identity = os.environ.get("XX_RELEASE_SSH_KEY", "")
    if not identity or not Path(identity).is_file():
        raise ValueError("Set XX_RELEASE_SSH_KEY to an existing private identity file")
    user = setting("SSH_USER", r"[a-zA-Z_][a-zA-Z0-9_-]*")
    host = setting("SSH_HOST", r"[a-zA-Z0-9][a-zA-Z0-9.-]*")
    proc = subprocess.run([
        "ssh", "-i", str(identity), "-o", "IdentitiesOnly=yes", "-o", "BatchMode=yes",
        "-o", "StrictHostKeyChecking=yes", "-o", "ConnectTimeout=20", "-o", "ServerAliveInterval=20",
        f"{user}@{host}", command,
    ], input=data, stdout=subprocess.PIPE, timeout=timeout, check=True)
    return proc.stdout.decode().strip()


def cos(action, key, size, digest, stage=""):
    remote = shlex.join([
        "systemd-run", "--quiet", "--wait", "--pipe", "--collect", "-p",
        "EnvironmentFile=" + remote_path("COS_ENV_FILE"), "/usr/bin/node", "-",
        action, key, str(size), digest, setting("COS_BUCKET", r"[a-z0-9-]+-[0-9]+"),
        setting("COS_REGION", r"[a-z0-9-]+"), remote_path("COS_MODULE"), stage,
    ])
    return json.loads(ssh(remote, Path(__file__).with_suffix(".cjs").read_bytes()))


def upload(version, kind, path, args):
    prefix = f"/var/tmp/xx-link-{version.replace('.', '')}-{kind}-"
    stage = ssh(f"umask 077; mktemp -d {prefix}XXXXXXXX")
    if not re.fullmatch(re.escape(prefix) + "[a-zA-Z0-9]{8}", stage):
        raise RuntimeError("Unexpected staging directory")
    try:
        ssh(f"umask 077; cat > {stage}/artifact", path.read_bytes(), timeout=1800)
        return cos("publish", *args, stage)
    finally:
        ssh(f"rm -f -- {stage}/artifact && rmdir -- {stage}")


def verify_cdn(key, size, digest, host):
    conn = http.client.HTTPSConnection(host, timeout=120)
    try:
        conn.request("GET", "/" + key)
        with conn.getresponse() as reply:
            if reply.status != 200 or reply.getheader("Content-Length") != str(size):
                raise RuntimeError(f"CDN GET returned HTTP {reply.status} or wrong length for {key}")
            sha = hashlib.sha256()
            while block := reply.read(1024 * 1024):
                sha.update(block)
            if sha.hexdigest() != digest:
                raise RuntimeError(f"CDN hash mismatch for {key}")
            mime = reply.getheader("Content-Type")
        # Large downloads can outlive the edge node's keep-alive timeout.
        conn.close()
        conn = http.client.HTTPSConnection(host, timeout=120)
        conn.request("GET", "/" + key, headers={"Range": "bytes=0-3"})
        with conn.getresponse() as reply:
            magic = b"MZ" if key.endswith(".exe") else b"PK\x03\x04"
            if (reply.status != 206 or reply.getheader("Content-Range") != f"bytes 0-3/{size}"
                    or reply.getheader("Content-Length") != "4" or not reply.read().startswith(magic)):
                raise RuntimeError(f"CDN range check failed for {key} (HTTP {reply.status})")
            return dict(cdnGet=200, cdnRange=206, cdnContentType=mime, cdnSha256=sha.hexdigest())
    finally:
        conn.close()


def publish(version, kind, verify_only, artifact):
    local, remote = TARGETS[kind]
    path = ROOT / "dist" / local.format(version)
    key = remote.format(version)
    size, digest = artifact["size"], artifact["sha256"]
    cdn = cdn_host()
    args = key, size, digest
    result = cos("verify" if verify_only else "check", *args)
    if result.get("missing") and not verify_only:
        print(f"Uploading {key} ({size} bytes)", flush=True)
        result = upload(version, kind, path, args)
    if result.get("sha256") != digest or result.get("size") != size:
        raise RuntimeError("COS verification failed")
    print(f"COS verified: {key} {digest}", flush=True)
    origin = f"{os.environ['XX_RELEASE_COS_BUCKET']}.cos.{os.environ['XX_RELEASE_COS_REGION']}.myqcloud.com"
    result.update(file=path.name, key=key, origin=f"https://{origin}/{key}",
                  cdn=f"https://{cdn}/{key}", **verify_cdn(key, size, digest, cdn))
    output = ROOT / "dist" / f"verification-{version}" / f"cos-{kind}.json"
    output.parent.mkdir(exist_ok=True)
    output.write_text(json.dumps(result, indent=2) + "\n", encoding="utf-8")
    print(f"CDN verified: {result['cdn']}", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    parser.add_argument("--target", choices=TARGETS)
    parser.add_argument("--verify-only", action="store_true")
    options = parser.parse_args()
    verified = verify_release(options.version, read_only=options.verify_only)
    for target in [options.target] if options.target else TARGETS:
        publish(options.version, target, options.verify_only, verified["artifacts"][target])
