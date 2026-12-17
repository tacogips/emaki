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
    Path(".raven").mkdir(exist_ok=True)
    source = Path(__file__).resolve()
    with tempfile.TemporaryDirectory(dir=".raven") as directory:
        root = Path(directory).resolve()
        verify = root / ".riela" / "workflows" / source.parent.name / "verify.py"
        verify.parent.mkdir(parents=True)
        shutil.copyfile(source.with_name("verify.py"), verify)
        previous = Path.cwd()
        os.chdir(root)
        try:
            for case in ("valid", "external_root", "deadline", "command_timeout", "build", "proof", "vectors", "exit", "regression", "stale", "empty", "duplicate", "missing", "skip", "outside", "old", "linked", "redirect", "rewrite"):
                if case == "external_root":
                    target = root / "external builds"
                    (root / ".raven").rename(target)
                    (root / ".raven").symlink_to(target, target_is_directory=True)
                calls = []

                def now():
                    # Consume the shared allowance in four commands. A fresh
                    # manifest must not authorize a fifth invocation afterwards.
                    return len(calls) * 6200 if case == "deadline" else 0

                def run(command, *, env, **kwargs):
                    assert kwargs["timeout"] == min(8200, 24600 - now())
                    calls.append(command)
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
                    if case == "command_timeout" and len(calls) == 4:
                        raise subprocess.TimeoutExpired(command, kwargs["timeout"])
                    fail_at = {"build": 1, "proof": 2, "vectors": 3, "exit": 4, "regression": 5}.get(case)
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at))

                output = io.StringIO()
                with patch("time.monotonic", now), patch("subprocess.run", run), contextlib.redirect_stdout(output):
                    runpy.run_path(str(verify), run_name="__main__")
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['mise', 'exec', '--', 'python', '-B', 'odin/editor_video/verify_proofs.py'], ['mise', 'exec', '--', 'python', '-B', 'odin/editor_video/verify_vectors.py'], ['mise', 'exec', '--', 'python', '-B', 'odin/editor_video/check.py'], ['mise', 'exec', '--', 'python', '-B', 'odin/editor_video/check.py', '--unchanged-regressions']]
                limit = 1 if case == "build" else 2 if case == "proof" else 3 if case == "vectors" else 5 if case in ("valid", "external_root", "regression") else 4
                if gate["passed"] is not (case in ("valid", "external_root")) or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
