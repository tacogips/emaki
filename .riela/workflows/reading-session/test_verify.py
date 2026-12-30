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
from unittest.mock import patch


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
            for case in ("valid", "bad_home", "linked", "build", "exit", "regression", "stale", "empty", "duplicate", "missing", "skip", "outside"):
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
                    if "READING_SESSION_EVIDENCE" in env and case != "stale":
                        base = Path(env["READING_SESSION_EVIDENCE"])
                        groups = "lean vectors quint replay debug speed consumer native mutations"
                        stages = {g: g + ".log" for g in groups.split()}
                        for log in stages.values():
                            (base / log).write_text("finished")
                        if case == "outside":
                            (base.parent / "outside").write_text("not in this run")
                            stages["lean"] = "../outside"
                        if case == "empty":
                            (base / "lean.log").write_text("")
                        if case == "duplicate":
                            stages["lean"] = stages["native"]
                        if case == "missing":
                            del stages["lean"]
                        (base / "manifest.json").write_text(json.dumps({
                            "complete": True, "failures": [], "stages": stages,
                            "skipped": ["native"] if case == "skip" else [],
                        }))
                    fail_at = {"build": 1, "exit": 2, "regression": 3}.get(case)
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at))

                output = io.StringIO()
                with patch.dict(os.environ, {"ODIN_CHECK_RELEASE": "1"}), patch("subprocess.run", run), \
                        contextlib.redirect_stdout(output):
                    try:
                        runpy.run_path(str(verify), run_name="__main__")
                    except SystemExit as exc:
                        if exc.code != 0 or case not in ("build", "bad_home"):
                            raise
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['mise', 'exec', '--', 'python', '-B', 'tests/reading_session/check.py'], ['mise', 'run', 'test:rich-editor', ':::', 'verify:packages']]
                limit = 1 if case in ("build", "bad_home") else 3 if case in ("valid", "linked", "regression") else 2
                if gate["passed"] is not (case in ("valid", "linked")) or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
