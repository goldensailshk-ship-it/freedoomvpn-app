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

# FreedoomVPN Stage (owner, 30.12.2026): FREEDOOM_VARIANT=stage builds
# org.freedoomvpn.app.stage — the working App against the test backend with the
# test environment's public key. The key is the marker: only Stage has it.
STAGE_MARKER = b"d2f7e9fe6076711540145d2500cc54ae6e3a738c82fa942e383009bb80897d71"


def variant() -> str:
    value = os.environ.get("FREEDOOM_VARIANT", "").strip().lower()
    return value if value in ("test", "stage") else "release"


def is_test_variant() -> bool:
    return variant() == "test"


def variant_arguments(test: bool, stage: bool = False) -> list[str]:
    # Gradle reads the same defines (android/app/build.gradle.kts).
    if test:
        return ["--dart-define=FREEDOOM_TEST=true"]
    if stage:
        return ["--dart-define=FREEDOOM_STAGE=true"]
    return []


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


def check_marker(apk: Path, test: bool, stage: bool = False) -> None:
    """The test marker is in every test APK only; the test environment's key
    is in every Stage APK only."""
    code = b""
    with zipfile.ZipFile(apk) as archive:
        for entry in archive.namelist():
            if entry.endswith("libapp.so"):
                code += archive.read(entry)
    found = TEST_MARKER in code
    if found != test:
        state = "missing in the test build" if test else "found in this build"
        raise RuntimeError(f"Test-only code {state}: {apk.name}")
    key = STAGE_MARKER in code
    if key != stage:
        state = "missing in the Stage build" if stage else "found in this build"
        raise RuntimeError(f"Test environment key {state}: {apk.name}")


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
        stage = variant() == "stage"
        suffix = "-Test" if test else "-Stage" if stage else ""
        name = self.project_config["app.name"] + suffix
        extra = variant_arguments(test, stage)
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
            check_marker(source, test, stage)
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
        check_marker(source, test, stage)
        shutil.copy2(source, target)
        outputs.append(target)

        # SHA-256 per file, the format of `sha256sum`, for /app/release and the updater.
        lines = [f"{_sha256(path)}  {path.name}\n" for path in outputs]
        (Path(self.output_dir) / f"{name}-{version}-android.sha256").write_text(
            "".join(lines), encoding="utf-8"
        )
        if test or stage:
            # Updates between test builds (GitHub pre-releases, no backend):
            # the build number and the SHA-256 of every APK.
            write_test_manifest(
                Path(self.output_dir) / f"{name}-{version}-android.json",
                version,
                self.build_number,
                outputs,
            )
