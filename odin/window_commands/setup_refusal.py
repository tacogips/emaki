"""Refuse the first and second fixture opens of every window command test in turn.

Usage: setup_refusal.py TEST_BINARY. A test that loses its fixture must report that setup
failure alone: no crash, no other assertion, no leak and no bad free. The normal test run
covers the retry.
"""
import os
from pathlib import Path
import re
import subprocess
import sys

TIMEOUT = 1800
PACKAGE = "emaki_window_commands"


def tests():
    for path in sorted(Path(__file__).parent.glob("*_test.odin")):
        yield from re.findall(r"@\(test\)\s*(\w+) :: proc", path.read_text())


def main():
    binary = str(Path(sys.argv[1]).resolve())
    failures, refused = [], 0
    for name in tests():
        for k in (1, 2):
            for at in (1, 2):
                env = dict(os.environ, WINDOW_COMMANDS_REFUSE_OPEN=f"{k},{at}")
                run = subprocess.run([binary, f"-tests:{PACKAGE}.{name}"], env=env, capture_output=True,
                                     text=True, errors="replace", timeout=TIMEOUT)
                output = run.stdout + run.stderr
                # The runner repeats a failed test's memory totals at the same level; "+++" lines
                # below them are the leaks and bad frees checked here.
                errors = [line for line in output.splitlines()
                          if line.startswith(("[ERROR]", "[FATAL]")) and not re.search(r"> :: \S+$", line)]
                if run.returncode == 0 and not errors:
                    continue  # the test opens fewer fixtures than k
                refused += 1
                alone = errors and all(":open()] open" in line for line in errors)
                if run.returncode != 1 or not alone or "+++ " in output:
                    failures.append(f"{name} open {k} allocation {at}: exit {run.returncode}\n" + "\n".join(errors[:4]))
    print(f"setup refusal: {refused} refused runs, {len(failures)} failures")
    if refused == 0:
        sys.exit("no setup was refused: the control is not wired")
    if failures:
        sys.exit("\n".join(failures))


if __name__ == "__main__":
    main()
