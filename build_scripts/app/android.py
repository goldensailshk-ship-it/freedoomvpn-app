import hashlib
import shutil
from pathlib import Path

from app.builder import Builder
from app.command_line import flutter_command, run_command

# FreedoomVPN ships APKs directly (own server, GitHub as fallback), not Google Play.
# One APK per architecture for the auto-updater, plus a universal APK for manual
# installs. armeabi-v7a covers 32-bit phones (owner decision 12.12.2026).
_TARGET_PLATFORMS = "android-arm,android-arm64,android-x64"
_ABIS = ("arm64-v8a", "armeabi-v7a", "x86_64")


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
        name = self.project_config["app.name"]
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
            ],
            cwd=self.root_dir,
        )
        for abi in _ABIS:
            source = apk_dir / f"app-{abi}-release.apk"
            if not source.is_file():
                raise FileNotFoundError(f"APK missing: {source}")
            target = Path(self.output_dir) / f"{name}-{version}-android-{abi}.apk"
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
            ],
            cwd=self.root_dir,
        )
        source = apk_dir / "app-release.apk"
        if not source.is_file():
            raise FileNotFoundError(f"APK missing: {source}")
        target = Path(self.output_dir) / f"{name}-{version}-android-universal.apk"
        shutil.copy2(source, target)
        outputs.append(target)

        # SHA-256 per file, the format of `sha256sum`, for /app/release and the updater.
        lines = [f"{_sha256(path)}  {path.name}\n" for path in outputs]
        (Path(self.output_dir) / f"{name}-{version}-android.sha256").write_text(
            "".join(lines), encoding="utf-8"
        )
