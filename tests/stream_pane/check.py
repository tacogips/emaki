"""Checked and speed Stream pane fixtures, then the mutation controls.

Usage: check.py RUN_DIR SUITE_DIR. RUN_DIR is private to the run. SUITE_DIR holds
the unmutated test binaries SUITE-MODE that verify:stream-pane built; each clean
baseline selects its one test from them, so only the mutants are compiled here.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.insert(0, "tests")
import workspace_silent as silent
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import check_modes  # noqa: E402
sys.path.append(str(Path(__file__).resolve().parent))
import controls  # noqa: E402

PHASES = ("Init", "Service", "Draw", "Close")
SCENARIOS = {
    "full": [
        "utf16_boundaries", "japanese_composition", "cancel_routes", "refusals",
        "shortcuts_while_marked", "return_and_submit", "callback_starts_stream",
        "queries_and_rectangle", "stream_code_stream", "blur_during_conversion", "draft_kept",
    ],
    "close": [],
}
# name, file, original, replacement, package, test
MUTATIONS = [
    ("origin", "odin/composer/native/render.odin",
     "e.x, e.y = e.x + a.origin_x, e.y + a.origin_y", "e.x = e.x + a.origin_x",
     "odin/composer/native", "composer_native.embedded_panes_follow_body_origin"),
    ("follow", "odin/composer/native/embedded.odin",
     "if follow {return max(0, limit)}", "_ = follow",
     "odin/composer/native", "composer_native.embedded_follow_and_anchor"),
    ("late-append", "odin/workspace_host/stream_pane.odin",
     "\tif ws.closed {return nil, .Stale}\n", "",
     "odin/workspace_host", "emaki_workspace_host.stream_api_admission"),
    ("service-demand", "odin/workspace_host/stream_pane.odin",
     "b.stream.servicing = keep", "_ = keep",
     "odin/workspace_host", "emaki_workspace_host.stream_service_arming"),
    ("document-inset", "odin/workspace_host/lasso_document.odin",
     "b.body.x + DOC_PAD, b.body.y)", "b.body.x, b.body.y)",
     "odin/workspace_host/consumer", "main.document_lasso_at_1x"),
    ("document-copy", "odin/workspace_host/document.odin",
     "\ts.lasso_copy = {user = b, write = document_clip_write}\n", "",
     "odin/workspace_host/consumer", "main.document_lasso_copy_and_reload"),
]


# mutant -> the source and procedure that assert it, and every message the mutant
# must produce there. Line numbers and elapsed times are not compared.
EXPECTED = {
    "origin": ("embedded_test.odin", "embedded_panes_follow_body_origin",
               (r"expected input\.y to be 150\.5, got 100\.5", r"got 106\.5 want 156\.5",
                r"got 100 want 150", r"got 100\.5 want 150\.5")),
    # The scroll extents depend on text layout, so their values are not pinned.
    "follow": ("embedded_test.odin", "embedded_follow_and_anchor",
               (r"got 0 want [0-9.]+", r"expected changed && hit && !r\.a\.follow to be true",
                r"got [0-9.]+ want [0-9.]+")),
    "late-append": ("stream_pane_test.odin", "stream_api_admission",
                    (r"expected serr to be Stale, got None", r"expected aerr to be Stale, got None",
                     r"expected ferr to be Stale, got None")),
    "service-demand": ("stream_pane_test.odin", "stream_service_arming",
                       (r"expected probe\.calls to be 3, got 6",
                        r"expected !stream_demand\(&ws\) to be true")),
    "document-inset": ("lasso_document_test.odin", "document_lasso_case",
                       (r"expected first to be Point\{x = 2, y = 46\}, got Point\{x = 12, y = 46\}",)),
    "document-copy": ("lasso_document_test.odin", "document_lasso_copy_and_reload",
                      (r"expected board\.writes to be 1, got 0",
                       r"expected board\.value to be Second paragraph\., got ",
                       r"expected board\.writes to be 2, got 1", r"expected board\.writes to be 3, got 1",
                       r"expected board\.value to be Second revision\., got Second paragraph\.")),
}
# package -> the suite binary of verify:stream-pane that holds its tests.
SUITES = {
    "odin/composer/native": "embedded",
    "odin/workspace_host": "windowless",
    "odin/workspace_host/consumer": "stage",
}
# Every compiler start of this script, by output name.
BUILDS = []
RUNNER_STARTED = "Starting test runner"
REPORT = re.compile(r"\[(?:ERROR|FATAL) *\] --- \[[^\]]*\] \[([^:\]]+):\d+:(\w*)\(\)\] (.*)")


def test_report(output):
    """The runner's output and its error lines. A build or setup failure has no runner."""
    _, started, report = output.partition(RUNNER_STARTED)
    lines = report.splitlines()
    errors = [line for line in lines if line.startswith(("[ERROR", "[FATAL"))]
    memory = any(line.lstrip().startswith("+++ ") or "Memory failure" in line for line in lines)
    return bool(started), report, errors, memory


def one_test(report, result):
    return re.search(rf"^Finished 1 test in [^\n]*\. The test {result}\.$", report, re.M) is not None


def clean_pass(code, output):
    started, report, errors, memory = test_report(output)
    return code == 0 and started and one_test(report, "was successful") and not errors and not memory


def intended_failure(name, test, code, output):
    """Only the mutant's own assertions, all of them, in its own test."""
    source, procedure, patterns = EXPECTED[name]
    started, report, errors, memory = test_report(output)
    if code != 1 or not started or memory or not one_test(report, "failed"):
        return False
    if not re.search(rf"^ - {re.escape(test)}\s", report, re.M):
        return False
    missing = set(patterns)
    for line in errors:
        found = REPORT.fullmatch(line)
        if not found or found.group(1, 2) != (source, procedure):
            return False
        pattern = next((p for p in patterns if re.fullmatch(p, found[3])), None)
        if pattern is None:
            return False
        missing.discard(pattern)
    return not missing


def run_fixtures(out):
    for mode in check_modes.modes():
        binary = out / f"stream-pane-{mode}"
        BUILDS.append(binary.name)
        silent.build(["odin", "build", "tests/stream_pane", "-vet", "-collection:emaki=odin",
                      "-define:WORKSPACE_QUERY_FIXTURE=true", f"-o:{mode}", f"-out:{binary}"],
                     check_jobs.TIMEOUT)
        for case, expected in SCENARIOS.items():
            label = f"stream-pane {mode} {case}"
            result = silent.run_direct([binary, case], check_jobs.TIMEOUT)
            sys.stdout.write(result.stdout.decode(errors="replace"))
            sys.stderr.write(result.stderr.decode(errors="replace"))
            silent.require_inert(result, PHASES, label)
            result.check_returncode()
            lines = result.stdout.decode().splitlines()
            seen = [line.removeprefix("SCENARIO ") for line in lines if line.startswith("SCENARIO ")]
            if seen != expected or f"STREAM_PANE_OK {case}" not in lines:
                raise AssertionError(f"{label}: scenarios {seen}")


def process(argv, tree):
    """Returns the exit status and the complete output of one command."""
    done = subprocess.run(argv, cwd=tree, stdin=subprocess.DEVNULL, capture_output=True,
                          timeout=check_jobs.TIMEOUT)
    output = done.stdout.decode(errors="replace") + done.stderr.decode(errors="replace")
    return done.returncode, output


def run_test(binary, tree, test):
    """Selects one test from an already compiled test binary."""
    return process([str(binary), f"-tests:{test}"], tree)


def build_and_run(tree, binary, package, test):
    """Compiles the package of the tree once and runs one test of it. A failed build does not run."""
    BUILDS.append(binary.name)
    code, output = process(
        ["odin", "build", package, "-build-mode:test", "-collection:emaki=odin", "-vet",
         f"-o:{check_modes.modes()[0]}", "-define:ODIN_TEST_INLINE=true",
         "-define:ODIN_TEST_RANDOM_SEED=12345", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
         f"-out:{binary}"], tree)
    if code:
        return code, output
    code, report = run_test(binary, tree, test)
    return code, output + report


def run_mutations(out, suites):
    tree = out / "mutation-tree"
    out.mkdir(parents=True, exist_ok=True)
    # The packages import every vendored library, and their tests share helpers.
    for part in ("odin", "tests", "vendor/gekko", "vendor/odin-pdf", "vendor/raven/quint-odin"):
        # Links stay links, so that one package never has two paths.
        shutil.copytree(part, tree / part, symlinks=True,
                        ignore=shutil.ignore_patterns(".git"))
    for name, file, old, new, package, test in MUTATIONS:
        # The clean baseline is the suite binary of the unmutated sources.
        code, output = run_test(suites / f"{SUITES[package]}-{check_modes.modes()[0]}", None, test)
        if not clean_pass(code, output):
            raise AssertionError(f"baseline {test} is not clean:\n{output[-4000:]}")
        print("BASELINE_CLEAN", name, test, flush=True)
        path = tree / file
        original = path.read_text()
        if original.count(old) != 1:
            raise AssertionError(f"{name}: expected one match, found {original.count(old)}")
        path.write_text(original.replace(old, new))
        try:
            code, output = build_and_run(tree, out / f"mutant-{name}", package, test)
        finally:
            path.write_text(original)
        if path.read_text() != original:
            raise AssertionError(f"{name}: {file} was not restored")
        # A build failure, a survivor or any other failure proves nothing.
        if not intended_failure(name, test, code, output):
            raise AssertionError(f"{name}: {test} did not fail on its own assertion:\n{output[-4000:]}")
        print("MUTATION_REJECTED", name, test, flush=True)


def main():
    enabled = fault_controls.wanted("verify:stream-pane", [row[:3] for row in MUTATIONS])
    out = Path(sys.argv[1]).resolve()
    suites = Path(sys.argv[2]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    controls.run(sys.modules[__name__], out / "verdict-controls")
    BUILDS.clear()  # the controls compile nothing
    run_fixtures(out)
    if enabled:
        run_mutations(out, suites)
    wanted = ([f"stream-pane-{mode}" for mode in check_modes.modes()] +
              ([f"mutant-{name}" for name, *_ in MUTATIONS] if enabled else []))
    if BUILDS != wanted:
        raise AssertionError(f"builds {BUILDS}, expected {wanted}")
    print("STREAM_PANE_BUILDS_OK", len(BUILDS), "compiles,", (len(MUTATIONS) if enabled else 0), "clean baselines reused", flush=True)


if __name__ == "__main__":
    main()
