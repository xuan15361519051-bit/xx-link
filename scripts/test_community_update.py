"""Offline Community update descriptor checks with disposable synthetic builds."""

import hashlib
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import community_update as update


class CommunityUpdateTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory(prefix="xxlink-community-")
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        self.output = root / "community-update.json"
        self.windows = root / "Windows build" / "XXLinkCommunity-1.6.4-windows-x64.json"
        self.android = root / "安卓" / "XXLinkCommunity-1.6.4-arm64-v8a.json"
        self.expected = {}
        for path, build, target, suffix in [
            (self.windows, 79, "windows-x64", "windows-x64-setup.exe"),
            (self.android, 2079, "android-arm64-v8a", "arm64-v8a-release.apk"),
        ]:
            path.parent.mkdir()
            name = "XXLinkCommunity-1.6.4-" + suffix
            data = target.encode()
            path.with_name(name).write_bytes(data)
            digest = hashlib.sha256(data).hexdigest()
            self.expected[target] = dict(name=name, size=len(data), sha256=digest)
            record = dict(edition="community", appName="XXLinkCommunity", authBaseUrl="",
                          sourceUrl=update.REPOSITORY, updateBaseUrl=update.REPOSITORY,
                          updateChannel="community-stable", autoUpdate=True, version="1.6.4",
                          buildNumber=build, sourceRevision="a" * 40, artifacts={name: digest})
            if path == self.windows:
                record["artifacts"]["XXLinkCommunity-1.6.4-windows-x64-portable.zip"] = "b" * 64
            path.write_text(json.dumps(record), encoding="utf-8-sig")

    def cli(self, *extra):
        return subprocess.run([sys.executable, "-B", update.__file__, "--windows", self.windows,
                               "--android", self.android, "--output", self.output, *extra],
                              cwd=self.output.parent, capture_output=True)

    def test_cli_emits_only_the_two_installer_records(self):
        result = self.cli("--notes", "修复连接问题")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(self.output.read_text(encoding="utf-8")), {
            "schema": 1, "edition": "community", "channel": "community-stable",
            "version": "1.6.4", "build_number": 79, "release_notes": "修复连接问题",
            "artifacts": self.expected,
        })
        update.generate(self.windows, self.android, self.output, "🌏" * 2048)
        self.assertEqual(self.cli().returncode, 0)
        self.assertEqual(json.loads(self.output.read_text(encoding="utf-8"))["release_notes"], "")

    def test_rejects_noncommunity_or_inconsistent_manifests(self):
        original = json.loads(self.android.read_text(encoding="utf-8-sig"))
        for field, value in [
            ("edition", "official"), ("appName", "DeskLink"), ("autoUpdate", 1),
            ("updateBaseUrl", ""), ("sourceUrl", update.REPOSITORY + "/"), ("authBaseUrl", "https://example.org"),
            ("updateChannel", "stable"), ("version", "1.06.4"), ("version", "1.6.5"),
            ("version", "9223372036854775808.0.0"),
            ("sourceRevision", "a" * 40 + "-dirty"), ("sourceRevision", "b" * 40),
            ("buildNumber", 2080), ("buildNumber", 2079.0),
            ("artifacts", {"DeskLink-1.6.4-arm64-v8a-release.apk": "a" * 64}),
        ]:
            with self.subTest(field=field, value=value):
                self.android.write_text(json.dumps({**original, field: value}), encoding="utf-8")
                with self.assertRaises(ValueError):
                    update.generate(self.windows, self.android, self.output)
                self.assertFalse(self.output.exists())

    def test_rejects_corruption_and_limits_without_replacing_previous_output(self):
        self.output.write_bytes(b"previous")
        with patch.object(update, "MAX_ARTIFACT_BYTES", 1), self.assertRaises(ValueError):
            update.generate(self.windows, self.android, self.output)
        with self.assertRaises(ValueError):
            update.generate(self.windows, self.android, self.output, "字" * 2049)
        with self.assertRaises(ValueError):
            update.generate(self.windows, self.android, self.windows)
        path = self.windows.with_name(self.expected["windows-x64"]["name"])
        path.write_bytes(b"tampered")
        result = self.cli()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn(b"SHA-256 mismatch", result.stderr)
        self.assertEqual(self.output.read_bytes(), b"previous")


if __name__ == "__main__":
    unittest.main()
