import os
import tempfile
import unittest
from pathlib import Path
from unittest import mock

from app import fcore


class FcoreBindTest(unittest.TestCase):
    def test_bind_command_keeps_libxray_flags_and_adds_fcore(self):
        command = fcore.android_bind_command("/w/libXray/libXray.aar", 24)
        self.assertEqual(command[:7], ["gomobile", "bind", "-target", "android", "-androidapi", "24", "-trimpath"])
        self.assertIn("--pack-dyn-relocs=android", command[7])
        self.assertIn("max-page-size=16384", command[7])
        self.assertEqual(command[8:10], ["-o", "/w/libXray/libXray.aar"])
        self.assertEqual(command[-2:], [fcore.LIBXRAY_PACKAGE, fcore.FCORE_PACKAGE])
        self.assertIn("relr", fcore.android_bind_command("x", 28)[7])

    def test_build_replaces_the_libxray_archive_from_the_fcore_module(self):
        with tempfile.TemporaryDirectory() as temp:
            root = Path(temp) / "OneXray"
            lib = Path(temp) / "libXray"
            (root / "fcore").mkdir(parents=True)
            lib.mkdir()
            (lib / "libXray.aar").write_bytes(b"libXray only")
            (lib / "libXray-sources.jar").write_bytes(b"libXray only")
            calls = []

            def bind(command, cwd):
                calls.append((command, cwd))
                (lib / "libXray.aar").write_bytes(b"libXray + fcore")
                (lib / "libXray-sources.jar").write_bytes(b"sources")
                return mock.Mock(returncode=0)

            with (
                mock.patch.dict(os.environ, {"LIBXRAY_ANDROID_API": "24"}),
                mock.patch("app.fcore.subprocess.run", side_effect=bind),
            ):
                fcore.build_android(str(root), str(lib))
            self.assertEqual(calls[0][1], str(root / "fcore"))
            self.assertEqual((lib / "libXray.aar").read_bytes(), b"libXray + fcore")

    def test_failed_bind_raises(self):
        with tempfile.TemporaryDirectory() as temp:
            with (
                mock.patch("app.fcore.subprocess.run", return_value=mock.Mock(returncode=1)),
                self.assertRaises(RuntimeError),
            ):
                fcore.build_android(temp, temp)


if __name__ == "__main__":
    unittest.main()
