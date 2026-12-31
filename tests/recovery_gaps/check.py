"""Verify recovery in all workspace panes and directory creation in private homes."""
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs
import check_modes
import fault_controls

spec = importlib.util.spec_from_file_location("recovery_check", ROOT / "tests/recovery/check.py")
recovery = importlib.util.module_from_spec(spec)
spec.loader.exec_module(recovery)
plain_test = recovery.test

SUITES = {
    "guard": ("odin/recovery_host", "recovery_host", ()),
    "rich": ("odin/rich_editor", "rich_editor", ("content_stamp_counts_content_only",)),
    "diagram": ("odin/diagram_recovery", "diagram_recovery", ("label_is_work",)),
    "diagram-window": ("odin/diagram_window", "emaki_diagram_window", (
        "diagram_keeps_open_label", "diagram_restore_undo_and_redo",
    )),
    "workspace": ("odin/workspace_host", "emaki_workspace_host", (
        "restore_from_visible_rich", "restore_from_every_pane", "restore_keeps_newer_work",
        "restore_file_backed_code_after_edit", "restore_waits_for_the_disk", "restore_waits_for_input",
        "draw_refuses_foreign_body",
        "save_request_is_answered", "movie_insertion_is_no_work",
    )),
}
recovery.SUITES = SUITES

MUTATIONS = (
    ("paint-counter", "odin/rich_editor/dispatch.odin",
     "revision = rc.revision(&p.cmds),", "revision = p.generation,",
     "rich", "content_stamp_counts_content_only"),
    ("restore-over-own-work", "odin/recovery/keeper.odin",
     "return captured == current && (status == .Clean || status == .Kept)",
     "return captured == captured && current == current && status == status",
     "workspace", "restore_keeps_newer_work"),
    ("first-stroke-only", "odin/rich_editor/canvas.odin",
     "b.edits += 1\n\tif c.changed == 0 {", "if c.changed == 0 {\n\t\tb.edits += 1",
     "rich", "content_stamp_counts_content_only"),
    ("label-not-kept", "odin/diagram_input/work.odin",
     "if !c.draft.active do return .Ok", "if c.draft.active || !c.draft.active do return .Ok",
     "diagram", "label_is_work"),
    ("outside-home", "odin/recovery_host/host_darwin.odin",
     "return {base = string(resolved), below = USER_BELOW}, true",
     'return {base = fmt.tprintf("%s/Library/Application Support", string(resolved)), below = "Emaki/recovery"}, true',
     "guard", "user_folder_process"),
    ("save-silent", "odin/workspace_host/native.odin",
     "return handled || (save_chord(key, ev) && save_refused(ws))",
     "return handled",
     "workspace", "save_request_is_answered"),
)

HOME_BELOW = "Library/Application Support/Emaki/recovery"


def run_home(binary, root, case, *, fail=False):
    env = recovery.environment(root, case)
    home = Path(env["HOME"])
    target = home
    outside = root / "outside"
    if case in ("library-link", "support-link"):
        outside.mkdir(mode=0o700)
        if case == "library-link":
            (home / "Library").symlink_to(outside, target_is_directory=True)
        else:
            (home / "Library").mkdir(mode=0o700)
            (home / "Library/Application Support").symlink_to(outside, target_is_directory=True)
    elif case == "writable":
        (home / "Library").mkdir()
        (home / "Library").chmod(0o777)
    elif case == "missing":
        env.pop("HOME")
    elif case == "relative":
        env["HOME"] = "home"
    elif case == "linked-home":
        target = root / "real-home"
        home.rename(target)
        home.symlink_to(target, target_is_directory=True)

    test = "recovery_host.user_folder_process"
    output = recovery.run(
        ["/bin/sh", "-c", 'umask 0; exec "$@"', "sh", binary, f"-tests:{test}"],
        root / "run.log", env=env, cwd=root, expected=int(fail),
    )
    assert re.search(r"(?m)^Finished 1 test in ", output), root
    if fail:
        assert re.search(rf"(?m)^ - {re.escape(test)}\s+", output) and "Memory failure" not in output, root
    elif case in ("new", "linked-home"):
        path = target
        for part in Path(HOME_BELOW).parts:
            path /= part
            assert path.is_dir() and not path.is_symlink() and path.stat().st_mode & 0o777 == 0o700, path
        rows = recovery.read_records(target, HOME_BELOW)
        assert len(rows) == 1 and rows[0][1:] == (b"private", b""), root
    else:
        assert not (home / HOME_BELOW).exists(), root
        if case in ("missing", "relative"):
            assert not list(home.iterdir()), home
        if outside.exists():
            assert not list(outside.iterdir()), outside


def test(binary, label, names, out, **kwargs):
    if label == "guard" and names == ("user_folder_process",):
        run_home(binary, out, "new", fail=kwargs.get("fail", False))
    else:
        plain_test(binary, label, names, out, **kwargs)


recovery.test = test


def canvas_cases(binary, root):
    env = recovery.environment(root, "gap-canvas")
    prefix = SUITES["workspace"][1]
    log = root / "kill.log"
    with log.open("w") as stream, subprocess.Popen(
        [str(binary), f"-tests:{prefix}.canvas_recovery_process"], env=env, cwd=ROOT,
        stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT,
    ) as child:
        try:
            until = time.monotonic() + recovery.TIMEOUT
            while "RECOVERY_READY" not in log.read_text(errors="replace"):
                if child.poll() is not None or time.monotonic() >= until:
                    raise AssertionError(f"child never finished the stroke and label: {log}")
                time.sleep(0.01)
            time.sleep(2)
            child.kill()
            assert child.wait(timeout=recovery.TIMEOUT) == -signal.SIGKILL, log
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=recovery.TIMEOUT)
            print(f"{child.returncode} {log}", flush=True)
    recovery.home_empty(env)
    rows = recovery.read_records(root)
    by_kind = {meta["kind"]: body for meta, body, mark in rows if not mark}
    assert len(rows) == 2 and set(by_kind) == {"drawing", "diagram"}, root
    canvases = json.loads(by_kind["drawing"])["canvases"]
    assert len(canvases) == 1 and len(canvases[0]["shapes"]) == 4, root
    stroke = canvases[0]["shapes"][-1]["kind"]
    assert stroke["kind"] == "freehand", stroke
    points = stroke["points"]
    assert points[0] == {"x": 10, "y": 20} and points[-1] == {"x": 60, "y": 80}, points
    lines = [json.loads(line) for line in by_kind["diagram"].splitlines()]
    elements = [row for row in lines if row["k"] == "el"]
    assert len(elements) == 1 and elements[0]["labels"]["main"] == "Startabc123", lines

    env = recovery.environment(root / "restore")
    env["EMAKI_GAP_CANVAS_RECORDS"] = str(root)
    output = recovery.run([binary, f"-tests:{prefix}.restore_canvas_panes"], root / "restore" / "run.log", env=env)
    assert re.search(r"(?m)^Finished 1 test in ", output), root
    recovery.home_empty(env)


def home_cases(binary, root):
    for case in ("new", "library-link", "support-link", "writable", "missing", "relative", "linked-home"):
        run_home(binary, root / case, case)


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    requested = fault_controls.wanted("verify:recovery-gaps", [row[:3] for row in MUTATIONS])
    modes = check_modes.modes()
    with ThreadPoolExecutor(max_workers=min(3, check_jobs.workers())) as pool:
        for mode in modes:
            suite_dir = out / mode
            suite_dir.mkdir(exist_ok=True)
            builds = {label: pool.submit(recovery.build, label, mode, suite_dir) for label in SUITES}
            binaries = {label: job.result() for label, job in builds.items()}
            checks = [
                pool.submit(test, binaries[label], label, names, suite_dir / f"{label}-tests")
                for label, (_, _, names) in SUITES.items() if names
            ]
            checks += [
                pool.submit(home_cases, binaries["guard"], suite_dir / "homes"),
                pool.submit(canvas_cases, binaries["workspace"], suite_dir / "canvases"),
            ]
            for check in checks:
                check.result()
        if requested:
            controls = [pool.submit(recovery.controls, row, modes[0], out / modes[0]) for row in MUTATIONS]
            for control in controls:
                control.result()


if __name__ == "__main__":
    main()
