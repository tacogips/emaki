"""Run the real verifier with isolated command results and fresh or invalid evidence."""
import contextlib
import io
import json
import os
from pathlib import Path
import runpy
import shutil
import subprocess
import sys
import tempfile
from unittest.mock import patch

OFF_CASES = ("off", "off_silent", "off_claimed")

# Written out here, not taken from the validator under test.
DEFAULT_STAGES = "lean vectors quint replay debug deps native mutations".split()
RELEASE_STAGES = DEFAULT_STAGES + ["speed", "benchmark"]
# The release manifests are synthetic: no optimized stage runs for this test.
RELEASE_CASES = ("release", "release_no_speed", "release_no_benchmark", "release_default")
PASSING = ("off", "valid", "linked", "release")
# The shared floor, written out: a 1,799 s limit is refused, and each child gets its own budget.
SHARED = 1800
# build, home, checker, regression.
BUDGETS = [SHARED, SHARED, 5700, 7800]
NESTED = "nested run timed out after 7 seconds"
# The child that never finishes, by case: build, home probe, checker and regression.
EXPIRED = {"expired_build": 1, "expired_home": 0, "expired_check": 2, "expired_regression": 3}


SETUP_FAILURES = ("build", "bad_home", "expired_build", "expired_home")


def main():
    source = Path(__file__).resolve()
    scripts = source.parents[3] / "scripts"
    sys.path.insert(0, str(scripts))
    import check_modes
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
            for case in ("valid", *OFF_CASES, "bad_home", "linked", "build", "exit", "regression", "rejected", "invalid", "nonbool", "stale", "empty", "duplicate", "missing", "skip", "outside", "extra", "substitute", "hardlink",
                         "default_release", "nested", "nested_passed", *EXPIRED, *RELEASE_CASES):
                if case == "linked":
                    target = root / "external builds"
                    (root / "mock-output").rename(target)
                    (root / "mock-output").symlink_to(target, target_is_directory=True)
                calls, limits = [], []

                def run(command, *, env, timeout=None, **kwargs):
                    if timeout is None:
                        raise AssertionError(("unbounded child", command))
                    home = Path(command[0]).name == "raven" and command[1:2] == ["home"]
                    limits.append(timeout)
                    if timeout < SHARED or (home and case == "expired_home") or (
                            not home and EXPIRED.get(case) == len(calls) + 1):
                        if not home:
                            calls.append(["raven", *command[1:]] if Path(command[0]).name == "raven" else command)
                        raise subprocess.TimeoutExpired(command, timeout)
                    if home:
                        value = "relative" if case == "bad_home" else str((root / "mock-output").resolve())
                        return subprocess.CompletedProcess(command, 0, stdout=value + "\n")
                    if not calls:
                        if case == "valid" and (root / "mock-output").exists():
                            raise AssertionError("created local storage before the build")
                        (root / "mock-output").mkdir(exist_ok=True)
                    calls.append(["raven", *command[1:]] if Path(command[0]).name == "raven" else command)
                    if "RIELA_VIDEO_EVIDENCE" in env and case != "stale":
                        base = Path(env["RIELA_VIDEO_EVIDENCE"])
                        groups = RELEASE_STAGES if case.startswith("release") or case == "default_release" else DEFAULT_STAGES
                        if case == "release_default":
                            groups = DEFAULT_STAGES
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
                            "skipped": skipped,
                        }))
                    fail_at = {"build": 1, "exit": 2, "regression": 3}.get(case)
                    response = {"rejected": '{"passed":false}', "invalid": "not JSON",
                                "nonbool": '{"passed":1}',
                                "nested": json.dumps(dict(passed=False, incomplete=NESTED)),
                                "nested_passed": json.dumps(dict(passed=True, incomplete=NESTED))}.get(case, '{"passed":true}')
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at), stdout=response)

                output = io.StringIO()
                environment = {check_modes.ENV: "1" if case in RELEASE_CASES else "",
                               check_modes.CONTROLS_ENV: "" if case in OFF_CASES else "1"}
                with patch.dict(os.environ, environment), patch("subprocess.run", run), \
                        contextlib.redirect_stdout(output):
                    try:
                        runpy.run_path(str(verify), run_name="__main__")
                    except SystemExit as exc:
                        # A setup refusal exits 0; anywhere else it must not end the test as a success.
                        if exc.code != 0 or case not in SETUP_FAILURES:
                            raise AssertionError((case, "verifier stopped", output.getvalue())) from exc
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['mise', 'exec', '--', 'python', '-B', 'odin/video_source/region/check.py'], ['python3', '-B', '.riela/workflows/video-source/verify.py']]
                limit = 1 if case in SETUP_FAILURES else EXPIRED[case] if case in EXPIRED else 3 if case in (*PASSING, "regression", "rejected", "invalid", "nonbool", "nested", "nested_passed") else 2
                if gate["passed"] is not (case in PASSING) or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                # Setup asks for the build, then the home; a refused one stops there.
                if limits != BUDGETS[:len(limits)] or (case in PASSING and len(limits) != len(BUDGETS)):
                    raise AssertionError((case, "budgets", limits))
                if case in EXPIRED:
                    if "timed out" not in gate.get("incomplete", ""):
                        raise AssertionError((case, "expiry not reported as incomplete", gate))
                elif case.startswith("nested"):
                    if gate.get("incomplete") != NESTED:
                        raise AssertionError((case, "nested reason lost", gate))
                elif "incomplete" in gate:
                    raise AssertionError((case, "refusal reported as incomplete", gate))
                if case in ("build", "bad_home") and not gate.get("error"):
                    raise AssertionError((case, "refusal lost its diagnostic", gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
