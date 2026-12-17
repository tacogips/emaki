#!/usr/bin/env python3
"""Run available widget checks and fail closed while required stages are missing."""
import os
from pathlib import Path
import shlex
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
MISSING = ("lean", "vectors", "quint", "replay", "deps", "native", "mutations", "benchmark")


def run_stage(name, commands, evidence, env=None):
    log = evidence / (name + ".log")
    ok = True
    with log.open("x", encoding="utf-8") as out:
        out.write(f"cwd: {ROOT}\nlog: {log}\n")
        for command in commands:
            out.write(f"command: {shlex.join(command)}\n")
            out.flush()
            try:
                result = subprocess.run(command, cwd=ROOT, stdout=out, stderr=subprocess.STDOUT,
                                        timeout=300, check=False, env=env)
                status = result.returncode
            except subprocess.TimeoutExpired:
                out.write("command timed out after 300 seconds\n")
                status = 124
            except OSError as error:
                out.write(f"command could not start: {error}\n")
                status = 127
            out.write(f"exit status: {status}\n")
            out.flush()
            if status:
                print(f"FAIL: {name}: exit {status}: {shlex.join(command)} (log: {log})", file=sys.stderr)
            ok = ok and status == 0
    return ok


def main():
    value = os.environ.get("RIELA_WIDGET_EVIDENCE")
    if not value:
        print("FAIL: RIELA_WIDGET_EVIDENCE is required", file=sys.stderr)
        return 1
    path = Path(value)
    if not path.is_absolute() or path.is_symlink() or not path.is_dir():
        print("FAIL: evidence must be an existing absolute directory", file=sys.stderr)
        return 1
    try:
        if any(path.iterdir()):
            print("FAIL: evidence directory must be empty", file=sys.stderr)
            return 1
        failures = []
        # These commands validate the existing mathematical model, but the Lean
        # stage is still incomplete until the approved oracle and proofs exist.
        lean_env = dict(os.environ, RAVEN_LEAN_SRC="odin/widgets/proofs",
                        RAVEN_LEAN_OLEAN=str(path / "lean-olean"))
        lean_commands = [
            ["mise", "exec", "--", ".raven/raven", "lean", "prove", "odin/widgets/proofs/Verified.lean"],
            ["mise", "exec", "--", ".raven/raven", "lean", "audit", "odin/widgets/proofs/Verified.lean"],
        ]
        if not run_stage("lean-partial", lean_commands, path, lean_env):
            failures.append("lean-partial")
        # This scan is only one part of the dependency and public API audit.
        # Keep it runnable even though the remaining dependency probes are absent.
        if not run_stage("deps-partial", [["mise", "exec", "--", "python", "-B",
                                          "tests/gpu_boundary.py"],
                                         ["mise", "exec", "--", "python", "-B",
                                          "odin/widgets/test_directives.py"]], path):
            failures.append("deps-partial")
        for name, mode in (("debug", "-debug"), ("speed", "-o:speed")):
            common = ["mise", "exec", "--", "odin"]
            commands = [
                common + ["test", "odin/widgets", mode, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{path / (name + '-tests') }"],
                common + ["test", "odin/widgets/paint", mode, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{path / (name + '-paint-tests') }"],
                common + ["run", "odin/widgets/example", mode, "-collection:emaki=odin", f"-out:{path / (name + '-example') }"],
            ]
            if not run_stage(name, commands, path):
                failures.append(name)
        if failures:
            print("FAIL: stages failed: " + ", ".join(failures), file=sys.stderr)
        print("FAIL: missing required stages: " + ", ".join(MISSING), file=sys.stderr)
        print("FAIL: verification incomplete; no manifest written", file=sys.stderr)
        return 1
    except OSError as error:
        print(f"FAIL: cannot access evidence directory or log: {error}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
