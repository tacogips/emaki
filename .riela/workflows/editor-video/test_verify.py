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
            for case in ("valid", "bad_home", "build", "proof", "vectors", "exit", "regression", "stale", "empty", "duplicate", "missing", "skip", "outside", "old", "linked", "redirect", "rewrite"):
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
                    if "EMAKI_EDITOR_VIDEO_EVIDENCE" in env and case != "stale":
                        base = Path(env["EMAKI_EDITOR_VIDEO_EVIDENCE"])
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
                    fail_at = {"build": 1, "proof": 2, "vectors": 3, "exit": 4, "regression": 5}.get(case)
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at))

                output = io.StringIO()
                with patch("subprocess.run", run), contextlib.redirect_stdout(output):
                    try:
                        runpy.run_path(str(verify), run_name="__main__")
                    except SystemExit as exc:
                        if exc.code != 0 or case not in ("build", "bad_home"):
                            raise
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['mise', 'exec', '--', 'python', '-B', 'odin/editor_video/verify_proofs.py'], ['mise', 'exec', '--', 'python', '-B', 'odin/editor_video/verify_vectors.py'], ['mise', 'exec', '--', 'python', '-B', 'odin/editor_video/check.py'], ['mise', 'run', 'verify:video-region', ':::', 'test:rich-editor']]
                limit = 1 if case in ("build", "bad_home") else 2 if case == "proof" else 3 if case == "vectors" else 5 if case in ("valid", "regression") else 4
                if gate["passed"] is not (case == "valid") or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
