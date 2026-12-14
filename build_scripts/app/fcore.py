"""FreedoomVPN fcore: our Go package bound together with XTLS/libXray.

libXray allows one Go runtime per process, so fcore is not a second library:
after libXray's own build, the Android AAR is rebuilt from the fcore module
with both packages in one `gomobile bind`. Java keeps `libXray.LibXray` and
gains `fcore.Fcore`; file names stay `libXray.aar` / `libXray-sources.jar`.
"""

import os
import subprocess

LIBXRAY_PACKAGE = "github.com/xtls/libxray"
FCORE_PACKAGE = "github.com/goldensailshk-ship-it/freedoomvpn-app/fcore"


def android_bind_command(output: str, api: int) -> list[str]:
    """The same flags as libXray's Android builder, plus the fcore package."""
    extldflags = "-Wl,-z,max-page-size=16384"
    if api >= 28:
        extldflags += ",--pack-dyn-relocs=relr,--use-android-relr-tags"
    elif api >= 23:
        extldflags += ",--pack-dyn-relocs=android"
    return [
        "gomobile",
        "bind",
        "-target",
        "android",
        "-androidapi",
        str(api),
        "-trimpath",
        "-ldflags=-checklinkname=0 -s -w -buildid= " f"-extldflags={extldflags}",
        "-o",
        output,
        LIBXRAY_PACKAGE,
        FCORE_PACKAGE,
    ]


def build_android(root_dir: str, lib_dir: str) -> None:
    """Replaces lib_dir/libXray.aar with the libXray + fcore binding."""
    fcore_dir = os.path.join(root_dir, "fcore")
    api = int(os.environ.get("LIBXRAY_ANDROID_API") or 24)
    output = os.path.join(lib_dir, "libXray.aar")
    for name in ("libXray.aar", "libXray-sources.jar"):
        path = os.path.join(lib_dir, name)
        if os.path.exists(path):
            os.remove(path)
    command = android_bind_command(output, api)
    print(command)
    result = subprocess.run(command, cwd=fcore_dir)
    if result.returncode != 0:
        raise RuntimeError("fcore gomobile bind failed")
    for name in ("libXray.aar", "libXray-sources.jar"):
        if not os.path.isfile(os.path.join(lib_dir, name)):
            raise FileNotFoundError(f"fcore bind did not produce {name}")
