import hashlib
import json
import os
import shutil
import zipfile
from pathlib import Path

from app.builder import Builder
from app.command_line import flutter_command, run_command

# FreedoomVPN ships APKs directly (own server, GitHub as fallback), not Google Play.
# One APK per architecture for the auto-updater, plus a universal APK for manual
# installs. armeabi-v7a covers 32-bit phones (owner decision 12.12.2026).
_TARGET_PLATFORMS = "android-arm,android-arm64,android-x64"
_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")

# FreedoomVPN Test (owner test run without the backend, 18.12.2026):
# FREEDOOM_VARIANT=test builds org.freedoomvpn.app.test with the test-only
# Dart code. The marker lives only in that code; the working build must not
# contain it (the compiler drops code behind a false constant).
TEST_MARKER = b"FV-TEST-ONLY"


def is_test_variant() -> bool:
    return os.environ.get("FREEDOOM_VARIANT", "").strip().lower() == "test"


def variant_arguments(test: bool) -> list[str]:
    if not test:
        return []
    # Gradle reads the same define (android/app/build.gradle.kts).
    return ["--dart-define=FREEDOOM_TEST=true"]


def write_test_manifest(
    path: Path, version: str, build: int, outputs: list[Path]
) -> None:
    files = {}
    for apk in outputs:
        abi = apk.stem.rsplit("-android-", 1)[1]
        files[abi] = {"name": apk.name, "sha256": _sha256(apk)}
    path.write_text(
        json.dumps({"version": version, "build": build, "files": files}, indent=2),
        encoding="utf-8",
    )


def check_marker(apk: Path, test: bool) -> None:
    """The test marker is in every test APK and in no working APK."""
    found = False
    with zipfile.ZipFile(apk) as archive:
        for entry in archive.namelist():
            if entry.endswith("libapp.so") and TEST_MARKER in archive.read(entry):
                found = True
                break
    if found != test:
        state = "missing in the test build" if test else "found in the working build"
        raise RuntimeError(f"Test-only code {state}: {apk.name}")


def _sha256(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as file:
        for chunk in iter(lambda: file.read(1 << 20), b""):
            digest.update(chunk)
    return digest.hexdigest()


class AndroidBuilder(Builder):
    def build_app(self):
        apk_dir = Path(self.root_dir) / "build/app/outputs/flutter-apk"
        version = self.read_version().split("+", maxsplit=1)[0]
        test = is_test_variant()
        name = self.project_config["app.name"] + ("-Test" if test else "")
        extra = variant_arguments(test)
        outputs: list[Path] = []

        run_command(
            [
                flutter_command(),
                "build",
                "apk",
                "--release",
                "--split-per-abi",
                "--target-platform",
                _TARGET_PLATFORMS,
                *extra,
            ],
            cwd=self.root_dir,
        )
        for abi in _ABIS:
            source = apk_dir / f"app-{abi}-release.apk"
            if not source.is_file():
                raise FileNotFoundError(f"APK missing: {source}")
            target = Path(self.output_dir) / f"{name}-{version}-android-{abi}.apk"
            check_marker(source, test)
            shutil.copy2(source, target)
            outputs.append(target)

        run_command(
            [
                flutter_command(),
                "build",
                "apk",
                "--release",
                "--target-platform",
                _TARGET_PLATFORMS,
                *extra,
            ],
            cwd=self.root_dir,
        )
        source = apk_dir / "app-release.apk"
        if not source.is_file():
            raise FileNotFoundError(f"APK missing: {source}")
        target = Path(self.output_dir) / f"{name}-{version}-android-universal.apk"
        check_marker(source, test)
        shutil.copy2(source, target)
        outputs.append(target)

        # SHA-256 per file, the format of `sha256sum`, for /app/release and the updater.
        lines = [f"{_sha256(path)}  {path.name}\n" for path in outputs]
        (Path(self.output_dir) / f"{name}-{version}-android.sha256").write_text(
            "".join(lines), encoding="utf-8"
        )
        if test:
            # Updates between test builds (GitHub pre-releases, no backend):
            # the build number and the SHA-256 of every APK.
            write_test_manifest(
                Path(self.output_dir) / f"{name}-{version}-android.json",
                version,
                self.build_number,
                outputs,
            )
