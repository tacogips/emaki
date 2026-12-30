"""Run standalone spatial and playback gates without modifying Riela evidence."""
import argparse
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import tempfile

from raven_workflow import prepare_raven, scratch_run

import raven_home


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


def stage(workflow, base, prove):
    # Run each verifier in a separate process. They import package-specific helpers.
    home = (raven_home.active_dir(ROOT)).resolve(strict=True)
    if (base.parent != home or base.is_symlink() or not base.is_dir()
            or not base.name.startswith("standalone-")):
        raise ValueError("invalid standalone evidence directory")
    verify = runpy.run_path(str(ROOT / ".riela/workflows" / workflow / "verify.py"))["verify"]
    phase = "prove" if prove else "verify"
    path = base / f"{workflow}-{phase}.log"
    with path.open("x") as log:
        try:
            verify(base, log, prove)
        except Exception as error:
            print("FAIL", error, file=log)
            raise
    print(json.dumps({"passed": True, "log": str(path)}))


def run_gate(workflow, phase, env, base):
    expected = base / f"{workflow}-{phase}.log"
    # Preserve previous evidence while requiring this invocation to write its own.
    if expected.is_symlink():
        raise ValueError("unexpected log symlink")
    before = expected.stat() if expected.is_file() else None
    args = ["scripts/verify_space.py", "--stage", workflow, "--base", str(base)]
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


def main(workflows=WORKFLOWS):
    home, _ = prepare_raven()
    if not home.samefile(raven_home.active_dir(ROOT)):
        raise ValueError("Raven home mismatch")
    base = Path(tempfile.mkdtemp(prefix="standalone-", dir=home))
    print(f"Evidence {base}", flush=True)
    with scratch_run() as scratch:
        env = dict(os.environ, TMPDIR=scratch, TMP=scratch, TEMP=scratch, MISE_JOBS="1")
        for workflow in workflows:
            result = command([f".riela/workflows/{workflow}/test_verify.py"], env, 180)
            if not re.search(r"^Ran [1-9]\d* tests? in ", result.stderr, re.M):
                raise ValueError(f"{workflow} admission tests did not run")
            for phase in ("prove", "verify"):
                run_gate(workflow, phase, env, base)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(allow_abbrev=False)
    parser.add_argument("--reader", action="store_true")
    parser.add_argument("--stage", choices=(*WORKFLOWS, "reader-interrupt"))
    parser.add_argument("--base", type=Path)
    parser.add_argument("--prove", action="store_true")
    args = parser.parse_args()
    if args.stage:
        if args.reader or args.base is None:
            parser.error("stage requires --base and excludes --reader")
        stage(args.stage, args.base, args.prove)
    elif args.base or args.prove:
        parser.error("--base and --prove require --stage")
    else:
        main(("reader-interrupt",) if args.reader else WORKFLOWS)
