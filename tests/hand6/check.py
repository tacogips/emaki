#!/usr/bin/env python3
"""Run the offscreen Hand6 regressions and optional fault controls."""
import importlib.util
from pathlib import Path
import sys

TESTS = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("hand4_check", TESTS / "hand4" / "check.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)
import fault_controls

SUITES = {
    "modal_focus": ("emaki_modal_focus", ("plan_table", "restore_through_appkit")),
    "file_window": ("file_window", ("typing_after_question", "typing_waits_for_activation",
                                   "quit_while_marked", "save_while_marked", "select_all_keeps_mark")),
    "drawing_window": ("emaki_drawing_window", ("typing_after_unsaved_question",)),
    "diagram_window": ("emaki_diagram_window", (
        "typing_after_json_question", "a_json_prompt_is_admitted_again_after_its_nested_loop",
    )),
    "hop/session": ("emaki_hop_session", ("label_runs",)),
    "workspace_host": ("emaki_workspace_host", (
        "strip_title_busy_rollback", "title_alone_go", "title_alone_failed",
        "cold_composition_failure_sweep",
    )),
    "workspace_host/consumer": ("main", (
        "hop_long_file_at_1x", "hop_long_file_at_2x", "dense_code_draws_at_1x", "dense_code_draws_at_2x",
        "refused_labels_keep_the_document", "contended_labels_retry", "hop_code_badges_at_1x", "hop_code_badges_at_2x",
        "document_hop_labels_at_1x", "document_hop_labels_at_2x", "history_hop_reaches_text",
    )),
    "strip_window": ("emaki_strip_window", ("overlay_rollback", "title_refusal_keeps_the_panes")),
}

CONTROLS = {
    "question-keeps-keyboard": (
        "odin/file_window/focus_darwin.odin", "w.refocus = focus.restore(w.window, w.view) == .Waiting",
        "w.refocus = w.window == nil && focus.restore(w.window, w.view) == .Waiting", "file_window", "typing_after_question",
    ),
    "keyboard-stolen": (
        "odin/modal_focus/focus.odin", "p.make_key = f.key == .None",
        "p.make_key = true", "modal_focus", "plan_table",
    ),
    "whole-labels": (
        "odin/code_editor/hop.odin", "n := hp.label_run(label)", "n := len(label)",
        "workspace_host/consumer", "hop_long_file_at_1x",
    ),
    "old-limit": (
        "odin/strip_window/textcache.odin", "TEXT_CACHE_MAX_ENTRIES :: 4096",
        "TEXT_CACHE_MAX_ENTRIES :: 256", "workspace_host/consumer", "dense_code_draws_at_1x",
    ),
    "labels-fail-pane": (
        "odin/workspace_host/code.odin", "if overlay_withdrawn(c, mark) {",
        "if false && overlay_withdrawn(c, mark) {", "workspace_host/consumer", "refused_labels_keep_the_document",
    ),
    "title-drops-frame": (
        "odin/strip_window/compose.odin", "!drawn && cv.text_status == .Busy && !canvas_contended(&cv) {",
        "!drawn && cv.text_status == .Busy && !canvas_contended(&cv) && false {",
        "workspace_host", "title_alone_go",
    ),
    "rollback-leaks-pins": (
        "odin/strip_window/canvas.odin", "for e in l.pins[mark.list.pins:] {tc_unpin(c.cache, e, c.slot)}",
        "", "strip_window", "overlay_rollback",
    ),
}


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    table = [(name, rule[0], rule[1]) for name, rule in CONTROLS.items()]
    controls = fault_controls.wanted("verify:hand6", table)
    runner.SUITES = SUITES
    runner.CONTROLS = CONTROLS
    return runner.run_all(out, controls)


if __name__ == "__main__":
    sys.exit(main())
