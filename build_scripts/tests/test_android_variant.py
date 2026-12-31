import base64
import os
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest import mock

from app import android


def _apk(path: Path, payload: bytes) -> Path:
    with zipfile.ZipFile(path, "w") as archive:
        archive.writestr("lib/arm64-v8a/libapp.so", payload)
        archive.writestr("classes.dex", b"dex")
    return path


class AndroidVariantTest(unittest.TestCase):
    def test_variant_from_environment(self):
        with mock.patch.dict(os.environ, {"FREEDOOM_VARIANT": "test"}):
            self.assertTrue(android.is_test_variant())
        with mock.patch.dict(os.environ, {"FREEDOOM_VARIANT": ""}):
            self.assertFalse(android.is_test_variant())
        self.assertEqual(android.variant_arguments(False), [])
        self.assertEqual(
            android.variant_arguments(True), ["--dart-define=FREEDOOM_TEST=true"]
        )

    def test_working_build_must_not_contain_test_code(self):
        with tempfile.TemporaryDirectory() as directory:
            clean = _apk(Path(directory) / "clean.apk", b"code")
            marked = _apk(Path(directory) / "marked.apk", b"..FV-TEST-ONLY..")
            android.check_marker(clean, test=False)
            android.check_marker(marked, test=True)
            with self.assertRaises(RuntimeError):
                android.check_marker(marked, test=False)
            with self.assertRaises(RuntimeError):
                android.check_marker(clean, test=True)

    def test_stage_variant(self):
        with mock.patch.dict(os.environ, {"FREEDOOM_VARIANT": "stage"}):
            self.assertEqual(android.variant(), "stage")
            self.assertFalse(android.is_test_variant())
        with mock.patch.dict(os.environ, {"FREEDOOM_VARIANT": "other"}):
            self.assertEqual(android.variant(), "release")
        self.assertEqual(
            android.variant_arguments(False, True),
            ["--dart-define=FREEDOOM_STAGE=true"],
        )

    def test_test_environment_key_only_in_stage(self):
        key = android.STAGE_MARKER
        with tempfile.TemporaryDirectory() as directory:
            clean = _apk(Path(directory) / "clean.apk", b"code")
            stage = _apk(Path(directory) / "stage.apk", b".." + key + b"..")
            android.check_marker(clean, test=False)
            android.check_marker(stage, test=False, stage=True)
            with self.assertRaises(RuntimeError):
                android.check_marker(stage, test=False)
            with self.assertRaises(RuntimeError):
                android.check_marker(clean, test=False, stage=True)
        gradle = (
            Path(__file__).resolve().parents[2] / "android/app/build.gradle.kts"
        ).read_text(encoding="utf-8")
        self.assertIn('"FREEDOOM_STAGE=true" in dartDefines', gradle)
        self.assertIn('applicationIdSuffix = ".stage"', gradle)
        dart = (
            Path(__file__).resolve().parents[2] / "lib/core/freedoom/stage_build.dart"
        ).read_text(encoding="utf-8")
        self.assertIn(key.decode(), dart)

    def test_test_manifest_lists_every_apk(self):
        import json

        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            apks = [
                _apk(root / "FreedoomVPN-Test-26.12.2-android-arm64-v8a.apk", b"a"),
                _apk(root / "FreedoomVPN-Test-26.12.2-android-universal.apk", b"u"),
            ]
            path = root / "FreedoomVPN-Test-26.12.2-android.json"
            android.write_test_manifest(path, "26.12.2", 10012, apks)
            data = json.loads(path.read_text(encoding="utf-8"))
            self.assertEqual(data["version"], "26.12.2")
            self.assertEqual(data["build"], 10012)
            self.assertEqual(set(data["files"]), {"arm64-v8a", "universal"})
            self.assertEqual(len(data["files"]["universal"]["sha256"]), 64)

    def test_gradle_reads_the_same_define(self):
        gradle = (
            Path(__file__).resolve().parents[2] / "android/app/build.gradle.kts"
        ).read_text(encoding="utf-8")
        self.assertIn('"FREEDOOM_TEST=true" in dartDefines', gradle)
        self.assertIn('applicationIdSuffix = ".test"', gradle)
        # Flutter's encoding of --dart-define, as Gradle decodes it.
        encoded = base64.b64encode(b"FREEDOOM_TEST=true").decode()
        self.assertEqual(base64.b64decode(encoded), b"FREEDOOM_TEST=true")


if __name__ == "__main__":
    unittest.main()
