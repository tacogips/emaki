#!/usr/bin/env python3
"""Build and run the rest-markup tests and four named mutation controls."""
import concurrent.futures
import re
import shutil
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "scripts"))
import fault_controls
import check_modes  # noqa: E402
import check_jobs  # noqa: E402

TIMEOUT = 1800
TESTS = {
    "markup_rest": ("tests/markup_rest", "rest_test.odin"),
    "typeset": ("odin/typeset", "latex_rare_test.odin"),
}
MUTANTS = (
    ("run_left", "odin/markup/runs.odin", "left := run_left(p, suffix, kind, end)",
     "left := min(0, run_left(p, suffix, kind, end))", "markup_rest", "rest_runs"),
    ("lazy_all", "odin/markup/scan.odin", "lazy_line :: proc(p: ^Parser, lo, hi: int) -> bool {",
     "lazy_line :: proc(p: ^Parser, lo, hi: int) -> bool {\n\tif lo <= hi {\n\t\treturn true\n\t}", "markup_rest", "rest_quotes"),
    ("item_kept", "odin/markup/markers.odin", "p.item.on = false", "_ = p.item.on",
     "markup_rest", "rest_items"),
    ("mu_unit", "odin/typeset/latex_rare.odin", '"em / 18"', '"em"', "typeset", "rare_lengths"),
)


def run(argv, tree, log):
    with log.open("w") as stream:
        print("$", *argv, file=stream, flush=True)
        try:
            proc = check_jobs.run_limited(argv, units=check_jobs.command_units(argv), cwd=tree, stdout=stream, stderr=subprocess.STDOUT,
                                  stdin=subprocess.DEVNULL, timeout=TIMEOUT)
        except subprocess.TimeoutExpired as exc:
            print(f"timeout after {exc.timeout} seconds", file=stream)
            raise RuntimeError(f"command timed out, log {log}") from exc
        print(f"exit {proc.returncode}", file=stream)
    return proc.returncode, log.read_text()


def build(tree, output, suite, mode):
    pkg, _ = TESTS[suite]
    exe = output / "tests"
    log = output / "build.log"
    code, _ = run(["odin", "build", pkg, "-build-mode:test", "-thread-count:1", "-debug", "-vet", f"-o:{mode}",
                   "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_THREADS=1",
                   f"-out:{exe}"], tree, log)
    if code != 0:
        raise RuntimeError(f"{suite} build exited {code}, log {log}")
    return exe


def baseline(out, suite, mode):
    _, file = TESTS[suite]
    pkg = ROOT / TESTS[suite][0]
    tests = re.findall(r"@\(test\)\n(\w+) ::", (pkg / file).read_text())
    if not tests or len(tests) != len(set(tests)):
        raise RuntimeError(f"{suite}: invalid test list")
    job = out / f"{suite}-{mode}"
    job.mkdir()
    exe = build(ROOT, job, suite, mode)
    names = ",".join(f"{suite}.{test}" for test in tests)
    log = job / "run.log"
    code, report = run([exe, f"-tests:{names}"], ROOT, log)
    if code != 0 or not re.search(rf"Finished {len(tests)} tests? in ", report):
        raise RuntimeError(f"{suite} -o:{mode} did not pass its selected tests, log {log}")
    return f"{suite} -o:{mode}: {len(tests)} tests passed"


def mutation(out, mutant):
    name, path, old, new, suite, test = mutant
    job = out / name
    tree = job / "tree"
    tree.mkdir(parents=True)
    if suite == "typeset":
        shutil.copytree(ROOT / "odin", tree / "odin", symlinks=True)
        (tree / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    else:
        shutil.copytree(ROOT / "odin/markup", tree / "odin/markup")
        shutil.copytree(ROOT / "tests/markup_rest", tree / "tests/markup_rest")
    file = tree / path
    source = file.read_text()
    if source.count(old) != 1:
        raise RuntimeError(f"{name}: expected one mutation anchor in {path}")
    file.write_text(source.replace(old, new, 1))
    exe = build(tree, job, suite, check_modes.modes()[0])
    log = job / "run.log"
    code, report = run([exe, f"-tests:{suite}.{test}"], tree, log)
    if code != 1 or "Finished 1 test in " not in report or "[ERROR]" not in report:
        raise RuntimeError(f"{name}: {test} did not report the expected failure, log {log}")
    return f"{name}: {test} rejected the mutation"


def main(out):
    enabled = fault_controls.wanted("verify:emaki-rest-markup", [row[:3] for row in MUTANTS])
    out.mkdir(parents=True, exist_ok=True)
    with concurrent.futures.ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        checks = [pool.submit(baseline, out, suite, mode) for mode in check_modes.modes() for suite in TESTS]
        for job in checks:
            print(job.result(), flush=True)
        if enabled:
            controls = [pool.submit(mutation, out, mutant) for mutant in MUTANTS]
            for job in controls:
                print(job.result(), flush=True)


if __name__ == "__main__":
    main(Path(sys.argv[1]).resolve())
