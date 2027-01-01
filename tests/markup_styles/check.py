"""Gate of the Djot presentation. See docs/migration/emaki-markup-styles.md.

    python3 -B tests/markup_styles/check.py OUT

Runs every named test in both build modes, then mutates a private copy of the sources one
change at a time and requires the named test to run and fail. Tracked files are never edited.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import os
import re
import shutil
import subprocess
import sys
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs
import fault_controls
import check_modes  # noqa: E402

STYLES = ("tests/markup_styles", "markup_styles_test.")
NATIVE = ("odin/document_host/native", "document_host_native.")
PANE = ("odin/workspace_host/consumer", "main.")
LAYOUT = ("odin/rich_layout", "rich_layout.")
VIEWER = ("tests/document_viewer", "viewer_test.")
SUITES = (
    (STYLES, ("projection_keeps_source_order", "styles_have_exact_ranges", "columns_come_from_the_source",
              "pads_fill_every_small_column", "table_fit_is_exact_and_bounded",
              "every_failed_allocation_leaves_nothing", "bad_input_is_refused")),
    (LAYOUT, ("shift_moves_glyphs_and_keeps_the_row", "shift_only_row_keeps_its_strut",
              "pad_moves_only_later_stops", "shift_splits_an_unstyled_piece",
              "shift_and_pad_input_is_validated")),
    (NATIVE, ("djot_scripts_and_marks_paint", "djot_columns_line_up", "djot_queries_follow_glyphs",
              "djot_loan_ends_with_its_source", "djot_narrow_table_keeps_natural_rows",
              "djot_quoted_table_counts_its_marker")),
    (VIEWER, ("djot_viewer_starts_and_replaces",)),
    (PANE, ("djot_pane_at_1x", "djot_pane_at_2x")),
)
VIEW = "odin/markup_view/markup_view.odin"
TABLE = "odin/markup_view/table.odin"
BUILD = "odin/rich_layout/build.odin"
# name, file, exact source text (must occur once), replacement, package, test
MUTATIONS = (
    ("raise-sign", VIEW, "rise += RAISE * size", "rise -= RAISE * size", STYLES, "styles_have_exact_ranges"),
    ("footnote-label", VIEW, "put(b, block.footnote)", 'put(b, "?")', STYLES, "projection_keeps_source_order"),
    ("code-separator", TABLE, "if .Code in block.runs[run].style {continue}", "", STYLES, "columns_come_from_the_source"),
    ("right-as-left", TABLE, "case .Right: before = slack", "case .Right: before = 0", STYLES, "pads_fill_every_small_column"),
    ("glyph-rise", "odin/rich_layout/frame_access.odin", "return baseline - y - rise", "return baseline - y", NATIVE, "djot_scripts_and_marks_paint"),
    ("strike-rise", "odin/rich_paint/plan.odin", "y = f64(baseline) - s.rise - ", "y = f64(baseline) - ", NATIVE, "djot_scripts_and_marks_paint"),
    ("pad-stops", BUILD, "stop.x += extra", "_ = extra", NATIVE, "djot_columns_line_up"),
    ("stale-loan", "odin/document_host/native/djot.odin", "if !ok || snap.source_epoch != s.markup_epoch {return nil}",
     "if !ok || snap.source_epoch == 0 {return nil}", NATIVE, "djot_loan_ends_with_its_source"),
    ("pane-format", "odin/workspace_host/workspace.odin", "dst.doc_format = src.doc_format", "dst.doc_format = .Markdown",
     PANE, "djot_pane_at_1x"),
    ("reload-format", "odin/workspace_host/reload.odin",
     "if staged.typed == nil && b.ws.specs[b.spec_index].doc_format == .Djot {", "if false {", PANE, "djot_pane_at_1x"),
)


class Failure(Exception):
    pass


def run(tree, out, label, package, names, mode="none"):
    path, prefix = package
    done = check_jobs.run_limited(
        ["odin", "test", path, "-thread-count:1", "-collection:emaki=odin", "-vet", f"-o:{mode}", "-define:ODIN_TEST_INLINE=true",
         "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
         "-define:ODIN_TEST_NAMES=" + ",".join(prefix + n for n in names), f"-out:{out / label}"],
        cwd=tree, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.STDOUT,
        text=True, errors="replace", timeout=check_jobs.TIMEOUT, env=os.environ | {"MTL_DEBUG_LAYER": "1"})
    (out / f"{label}.log").write_text(done.stdout + f"\nexit {done.returncode}\n")
    ran = re.search(rf"Finished {len(names)} tests? in", done.stdout) is not None
    return done.returncode, ran, done.stdout


def suite(job):
    out, mode, (package, names) = job
    code, ran, text = run(Path.cwd(), out, f"{package[1].rstrip('.')}-{mode}", package, names, mode)
    if code != 0 or not ran:
        raise Failure(f"{package[0]} -o:{mode} failed:\n{text[-4000:]}")
    print("SUITE_OK", package[0], mode, len(names), flush=True)


def mutations(out):
    tree = out / "tree"
    for part in ("odin", "tests", "vendor/gekko", "vendor/odin-pdf", "vendor/raven/quint-odin"):
        # Links stay links, so that one package never has two paths.
        shutil.copytree(part, tree / part, symlinks=True, ignore=shutil.ignore_patterns(".git"))
    for i, package in enumerate((STYLES, NATIVE, PANE)):
        names = sorted({m[5] for m in MUTATIONS if m[4] is package})
        code, ran, text = run(tree, out, f"baseline-{i}", package, names)
        if code != 0 or not ran:
            raise Failure(f"baseline {names} failed:\n{text[-4000:]}")
    for name, file, old, new, package, test in MUTATIONS:
        path = tree / file
        original = path.read_text()
        if original.count(old) != 1:
            raise Failure(f"{name}: anchor occurs {original.count(old)} times in {file}")
        path.write_text(original.replace(old, new))
        try:
            code, ran, text = run(tree, out, name, package, [test])
        finally:
            path.write_text(original)
        # A mutant that does not compile proves nothing: the test must run and fail.
        if code == 0 or not ran:
            raise Failure(f"{name}: {test} did not run and fail:\n{text[-4000:]}")
        print("MUTATION_REJECTED", name, test, flush=True)


def main():
    enabled = fault_controls.wanted("verify:markup-styles", [row[:3] for row in MUTATIONS])
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True)
    # The controls use their own tree and prove their own baseline, so they overlap the suites.
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        jobs = [pool.submit(mutations, out)] if enabled else []
        jobs += [pool.submit(suite, (out, mode, s)) for mode in reversed(check_modes.modes()) for s in SUITES]
        for job in jobs:
            job.result()
    print("MARKUP_STYLES_OK")


if __name__ == "__main__":
    try:
        main()
    except Failure as error:
        raise SystemExit(str(error))
