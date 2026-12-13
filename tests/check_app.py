#!/usr/bin/env python3
"""FreedoomVPN app self-check (project convention: last line "ИТОГ: ...").

Runs the Python suites that need no Flutter: build scripts and the mock API.
Flutter tests (`flutter test`) and the APK build run in GitHub Actions
(workflows Validate and Build).

Run from the repository root: python3 tests/check_app.py
"""

import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

SUITES = [
    ("Скрипты сборки", ROOT / "build_scripts", ["-m", "unittest", "discover", "-s", "tests", "-p", "test_*.py"]),
    ("Заглушка API", ROOT / "tools/mock_api", ["-m", "unittest", "discover", "-p", "test_*.py"]),
]


def main() -> int:
    failed = []
    for name, cwd, args in SUITES:
        print(f"== {name}", flush=True)
        result = subprocess.run([sys.executable, *args], cwd=cwd)
        if result.returncode != 0:
            failed.append(name)
    if failed:
        print("ИТОГ: ОШИБКА — " + ", ".join(failed))
        return 1
    print(f"ИТОГ: OK — {len(SUITES)} набора тестов прошли")
    return 0


if __name__ == "__main__":
    sys.exit(main())
