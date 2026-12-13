#!/usr/bin/env python3
"""Runs checks and writes a Markdown report for the `ci-reports` branch.

Used by .github/workflows/dev-toolchain.yml. Each check runs even if an
earlier one failed; the report has the status and the tail of each output.

Usage: report.py <report.md> <title> -- <name>::<shell command> [...]
"""

import subprocess
import sys
import time

TAIL = 150


def main() -> int:
    if len(sys.argv) < 4 or sys.argv[3] != "--":
        print(__doc__)
        return 2
    path, title, checks = sys.argv[1], sys.argv[2], sys.argv[4:]
    lines = [f"# {title}", ""]
    failed = []
    details = []
    for check in checks:
        name, _, command = check.partition("::")
        started = time.monotonic()
        result = subprocess.run(
            ["bash", "-o", "pipefail", "-c", command],
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            text=True,
            errors="replace",
        )
        seconds = int(time.monotonic() - started)
        ok = result.returncode == 0
        if not ok:
            failed.append(name)
        lines.append(f"- {'OK' if ok else 'FAIL'} — {name} ({seconds} s, exit {result.returncode})")
        output = result.stdout.splitlines()
        details += [f"## {name}: {'OK' if ok else 'FAIL'}", "", "```"]
        details += output[-TAIL:] if not ok else output[-20:]
        details += ["```", ""]
        print(f"== {name}: {'OK' if ok else 'FAIL'}", flush=True)
        print("\n".join(output[-TAIL:]), flush=True)
    lines += ["", f"ИТОГ: {'OK' if not failed else 'ОШИБКА — ' + ', '.join(failed)}", ""]
    with open(path, "w", encoding="utf-8") as report:
        report.write("\n".join(lines + details) + "\n")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
