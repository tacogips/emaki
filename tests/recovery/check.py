"""Verify recovery in private directories with hidden windows and owned child processes."""
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import tempfile
import signal
import subprocess
import sys
import time

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs
import check_modes
import fault_controls

TIMEOUT = 1800
WORKERS = min(3, check_jobs.workers())
TEXT = "aé日\n"
SUITES = {
    "store": ("odin/recovery", "recovery", (
        "codec_exact_bytes_and_corruption", "store_generation_race",
        "store_empty_corrupt_and_permissions", "keeper_continuous_typing",
        "store_refuses_links_and_foreign_modes", "store_allocation_failure_preserves_record",
        "keeper_failed_write_and_committed_save",
    )),
    "guard": ("odin/recovery_host", "recovery_host", ("close_answers_with_failed_store", "offers_three_untitled_copies_once")),
    "mac": ("odin/mac", "main", ("mac_mark_recovery_coordinates", "mac_recovery_save_transaction")),
    "drawing": ("odin/drawing_window", "emaki_drawing_window", ("drawing_recovery_camera_only",)),
    "diagram": ("odin/diagram_window", "emaki_diagram_window", ("diagram_restore_undo_and_redo",)),
    "workspace": ("odin/workspace_host", "emaki_workspace_host", (
        "workspace_mark_ranges", "workspace_restore_without_taking_focus", "workspace_recovery_releases_timer",
    )),
    "rich": ("odin/rich_editor", "rich_editor", ("recovery_snapshot_includes_edited_canvases",)),
    "replay": ("odin/recovery/replay", "main", ("replay_reports_wrong_body", "replay_reports_wrong_want")),
    "file": ("examples/file_window", "", ()),
}

MUTATIONS = (
    ("publish-without-lock", "odin/recovery/files_darwin.odin",
     "err = take_lock(s.lock)\n\tif err != .None do return {}, err\n\tlocked = true",
     "err = .None", "store", "store_generation_race"),
    ("stamp-ignored", "odin/recovery/files_darwin.odin",
     "if stamp_err == .None && actual == ref.stamp {", "if stamp_err == .None && actual == actual {",
     "store", "store_generation_race"),
    ("drop-before-save", "odin/mac/commands.odin",
     "if out.err != .None {\n\t\tset_status(h, out.detail",
     "if out.err != .None {\n\t\tif out.err == .Post_Rename {code_recovery_saved(h, cur)}\n\t\tset_status(h, out.detail",
     "mac", "mac_recovery_save_transaction"),
    ("live-record-offered", "odin/recovery/files_darwin.odin",
     "return flock(fd, LOCK_SH | LOCK_NB) != 0",
     "return flock(fd, LOCK_SH | LOCK_NB) != 0 && !s.opened",
     "store", "store_generation_race"),
    ("no-flush-before-fatal", "odin/workspace_host/native.odin",
     "rh.end(&ws.recovery.guard)\n\t// Sample before any release",
     "// Sample before any release", "workspace", "fatal"),
    ("checksum-skipped", "odin/recovery/codec.odin",
     "if !valid || digest(string(rest)) != stamp", "if !valid",
     "store", "codec_exact_bytes_and_corruption"),
    ("mark-lost", "odin/mac/recovery.odin",
     "strings.clone(visible[mark_start:mark_end], allocator)", 'strings.clone(visible[mark_start:mark_start + 0 * mark_end], allocator)',
     "mac", "mac_mark_recovery_coordinates"),
    ("timer-kept-at-close", "odin/recovery_host/host_darwin.odin",
     "_ = window.timer_release(&g.timer)", "_ = g.timer",
     "workspace", "workspace_recovery_releases_timer"),
    ("preview-range", "odin/composer/controller.odin",
     "value.from, value.to = c.mark_from, c.mark_to",
     "value.from, value.to, _ = controller_mark_range(c)",
     "workspace", "workspace_mark_ranges"),
    ("restore-needs-focus", "odin/composer/controller.odin",
     "if c == nil || !c.ready || c.mode != .Code || c.marked { return false, .Invalid_Data }",
     "if c == nil || !c.ready || c.mode != .Code || c.marked || !c.focused { return false, .Invalid_Data }",
     "workspace", "workspace_restore_without_taking_focus"),
    ("interval-doubled", "odin/recovery/keeper.odin",
     "INTERVAL_NS :: 750 * 1_000_000", "INTERVAL_NS :: 1500 * 1_000_000",
     "store", "keeper_continuous_typing"),
)


def run(argv, log, *, cwd=ROOT, env=None, expected=0):
    with log.open("w") as stream:
        job = check_jobs.run_limited(
            [str(arg) for arg in argv], units=check_jobs.command_units(argv), cwd=cwd,
            env=env, stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT, timeout=TIMEOUT,
        )
    print(f"{job.returncode} {log}", flush=True)
    output = log.read_text(errors="replace")
    if job.returncode != expected:
        raise AssertionError(f"{log}: exit {job.returncode}, expected {expected}\n{output[-6000:]}")
    return output


def build(label, mode, out, tree=ROOT):
    package, prefix, _ = SUITES[label]
    binary = out / label
    args = ["odin", "build", package, "-collection:emaki=odin", "-vet", "-thread-count:1", f"-o:{mode}", f"-out:{binary}"]
    if prefix:
        args += ["-build-mode:test", "-define:ODIN_TEST_INLINE=true",
                 "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
    run(args, out / f"{label}.build.log", cwd=tree)
    return binary


def environment(root, case=None):
    root.mkdir(parents=True, exist_ok=True)
    home = root / "home"
    tmp = root / "tmp"
    home.mkdir(exist_ok=True)
    tmp.mkdir(exist_ok=True)
    env = {**os.environ, "RAVEN_RUN_DIR": str(root), "HOME": str(home), "CFFIXED_USER_HOME": str(home),
           "TMPDIR": str(tmp), "TMP": str(tmp), "TEMP": str(tmp)}
    env.pop("EMAKI_RECOVERY_CASE", None)
    if case:
        env["EMAKI_RECOVERY_CASE"] = case
    return env


def home_empty(env):
    if list(Path(env["HOME"]).iterdir()):
        raise AssertionError(f"the fixture touched its HOME: {env['HOME']}")


def test(binary, label, names, out, *, case=None, fail=False, code=None):
    env = environment(out, case)
    prefix = SUITES[label][1]
    tests = ",".join(f"{prefix}.{name}" for name in names)
    status = int(fail) if code is None else code
    output = run([binary, f"-tests:{tests}"], out / "run.log", env=env, expected=status)
    home_empty(env)
    if code is None and not re.search(rf"(?m)^Finished {len(names)} tests? in ", output):
        raise AssertionError(f"missing test results: {out / 'run.log'}")
    if fail:
        name = names[0]
        if not (re.search(rf"\[{re.escape(name)}\]|\b{re.escape(name)}\(\)", output)
                and "Memory failure" not in output
                and re.search(rf"(?m)^ - {re.escape(tests)}\s+", output)):
            raise AssertionError(f"the control missed its assertion: {out / 'run.log'}")


def read_records(root, subdir="records"):
    rows = []
    for path in sorted((root / subdir).glob("rec-*")):
        assert path.stat().st_mode & 0o777 == 0o600, path
        first, rest = path.read_bytes().split(b"\n", 1)
        assert first == b"RECOVERY 1 " + hashlib.sha256(rest).hexdigest().encode(), path
        header, body = rest.split(b"\n", 1)
        meta = json.loads(header)
        assert len(body) == meta["committed"] + meta["marked"], path
        assert b"source.txt" not in first + header and TEXT.encode() not in first + header, path
        assert TEXT not in path.name and "source.txt" not in path.name, path
        rows.append((meta, body[:meta["committed"]], body[meta["committed"]:]))
    return rows


def require_body(root, label):
    rows = read_records(root)
    expected = {"mac": {"text"}, "file": {"text"}, "drawing": {"drawing"}, "diagram": {"diagram"},
                "workspace": {"text", "rich", "stream"}}[label]
    assert len(rows) == len(expected), f"{label}: expected {len(expected)} records, found {len(rows)} at {root}"
    assert {row[0]["kind"] for row in rows} == expected, root
    for meta, body, mark in rows:
        assert not mark, root
        if meta["kind"] in ("rich", "drawing"):
            assert json.loads(body)["text"] == TEXT, root
        elif meta["kind"] == "diagram":
            assert json.loads(body.splitlines()[0])["title"] == TEXT, root
        else:
            assert body == TEXT.encode(), root


def child_command(binary, label, mode, root):
    if label == "file":
        return [str(binary), "--recovery-check", mode, str(root)]
    prefix = SUITES[label][1]
    return [str(binary), f"-tests:{prefix}.{label}_recovery_process"]


def kill_child(binary, label, root):
    env = environment(root, "kill")
    if label == "file":
        (root / "source.txt").write_bytes(b"seed")
    log = root / "kill.log"
    with log.open("w") as stream, subprocess.Popen(
        child_command(binary, label, "kill", root), env=env, cwd=ROOT,
        stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT,
    ) as child:
        try:
            until = time.monotonic() + TIMEOUT
            while "RECOVERY_READY" not in log.read_text(errors="replace"):
                if child.poll() is not None or time.monotonic() >= until:
                    raise AssertionError(f"child never typed: {log}")
                time.sleep(0.01)
            time.sleep(2)
            child.kill()
            assert child.wait(timeout=TIMEOUT) == -signal.SIGKILL, log
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=TIMEOUT)
            print(f"{child.returncode} {log}", flush=True)
    home_empty(env)
    require_body(root, label)


def fatal_child(binary, label, root):
    env = environment(root, "fatal")
    if label == "file":
        (root / "source.txt").write_bytes(b"seed")
    code = 70 if label == "workspace" else 0
    run(child_command(binary, label, "fatal", root), root / "fatal.log", env=env, expected=code)
    home_empty(env)
    require_body(root, label)


def live_offer(binary, mac, root):
    env = environment(root, "kill")
    log = root / "live.log"
    with log.open("w") as stream, subprocess.Popen(
        child_command(mac, "mac", "kill", root), env=env, cwd=ROOT,
        stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT,
    ) as child:
        try:
            deadline = time.monotonic() + TIMEOUT
            while not read_records(root):
                if child.poll() is not None or time.monotonic() >= deadline:
                    raise AssertionError(f"no live record: {log}")
                time.sleep(0.01)
            live = environment(root, "live")
            run([binary, "-tests:recovery.store_live_offer_process"], root / "hidden.log", env=live)
            child.kill()
            assert child.wait(timeout=TIMEOUT) == -signal.SIGKILL, log
            ended = environment(root, "ended")
            run([binary, "-tests:recovery.store_live_offer_process"], root / "visible.log", env=ended)
        finally:
            if child.poll() is None:
                child.kill()
                child.wait(timeout=TIMEOUT)
            print(f"{child.returncode} {log}", flush=True)
    home_empty(env)


def process_race(binary, root):
    env = environment(root, "seed")
    arguments = [str(binary), "-tests:recovery.store_process_race"]
    run(arguments, root / "seed.log", env=env)

    def writer(tag, stream):
        return subprocess.Popen(arguments, env=environment(root, tag), cwd=ROOT,
                                stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT)

    with (root / "writer-a.log").open("w") as first, (root / "writer-b.log").open("w") as second:
        with writer("writer-a", first) as a, writer("writer-b", second) as b:
            try:
                for child, stream in ((a, first), (b, second)):
                    rc = child.wait(timeout=TIMEOUT)
                    print(f"{rc} {stream.name}", flush=True)
                    assert rc == 0, stream.name
            finally:
                for child in (a, b):
                    if child.poll() is None:
                        child.kill()
                        child.wait(timeout=TIMEOUT)
    home_empty(env)
    for i in range(200):
        rows = read_records(root, f"round-{i}")
        assert len(rows) == 2 and {body for _, body, _ in rows} == {b"a", b"b"}, (root, i)


def file_cases(binary, root):
    for mode, seed in (("marked", "\ufeffa😀b"), ("empty", "seed"), ("save", "seed")):
        folder = root / mode
        env = environment(folder)
        file = folder / "source.txt"
        file.write_text(seed)
        run([binary, "--recovery-check", mode, folder], folder / "run.log", env=env)
        home_empty(env)
        rows = read_records(folder)
        if mode == "save":
            assert not rows and file.read_text() == TEXT, folder
        else:
            expected = (seed.encode(), "かな".encode()) if mode == "marked" else (b"", b"")
            assert len(rows) == 1 and rows[0][1:] == expected, folder
            if mode == "marked":
                assert (rows[0][0]["mark_from"], rows[0][0]["mark_to"]) == (8, 9), folder
            assert file.read_text() == seed, folder
            if mode == "empty":
                file.write_text("changed since editing began")
                before = (file.read_bytes(), file.stat().st_mtime_ns)
                run([binary, "--recovery-check", "restore-empty", folder], folder / "restore.log", env=env)
                assert (file.read_bytes(), file.stat().st_mtime_ns) == before, folder
                assert len(read_records(folder)) == 1, folder

    folder = root / "file-kill"
    env = environment(folder)
    file = folder / "source.txt"
    file.write_text("new baseline after the crash")
    before = (file.read_bytes(), file.stat().st_mtime_ns)
    run([binary, "--recovery-check", "restore", folder], folder / "restore.log", env=env)
    assert (file.read_bytes(), file.stat().st_mtime_ns) == before, folder
    assert len(read_records(folder)) == 1, folder
    home_empty(env)


def controls(row, mode, suite_dir):
    name, file, old, new, label, target = row
    out = suite_dir / "controls" / name
    out.mkdir(parents=True, exist_ok=True)
    tree = Path(tempfile.mkdtemp(prefix=f"{name}-", dir=os.environ["TMPDIR"]))
    try:
        # Clone only the source tree this check can change. Pinned dependencies remain read-only.
        run(["cp", "-cR", ROOT / "odin", tree / "odin"], out / "copy.log")
        (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
        source = tree / file
        source.write_text(source.read_text().replace(old, new, 1))
        binary = build(label, mode, out, tree)
        clean = suite_dir / label
        if target == "fatal":
            fatal_child(clean, label, out / "baseline")
            try:
                fatal_child(binary, label, out / "mutant")
            except AssertionError as exc:
                if "expected 3 records, found 0" not in str(exc):
                    raise
                print(f"detected {name}: all three fatal-close records are missing", flush=True)
            else:
                raise AssertionError(f"control survived: {name}")
        else:
            test(clean, label, (target,), out / "baseline")
            test(binary, label, (target,), out / "mutant", fail=True)
    finally:
        shutil.rmtree(tree)


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    requested = fault_controls.wanted("verify:recovery", [row[:3] for row in MUTATIONS])
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        for mode in check_modes.modes():
            suite_dir = out / mode
            suite_dir.mkdir(exist_ok=True)
            builds = {label: pool.submit(build, label, mode, suite_dir) for label in SUITES}
            binaries = {label: result.result() for label, result in builds.items()}
            tests = [
                pool.submit(test, binaries[label], label, names, suite_dir / f"{label}-tests")
                for label, (_, _, names) in SUITES.items() if names
            ]
            for result in tests:
                result.result()
            if mode == check_modes.product() and check_modes.release():
                test(binaries["store"], "store", ("keeper_one_mebibyte_main_thread",), suite_dir / "timing")
            for label in ("mac", "drawing", "diagram", "workspace", "file"):
                kill_child(binaries[label], label, suite_dir / f"{label}-kill")
                fatal_child(binaries[label], label, suite_dir / f"{label}-fatal")
            live_offer(binaries["store"], binaries["mac"], suite_dir / "leases")
            process_race(binaries["store"], suite_dir / "two-process-race")
            file_cases(binaries["file"], suite_dir)
        if requested:
            mode = check_modes.modes()[0]
            pending = [pool.submit(controls, row, mode, out / mode) for row in MUTATIONS]
            for result in pending:
                result.result()


if __name__ == "__main__":
    main()
