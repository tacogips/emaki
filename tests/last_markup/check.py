#!/usr/bin/env python3
"""Gate of `mise run verify:last-markup`. See docs/migration/emaki-last-markup.md.

    python3 -B tests/last_markup/check.py OUT

In every build mode it runs the consumer tests, compares each Djot case with the frozen Rust
records, runs the LaTeX tests that hold the caption rules and renders the figure and table
documents. Then it builds mutated copies, each of which must fail at its named test or page.
Never runs Rust, writes an expectation or edits a tracked file. No window and no network.
"""
import concurrent.futures
import hashlib
import os
import re
import shutil
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls


def module(folder, name):
    """Imports one helper; two of the folders hold a check.py."""
    import importlib.util
    spec = importlib.util.spec_from_file_location(f"last_{name}", ROOT / folder / f"{name}.py")
    loaded = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(loaded)
    return loaded


sys.path.insert(0, str(ROOT / "tests/markup_djot"))
import compare  # noqa: E402
import last_cases  # noqa: E402
pages = module("tests/typeset_full", "check")
Failed = pages.Failed

HERE = Path("tests/last_markup")
CONSUMER_TESTS = 10
LEAST_STRICT, LEAST_DIVERGENT = 263, 10
LATEX_TESTS = ("templates_are_exact", "refusals_name_the_place", "work_is_linear_on_hostile_input",
               "every_allocation_failure_is_clean", "references_do_not_touch_other_documents")
FLOATS = re.compile(r"(fig_\w+|figure|table_\w+|tabular_float|caption_out|ref_numbers)\.tex")
LEAST_FLOATS = 16

# name, file, exact source text (must occur once), replacement, consumer test that must fail
MUTANTS = (
    ("label_ends_at_first_bracket", "odin/markup/labels.odin", "\t\t\treturn bracket_partner(p, from - 1)\n",
     "\t\t\tj += 1\n\t\t\tcontinue\n", "labels_balance_brackets"),
    ("caption_anywhere", "odin/markup/rows.odin",
     "if !table.on || table.qd != qd || table.frames != len(p.frames) {", "if table.frames > len(p.frames) {",
     "captions_belong_to_tables"),
    ("dash_before_closer_taken", "odin/markup/inline.odin", "L := plain_run_width(js, i, m, '-')",
     "L := run_of(js, i, m, '-')", "deletions_have_positions"),
    ("long_dashes_literal", "odin/markup/inline.odin", "case L >= 2:", "case L == 2 || L == 3:",
     "punctuation_runs_keep_positions"),
    ("long_dots_literal", "odin/markup/inline.odin", "j + 3 <= i + L; j += 3 {",
     "j + 3 <= i + L && L == 3; j += 3 {", "punctuation_runs_keep_positions"),
    ("empty_quotes_open", "odin/markup/quotes.odin", "p.toks[from].aux = 2 if hollow else 1",
     "p.toks[from].aux = 1 if hollow else 1", "quotes_have_sides_and_positions"),
    ("first_delimiter_only", "odin/markup_view/table.odin", "\t\tnext += 1\n", "\t\tnext += 1\n\t\tbreak\n",
     "delimiter_lines_keep_one_table"),
)
# name, file of odin/typeset, exact source text, replacement, document whose row must no longer hold
PAGE_MUTANTS = (
    ("text_after_caption_lost", "latex_float.odin", "if first < 0 || trailing && !top {", "if first < 0 {",
     "fig_middle.tex"),
    ("second_caption_lost", "latex_float.odin", "\t\tat = following\n", "\t\tat = min(following, -1)\n",
     "fig_twocap.tex"),
)


def test_flags(mode, exe):
    return ["-collection:emaki=odin", "-vet", *mode, "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
            "-define:ODIN_TEST_THREADS=1", f"-out:{exe}"]


def consumer(out, mode, flags):
    names = re.findall(r"@\(test\)\s*\n\s*(\w+)\s*::", (ROOT / HERE / "last_test.odin").read_text())
    if len(set(names)) != CONSUMER_TESTS or len(names) != CONSUMER_TESTS:
        raise Failed(f"consumer tests missing or duplicated: {names}")
    exe = out / f"consumer-{mode}"
    pages.run(["odin", "build", HERE, "-build-mode:test", *test_flags(flags, exe)])
    text = pages.run([exe, "-tests:" + ",".join("last_markup." + name for name in names)]).stdout
    if f"Finished {CONSUMER_TESTS} tests" not in text:
        raise Failed(f"consumer -o:{mode} did not finish {CONSUMER_TESTS} tests")
    return f"-o:{mode}: {CONSUMER_TESTS} consumer tests passed"


def differential(out, mode, flags, reference):
    exe = out / f"dump-{mode}"
    pages.run(["odin", "build", "tests/markup_djot/dump", "-collection:emaki=odin", "-vet", *flags, f"-out:{exe}"])
    text = pages.run([exe, out / "cases.txt"]).stdout
    if "# leaks=0 bad_frees=0" not in text:
        raise Failed(f"differential -o:{mode}: no clean allocator report")
    records = compare.parse_records(text)
    compare.check_inventory(records, mode)
    problems = compare.compare(reference, records)
    if problems:
        raise Failed(f"differential -o:{mode}:\n" + "\n".join(problems))
    strict, divergent = compare.counts()
    return f"-o:{mode}: {strict} strict and {divergent} divergence cases hold"


def latex(out, mode, flags, stall, typst):
    exe, job = pages.build_tests(ROOT, out, f"package-{mode}", flags, stall, typst)
    ok, proc = pages.passed(exe, job, LATEX_TESTS)
    if not ok:
        raise Failed(f"LaTeX tests -o:{mode}:\n{proc.stdout[-4000:]}")
    return f"-o:{mode}: {len(LATEX_TESTS)} LaTeX tests passed"


def floats(out, mode, flags, env, rows, digests, pinned):
    render, scratch = out / f"render-{mode}", out / f"scratch-{mode}"
    pages.run(["odin", "build", "tests/typeset_full/render", "-vet", *flags, f"-out:{render}"])
    scratch.mkdir()
    judged = [pages.judge(env, render, scratch, r, digests, pinned, f"{mode}-{r[0]}") for r in rows]
    for ok, line in judged:
        print(("ok   " if ok else "FAIL ") + line, flush=True)
    if not all(ok for ok, _ in judged) or list(scratch.iterdir()):
        raise Failed(f"figure and table documents -o:{mode}")
    return f"-o:{mode}: {len(judged)} figure and table documents hold"


def mutation(out, mutant):
    name, file, old, new, test = mutant
    tree = out / f"mutation-{name}"
    shutil.copytree(ROOT / "odin", tree / "odin", ignore=shutil.ignore_patterns("__pycache__"))
    shutil.copytree(ROOT / HERE, tree / HERE)
    (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    source = (tree / file).read_text()
    if source.count(old) != 1:
        raise Failed(f"mutation {name}: the anchor occurs {source.count(old)} times in {file}")
    (tree / file).write_text(source.replace(old, new))
    exe = tree / "tests.bin"
    pages.run(["odin", "build", HERE, "-build-mode:test", *test_flags(("-o:none", "-debug"), exe)], cwd=tree)
    proc = pages.run([exe, f"-tests:last_markup.{test}"], cwd=tree, expect=None)
    if proc.returncode <= 0 or not re.search(r"Finished 1 test in .*failed", proc.stdout):
        raise Failed(f"mutation {name}: {test} did not fail cleanly\n{proc.stdout[-4000:]}")
    return f"mutation {name}: rejected by {test}"


def collect(jobs):
    """Prints every result, then fails if one failed."""
    failures = []
    for job in jobs:
        try:
            print(job.result(), flush=True)
        except (Failed, compare.Failure) as error:
            print(f"FAIL {error}", flush=True)
            failures.append(str(error))
    if failures:
        raise Failed(f"{len(failures)} checks failed")


def main(out):
    enabled = fault_controls.wanted("verify:last-markup", [row[:3] for row in MUTANTS] + [(row[0], Path("odin/typeset") / row[1], row[2]) for row in PAGE_MUTANTS])
    out.mkdir(parents=True)
    if sys.platform != "darwin":
        raise Failed("macOS is required")
    found = shutil.which("typst")
    if found is None or f"typst {pages.COMPILER_VERSION}" not in pages.run([found, "--version"]).stdout:
        raise Failed(f"typst {pages.COMPILER_VERSION} is required on PATH")
    typst = str(Path(found).resolve())
    os.environ.update({"TMPDIR": str(out), "TMP": str(out), "TEMP": str(out)})
    compare.validate_manifest()
    strict = sum(len(cases) for cases in last_cases.STRICT.values())
    if strict < LEAST_STRICT or len(last_cases.DIVERGENT) < LEAST_DIVERGENT:
        raise Failed(f"cases of this slice: {strict} strict, {len(last_cases.DIVERGENT)} divergent")
    reference, _, _ = compare.load_reference()
    (out / "cases.txt").write_text(compare.case_lines())
    all_rows, digests = pages.rows()
    by_name = {r[0]: r for r in all_rows}
    rows = [r for r in all_rows if FLOATS.fullmatch(r[0])]
    if len(rows) < LEAST_FLOATS:
        raise Failed(f"only {len(rows)} figure and table documents")
    pinned = Path(pages.W3).is_file() and hashlib.sha256(Path(pages.W3).read_bytes()).hexdigest() == pages.W3_SHA256
    if not pinned:
        print("NOTE: the Japanese font file is not the measured one; Japanese rows do not compare with Rust")
    env = pages.Env(out, typst)
    stall = out / "stall"  # the package's tests need its path; none here starts a child
    with concurrent.futures.ThreadPoolExecutor(pages.WORKERS) as pool:
        jobs = []
        for mode, flags in pages.MODES:
            jobs += [pool.submit(consumer, out, mode, flags), pool.submit(differential, out, mode, flags, reference),
                     pool.submit(latex, out, mode, flags, stall, typst),
                     pool.submit(floats, out, mode, flags, env, rows, digests, pinned)]
        collect(jobs)
        # Controls count only after the unmodified tree passed.
        if enabled:
            jobs = [pool.submit(mutation, out, m) for m in MUTANTS]
            jobs += [pool.submit(pages.control, env, out, m, by_name, digests, pinned, stall) for m in PAGE_MUTANTS]
            collect(jobs)
    print("ALL CHECKS PASSED", flush=True)


if __name__ == "__main__":
    try:
        main(Path(sys.argv[1]).resolve())
    except (Failed, compare.Failure) as problem:
        raise SystemExit(f"GATE FAILED\n{problem}") from None
