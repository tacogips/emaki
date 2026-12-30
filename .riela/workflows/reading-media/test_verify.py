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
    home = subprocess.check_output(["bin/raven", "home"], text=True).rstrip("\n")
    source = Path(__file__).resolve()
    with tempfile.TemporaryDirectory(dir=home) as directory:
        root = Path(directory).resolve()
        verify = root / ".riela" / "workflows" / source.parent.name / "verify.py"
        verify.parent.mkdir(parents=True)
        (root / "scripts").symlink_to(source.parents[3] / "scripts", target_is_directory=True)
        shutil.copyfile(source.with_name("verify.py"), verify)
        previous = Path.cwd()
        os.chdir(root)
        try:
            for case in ("valid", "linked", "build", "home", "blank", "exit", "regression", "stale", "empty", "duplicate", "missing", "skip", "outside"):
                if case == "linked":
                    target = root / "external builds"
                    (root / "mock-output").rename(target)
                    (root / "mock-output").symlink_to(target, target_is_directory=True)
                calls = []

                def run(command, *, env, **kwargs):
                    calls.append(["raven", *command[1:]] if Path(command[0]).name == "raven" else command)
                    if command == ["mise", "run", "build:port-raven"]:
                        if case == "valid":
                            assert not (root / "mock-output").exists()
                            (root / "mock-output").mkdir()
                        return subprocess.CompletedProcess(command, int(case == "build"), "build")
                    if Path(command[0]).name == "raven" and command[1:2] == ["home"]:
                        return subprocess.CompletedProcess(command, int(case == "home"),
                            "" if case == "blank" else str((root / "mock-output").resolve()) + "\n")
                    if "READING_MEDIA_EVIDENCE" in env and case != "stale":
                        base = Path(env["READING_MEDIA_EVIDENCE"])
                        groups = "lean consumer debug speed native failures mutations"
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
                    fail_at = {"exit": 3, "regression": 4}.get(case)
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at))

                output = io.StringIO()
                with patch.dict(os.environ, {"ODIN_CHECK_RELEASE": "1"}), patch("subprocess.run", run), \
                        contextlib.redirect_stdout(output):
                    try:
                        runpy.run_path(str(verify), run_name="__main__")
                    except SystemExit as exit_status:
                        assert exit_status.code == 0
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['raven', 'home'], ['mise', 'exec', '--', 'python', '-B', 'tests/reading_media/check.py'], ['mise', 'run', 'test:rich-images', ':::', 'test:rich-editor', ':::', 'verify:packages']]
                limit = 1 if case == "build" else 2 if case in ("home", "blank") else 4 if case in ("valid", "linked", "regression") else 3
                if gate["passed"] is not (case in ("valid", "linked")) or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
