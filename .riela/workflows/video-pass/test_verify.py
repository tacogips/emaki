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
    subprocess.run(["mise", "run", "builds:prepare"], check=True)
    source = Path(__file__).resolve()
    home = subprocess.check_output(["bin/raven", "home"], text=True).strip()
    with tempfile.TemporaryDirectory(dir=home) as directory:
        root = Path(directory).resolve()
        verify = root / ".riela" / "workflows" / source.parent.name / "verify.py"
        verify.parent.mkdir(parents=True)
        shutil.copyfile(source.with_name("verify.py"), verify)
        (root / "scripts").mkdir()
        # The helper and what it imports; nothing else of the checkout is visible to the fixture.
        for helper in ("raven_workflow.py", "check_jobs.py", "odin_paths.py", "raven_home.py"):
            shutil.copyfile(Path("scripts") / helper, root / "scripts" / helper)
        external = root / "external builds"
        external.mkdir()
        (root / "mock-output").symlink_to(external, target_is_directory=True)
        previous = Path.cwd()
        os.chdir(root)
        try:
            for case in ("valid", "home-mismatch", "build", "exit", "regression", "stale", "empty", "duplicate", "missing", "skip", "outside", "old", "linked", "redirect", "rewrite"):
                calls = []

                def run(command, *, env=None, **kwargs):
                    if command == ["mise", "run", "builds:prepare"]:
                        return subprocess.CompletedProcess(command, 0)
                    if Path(command[0]).name == "raven" and command[1:2] == ["home"]:
                        home = root if case == "home-mismatch" and "--project" not in command else external
                        return subprocess.CompletedProcess(command, 0, str(home) + "\n")
                    calls.append(["raven", *command[1:]] if Path(command[0]).name == "raven" else command)
                    if "EMAKI_VIDEO_PASS_EVIDENCE" in env and case != "stale":
                        base = Path(env["EMAKI_VIDEO_PASS_EVIDENCE"])
                        assert base.parent == external
                        groups = "lean vectors quint replay debug speed deps native mutations editor"
                        stages = {g: g + ".log" for g in groups.split()}
                        for log in stages.values():
                            (base / log).write_text("finished")
                        if case == "old":
                            os.utime(base / "lean.log", (1, 1))
                        if case == "linked":
                            os.link(base / "lean.log", base / "alias")
                        if case == "redirect":
                            (base / "inside").symlink_to(".", target_is_directory=True)
                            stages["lean"] = "inside/lean.log"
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
                        if case == "rewrite":
                            future = (base / "manifest.json").stat().st_mtime_ns + 1000000000
                            os.utime(base / "lean.log", ns=(future, future))
                    fail_at = {"build": 1, "exit": 2, "regression": 3}.get(case)
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at))

                output = io.StringIO()
                with patch("subprocess.run", run), contextlib.redirect_stdout(output):
                    runpy.run_path(str(verify), run_name="__main__")
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['mise', 'exec', '--', 'python', '-B', 'odin/video_pass/check.py'], ['mise', 'run', 'verify:video-region', ':::', 'test:rich-editor', ':::', 'test:rich-paint']]
                limit = 1 if case in ("build", "home-mismatch") else 3 if case in ("valid", "regression") else 2
                if gate["passed"] is not (case == "valid") or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
