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
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
from raven_workflow import scratch_run
from unittest.mock import patch

import check_modes

OFF_CASES = ("off", "off_silent", "off_claimed")


def main():
    source = Path(__file__).resolve()
    with scratch_run() as directory:
        root = Path(directory).resolve()
        home = root / "external storage"
        home.mkdir()
        (root / "mock-output").symlink_to(home, target_is_directory=True)
        verify = root / ".riela" / "workflows" / source.parent.name / "verify.py"
        verify.parent.mkdir(parents=True)
        shutil.copyfile(source.with_name("verify.py"), verify)
        previous = Path.cwd()
        os.chdir(root)
        try:
            for case in (*OFF_CASES, "valid", "build", "foreign", "exit", "regression", "stale", "empty", "duplicate", "missing", "skip", "outside", "old", "linked", "redirect", "rewrite", "lost", "failed-command", "false-exit", "failed-stage", "empty-command"):
                calls = []

                def run(command, *, env, **kwargs):
                    if Path(command[0]).name == "raven" and "--project" in command:
                        assert command[1:] == ["home", "--project", root]
                        return subprocess.CompletedProcess(command, 0, str(home) + "\n", "")
                    calls.append(["raven", *command[1:]] if Path(command[0]).name == "raven" else command)
                    if Path(command[0]).name == "raven" and command[1:2] == ["home"]:
                        where = root if case == "foreign" else home
                        return subprocess.CompletedProcess(command, 0, str(where) + "\n", "")
                    if "EMAKI_VIM_STATUS_EVIDENCE" in env and case != "stale":
                        base = Path(env["EMAKI_VIM_STATUS_EVIDENCE"])
                        assert base.parent == home
                        groups = "lean vectors quint replay debug speed deps native mutations editor"
                        groups = groups.split()
                        if case in OFF_CASES:
                            groups.remove("speed")
                        if case in ("off", "off_silent"):
                            groups = [g for g in groups if g != "mutations"]
                        skipped = {"skip": ["native"], "off": ["mutations"],
                                   "off_claimed": ["mutations"]}.get(case, [])
                        stages = {g: g + ".log" for g in groups}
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
                        statuses = dict.fromkeys(groups, 0)
                        commands = {g: [["test", g]] for g in groups}
                        exits = {g: [0] for g in groups}
                        if case == "lost":
                            exits["native"] = []
                        if case == "failed-command":
                            exits["native"] = [124]
                        if case == "false-exit":
                            exits["lean"] = [False]
                        if case == "failed-stage":
                            statuses["quint"] = 1
                        if case == "empty-command":
                            commands["editor"] = [[]]
                        (base / "manifest.json").write_text(json.dumps({
                            "statuses": statuses, "commands": commands, "command_statuses": exits,
                            "complete": True, "failures": [], "stages": stages,
                            "skipped": skipped,
                        }))
                        if case == "rewrite":
                            future = (base / "manifest.json").stat().st_mtime_ns + 1000000000
                            os.utime(base / "lean.log", ns=(future, future))
                    fail_at = {"build": 1, "exit": 3, "regression": 4}.get(case)
                    return subprocess.CompletedProcess(command, int(len(calls) == fail_at))

                output = io.StringIO()
                mode = "" if case in OFF_CASES else "1"
                environment = {check_modes.ENV: mode, check_modes.CONTROLS_ENV: mode}
                with patch.dict(os.environ, environment), patch("subprocess.run", run), contextlib.redirect_stdout(output):
                    try:
                        runpy.run_path(str(verify), run_name="__main__")
                    except SystemExit as exc:
                        if exc.code != 0 or case not in ("build", "foreign"):
                            raise
                gate = json.loads(output.getvalue())
                expected = [['mise', 'run', 'build:port-raven'], ['raven', 'home'], ['mise', 'exec', '--', 'python', '-B', 'odin/vim_status/check.py'], ['mise', 'run', 'test:vim-route', ':::', 'test:mac', ':::', 'test:metalview', ':::', 'verify:packages', ':::', 'smoke:mac', ':::', 'smoke:mac-vim', ':::', 'smoke:mac-hop']]
                limit = 1 if case == "build" else 2 if case == "foreign" else 4 if case in ("off", "valid", "regression") else 3
                if gate["passed"] is not (case in ("off", "valid")) or calls != expected[:limit]:
                    raise AssertionError((case, calls, gate))
                print(case, gate["passed"])
        finally:
            os.chdir(previous)


if __name__ == "__main__":
    main()
