"""Checked and speed Stream pane fixtures, then the mutation controls.

Usage: check.py RUN_DIR. The directory is private to the run.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.insert(0, "tests")
import workspace_silent as silent
sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import check_modes  # noqa: E402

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


def run_fixtures(out):
    for mode in check_modes.modes():
        binary = out / f"stream-pane-{mode}"
        silent.build(["odin", "build", "tests/stream_pane", "-vet", "-collection:emaki=odin",
                      "-define:WORKSPACE_QUERY_FIXTURE=true", f"-o:{mode}", f"-out:{binary}"], 900)
        for case, expected in SCENARIOS.items():
            label = f"stream-pane {mode} {case}"
            result = silent.run_direct([binary, case], 180)
            sys.stdout.write(result.stdout.decode(errors="replace"))
            sys.stderr.write(result.stderr.decode(errors="replace"))
            silent.require_inert(result, PHASES, label)
            result.check_returncode()
            lines = result.stdout.decode().splitlines()
            seen = [line.removeprefix("SCENARIO ") for line in lines if line.startswith("SCENARIO ")]
            if seen != expected or f"STREAM_PANE_OK {case}" not in lines:
                raise AssertionError(f"{label}: scenarios {seen}")


def run_test(tree, out, package, test, label):
    """Returns the exit status and whether exactly the named test ran."""
    done = subprocess.run(
        ["odin", "test", package, "-collection:emaki=odin", "-vet",
         "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_RANDOM_SEED=12345",
         "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-define:ODIN_TEST_NAMES={test}",
         f"-out:{out / label}"],
        cwd=tree, stdin=subprocess.DEVNULL, capture_output=True, timeout=900)
    output = done.stdout.decode(errors="replace") + done.stderr.decode(errors="replace")
    return done.returncode, re.search(r"Finished 1 test in", output) is not None, output


def run_mutations(out):
    tree = out / "mutation-tree"
    # The packages import every vendored library, and their tests share helpers.
    for part in ("odin", "tests", "vendor/gekko", "vendor/odin-pdf", "vendor/raven/quint-odin"):
        # Links stay links, so that one package never has two paths.
        shutil.copytree(part, tree / part, symlinks=True,
                        ignore=shutil.ignore_patterns(".git", ".raven"))
    for name, file, old, new, package, test in MUTATIONS:
        code, ran, output = run_test(tree, out, package, test, f"baseline-{name}")
        if code != 0 or not ran:
            raise AssertionError(f"baseline {test} failed:\n{output[-4000:]}")
        path = tree / file
        original = path.read_text()
        if original.count(old) != 1:
            raise AssertionError(f"{name}: expected one match, found {original.count(old)}")
        path.write_text(original.replace(old, new))
        try:
            code, ran, output = run_test(tree, out, package, test, f"mutant-{name}")
        finally:
            path.write_text(original)
        # A mutant that does not compile proves nothing: the test must run.
        if code == 0 or not ran:
            raise AssertionError(f"{name}: {test} did not run and fail:\n{output[-4000:]}")
        print("MUTATION_REJECTED", name, test, flush=True)


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    run_fixtures(out)
    run_mutations(out)


if __name__ == "__main__":
    main()
