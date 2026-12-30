#!/usr/bin/env python3
"""Run the focused viewer checks and require the intended failure from each mutant."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import check_jobs
import check_modes

NATIVE = "odin/document_host/native"
VIEWER = "tests/emaki_viewer"
CONSUMER = "tests/viewer_source/consumer"
FLAGS = (
    "-vet", "-thread-count:1",
    "-define:ODIN_TEST_INLINE=true",
    "-define:ODIN_TEST_TRACK_MEMORY=true",
    "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
    "-define:ODIN_TEST_CLIPBOARD=false",
)
NATIVE_TESTS = (
    "chrome_table", "drag_table", "place_round_trip", "ink_pixels", "overlay_follows_origin",
    "viewer_lasso_selection_ranges", "viewer_quiesce_keeps_refused_owner",
)
MUTANTS = (
    ("place-retaken", NATIVE + "/viewer.odin",
     "if status == .None && !a.plain && !a.src.pending {viewer_take_place(a)}",
     "if status == .None && !a.plain && !a.src.pending {a.place = nil; viewer_take_place(a)}",
     VIEWER, "viewer_strip_selection_and_pane", "the document place survives the pane round trip"),
    ("press-unshifted", NATIVE + "/viewer_chrome.odin",
     "local.x, local.y = e.x - a.chrome.content.x, e.y - a.chrome.content.y",
     "local.x, local.y = e.x, e.y",
     VIEWER, "viewer_strip_selection_and_pane", "strip-offset selection"),
    ("ink-unkeyed", NATIVE + "/overlay.odin", " && e.color == color", "",
     NATIVE, "ink_pixels", "action label uses the new colour"),
    ("view-kept", NATIVE + "/viewer.odin",
     "if !viewer_apply_focus(a, true) {a.unsafe_focus, a.failed = true, true}",
     "if a.lent {a.unsafe_focus, a.failed = true, true}",
     VIEWER, "viewer_lends_and_recovers_text_field", "lent view is returned at quiesce"),
)
TIMEOUT = 1800


def child(argv, cwd, log_path):
    with log_path.open("w", encoding="utf-8") as log:
        print(shlex.join([str(arg) for arg in argv]), file=log, flush=True)
        try:
            code = check_jobs.run_limited(argv, units=check_jobs.command_units(argv), cwd=cwd, stdin=subprocess.DEVNULL, stdout=log,
                                  stderr=subprocess.STDOUT, timeout=TIMEOUT, check=False).returncode
        except subprocess.TimeoutExpired:
            code = 124
        except OSError as exc:
            print(f"Could not start child: {exc}", file=log)
            code = 127
        print(f"exit={code}", file=log)
    print(f"{log_path}: exit {code}", flush=True)
    return code


def build(cwd, package, binary, mode, log):
    collections = ["-collection:emaki=odin"] if package == CONSUMER else []
    argv = ["odin", "build", package, "-build-mode:test", *FLAGS, *collections,
            f"-o:{mode}", f"-out:{binary}"]
    if child(argv, cwd, log) != 0 or not binary.is_file():
        raise RuntimeError(f"compilation failed: {log}")


def baseline(package, binary, mode, logs, names=()):
    build(ROOT, package, binary, mode, logs / f"{binary.name}-compile.log")
    command = [binary]
    if names:
        command.append("-tests:" + ",".join("document_host_native." + name for name in names))
    log = logs / f"{binary.name}.log"
    if child(command, ROOT, log) != 0:
        raise RuntimeError(f"baseline failed: {log}")


def mutation(spec, work, logs):
    name, path, old, new, package, case, marker = spec
    tree = work / name
    tree.mkdir()
    for directory in ("odin", "tests"):
        shutil.copytree(ROOT / directory, tree / directory, symlinks=True)
    (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    source = tree / path
    contents = source.read_text(encoding="utf-8")
    if contents.count(old) != 1:
        raise RuntimeError(f"{name}: expected one mutation target in {path}")
    source.write_text(contents.replace(old, new), encoding="utf-8")
    binary = tree / "viewer-test"
    build(tree, package, binary, check_modes.modes()[0], logs / f"{name}-compile.log")
    log = logs / f"{name}.log"
    test_package = "document_host_native" if package == NATIVE else "emaki_viewer_test"
    code = child([binary, f"-tests:{test_package}.{case}"], tree, log)
    output = log.read_text(encoding="utf-8")
    if code != 1 or marker not in output or not re.search(r"\b" + re.escape(case) + r"\b", output):
        raise RuntimeError(f"{name}: expected the named assertion to fail: {log}")


def main(work):
    enabled = fault_controls.wanted("verify:emaki-viewer", [row[:3] for row in MUTANTS])
    work.mkdir(parents=True)
    log_root = raven_home.output_dir() / "emaki-viewer"
    log_root.mkdir(parents=True, exist_ok=True)
    logs = Path(tempfile.mkdtemp(prefix="run.", dir=log_root))
    print(f"Complete child logs: {logs}", flush=True)
    model = "odin/document_host/native/viewer_focus.qnt"
    if child([raven_home.raven(), "quint", "check", model], ROOT, logs / "quint.log") != 0:
        return 1
    if child(["quint", "run", model, "--invariant=safe", "--max-samples=1000",
              "--max-steps=30", "--seed=12345", "--backend", "rust"],
             ROOT, logs / "focus-model.log") != 0:
        return 1
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as workers:
        for mode in check_modes.modes():
            cases = ((NATIVE, NATIVE_TESTS), (VIEWER, ()), (CONSUMER, ()))
            checks = [workers.submit(baseline, package, work / f"{Path(package).name}-{mode}",
                                     mode, logs, names) for package, names in cases]
            for check in checks:
                check.result()
        if enabled:
            controls = [workers.submit(mutation, spec, work, logs) for spec in MUTANTS]
            for control in controls:
                control.result()
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(Path(sys.argv[1]).resolve()))
    except (RuntimeError, OSError) as exc:
        sys.exit(str(exc))
