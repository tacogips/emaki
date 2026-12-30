#!/usr/bin/env python3
"""Gate of `mise run verify:typeset-latex`: every LaTeX structure of the typeset slice.

It reads constructs.tsv (name, a document alone, nested, wrong, Japanese or -),
renders every `.tex` row of expected.tsv and compares pages, reasons and places
with the helpers of check.py, runs the tests of latex_test.odin (exact
templates, refusals, the nesting and work bounds, allocation failures) and runs
the mutation controls on copies. No window is shown and no network is used.
"""
import concurrent.futures
import hashlib
import os
import re
import shutil
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls

sys.path.insert(0, str(Path(__file__).resolve().parent))
import check  # noqa: E402
from check import Failed, ROOT, HERE, PKG  # noqa: E402

MIN_RAN, MIN_PAGES = 160, 110
TEST_FILE = "latex_test.odin"

# The constructs of the design, section 6. Each needs a line in constructs.tsv.
CONSTRUCTS = (
    "signs", "groups", "comments", "over", "choose", "limits", "styles", "fractions", "binom", "operatorname",
    "angle", "accents", "names", "one-token", "delimiters", "middle", "cases", "matrix", "aligned", "split", "align",
    "text-group", "newline", "underline", "texttt", "url", "href", "footnote", "label", "ref", "section-star",
    "figure", "table", "tabular", "rare-signs", "rare-space", "rare-size",
)

# (name, file, old, new, detector): each row must no longer hold.
MUTANTS = (
    ("over", "latex_math.odin", '{"over", "frac("}', '{"over", "binom("}', "over_plain.tex"),
    ("seam", "latex_math.odin", "at += 1", "at += 0", "over_rows.tex"),
    ("raw-opener", "latex_math.odin", "f.paired += 1", "f.paired += 0", "floor_cell.tex"),
    ("limits", "latex_math.odin", '{"limits", "limits("}', '{"limits", "scripts("}', "limits_all.tex"),
    ("group", "latex_math.odin", 'BARE_OPEN :: "class(\\"normal\\", "', 'BARE_OPEN :: "class(\\"binary\\", "',
     "group_sign.tex"),
    ("paren", "latex_math.odin", '{"(", "\\\\("}, {")", "\\\\)"}', '{"(", "("}, {")", ")"}', "paren_tall.tex"),
    ("row", "latex_math.odin", 'MATRIX_ROW :: ";"', 'MATRIX_ROW :: ","', "pmatrix.tex"),
    ("pairs", "latex_math.odin", 'PAIR_GAP :: "& wide"', 'PAIR_GAP :: "&"', "align_pairs.tex"),
    ("padding", "latex_float.odin", "for n := cells; n < columns; n += 1 {", "for n := columns; n < columns; n += 1 {",
     "tabular_short.tex"),
    ("columns", "latex_float.odin", "if cells + 1 > columns {", "if false && cells + 1 > columns {",
     "tabular_wide.tex"),
    ("caption", "latex_float.odin", "position: top", "position: bottom", "fig_top.tex"),
    ("table-kind", "latex_float.odin", 'TABLE_FLOAT :: "kind: table, supplement: [Table]"',
     'TABLE_FLOAT :: "kind: image, supplement: [Figure]"', "table_cap.tex"),
    ("numbering", "latex_refs.odin", 'HEADING_NUMBERS :: "#set heading(numbering: \\"1.1\\")\\n"',
     'HEADING_NUMBERS :: ""', "ref_numbers.tex"),
    ("duplicate", "latex_refs.odin", "if k + 1 < len(labels) && labels[k + 1].name == r.name {",
     "if false {", "ref_double.tex"),
    ("footnote", "latex.odin", "if (k == .Footnote && place != .Body) || e.depth >= MAX_NEST {",
     "if e.depth >= MAX_NEST {", "footnote_head.tex"),
)


def constructs(by_name):
    """Every construct has its documents; a wrong one is refused and no other."""
    seen = []
    for line in (HERE / "constructs.tsv").read_text().splitlines():
        name, alone, nested, wrong, japanese = line.split("\t")
        seen.append(name)
        for document, refused in ((alone, False), (nested, False), (wrong, True), (japanese, False)):
            if document == "-":
                continue
            if document not in by_name or not (HERE / "corpus" / document).is_file():
                raise Failed(f"construct {name}: {document} is missing")
            if (by_name[document][1] == "refused") != refused:
                raise Failed(f"construct {name}: {document} is {by_name[document][1]}")
        if "-" in (alone, nested, wrong):
            raise Failed(f"construct {name}: a document alone, nested and wrong is required")
        if japanese != "-" and not check.JAPANESE.search((HERE / "corpus" / japanese).read_text()):
            raise Failed(f"construct {name}: {japanese} has no Japanese text")
    if sorted(seen) != sorted(CONSTRUCTS):
        raise Failed(f"constructs.tsv differs from the design: {sorted(set(seen) ^ set(CONSTRUCTS))}")
    print(f"{len(seen)} constructs, each alone, nested and wrong", flush=True)


def checks(run_dir):
    enabled = fault_controls.wanted("verify:typeset-latex", [
        (name, Path("odin/typeset") / file, old) for name, file, old, *_ in MUTANTS
    ])
    if sys.platform != "darwin":
        raise Failed("macOS is required")
    typst = shutil.which("typst")
    if typst is None:
        raise Failed(f"typst {check.COMPILER_VERSION} is not on PATH")
    typst = str(Path(typst).resolve())
    if f"typst {check.COMPILER_VERSION}" not in check.run([typst, "--version"]).stdout:
        raise Failed(f"typst {check.COMPILER_VERSION} is required")
    os.environ.update({"TMPDIR": str(run_dir), "TMP": str(run_dir), "TEMP": str(run_dir)})
    env = check.Env(run_dir, typst)
    all_rows, digests = check.rows()
    by_name = {r[0]: r for r in all_rows}
    latex = [r for r in all_rows if r[0].endswith(".tex")]
    constructs(by_name)
    pinned_w3 = Path(check.W3).is_file() and hashlib.sha256(Path(check.W3).read_bytes()).hexdigest() == check.W3_SHA256
    if not pinned_w3:
        print("NOTE: the Japanese font file is not the measured one; Japanese rows do not compare with Rust")

    stall = run_dir / "stall"  # no test here starts a child
    names = re.findall(r"@\(test\)\n(\w+) ::", (ROOT / PKG / TEST_FILE).read_text())
    if not names:
        raise Failed(f"{TEST_FILE} has no test")
    failures = []
    with concurrent.futures.ThreadPoolExecutor(check.WORKERS) as pool:
        for mode, flags in check.MODES:
            render = run_dir / f"render-{mode}"
            check.run(["odin", "build", HERE / "render", "-vet", *flags, f"-out:{render}"])
            scratch = run_dir / f"scratch-{mode}"
            scratch.mkdir()
            exe, job = check.build_tests(ROOT, run_dir, f"package-{mode}", flags, stall, typst)
            tests = pool.submit(check.passed, exe, job, names)
            judged = list(pool.map(
                lambda r: check.judge(env, render, scratch, r, digests, pinned_w3, f"{mode}-{r[0]}"), latex))
            drawn = 0
            for row, (ok, line) in zip(latex, judged):
                print(("ok   " if ok else "FAIL ") + line, flush=True)
                if not ok:
                    failures.append(f"-o:{mode} {line}")
                elif row[1] != "refused":
                    drawn += 1
            print(f"-o:{mode}: ran {len(latex)} LaTeX documents, {drawn} with pages", flush=True)
            if len(latex) < MIN_RAN or drawn < MIN_PAGES:
                failures.append(f"-o:{mode}: too few LaTeX documents: {len(latex)} ran, {drawn} with pages")
            if list(scratch.iterdir()):
                failures.append(f"-o:{mode}: the corpus left files in the scratch root")
            ok, proc = tests.result()
            print(f"-o:{mode}: {len(names)} unit tests passed" if ok else proc.stdout, flush=True)
            if not ok:
                failures.append(f"-o:{mode}: the unit tests failed")
        if failures:
            raise Failed("the controls need an unchanged tree that passes:\n" + "\n".join(failures))

        jobs = [pool.submit(check.control, env, run_dir, m, by_name, digests, pinned_w3, stall) for m in MUTANTS] if enabled else []
        for job in jobs:
            try:
                print(job.result(), flush=True)
            except Failed as e:
                print(f"FAIL {e}", flush=True)
                failures.append(str(e))
    if failures:
        raise Failed("\n".join(failures))


def main():
    root = check.run([sys.executable, "-B", "scripts/odin_paths.py"]).stdout.strip()
    Path(root).mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix="run.", dir=root)).resolve()
    print(f"run directory {run_dir}", flush=True)
    try:
        checks(run_dir)
    except Failed as e:
        print(f"GATE FAILED\n{e}", flush=True)
        return 1
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)
    print("ALL CHECKS PASSED", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
