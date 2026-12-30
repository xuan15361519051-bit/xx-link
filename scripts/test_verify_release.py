"""Offline release-gate tests. No deployment credentials, devices or network required."""

import hashlib
import importlib.util
import json
from pathlib import Path
import sqlite3
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
import verify_release as gate

spec = importlib.util.spec_from_file_location("register_cdn", Path(__file__).with_name("register-cdn.py"))
registration = importlib.util.module_from_spec(spec)
spec.loader.exec_module(registration)


class OfficialReleaseTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.version = "1.6.4"
        self.revision = "a" * 40
        endpoint = "https://auth.fixture.dev/xx-link"
        self.profile = dict(edition="official", appName="DeskLink", updateChannel="stable", autoUpdate=True,
                            authBaseUrl=endpoint, updateBaseUrl=endpoint, sourceUrl="https://code.fixture.dev/1.6.4")
        self.config = self.root / "config/official.local.json"
        self.config.parent.mkdir()
        self.config.write_text(json.dumps(self.profile), encoding="utf-8")
        self.records = {}
        for platform, suffix, build in [("windows", "windows-x64", 79), ("android", "arm64-v8a", 2079)]:
            folder = self.root / "dist" / platform
            folder.mkdir(parents=True)
            hashes = {}
            for name, (local, _) in gate.TARGETS.items():
                if local.startswith(platform + "/"):
                    path = self.root / "dist" / local.format(self.version)
                    path.write_bytes(name.encode())
                    hashes[path.name] = hashlib.sha256(name.encode()).hexdigest()
            record = dict(self.profile, version=self.version, sourceRevision=self.revision,
                          buildNumber=build, artifacts=hashes)
            path = folder / f"DeskLink-{self.version}-{suffix}.json"
            path.write_text(json.dumps(record), encoding="utf-8")
            self.records[platform] = (path, record)
        self.enterContext(patch.object(gate, "SERVICE_SHA256", hashlib.sha256(endpoint.encode()).hexdigest()))

    def verify(self, *, status=b"", windows=79, android=2079, platform="all"):
        with (patch.object(gate, "windows_build", return_value=windows),
              patch.object(gate, "android_build", return_value=android),
              patch.object(gate.subprocess, "check_output", side_effect=[self.revision, status])):
            return gate.verify_release(self.version, root=self.root, platform=platform)

    def test_one_platform_hotfix_does_not_require_the_unaffected_platform(self):
        (self.root / "dist" / gate.TARGETS["android"][0].format(self.version)).unlink()
        result = self.verify(platform="windows")
        self.assertEqual(result["builds"], {"windows": 79})
        self.assertEqual(set(result["artifacts"]), {"portable", "setup"})
        files, rows = registration.release_plan(result, "", "files.example.org",
                                                direct_path="/xx-link", platform="windows")
        self.assertEqual(len(files), 1)
        self.assertEqual(rows[0]["download_url"], "/releases/DeskLink-1.6.4-windows-x64-setup.exe")
        with self.assertRaises(FileNotFoundError):
            self.verify()
        path, record = self.records["windows"]
        path.write_text(json.dumps(dict(record, buildNumber=1)), encoding="utf-8")
        self.assertEqual(self.verify(platform="windows", windows=1)["builds"], {"windows": 1})

    def test_failed_update_probe_restores_both_platforms_without_changing_community(self):
        _, rows = registration.release_plan(self.verify(), "notes", "files.example.org")
        db = self.root / "releases.db"
        old = [dict(r, version="1.6.3", build_number=r["build_number"] - 1, published_at=100)
               for r in rows]
        old.append(dict(old[0], channel="community-stable"))
        fields = ",".join(old[0])
        with sqlite3.connect(db) as conn:
            conn.execute(f"CREATE TABLE app_releases ({fields}, PRIMARY KEY (platform, arch, channel))")
            conn.executemany("INSERT INTO app_releases VALUES (" + ",".join(":" + k for k in old[0]) + ")", old)
            conn.commit()
            android = next(row for row in rows if row["platform"] == "android")
            with (patch.object(registration, "check_updates", side_effect=AssertionError("probe too early")),
                  self.assertRaisesRegex(RuntimeError, "versionCode must increase")):
                registration.register([], [dict(android, build_number=2078)], True, db=str(db))
            with (patch.object(registration, "check_updates", side_effect=RuntimeError("offline probe")),
                  self.assertRaisesRegex(RuntimeError, "offline probe")):
                registration.register([], rows, True, db=str(db))
            self.assertCountEqual(conn.execute(f"SELECT {fields} FROM app_releases").fetchall(),
                                  [tuple(r.values()) for r in old])
        conn.close()

    def test_official_pair_requires_clean_matching_revision_and_monotonic_builds(self):
        self.assertEqual(self.verify()["builds"], {"windows": 79, "android": 2079})
        with self.assertRaises(ValueError):
            self.verify(status=b" M code.rs")
        with self.assertRaises(ValueError):
            self.verify(android=2078)
        path, record = self.records["android"]
        for field, value in [("sourceRevision", "b" * 40), ("edition", "community"),
                             ("updateChannel", "community-stable"), ("autoUpdate", False)]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                path.write_text(json.dumps({**record, field: value}), encoding="utf-8")
                self.verify()

    def test_refuse_wrong_service_missing_source_and_changed_package(self):
        for field, value in [("updateBaseUrl", "https://other.fixture.dev"), ("sourceUrl", ""),
                             ("sourceUrl", "https://source.example.invalid"), ("sourceUrl", "https://localhost/x")]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.config.write_text(json.dumps({**self.profile, field: value}), encoding="utf-8")
                self.verify()
        self.config.write_text(json.dumps(self.profile), encoding="utf-8")
        (self.root / "dist" / gate.TARGETS["setup"][0].format(self.version)).write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "mismatch"):
            self.verify()

    def test_refuse_community_apk_or_untrusted_signing_certificate(self):
        package = b"package: name='com.desklink.app' versionCode='2079' versionName='1.6.4'\nnative-code: 'arm64-v8a'"
        cert = b"Signer #1 certificate SHA-256 digest: " + gate.ANDROID_CERT.encode()
        for info, signer in [(package.replace(b".app'", b".app.community'"), cert),
                             (package, cert.replace(gate.ANDROID_CERT.encode(), b"1" * 64))]:
            with (patch.object(gate, "android_tool", side_effect=lambda name: name),
                  patch.object(gate.subprocess, "check_output", side_effect=[info, signer]),
                  self.assertRaises(ValueError)):
                gate.android_build(self.version, "example.apk")


if __name__ == "__main__":
    unittest.main()
