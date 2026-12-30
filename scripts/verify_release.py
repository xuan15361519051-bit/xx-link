"""Check an official XX Link release locally, without contacting any service."""

import argparse
import hashlib
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
from urllib.parse import urlsplit
import zipfile


ROOT = Path(__file__).resolve().parents[1]
ANDROID_CERT = "8890f79bc3e1b3695fe53973c0ab4a3694b490c144668485d42929fc784d62e6"
# Bind installers to the existing official service, even when both manifests are misconfigured.
SERVICE_SHA256 = "db8501a8e01f0c68e8b22a79da5b597c18beaa6e4e3351044572e3b84d24c499"
TARGETS = {
    "setup": ("windows/DeskLink-{}-windows-x64-setup.exe", "pc/xx-link/xx-link-{}-x64-setup.exe"),
    "portable": ("windows/DeskLink-{}-windows-x64-portable.zip", "pc/xx-link/xx-link-{}-x64-portable.zip"),
    "android": ("android/DeskLink-{}-arm64-v8a-release.apk", "apk/xx-link/xx-link-{}-arm64-v8a.apk"),
}


def official_profile(root):
    config = json.loads((root / "config/official.local.json").read_text(encoding="utf-8-sig"))
    if (config.get("edition") != "official" or config.get("appName") != "DeskLink"
            or config.get("updateChannel") != "stable" or config.get("autoUpdate") is not True):
        raise ValueError("Invalid official identity or update policy")
    for field in ("authBaseUrl", "updateBaseUrl"):
        url = config.get(field)
        if not isinstance(url, str) or hashlib.sha256(url.rstrip("/").encode()).hexdigest() != SERVICE_SHA256:
            raise ValueError(f"Unrecognized official {field}")
    return config


def verify_source_url(value):
    if not isinstance(value, str) or re.search(r"""[\s\\?#"'<>]""", value):
        raise ValueError("A public HTTPS source URL is required")
    url = urlsplit(value)
    host = (url.hostname or "").rstrip(".")
    if (url.scheme != "https" or url.username is not None or not host or url.port == 0
            or re.search(r"(^|\.)(localhost|local|invalid|test|example|example\.(com|net|org))$", host)):
        raise ValueError("Invalid or placeholder source URL")
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        if "." not in host or not re.fullmatch(r"[a-z0-9.-]+", host) or ".." in host:
            raise ValueError("Invalid source host")
    else:
        if not address.is_global:
            raise ValueError("Source URL must be publicly routable")


def verify_manifests(root, version, artifacts, builds, read_only):
    config = official_profile(root)
    verify_source_url(config.get("sourceUrl"))
    revision = None
    if not read_only:
        revision = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=root, text=True).strip()
        if subprocess.check_output(["git", "--no-optional-locks", "status", "--porcelain", "--untracked-files=normal"], cwd=root):
            raise ValueError("Publish only from a clean checkout of the release commit")
    for platform, suffix, kinds in [
        ("windows", "windows-x64", ("setup", "portable")),
        ("android", "arm64-v8a", ("android",)),
    ]:
        if platform not in builds:
            continue
        path = root / "dist" / platform / f"DeskLink-{version}-{suffix}.json"
        record = json.loads(path.read_text(encoding="utf-8-sig"))
        sha = record.get("sourceRevision")
        if (not isinstance(sha, str) or not re.fullmatch("[a-f0-9]{40}", sha)
                or (revision is not None and sha != revision)):
            raise ValueError(f"Unverified source revision in {path.name}")
        revision = sha
        expected_hashes = {artifacts[k]["name"]: artifacts[k]["sha256"] for k in kinds}
        if (any(record.get(key) != config[key] for key in (
                "edition", "appName", "authBaseUrl", "updateBaseUrl", "updateChannel", "sourceUrl"))
                or record.get("autoUpdate") is not True or record.get("version") != version
                or type(record.get("buildNumber")) is not int or record["buildNumber"] != builds[platform]
                or record.get("artifacts") != expected_hashes):
            raise ValueError(f"Official profile, version or artifact mismatch in {path.name}")


def windows_build(version, portable, setup):
    exe = portable.with_suffix("") / "DeskLink.exe"
    with zipfile.ZipFile(portable) as archive:
        for name in ("DeskLink.exe", "librustdesk.dll", "LICENCE", "NOTICE.md"):
            if archive.namelist().count(name) != 1:
                raise ValueError(f"Missing or duplicate {name} in portable ZIP")
        if archive.read("DeskLink.exe") != exe.read_bytes():
            raise ValueError("Portable executable differs from the staged build")
    for path in (exe, setup):
        with path.open("rb") as stream:
            stream.seek(0x3C)
            offset = int.from_bytes(stream.read(4), "little")
            stream.seek(offset)
            if stream.read(6) != b"PE\0\0\x64\x86":
                raise ValueError(f"{path.name} is not an x64 Windows executable")
    command = (
        "Get-Item -LiteralPath $env:XX_CHECK_EXE,$env:XX_CHECK_SETUP | "
        "ForEach-Object { $_.VersionInfo } | "
        "Select-Object OriginalFilename,ProductName,ProductVersion | ConvertTo-Json -Compress"
    )
    runner, installer = json.loads(subprocess.check_output([
        "powershell.exe", "-NoProfile", "-NonInteractive", "-Command", command,
    ], env={**os.environ, "XX_CHECK_EXE": str(exe), "XX_CHECK_SETUP": str(setup)}))
    match = re.fullmatch(re.escape(version) + r"\+([1-9][0-9]*)", runner["ProductVersion"])
    if (not match or installer["ProductVersion"] != version or any(
            info["OriginalFilename"] != "DeskLink.exe" or info["ProductName"] != "XX Link"
            for info in (runner, installer))):
        raise ValueError("Incorrect Windows version or official product identity")
    return int(match[1])


def android_tool(name):
    sdk = os.environ.get("ANDROID_HOME") or os.environ.get("ANDROID_SDK_ROOT")
    if sdk:
        path = Path(sdk) / "build-tools" / "36.0.0" / name
        if path.is_file():
            return str(path)
    tool = shutil.which(name)
    if not tool:
        raise ValueError(f"Missing {name}. Configure ANDROID_HOME or PATH.")
    return tool


def android_build(version, apk):
    info = subprocess.check_output([android_tool("aapt2.exe"), "dump", "badging", apk]).decode("utf-8", "replace")
    package = re.search(r"^package: name='com\.desklink\.app' versionCode='([0-9]+)' versionName='([^']+)'", info, re.M)
    if not package or package[2] != version or not re.search(r"^native-code: 'arm64-v8a'\s*$", info, re.M):
        raise ValueError("Incorrect Android package identity, version or ABI")
    cert = subprocess.check_output([android_tool("apksigner.bat"), "verify", "--print-certs", apk])
    digests = re.findall(rb"^Signer #[0-9]+ certificate SHA-256 digest: ([0-9a-fA-F:]+)\s*$", cert, re.M)
    if [value.decode().replace(":", "").lower() for value in digests] != [ANDROID_CERT]:
        raise ValueError("Incorrect Android signing certificate")
    return int(package[1])


def verify_release(version, *, read_only=False, root=ROOT, platform="all"):
    if platform not in ("windows", "android", "all"):
        raise ValueError("Unknown release platform")
    if not re.fullmatch(r"(?:0|[1-9][0-9]*)(?:\.(?:0|[1-9][0-9]*)){2}", version):
        raise ValueError("Expected a numeric three-part version")
    historical = tuple(map(int, version.split("."))) <= (1, 6, 3)
    if historical and not read_only:
        raise ValueError("Already released versions can only be inspected with --verify-only")
    paths = {key: root / "dist" / local.format(version) for key, (local, _) in TARGETS.items()
             if platform == "all" or local.startswith(platform + "/")}
    artifacts = {}
    for key, path in paths.items():
        with path.open("rb") as stream:
            sha = hashlib.file_digest(stream, "sha256").hexdigest()
        artifacts[key] = {"name": path.name, "size": path.stat().st_size, "sha256": sha}
    builds = {}
    if "setup" in paths:
        builds["windows"] = windows_build(version, paths["portable"], paths["setup"])
    if "android" in paths:
        builds["android"] = android_build(version, paths["android"])
    if not historical:
        if (("android" in builds and builds["android"] <= 2078)
                or (platform == "all" and builds["android"] != builds["windows"] + 2000)):
            raise ValueError("Expected an increasing Android versionCode and ABI offset 2000")
        verify_manifests(root, version, artifacts, builds, read_only)
    return {"version": version, "builds": builds, "artifacts": artifacts}


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("version")
    parser.add_argument("--platform", choices=("windows", "android", "all"), default="all")
    parser.add_argument("--verify-only", action="store_true", help="Also allow archived builds and historical commits")
    args = parser.parse_args()
    try:
        print(json.dumps(verify_release(args.version, read_only=args.verify_only, platform=args.platform)))
    except (OSError, ValueError, KeyError, subprocess.CalledProcessError, zipfile.BadZipFile) as exc:
        parser.error(str(exc))
