"""Run spatial editor gates sequentially. Riela commands report failures as JSON."""
import json
import os
from pathlib import Path
import re
import subprocess
import sys

from raven_workflow import scratch_run


ROOT = Path(__file__).resolve().parents[1]
WORKFLOWS = ("space-core", "space-editor", "space-paint")


def command(args, env, timeout):
    try:
        result = subprocess.run([sys.executable, "-B", *args], cwd=ROOT, env=env,
                                text=True, capture_output=True, check=True, timeout=timeout)
    except subprocess.CalledProcessError as error:
        print(error.stdout, error.stderr, file=sys.stderr)
        raise
    print(result.stderr, file=sys.stderr, end="", flush=True)
    print(result.stdout, end="", flush=True)
    return result


def run_gate(workflow, phase, env):
    expected = ROOT / ".raven" / f"{workflow}-{phase}.log"
    # Preserve previous evidence while requiring this invocation to write its own.
    if expected.is_symlink():
        raise ValueError("unexpected log symlink")
    before = expected.stat() if expected.is_file() else None
    args = [f".riela/workflows/{workflow}/verify.py"]
    if phase == "prove":
        args.append("--prove")
    report = json.loads(command(args, env, 21600).stdout)
    if not isinstance(report, dict) or report.get("passed") is not True:
        raise ValueError(f"{workflow} {phase} failed")
    log = report.get("log")
    if not isinstance(log, str) or not log or not expected.is_file() or expected.is_symlink():
        raise ValueError(f"{workflow} {phase} missing evidence")
    current = expected.stat()
    if not current.st_size or (before and before.st_ino == current.st_ino
                                and before.st_mtime_ns == current.st_mtime_ns):
        raise ValueError(f"{workflow} {phase} empty or stale evidence")
    actual = ROOT / log
    if not actual.is_file() or not actual.samefile(expected):
        raise ValueError(f"{workflow} {phase} wrong evidence")


def main():
    with scratch_run() as scratch:
        env = dict(os.environ, TMPDIR=scratch, TMP=scratch, TEMP=scratch, MISE_JOBS="1")
        for workflow in WORKFLOWS:
            result = command([f".riela/workflows/{workflow}/test_verify.py"], env, 180)
            if not re.search(r"^Ran [1-9]\d* tests? in ", result.stderr, re.M):
                raise ValueError(f"{workflow} admission tests did not run")
            for phase in ("prove", "verify"):
                run_gate(workflow, phase, env)


if __name__ == "__main__":
    main()
