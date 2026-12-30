"""Mutation controls of the workspace canvas panes and Document Hop.

Usage: check.py RUN_DIR SUITE_DIR. RUN_DIR is private to the run. SUITE_DIR holds the
unmutated test binaries SUITE-MODE that verify:workspace-panes built: each clean baseline
selects its one test from them, so only the mutants are compiled here. Each mutant changes
one line of a private copy of the tree, must build, and must fail in the named test.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import queue
import re
import shutil
import subprocess
import sys

sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

# name, file, original, replacement, package, suite, test
MUTATIONS = [
    ("stroke-survives-blur", "odin/workspace_host/pane.odin",
     "(b.kind == .Draw || b.kind == .Diagram", "(b.kind == .Diagram",
     "odin/workspace_host", "pane", "emaki_workspace_host.gesture_ends_on_blur"),
    ("document-loses-the-chord", "odin/strip_window/routing.odin",
     "case .Code_Editor, .Document_View:", "case .Code_Editor:",
     "odin/workspace_host", "pane", "emaki_workspace_host.document_hop_from_cmd_j"),
    ("undo-keeps-the-drag", "odin/workspace_host/canvas.odin",
     "if b.gesture.route != .Button {canvas_cancel(b)}", "if b.gesture.route != .Button {}",
     "odin/workspace_host", "pane", "emaki_workspace_host.undo_ends_the_drag_first"),
    ("diagram-undo-skips-the-cancel", "odin/workspace_host/diagram_edit.odin",
     "plan.cmd == .Undo || plan.cmd == .Redo", "false",
     "odin/workspace_host", "pane", "emaki_workspace_host.undo_ends_the_drag_first"),
    ("escape-keeps-the-press", "odin/workspace_host/canvas.odin",
     "canvas_cancel(b) // also a pressed tool", "// also a pressed tool",
     "odin/workspace_host", "pane", "emaki_workspace_host.tool_needs_the_same_cell"),
    ("any-release-activates", "odin/workspace_host/canvas.odin",
     "canvas_tool_at(b, ev.window) == held.pressed", "canvas_tool_at(b, ev.window) >= -1",
     "odin/workspace_host", "pane", "emaki_workspace_host.tool_needs_the_same_cell"),
    ("always-damage", "odin/workspace_host/diagram_pane/pane.odin",
     "probe_of(p) != before", "probe_of(p) != before || true",
     "odin/workspace_host/diagram_pane", "graph", "workspace_diagram.damage_only_on_change"),
    ("band-in-a-short-pane", "odin/workspace_host/tool_band/band.odin",
     "h - height < CANVAS_MIN_H", "h - height < 0",
     "odin/workspace_host/tool_band", "band", "workspace_tool_band.short_pane_has_no_band"),
    ("hop-survives-hide", "odin/workspace_host/pane.odin",
     "{document_hop_end(b)}", "{}",
     "odin/workspace_host", "pane", "emaki_workspace_host.document_hop_ends_on_blur_and_hide"),
]

RUNNER_STARTED = "Starting test runner"
WORKERS = check_jobs.workers()


def process(argv, tree):
    done = check_jobs.run_limited(argv, units=check_jobs.command_units(argv), cwd=tree, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.STDOUT, timeout=check_jobs.TIMEOUT)
    return done.returncode, done.stdout.decode(errors="replace")


def finished(report, result):
    return re.search(rf"^Finished 1 test in [^\n]*\. The test {result}\.$", report, re.M) is not None


def clean_pass(code, output):
    _, started, report = output.partition(RUNNER_STARTED)
    return code == 0 and bool(started) and finished(report, "was successful")


def intended_failure(test, code, output):
    """The mutant built, ran only its test, and an assertion of that test failed."""
    _, started, report = output.partition(RUNNER_STARTED)
    procedure = test.rsplit(".", 1)[1]
    return (code == 1 and bool(started) and finished(report, "failed")
            and re.search(rf"^\[ERROR *\][^\n]*\[[\w./]+:\d+:{procedure}\(\)\]", report, re.M) is not None)


def main():
    if not fault_controls.wanted("verify:workspace-panes", [row[:3] for row in MUTATIONS]):
        return
    out = Path(sys.argv[1]).resolve()
    suites = Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    mode = check_modes.modes()[0]
    trees = queue.Queue()
    for n in range(min(WORKERS, len(MUTATIONS))):
        tree = out / f"tree-{n}"
        # The packages import every vendored library, and their tests share helpers.
        for part in ("odin", "tests", "vendor/gekko", "vendor/odin-pdf", "vendor/raven/quint-odin"):
            shutil.copytree(part, tree / part, symlinks=True,
                            ignore=shutil.ignore_patterns(".git", "__pycache__"))
        trees.put(tree)

    def control(mutation):
        name, file, old, new, package, suite, test = mutation
        code, output = process([str(suites / f"{suite}-{mode}"), f"-tests:{test}"], None)
        if not clean_pass(code, output):
            raise AssertionError(f"{name}: baseline {test} is not clean:\n{output[-4000:]}")
        tree = trees.get()
        try:
            path = tree / file
            original = path.read_text()
            if original.count(old) != 1:
                raise AssertionError(f"{name}: expected one match, found {original.count(old)}")
            path.write_text(original.replace(old, new))
            try:
                binary = out / f"mutant-{name}"
                code, output = process(
                    ["odin", "build", package, "-build-mode:test", "-collection:emaki=odin", "-vet",
                     f"-o:{mode}", "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_RANDOM_SEED=12345",
                     "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}"], tree)
                if code:
                    raise AssertionError(f"{name}: the mutant does not build:\n{output[-4000:]}")
                code, output = process([str(binary), f"-tests:{test}"], tree)
            finally:
                path.write_text(original)
        finally:
            trees.put(tree)
        if not intended_failure(test, code, output):
            raise AssertionError(f"{name}: {test} did not fail on its own assertion:\n{output[-4000:]}")
        print("MUTATION_REJECTED", name, test, flush=True)

    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        for _ in pool.map(control, MUTATIONS):
            pass
    print("WORKSPACE_PANES_CONTROLS_OK", len(MUTATIONS), flush=True)


if __name__ == "__main__":
    main()
