"""Run spatial editor gates sequentially. Riela commands report failures as JSON."""
import json
import os
from pathlib import Path
import subprocess
import sys

from raven_workflow import scratch_run


WORKFLOWS = ("space-core", "space-editor", "space-paint")


def run_gate(workflow, phase, env):
    script = Path(".riela/workflows") / workflow / "verify.py"
    command = [sys.executable, "-B", str(script)]
    if phase == "prove":
        command.append("--prove")
    result = subprocess.run(command, env=env, text=True, stdout=subprocess.PIPE, check=True)
    print(workflow, phase, result.stdout.strip(), flush=True)
    report = json.loads(result.stdout)
    if not isinstance(report, dict) or report.get("passed") is not True:
        raise ValueError(f"{workflow} {phase} failed")
    log = Path(report["log"])
    expected = Path(".raven") / f"{workflow}-{phase}.log"
    if not log.is_file() or not log.samefile(expected) or not log.stat().st_size:
        raise ValueError(f"{workflow} {phase} missing evidence")


def main():
    with scratch_run() as scratch:
        env = dict(os.environ, TMPDIR=scratch, TMP=scratch, TEMP=scratch, MISE_JOBS="1")
        for workflow in WORKFLOWS:
            directory = f".riela/workflows/{workflow}"
            subprocess.run([sys.executable, "-B", "-m", "unittest", "discover", "-s", directory,
                            "-p", "test_verify.py"], check=True, env=env)
            for phase in ("prove", "verify"):
                run_gate(workflow, phase, env)


if __name__ == "__main__":
    main()
