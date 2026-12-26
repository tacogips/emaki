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

# Written out here, not taken from the validator under test.
DEFAULT_STAGES = "lean vectors quint replay debug deps native mutations".split()
RELEASE_STAGES = DEFAULT_STAGES + ["speed", "benchmark"]
# The release manifests are synthetic: no optimized stage runs for this test.
RELEASE_CASES = ("release", "release_no_speed", "release_no_benchmark", "release_default")
PASSING = ("valid", "linked", "release")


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
            for case in ("valid", "bad_home", "linked", "build", "exit", "regression", "rejected", "invalid", "nonbool", "stale", "empty", "duplicate", "missing", "skip", "outside", "extra", "substitute", "hardlink",
                         "default_release", *RELEASE_CASES):
                if case == "linked":
                    target = root / "external builds"
                    (root / ".raven").rename(target)
                    (root / ".raven").symlink_to(target, target_is_directory=True)
                calls = []

                def run(command, *, env, **kwargs):
                    if command == [".raven/raven", "home"]:
                        value = "relative" if case == "bad_home" else str((root / ".raven").resolve())
                        return subprocess.CompletedProcess(command, 0, stdout=value + "\n")
                    if not calls:
                        if case == "valid" and (root / ".raven").exists():
                            raise AssertionError("created local storage before the build")
                        (root / ".raven").mkdir(exist_ok=True)
                    calls.append(command)
                    if "RIELA_VIDEO_EVIDENCE" in env and case != "stale":
                        base = Path(env["RIELA_VIDEO_EVIDENCE"])
                        groups = RELEASE_STAGES if case.startswith("release") or case == "default_release" else DEFAULT_STAGES
                        if case == "release_default":
                            groups = DEFAULT_STAGES
                        stages = {g: g + ".log" for g in groups}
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
                        if case == "release_no_speed":
                            del stages["speed"]
                        if case == "release_no_benchmark":
                            del stages["benchmark"]
                        if case in ("extra", "substitute"):
                            (base / "other.log").write_text("finished")
                            stages["other"] = "other.log"
                        if case == "substitute":
                            del stages["deps"]
                        if case == "hardlink":
                            (base / "lean.log").unlink()
                            os.link(base / "native.log", base / "lean.log")
                        (base / "manifest.json").write_text(json.dumps({
                            "complete": True, "failures": [], "stages": stages,
                            "skipped": ["native"] if case == "skip" else [],
                        }))
                    fail_at = {"build": 1, "exit": 2, "regression": 3}.get(case)
                    response = {"rejected": '{"passed":false}', "invalid": "not JSON",
                                "nonbool": '{"passed":1}'}.get(case, '{"passed":true}')
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at), stdout=response)

                output = io.StringIO()
                environment = {"ODIN_CHECK_RELEASE": "1" if case in RELEASE_CASES else ""}
                with patch.dict(os.environ, environment), patch("subprocess.run", run), contextlib.redirect_stdout(output):
                    try:
                        runpy.run_path(str(verify), run_name="__main__")
                    except SystemExit as exc:
                        if exc.code != 0 or case not in ("build", "bad_home"):
                            raise
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['mise', 'exec', '--', 'python', '-B', 'odin/video_source/region/check.py'], ['python3', '-B', '.riela/workflows/video-source/verify.py']]
                limit = 1 if case in ("build", "bad_home") else 3 if case in (*PASSING, "regression", "rejected", "invalid", "nonbool") else 2
                if gate["passed"] is not (case in PASSING) or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
