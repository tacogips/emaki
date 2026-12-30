"""Check that seven deliberate faults fail their named tests.

Usage: check.py RUN_DIR SUITE_DIR. The clean suites were built once by mise.
Each fault is built in a private copy of the Odin sources.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls
import check_jobs
import check_modes

MUTATIONS = [
    ("pan-ignores-zoom", "odin/document_blocks/pan.odin",
     " / f64(doc.camera.zoom)", "",
     "odin/document_blocks", "blocks", "document_blocks.pan_moves_the_copy_only"),
    ("pinch-bypasses-canvas", "odin/workspace_host/middle.odin",
     "if change > -1 {\n\t\t\tif b := canvas_target(ws, point); b != nil && canvas_pinch",
     "if false {\n\t\t\tif b := canvas_target(ws, point); b != nil && canvas_pinch",
     "odin/workspace_host", "pane", "emaki_workspace_host.pinch_has_one_owner"),
    ("completed-replies-have-marks", "odin/composer/native/history_marks.odin",
     "!ok || !entry.streaming ||", "!ok ||",
     "odin/composer/native", "vim", "composer_native.mark_follows_streaming"),
    ("stale-history-snapshot", "odin/composer/native/adapter.odin",
     "mark_dirty :: proc(a: ^Adapter, id: u64) {\n a.history_vim.stale = true",
     "mark_dirty :: proc(a: ^Adapter, id: u64) {",
     "odin/composer/native", "vim", "composer_native.search_after_append"),
    ("unverified-library", "odin/workspace_host/diagram_pane/libraries.odin",
     "if !watch.verify(w) {return libraries_rollback", "if false {return libraries_rollback",
     "odin/workspace_host/diagram_pane", "libraries", "workspace_diagram.changed_during_verify_is_rejected"),
    ("history-keys-without-characters", "odin/workspace_host/stream_history.odin",
     "(cn.history_hop_active(&b.stream.adapter) || cn.history_vim_live(&b.stream.adapter))",
     "cn.history_hop_active(&b.stream.adapter)",
     "odin/workspace_host/consumer", "stage", "main.stream_vim_keeps_the_draft"),
    ("middle-exits-as-left", "odin/workspace_host/diagram_edit.odin",
     "di.Pointer_Exit{button = button, token = token}",
     "di.Pointer_Exit{button = .Left, token = token}",
     "odin/workspace_host", "pane", "emaki_workspace_host.middle_ends"),
]


def process(argv, cwd, log):
    with log.open("w") as stream:
        result = check_jobs.run_limited(argv, units=check_jobs.command_units(argv), cwd=cwd, stdin=subprocess.DEVNULL,
                                stdout=stream, stderr=subprocess.STDOUT,
                                timeout=check_jobs.TIMEOUT)
    return result.returncode, log.read_text(errors="replace")


def finished(output, verdict):
    _, started, report = output.partition("Starting test runner")
    return bool(started) and re.search(
        rf"^Finished 1 test in [^\n]*\. The test {verdict}\.$", report, re.M
    ) is not None


def run_control(out, suites, mode, mutation):
    name, file, original, replacement, package, suite, test = mutation
    clean_log = out / f"{name}-clean.log"
    code, output = process([suites / f"{suite}-{mode}", f"-tests:{test}"], ROOT, clean_log)
    if code != 0 or not finished(output, "was successful"):
        raise RuntimeError(f"{name}: clean test did not pass (exit {code}, {clean_log})")
    with tempfile.TemporaryDirectory(prefix=f"{name}-", dir=out) as directory:
        tree = Path(directory)
        for part in ROOT.iterdir():
            if part.name == "odin":
                shutil.copytree(part, tree / part.name, symlinks=True)
            elif part.name in ("tests", "vendor"):
                (tree / part.name).symlink_to(part, target_is_directory=part.is_dir())
        path = tree / file
        source = path.read_text()
        expected_matches = 2 if name == "pan-ignores-zoom" else 1
        if source.count(original) != expected_matches:
            raise RuntimeError(f"{name}: expected {expected_matches} matching mutation sites")
        path.write_text(source.replace(original, replacement))
        binary = out / f"mutant-{name}"
        build_log = out / f"{name}-build.log"
        code, _ = process([
            "odin", "build", package, "-build-mode:test", "-collection:emaki=odin", "-vet",
            f"-o:{mode}", "-thread-count:1", "-define:ODIN_TEST_INLINE=true",
            "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            f"-out:{binary}",
        ], tree, build_log)
        if code != 0:
            raise RuntimeError(f"{name}: mutant did not build (exit {code}, {build_log})")
        test_log = out / f"{name}-mutant.log"
        code, output = process([binary, f"-tests:{test}"], tree, test_log)
    procedure = test.rsplit(".", 1)[1]
    assertion = re.search(rf"^\[ERROR *\][^\n]*\[[^\n]+:\d+:{procedure}\(\)\]", output, re.M)
    if code != 1 or not finished(output, "failed") or not assertion:
        raise RuntimeError(f"{name}: wrong failure (exit {code}, {test_log})")
    print(f"MUTATION_REJECTED {name} {test} (exit {code}, {test_log})", flush=True)


def main():
    if not fault_controls.wanted("verify:emaki-rest-panes", [(name, file, old, 2 if name == "pan-ignores-zoom" else 1) for name, file, old, *_ in MUTATIONS]):
        return
    out = Path(sys.argv[1]).resolve()
    suites = Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    mode = check_modes.modes()[0]
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        for _ in pool.map(lambda mutation: run_control(out, suites, mode, mutation), MUTATIONS):
            pass
    print("EMAKI_REST_PANES_CONTROLS_OK", len(MUTATIONS), flush=True)


if __name__ == "__main__":
    main()
