"""Run the real verifier with isolated command results and fresh or invalid evidence."""
import contextlib
import io
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import tempfile
import sys
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from unittest.mock import patch

import check_modes

OFF_CASES = ("off", "off_silent", "off_claimed")


def main():
    source = Path(__file__).resolve()
    scripts = source.parents[3] / "scripts"
    scratch = subprocess.check_output(["python3", "-B", str(scripts / "odin_paths.py")], text=True).strip()
    with tempfile.TemporaryDirectory(dir=scratch, prefix="run.") as directory:
        root = Path(directory).resolve()
        verify = root / ".riela" / "workflows" / source.parent.name / "verify.py"
        (root / "scripts").symlink_to(scripts, target_is_directory=True)
        verify.parent.mkdir(parents=True)
        shutil.copyfile(source.with_name("verify.py"), verify)
        previous = Path.cwd()
        os.chdir(root)
        try:
            for case in ("valid", *OFF_CASES, "bad_home", "linked", "build", "exit", "regression", "stale", "empty", "duplicate", "missing", "skip", "outside"):
                if case == "linked":
                    target = root / "external builds"
                    (root / "mock-output").rename(target)
                    (root / "mock-output").symlink_to(target, target_is_directory=True)
                calls = []

                def run(command, *, env, **kwargs):
                    if Path(command[0]).name == "raven" and command[1:2] == ["home"]:
                        value = "relative" if case == "bad_home" else str((root / "mock-output").resolve())
                        return subprocess.CompletedProcess(command, 0, stdout=value + "\n")
                    if not calls:
                        if case == "valid" and (root / "mock-output").exists():
                            raise AssertionError("created local storage before the build")
                        (root / "mock-output").mkdir(exist_ok=True)
                    calls.append(["raven", *command[1:]] if Path(command[0]).name == "raven" else command)
                    if "CATALOG_REPLAY_EVIDENCE" in env and case != "stale":
                        base = Path(env["CATALOG_REPLAY_EVIDENCE"])
                        groups = "lean witnesses random replay worker vetted closure mutations"
                        groups = groups.split()
                        if case in ("off", "off_silent"):
                            groups = [g for g in groups if g != "mutations"]
                        skipped = {"skip": ["native"], "off": ["mutations"],
                                   "off_claimed": ["mutations"]}.get(case, [])
                        stages = {g: g + ".log" for g in groups}
                        for log in stages.values():
                            (base / log).write_text("finished")
                        if case == "outside":
                            (base.parent / "outside").write_text("not in this run")
                            stages["lean"] = "../outside"
                        if case == "empty":
                            (base / "lean.log").write_text("")
                        if case == "duplicate":
                            stages["lean"] = stages["worker"]
                        if case == "missing":
                            del stages["lean"]
                        (base / "manifest.json").write_text(json.dumps({
                            "complete": True, "failures": [], "stages": stages,
                            "skipped": skipped,
                        }))
                    fail_at = {"build": 1, "exit": 2, "regression": 3}.get(case)
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at))

                output = io.StringIO()
                environment = {check_modes.ENV: "", check_modes.CONTROLS_ENV: "" if case in OFF_CASES else "1"}
                with patch.dict(os.environ, environment), patch("subprocess.run", run), contextlib.redirect_stdout(output):
                    try:
                        runpy.run_path(str(verify), run_name="__main__")
                    except SystemExit as exc:
                        if exc.code != 0 or case not in ("build", "bad_home"):
                            raise
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['mise', 'exec', '--', 'python', '-B', 'tests/catalog-view/check.py', '--replay-only'], ['mise', 'run', 'test:pdf-reader', ':::', 'verify:packages']]
                limit = 1 if case in ("build", "bad_home") else 3 if case in ("off", "valid", "linked", "regression") else 2
                if gate["passed"] is not (case in ("off", "valid", "linked")) or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
