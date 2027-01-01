"""Mutation controls of verify:rich-blocks.

Each mutant changes a private copy of the sources and must make one named test fail for
its own reason. A build failure, a trap or another test's failure is not a pass.
"""
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys

sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

# name, file, replacements, package, suite binary, test, message pattern, memory allowed
MUTATIONS = [
    ("composition-guard", "odin/rich_editor/editing.odin",
     [("if p.busy != 0 || p.comp.active || p.grant {", "if p.busy != 0 || p.grant {")],
     "odin/rich_tools", "tools", "rich_tools.composition_is_kept", r"expected re\.composing\(&r\.p\) to be true", False),
    ("drawing-pool", "odin/rich_editor/editing.odin",
     [("\tif e := rc.append_canvas(&p.cmds, &empty); e != .None {return Result{err = command_error(e)}}\n", "")],
     "odin/rich_editor", "editing", "rich_editor.empty_drawing_saved", r"expected len\(pool\) to be 1, got 0", False),
    # The pinned drawing keeps the pane, so what it owns is reported as leaked too.
    ("block-retire", "odin/workspace_host/draw.odin",
     [("\t\trich_frame_retired(b, s.rp_frame)\n", "")],
     "odin/workspace_host/consumer", "stage", "main.rich_drawing_in_flight_close",
     r"expected sw\.host_destroy\(h\) && s\.ws\.destroys == s\.ws\.nboxes to be true", True),
    ("unwanted-ready", "odin/rich_media/loader.odin",
     [("\t\te.cancelled = true // the worker frees it\n\t\treturn\n\t}\n\tfree_entry(l, at)",
       "\t\te.cancelled = true // the worker frees it\n\t\treturn\n\t}\n\tif e.state != .Ready {free_entry(l, at)}")],
     "odin/rich_media", "media", "rich_media.unwanted_results_do_not_stall", r"the seventh picture never became Ready", False),
    ("movie-seed", "odin/workspace_host/rich.odin",
     [("!b.video_inserted && len(b.ws.cfg.video) > 0 {", "!b.video_inserted {")],
     "odin/workspace_host/consumer", "stage", "main.rich_movie_mounts_on_insert", r"expected video\.src to be /nonexistent/emaki/missing\.mov, got ", False),
    ("key-repeat", "odin/rich_tools/tools.odin",
     [("if !repeat {r = press(t, t.focus)}", "r = press(t, t.focus)")],
     "odin/rich_tools", "tools", "rich_tools.keyboard", r"expected history\(&r\) to be 2, got 5", False),
    ("quote-source", "odin/workspace_host/book.odin",
     [("picked && b.kind == .Reader {", "picked && (b.kind == .Reader || b.kind == .Scans) {")],
     "odin/workspace_host/consumer", "stage", "main.scans_do_not_quote",
     r"expected d\.s\.ws\.quote to be , got > .*", False),
    ("access-name", "odin/rich_tools/access.odin",
     [("name = name(a)", "name = label(a)")],
     "odin/rich_tools", "tools", "rich_tools.nodes_follow_rows",
     r"expected node\.name to be Bold, got B", False),
    ("access-disabled", "odin/rich_tools/access.odin",
     [("|| !b.visible || b.disabled", "|| !b.visible")],
     "odin/rich_tools", "tools", "rich_tools.node_press_is_a_click",
     r"a disabled accessibility button handled a press", False),
    ("access-wake", "odin/view_access/access.odin",
     [("\ta.waiting = true\n", "")],
     "odin/view_access", "access", "view_access.press_comes_back_once",
     r"accepted press is not pending", False),
]
RUNNER_STARTED = "Starting test runner"
ERROR = re.compile(r"\[ERROR *\] --- \[[^\]]*\] \[([^:\]]+):\d+:(\w*)\(\)\] (.*)")


def process(argv, tree):
    done = check_jobs.run_limited(argv, units=check_jobs.command_units(argv), cwd=tree, stdin=subprocess.DEVNULL, capture_output=True,
                          timeout=check_jobs.TIMEOUT)
    return done.returncode, done.stdout.decode(errors="replace") + done.stderr.decode(errors="replace")


def one_test(report, result):
    return re.search(rf"^Finished 1 test in [^\n]*\. The test {result}\.$", report, re.M) is not None


def clean_pass(code, output):
    _, started, report = output.partition(RUNNER_STARTED)
    return (code == 0 and bool(started) and one_test(report, "was successful")
            and "[ERROR" not in report and "+++ " not in report)


def intended_failure(test, pattern, memory_allowed, code, output):
    """The named test failed on an assertion of its own procedure."""
    _, started, report = output.partition(RUNNER_STARTED)
    if code != 1 or not started or not one_test(report, "failed") or "[FATAL" in report:
        return False
    if not memory_allowed and ("+++ " in report or "Memory failure" in report):
        return False
    if not re.search(rf"^ - {re.escape(test)}\s", report, re.M):
        return False
    procedure = test.split(".", 1)[1]
    matched = False
    for line in report.splitlines():
        found = ERROR.fullmatch(line)
        if not found:
            continue
        if "Memory failure" in found[3] and memory_allowed:
            continue
        # A helper of the test file asserts on its behalf.
        if found[2] in (procedure, "toolbar_journey", "movies", "stage_close") and re.fullmatch(pattern, found[3]):
            matched = True
    return matched


def run_mutation(out, suites, mutation):
    name, file, replacements, package, suite, test, pattern, memory_allowed = mutation
    mode = check_modes.modes()[0]
    code, output = process([str(suites / f"{suite}-{mode}"), f"-tests:{test}"], None)
    if not clean_pass(code, output):
        raise AssertionError(f"baseline {test} is not clean:\n{output[-4000:]}")
    tree = out / f"tree-{name}"
    # Links stay links, so that one package never has two paths.
    for part in ("odin", "tests", "examples"):
        shutil.copytree(part, tree / part, symlinks=True, ignore=shutil.ignore_patterns(".git"))
    (tree / "vendor").symlink_to(Path("vendor").resolve())
    path = tree / file
    source = path.read_text()
    for old, new in replacements:
        if source.count(old) != 1:
            raise AssertionError(f"{name}: expected one match, found {source.count(old)}")
        source = source.replace(old, new)
    path.write_text(source)
    binary = out / f"mutant-{name}"
    code, output = process(
        ["odin", "build", package, "-build-mode:test", "-collection:emaki=odin", "-vet", f"-o:{mode}",
         "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_RANDOM_SEED=12345",
         "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}"], tree)
    if code:
        raise AssertionError(f"{name}: the mutant did not build:\n{output[-4000:]}")
    code, output = process([str(binary), f"-tests:{test}"], tree)
    if not intended_failure(test, pattern, memory_allowed, code, output):
        errors = "\n".join(line for line in output.splitlines() if line.startswith(("[ERROR", "[FATAL", " - ")))
        raise AssertionError(f"{name}: not rejected for its own reason (exit {code}):\n{errors[-6000:]}")
    shutil.rmtree(tree)
    asserted = [found[3][:160] for found in map(ERROR.fullmatch, output.splitlines()) if found]
    return name, test, asserted


def run(out, suites):
    if not fault_controls.wanted("verify:rich-blocks", [(f"{name}-{i}", path, old) for name, path, edits, *_ in MUTATIONS
                                               for i, (old, _) in enumerate(edits)]):
        return
    out.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=check_jobs.workers()) as pool:
        jobs = [pool.submit(run_mutation, out, suites, mutation) for mutation in MUTATIONS]
        for job in jobs:
            name, test, asserted = job.result()
            print("CONTROL_REJECTED", name, test, flush=True)
            for message in asserted:
                print("   ", message, flush=True)
