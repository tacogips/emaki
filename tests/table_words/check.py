#!/usr/bin/env python3
"""Check table sharing, native line breaks, and optional fault controls."""
import importlib.util
from pathlib import Path
import sys

TESTS = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("hand4_check", TESTS / "hand4" / "check.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)
import fault_controls

SUITES = {
    "markup_view": ("markup_view", (
        "report_table_shares_by_need", "one_long_word_breaks_alone", "small_tables_follow_the_rule",
        "refused_at_the_same_width", "many_columns",
    )),
    "typography": ("typography", ("places_in_mixed_text",)),
    "rich_layout": ("rich_layout", (
        "core_text_agrees", "a_broken_word_keeps_three", "mixed_sizes_break_at_the_hyphen",
        "japanese_cell_keeps_line_rules",
    )),
    "document_host/native": ("document_host_native", (
        "narrow_split_keeps_words", "narrow_djot_table_keeps_words", "around_the_sum_of_minimums",
        "resize_has_no_jump", "one_long_word_and_many_columns", "mixed_japanese_table",
    )),
}

CONTROLS = {
    "words-ignored": (
        "odin/document_host/native/grid.odin", "mv.share_columns(natural, available, shared, least)",
        "mv.share_columns(natural, available, shared)", "document_host/native", "narrow_split_keeps_words",
    ),
    "least-never-capped": (
        "odin/markup_view/columns.odin", "if whole {return want, natural[i]}",
        "if whole || true {return want, natural[i]}", "markup_view", "one_long_word_breaks_alone",
    ),
    "short-tail": (
        "odin/rich_layout/rows.odin", "if tail >= 3 {return 0, false}",
        "if tail >= 1 {return 0, false}", "rich_layout", "a_broken_word_keeps_three",
    ),
    "long-rest-settles": (
        "odin/rich_layout/rows.odin", "if tail >= 3 {return 0, false}",
        "if tail >= 3 {return max(uint), false}", "rich_layout", "a_broken_word_keeps_three",
    ),
    "resize-measures-again": (
        "odin/document_host/native/published.odin", "if !same {\n\t\tk.measured = false",
        "if !same || true {\n\t\tk.measured = false", "document_host/native", "resize_has_no_jump",
    ),
    "cell-shares-cache": (
        "odin/rich_layout/build.odin", "cell = cell}",
        "cell = false}", "rich_layout", "a_broken_word_keeps_three",
    ),
    "small-kana-starts-line": (
        "odin/typography/line_break.odin", "right := ideographic(after) && !cjk_small(after)",
        "right := ideographic(after)", "typography", "places_in_mixed_text",
    ),
}


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    table = [(name, rule[0], rule[1]) for name, rule in CONTROLS.items()]
    controls = fault_controls.wanted("verify:table-words", table)
    runner.SUITES = SUITES
    runner.CONTROLS = CONTROLS
    return runner.run_all(out, controls)


if __name__ == "__main__":
    sys.exit(main())
