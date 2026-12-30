"""Changed-trace rejection and mutation controls of verify:stream-history.

Usage: check.py SCRATCH SUITE_DIR. SCRATCH is private to the run. SUITE_DIR holds
the replay and the unmutated test binaries SUITE-MODE of verify:stream-history;
each clean baseline selects its one test from them, so only mutants are compiled.
"""
from concurrent.futures import ThreadPoolExecutor
import importlib.util
import json
from pathlib import Path
import re
import shutil
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.append(str(ROOT / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

# The runner verdict helpers of the Stream pane controls. Its file is check.py too.
_SPEC = importlib.util.spec_from_file_location("stream_pane_check", ROOT / "tests/stream_pane/check.py")
pane = importlib.util.module_from_spec(_SPEC)
_SPEC.loader.exec_module(pane)

SPLIT = "odin/stream_history"
NATIVE = "odin/composer/native"
CONSUMER = "odin/workspace_host/consumer"
# name, file, original, replacement, package, suite, test, source, procedure, messages
MUTATIONS = [
    ("open-cr", "odin/stream_history/chunks.odin", 
     "if content[end] == '\\r' && end + 1 == len(content) {", "if false {",
     SPLIT, "rows", "emaki_stream_history.split_keeps_an_open_cr",
     "chunks_test.odin", "split_keeps_an_open_cr",
     (r"a CR at the end of the content may still get its LF",
      r"expected open\.lines to be 33, got 32", r"expected open\.end to be 64, got 63")),
    ("hold", "odin/stream_history/selection.odin",
     "return s.follow && s.held == .None", "return s.follow",
     NATIVE, "view", "composer_native.history_drag_holds_the_view",
     "history_view_test.odin", "history_drag_holds_the_view",
     (r"expected layout\.scroll_y to be [0-9.]+, got [0-9.]+",
      r"expected a\.history\.head to be Pos\{entry = 39, byte = 2\}, got Pos\{entry = 59, byte = 2\}",
      r"output arrived, so the view is no longer at the end",
      r"expected history_wheel\(a, 100000\) to be true")),
    ("cluster-ceil", "odin/composer/native/history_rows.odin",
     "if stop.byte_offset >= a1 - row.from {last = stop.primary; break}",
     "if stop.byte_offset <= a1 - row.from {last = stop.primary}",
     NATIVE, "view", "composer_native.history_highlight_covers_clusters",
     "history_view_test.odin", "history_highlight_covers_clusters",
     (r"expected count to be 1, got 0", r"the selected letter keeps a box")),
    ("cache-sweep", "odin/composer/native/history_rows.odin",
     "if item.gen != layout.gen || item.stamp + 1 < layout.stamp {", "if item.gen != layout.gen {",
     NATIVE, "view", "composer_native.history_cache_is_bounded",
     "history_view_test.odin", "history_cache_is_bounded",
     (r"[0-9]+ chunks cached beyond the visible ones",)),
    ("view-top", "odin/stream_history/index.odin", 
     "\tif i < ix.view {ix.view_top += delta}\n", "",
     SPLIT, "rows", "emaki_stream_history.sync_matches_cold",
     "index_test.odin", "sync_matches_cold",
     (r"step [0-9]+: total [0-9.]+ view_top [0-9.]+",)),
    ("cmd-j", "odin/workspace_host/native.odin",
     "claims_cmd_j=box.kind == .Stream,", "claims_cmd_j=false,",
     CONSUMER, "stage", "main.history_hop_reaches_text",
     "stream_history_test.odin", "history_hop_reaches_text", (r"no labels",)),
    ("label-leak", "odin/workspace_host/stream_pane.odin",
     "\tif cn.history_hop_text(&s.adapter, value) {return {handled = true, damage = true}}\n",
     "\t_ = cn.embedded_insert(&s.adapter, value, ime.MISSING)\n\tif cn.history_hop_text(&s.adapter, value) {return {handled = true, damage = true}}\n",
     CONSUMER, "stage", "main.history_hop_reaches_text",
     "stream_history_test.odin", "history_hop_reaches_text", (r"expected stream_draft\(b\) to be , got a",)),
]


def intended_failure(source, procedure, patterns, test, code, output):
    """Only the mutant's own assertions, all of them, in its own test."""
    started, report, errors, memory = pane.test_report(output)
    if code != 1 or not started or memory or not pane.one_test(report, "failed"):
        return False
    if not re.search(rf"^ - {re.escape(test)}\s", report, re.M):
        return False
    missing = set(patterns)
    for line in errors:
        found = pane.REPORT.fullmatch(line)
        if not found or found.group(1, 2) != (source, procedure):
            return False
        pattern = next((p for p in patterns if re.fullmatch(p, found[3])), None)
        if pattern is None:
            return False
        missing.discard(pattern)
    return not missing


def changed_trace(scratch, suites):
    """An offset one too large after an append during a drag is refused."""
    trace = suites / "traces" / "dragHoldsViewTest.itf.json"
    code, output = pane.process([str(suites / "replay"), str(trace)], None)
    if code:
        raise AssertionError(f"the unchanged trace does not replay:\n{output[-4000:]}")
    data = json.loads(trace.read_text())
    for step, state in enumerate(data["states"]):
        if state["op"] == "append" and int(state["st"]["held"]["#bigint"]) == 1:
            offset = state["st"]["offset"]
            offset["#bigint"] = str(int(offset["#bigint"]) + 1)
            break
    else:
        raise AssertionError("the trace has no append during a drag")
    changed = scratch / "changed.itf.json"
    changed.write_text(json.dumps(data))
    code, output = pane.process([str(suites / "replay"), str(changed)], None)
    if code == 0 or "st.offset" not in output or not re.search(rf"\b(step|state)\W+{step}\b", output, re.I):
        raise AssertionError(f"the changed trace was not refused at step {step}: {code}\n{output[-4000:]}")
    print("CHANGED_TRACE_REJECTED step", step, flush=True)


def mutant(scratch, suites, row):
    name, file, old, new, package, suite, test, source, procedure, patterns = row
    code, output = pane.run_test(suites / f"{suite}-{check_modes.modes()[0]}", None, test)
    if not pane.clean_pass(code, output):
        raise AssertionError(f"baseline {test} is not clean:\n{output[-4000:]}")
    print("BASELINE_CLEAN", name, test, flush=True)
    tree = scratch / f"tree-{name}"
    # The packages import every vendored library, and their tests share helpers.
    for part in ("odin", "tests", "vendor/gekko", "vendor/odin-pdf", "vendor/raven/quint-odin"):
        # Links stay links, so that one package never has two paths.
        shutil.copytree(ROOT / part, tree / part, symlinks=True,
                        ignore=shutil.ignore_patterns(".git"))
    path = tree / file
    original = path.read_text()
    if original.count(old) != 1:
        raise AssertionError(f"{name}: expected one match, found {original.count(old)}")
    path.write_text(original.replace(old, new))
    code, output = pane.build_and_run(tree, scratch / f"mutant-{name}", package, test)
    # A build failure, a survivor or any other failure proves nothing.
    if not intended_failure(source, procedure, patterns, test, code, output):
        raise AssertionError(f"{name}: {test} did not fail on its own assertion:\n{output[-4000:]}")
    print("MUTATION_REJECTED", name, test, flush=True)


def main():
    enabled = fault_controls.wanted("verify:stream-history", [row[:3] for row in MUTATIONS])
    scratch = Path(sys.argv[1]).resolve()
    suites = Path(sys.argv[2]).resolve()
    scratch.mkdir(parents=True, exist_ok=True)
    changed_trace(scratch, suites)
    if enabled:
        with ThreadPoolExecutor(check_jobs.workers()) as pool:
            list(pool.map(lambda row: mutant(scratch, suites, row), MUTATIONS))
        print("STREAM_HISTORY_CONTROLS_OK", len(MUTATIONS), flush=True)


if __name__ == "__main__":
    main()
