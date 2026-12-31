"""Build the offscreen hand-run regressions and check their deliberate faults."""

from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import check_jobs
import check_modes
import fault_controls

ROOT = Path(__file__).resolve().parents[2]
TIMEOUT = 1800
WORKERS = min(3, check_jobs.workers())
TASK = "test:rich-editor"
STRIP = "emaki_strip_window."
RICH = "rich_editor.refused_frame_keeps_the_window"

SUITES = {
    "gate": ("odin/draw_gate", ["emaki_draw_gate.permanent_refusal_is_paced"]),
    "strip": ("odin/strip_window", [STRIP + name for name in (
        "refused_pane_leaves_the_others", "rollback_survives_a_removed_pane",
        "encode_refusal_shows_the_reason", "frame_refusal_keeps_running", "gpu_error_still_ends",
    )]),
    "activation": ("odin/workspace_host", ["emaki_workspace_host.activation_once"]),
    "hand-run": ("odin/workspace_host/consumer", ["main." + name for name in (
        "leaving_rich_with_a_movie", "leaving_rich_with_everything", "sliver_needs_no_ticket", "refused_pane_is_named",
    )]),
    "replay": ("odin/draw_gate/replay", ["main.replay_reports_a_wrong_deadline"]),
}
# Each mutation must reach a test assertion through a successfully built executable.
MUTATIONS = [
    ("sliver-reaches-the-editor", "odin/workspace_host/draw.odin",
     "dec.rect_empty(rich_clip(b, pl))", "dec.rect_empty(b.body_clip)",
     "hand-run", "main.leaving_rich_with_a_movie"),
    ("refusal-ends-the-program", "odin/strip_window/compose.odin",
     "record_refusal(h, &rec.gate, now, row.id, .Draw, retry_gate.text_of(&rec.note))",
     "if status != .Ok {host_fail(h); return .Child}",
     "strip", STRIP + "refused_pane_leaves_the_others"),
    ("rollback-keeps-the-operation", "odin/strip_window/compose.odin",
     "slot_retire_tail(h, i, mark, .Discard)",
     "skip := mark\n\tskip.customs = len(h.slots[i].list.customs)\n\tslot_retire_tail(h, i, skip, .Discard)",
     "strip", STRIP + "refused_pane_leaves_the_others"),
    ("retry-without-deadline", "odin/draw_gate/gate.odin",
     "if !pending(g^) || now < g.at {return false}", "if !pending(g^) {return false}",
     "gate", "emaki_draw_gate.permanent_refusal_is_paced"),
    ("gpu-error-is-contained", "odin/strip_window/compose.odin",
     "if !ok {\n\t\t\thost_fail(h)\n\t\t}", "_ = ok",
     "strip", STRIP + "gpu_error_still_ends"),
    ("chrome-window-still-ends", "odin/rich_editor/window.odin",
     "h.layer.open == nil && !h.unattended", "h.layer.open == nil && !h.unattended && !h.frames.single",
     "rich-editor", RICH),
    ("stale-record-after-rollback", "odin/strip_window/compose.odin",
     "ri = find_rec(h, row.id)\n\t\t\t\tif ri < 0 {continue}\n\t\t\t\trec = &h.recs[ri]",
     "// Keep the old record address despite the rollback.",
     "strip", STRIP + "rollback_survives_a_removed_pane"),
    ("asked-retry-repeats", "odin/rich_editor/window.odin",
     "contained(h) && !demand && h.gate.refused", "contained(h) && !demand && !retry_gate.ready(h.gate, refusal_now())",
     "rich-editor", RICH),
    ("waiting-retry-is-lost", "odin/rich_editor/window.odin",
     "if contained(h) {retry_gate.postpone(&h.gate, refusal_now())}", "_ = h",
     "rich-editor", RICH),
]


def run(args, log, cwd=ROOT, expected=0):
    with log.open("w") as stream:
        result = check_jobs.run_limited(
            args, units=check_jobs.command_units(args), cwd=cwd, stdin=subprocess.DEVNULL,
            stdout=stream, stderr=subprocess.STDOUT, timeout=TIMEOUT,
        )
    print(f"{result.returncode} {log}", flush=True)
    output = log.read_text(errors="replace")
    if result.returncode != expected:
        raise AssertionError(f"{args}: exit {result.returncode}, expected {expected}\n{output[-5000:]}")
    return output


def build(package, binary, mode, log, cwd=ROOT):
    run(["odin", "build", package, "-build-mode:test", "-collection:emaki=odin", "-vet",
         f"-o:{mode}", "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_RANDOM_SEED=12345",
         "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", f"-out:{binary}"], log, cwd)


def test(binary, tests, log, cwd=ROOT, fail=False):
    output = run([str(binary), f"-tests:{','.join(tests)}"], log, cwd, int(fail))
    count = len(tests)
    if not re.search(rf"(?m)^Finished {count} tests? in ", output):
        raise AssertionError(f"Test count differs from {count}: {log}")
    if fail:
        procedure = tests[0].rsplit(".", 1)[1]
        if procedure == "leaving_rich_with_a_movie":
            procedure = "hand_run"
        named = re.search(rf"(?m)^ - {re.escape(tests[0])}\s+", output)
        assertion = re.search(rf"(?m)^\[ERROR *\][^\n]*:\d+:{procedure}\(\)\]", output)
        if not named or not assertion or "Memory failure" in output:
            raise AssertionError(f"No intended assertion failure from {tests[0]}: {log}")


def suite(mode, label, out):
    package, tests = SUITES[label]
    binary = out / f"{label}-{mode}"
    build(package, binary, mode, out / f"{label}-{mode}.build.log")
    test(binary, tests, out / f"{label}-{mode}.log")


def mutation(row, out, suites, rich):
    name, file, old, new, label, target = row
    mode = check_modes.modes()[0]
    package = "odin/rich_editor" if rich else SUITES[label][0]
    original = suites / ("rich-editor-debug" if rich else f"{label}-{mode}")
    test(original, [target], out / f"{name}.baseline.log")
    with tempfile.TemporaryDirectory(prefix=f"{name}-", dir=out) as scratch:
        tree = Path(scratch)
        for part in ("odin", "tests", "vendor/gekko", "vendor/odin-pdf", "vendor/raven/quint-odin"):
            shutil.copytree(ROOT / part, tree / part, symlinks=True,
                            ignore=shutil.ignore_patterns(".git", "__pycache__"))
        source = tree / file
        source.write_text(source.read_text().replace(old, new, 1))
        binary = out / name
        build(package, binary, mode, out / f"{name}.build.log", tree)
        test(binary, [target], out / f"{name}.log", tree, fail=True)


def main():
    out, suites = (Path(path).resolve() for path in sys.argv[1:3])
    action = sys.argv[3] if len(sys.argv) > 3 else "controls"
    out.mkdir(parents=True, exist_ok=True)
    with ThreadPoolExecutor(max_workers=WORKERS) as pool:
        if action == "suites":
            jobs = [pool.submit(suite, mode, name, suites) for mode in check_modes.modes() for name in SUITES]
        else:
            rich = action == "rich"
            rows = [row for row in MUTATIONS if (row[4] == "rich-editor") == rich]
            if not fault_controls.wanted(TASK, [row[:3] for row in rows]):
                return
            jobs = [pool.submit(mutation, row, out, suites, rich) for row in rows]
        failures = []
        for job in jobs:
            try:
                job.result()
            except (AssertionError, OSError, subprocess.TimeoutExpired) as error:
                failures.append(str(error))
        if failures:
            raise SystemExit("\n".join(failures))


if __name__ == "__main__":
    main()
