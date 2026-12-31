"""Reject four semantic mutants through their named Odin regression tests."""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls
import check_jobs
import check_modes

SUITES = (
    ("window", "odin/rich_editor", (
        "reading_areas_tile", "reading_edge_table", "reading_one_turn_per_gesture",
        "reading_start_offset_once", "reading_select_copy_act", "reading_replace_ends_drag",
        "reading_refuses_bad_options",
    )),
    ("source", "odin/pdf_source", (
        "outline_positions", "outline_list_matches_outline", "supplied_find_select_copy",
        "supplied_refusals_and_leases", "supplied_concurrent",
    )),
    ("reader", "odin/pdf_reader", ("reader_point_jump",)),
)

MUTATIONS = (
    ("gesture-latch", "window", "odin/rich_editor/reading_window.odin",
     "over && run.o.edge != nil && !run.turned", "over && run.o.edge != nil",
     "rich_editor.reading_one_turn_per_gesture", "momentum cannot turn again"),
    ("strict-edge", "window", "odin/rich_editor/reading_model.odin",
     "if next > limit", "if next >= limit",
     "rich_editor.reading_edge_table", "strict edge crossing"),
    ("outline-y", "source", "odin/pdf_source/outline_position.odin",
     "info.h-clamp(dy, 0, info.h)", "clamp(dy, 0, info.h)",
     "pdf_source.outline_positions", "destination maps to displayed page coordinates"),
    ("supplied-locate", "source", "odin/pdf_source/text.odin",
     "supplied_matches(st, index, query, allocator); supplied {return boxes, err}",
     "supplied_matches(st, index, query, allocator); supplied {delete(boxes, allocator); _ = err}",
     "pdf_source.supplied_find_select_copy", "locate uses supplied whole-word boxes"),
)
ERROR = re.compile(r"^\[ERROR *\].*\[(?:[^\]]*:)?\d+:(\w+)\(\)\] (.*)$", re.M)


def process(args, cwd, log):
    with log.open("w") as output:
        print(shlex.join(args), file=output, flush=True)
        try:
            code = check_jobs.run_limited(args, units=check_jobs.command_units(args), cwd=cwd, stdin=subprocess.DEVNULL, stdout=output,
                                  stderr=subprocess.STDOUT, timeout=check_jobs.TIMEOUT).returncode
        except subprocess.TimeoutExpired:
            code = 124
        print(f"exit={code}", file=output)
    return code, log.read_text(errors="replace")


def run_suite(out, mode, suite):
    name, package, tests = suite
    binary = out / f"{name}-{mode}"
    log = out / f"{name}-{mode}.log"
    module = Path(package).name
    code, report = check_jobs.test_binary(
        package, binary, [f"{module}.{test}" for test in tests],
        ["-vet", f"-o:{mode}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"], cwd=ROOT,
        keep=check_modes.controls(),
    )
    log.write_text(report + f"\nexit={code}\n")
    expected = "The test was successful" if len(tests) == 1 else "All tests were successful"
    if code or not re.search(rf"^Finished {len(tests)} tests? in .*\. {expected}\.$", report, re.M):
        raise RuntimeError(f"{name}: suite exit {code}, log {log}")
    print(f"SUITE_PASSED {name} {mode} exit {code} {log}", flush=True)


def run_control(out, mode, mutation):
    name, suite, file, anchor, replacement, test, assertion = mutation
    baseline = out / f"{suite}-{mode}"
    control_log = out / f"{name}-baseline.log"
    code, report = process([str(baseline), f"-tests:{test}"], ROOT, control_log)
    if code or not re.search(r"^Finished 1 test in .*\. The test was successful\.$", report, re.M):
        raise RuntimeError(f"{name}: baseline check exit {code}, log {control_log}")

    tree = out / f"tree-{name}"
    for part in ("odin", "tests", "examples"):
        shutil.copytree(ROOT / part, tree / part, symlinks=True)
    (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    try:
        source = tree / file
        original = source.read_text()
        if original.count(anchor) != 1:
            raise RuntimeError(f"{name}: expected one mutation anchor in {file}")
        source.write_text(original.replace(anchor, replacement))
        binary = out / f"mutant-{name}"
        build_log = out / f"{name}-build.log"
        code, _ = process(
            ["odin", "build", str(Path(file).parent), "-build-mode:test", "-vet",
             "-thread-count:1", f"-o:{mode}", "-define:ODIN_TEST_THREADS=1",
             "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}"],
            tree, build_log,
        )
        if code:
            raise RuntimeError(f"{name}: mutant build exit {code}, log {build_log}")
        log = out / f"{name}-mutant.log"
        code, report = process([str(binary), f"-tests:{test}"], tree, log)
        procedure = test.split(".", 1)[1]
        errors = ERROR.findall(report)
        expected = (
            code == 1
            and re.search(r"^Finished 1 test in .*\. The test failed\.$", report, re.M)
            and re.search(rf"^ - {re.escape(test)}\s", report, re.M)
            and "[FATAL" not in report
            and "Memory failure" not in report
            and errors
            and all(proc == procedure and assertion in message for proc, message in errors)
        )
        if not expected:
            raise RuntimeError(f"{name}: unexpected mutant exit {code}, log {log}")
        return name, test, log
    finally:
        shutil.rmtree(tree)


def main(out):
    enabled = fault_controls.wanted("verify:emaki-reading", [(row[0], row[2], row[3]) for row in MUTATIONS])
    modes = check_modes.modes()
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as executor:
        suites = [executor.submit(run_suite, out, mode, suite) for mode in modes for suite in SUITES]
        for suite in suites:
            suite.result()
        if enabled:
            jobs = [executor.submit(run_control, out, modes[0], mutation) for mutation in MUTATIONS]
            for job in jobs:
                name, test, log = job.result()
                print(f"CONTROL_REJECTED {name} {test} {log}", flush=True)


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve(strict=True))
