"""Run both page suites and verify six PDF text-range mutations."""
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

SUITES = {
    "page": (
        "ink_range_by_hand", "ink_cut_by_hand", "copies_map_or_are_refused",
        "ink_agrees_with_brute_force", "layer_boxes_by_hand", "source_without_the_call",
    ),
    "pdf_source": (
        "range_lines_and_columns", "range_block_runs", "range_rotated_and_cropped",
        "range_vertical_and_sideways", "range_ligature_hyphen_repeat",
        "range_refusals", "range_cancel_and_limit", "range_supplied_text",
        "range_allocation_sweep", "range_through_a_wrapper",
    ),
}

MUTATIONS = (
    ("gutter-bridged", "pdf_source", "text_range.odin",
     "return same_row(prev, next) &&", "return false && same_row(prev, next) &&",
     "range_lines_and_columns"),
    ("block-as-one-range", "pdf_source", "text_range.odin",
     "else if range_joinable(it.text, pending_hi, start)",
     "else if pending_hi <= start || range_joinable(it.text, pending_hi, start)",
     "range_block_runs"),
    ("copy-not-compared", "pdf_source", "text_range.odin",
     "if !page.ink_take(&rest, d.text[lo:hi]) do return 0, .Text_Differs, .None",
     'if !page.ink_take(&rest, d.text[lo:hi]) do rest = ""',
     "range_refusals"),
    ("space-counted", "page", "text_place.odin",
     "after = before\n\tfor r, i in part {\n\t\tif unicode.is_space(r) do continue",
     "after = before\n\tfor r, i in part {\n\t\tif false && unicode.is_space(r) do continue",
     "copies_map_or_are_refused"),
    ("cancel-ignored", "pdf_source", "text_range.odin",
     "if cancelled(m.cancel) {", "if false && cancelled(m.cancel) {",
     "range_cancel_and_limit"),
    ("vertical-ignored", "page", "text_place.odin",
     "return tall > wide", "return false && tall > wide",
     "layer_boxes_by_hand"),
)


def run(argv, cwd, log):
    with log.open("w") as stream:
        code = check_jobs.run_limited(
            argv, units=check_jobs.command_units(argv), cwd=cwd, stdin=subprocess.DEVNULL, stdout=stream,
            stderr=subprocess.STDOUT, timeout=check_jobs.TIMEOUT,
        ).returncode
    return code, log.read_text(errors="replace")


def build(cwd, package, mode, binary, log):
    code, _ = run([
        "odin", "build", f"odin/{package}", "-build-mode:test", "-vet",
        f"-o:{mode}", "-thread-count:1", "-define:ODIN_TEST_INLINE=true",
        "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
        f"-out:{binary}",
    ], cwd, log)
    if code != 0:
        raise RuntimeError(f"{package}: build failed (exit {code}, {log})")


def test_passes(argv, cwd, log, expected=None):
    code, output = run(argv, cwd, log)
    report = re.search(
        r"^Finished (\d+) tests? in [^\n]+\. (?:The test was|All tests were) successful\.$",
        output, re.M,
    )
    if code != 0 or not report or (expected is not None and int(report[1]) != expected):
        raise RuntimeError(f"test run failed (exit {code}, {log})")
    print(f"PASSED {report[1]} tests (exit {code}, {log})", flush=True)


def clean_suite(out, package, mode):
    label = f"{package}-{mode}"
    binary = out / label
    build(ROOT, package, mode, binary, out / f"{label}-build.log")
    test_passes([binary], ROOT, out / f"{label}-suite.log")
    names = ",".join(f"{package}.{test}" for test in SUITES[package])
    test_passes([binary, f"-tests:{names}"], ROOT, out / f"{label}-acceptance.log", len(SUITES[package]))


def run_control(out, mode, mutation):
    name, package, file, anchor, edit, procedure = mutation
    binary = out / f"mutant-{name}"
    test = f"{package}.{procedure}"
    flags = [f"-tests:{test}"]
    test_passes([out / f"{package}-{mode}", *flags], ROOT, out / f"{name}-clean.log", 1)
    with tempfile.TemporaryDirectory(prefix=f"{name}-", dir=out) as directory:
        tree = Path(directory)
        shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True)
        (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
        path = tree / "odin" / package / file
        original = path.read_text()
        if original.count(anchor) != 1:
            raise RuntimeError(f"{name}: expected one mutation site in {path}")
        path.write_text(original.replace(anchor, edit))
        build(tree, package, mode, binary, out / f"{name}-build.log")
        log = out / f"{name}-mutant.log"
        code, output = run([binary, *flags], tree, log)
    verdict = re.search(r"^Finished 1 test in [^\n]+\. The test failed\.$", output, re.M)
    assertion = re.search(rf"^\[ERROR *\][^\n]*:\d+:{procedure}\(\)\]", output, re.M)
    if code != 1 or not verdict or not assertion:
        raise RuntimeError(f"{name}: expected an assertion failure (exit {code}, {log})")
    print(f"MUTATION_REJECTED {name} {test} (exit {code}, {log})", flush=True)


def main():
    enabled = fault_controls.wanted("verify:pdf-hit-outline", [(name, Path("odin") / package / file, old) for name, package, file, old, *_ in MUTATIONS])
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    modes = check_modes.modes()
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        suites = [pool.submit(clean_suite, out, package, mode) for mode in modes for package in SUITES]
        for suite in suites:
            suite.result()
        if enabled:
            for _ in pool.map(lambda mutation: run_control(out, modes[0], mutation), MUTATIONS):
                pass
    print("PDF_HIT_OUTLINE_OK", flush=True)


if __name__ == "__main__":
    main()
