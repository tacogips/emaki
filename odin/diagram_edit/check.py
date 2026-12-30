"""Run every check for odin/diagram_edit from the repository root, in the foreground.

Usage: python odin/diagram_edit/check.py [STEP...]

Each step runs one argument-array subprocess, writes its complete combined output to
diagram-edit-<step>.log in the Raven output directory (command first, exit status last) and prints
"<step> exit=<n> log=<path>". Exits non-zero when any step failed. Nothing is downloaded,
committed or published; generated files stay under the Raven output directory.
"""

import glob
import os
import subprocess
import sys

from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import raven_home

RAVEN = str(raven_home.raven())
QNT = "odin/diagram_edit/reducer.qnt"
TRACE_DIR = str((raven_home.output_dir() / 'diagram-edit-traces'))
SEED = "0x0123456789abcdef"


def steps():
    return [
        ("odin-check", lambda: ["odin", "check", "odin/diagram_edit", "-no-entry-point", "-vet"]),
        ("odin-test", lambda: ["odin", "test", "odin/diagram_edit", "-vet", '-out:' + str((raven_home.output_dir() / 'diagram-edit-tests'))]),
        # -vet is scoped: the vendored raven/quint-odin package is not ours to vet.
        (
            "replay-build",
            lambda: [
                "odin", "build", "odin/diagram_edit/replay", "-vet",
                "-vet-packages:main,emaki_diagram_edit", '-out:' + str((raven_home.output_dir() / 'diagram-edit-replay')),
            ],
        ),
        ("lean", lambda: [RAVEN, "lean", "prove", "odin/diagram_edit/Reducer.lean"]),
        ("quint-typecheck", lambda: ["quint", "typecheck", QNT]),
        (
            "quint-run",
            lambda: [
                "quint", "run", QNT, "--main", "reducer", "--invariant", "safe",
                "--backend", "rust", "--max-samples", "200", "--n-traces", "50",
                "--max-steps", "12", "--seed", SEED,
                "--out-itf", f"{TRACE_DIR}/{{seq}}.itf.json", "--verbosity", "1",
            ],
        ),
        ("quint-witnesses", lambda: ["quint", "test", QNT, "--main", "reducer", "--match", "_run$"]),
        ("replay", lambda: [str((raven_home.output_dir() / 'diagram-edit-replay')), *sorted(glob.glob(f"{TRACE_DIR}/*.itf.json"))]),
    ]


def run_step(name, argv):
    log = f"{raven_home.output_dir()}/diagram-edit-{name}.log"
    with open(log, "w", encoding="utf-8") as out:
        out.write("$ " + " ".join(argv) + "\n")
        out.flush()
        try:
            code = subprocess.run(argv, stdout=out, stderr=subprocess.STDOUT, check=False).returncode
        except OSError as err:
            out.write(f"cannot start: {err}\n")
            code = 127
        out.write(f"\nexit status: {code}\n")
    print(f"{name} exit={code} log={log}", flush=True)
    return code


def main():
    os.makedirs(TRACE_DIR, exist_ok=True)
    table = dict(steps())
    wanted = sys.argv[1:] or [n for n, _ in steps()]
    for n in wanted:
        if n not in table:
            print(f"unknown step {n}", file=sys.stderr)
            return 2
    failed = 0
    for n in wanted:
        if run_step(n, table[n]()) != 0:
            failed += 1
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
