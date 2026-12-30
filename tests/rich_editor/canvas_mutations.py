"""Require isolated canvas mutants to fail their test after a successful build.

The sources are copied into a private directory under TMPDIR. The checkout is never edited.
Each package is compiled once unmodified and every selected test must pass from that binary.
A mutant counts only when it builds and its own test fails with exactly its own diagnostics.
canvas_controls.py checks that verdict without compiling.
"""
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.path.append(str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
CONSUMER = ("tests/rich_editor", "rich_editor_canvas_consumer", "canvas_test.odin")
PRIVATE = ("odin/rich_editor", "rich_editor", "canvas_test.odin")
BLOCKS = ("odin/rich_editor", "rich_editor", "blocks_test.odin")
CANVAS = "odin/rich_editor/canvas.odin"
ATTACHMENT = "odin/rich_editor/blocks.odin"
SCALED = (
    "viewport = {layout.body.x * f64(req.pixels.x) / req.logical.x, "
    "layout.body.y * f64(req.pixels.y) / req.logical.y, "
    "layout.body.width * f64(req.pixels.x) / req.logical.x, "
    "layout.body.height * f64(req.pixels.y) / req.logical.y},"
)

# name, source, exact old text, replacement, suite, test
MUTANTS = [
    ("swapped rect and ellipse", CANVAS,
     "case .Rect: tool = .Rect\n\tcase .Ellipse: tool = .Ellipse",
     "case .Rect: tool = .Ellipse\n\tcase .Ellipse: tool = .Rect",
     CONSUMER, "public_toolbar_controls_draw_and_publish_only_changes"),
    ("clipped origin", ATTACHMENT, "viewport = layout.body,",
     "viewport = rp.rect_intersect(layout.body, req.clip),",
     CONSUMER, "public_offscreen_pixels_at_whole_and_fractional_scale"),
    ("scale applied twice", ATTACHMENT, "viewport = layout.body,", SCALED,
     CONSUMER, "public_offscreen_pixels_at_whole_and_fractional_scale"),
    ("wheel routed to text", CANVAS,
     "if p.blocks == nil || !p.focused || p.comp.active",
     "if p.blocks == nil || p.focused || p.comp.active",
     CONSUMER, "public_wheel_and_zoom_cells_clamp_without_scrolling"),
    ("live camera saved", ATTACHMENT, "header.camera = c.saved", "header.camera = c.doc.camera",
     CONSUMER, "public_export_keeps_the_camera_of_the_last_change"),
    ("history not published", CANVAS, "if .Changed in result.events {",
     "if .Changed in result.events && held.route != .Cell {",
     CONSUMER, "public_toolbar_controls_draw_and_publish_only_changes"),
    ("release reads cleared stamp", CANVAS, "held := incoming\n", "held := &b.gesture.stamp\n",
     PRIVATE, "canvas_release_snapshots_an_aliased_stamp"),
    ("element equality dropped", CANVAS, "a.element == b.element &&\n", "\n",
     PRIVATE, "canvas_stamp_mismatches_leave_the_held_press"),
    ("layout equality dropped", CANVAS, "a.layout == b.layout &&\n", "\n",
     PRIVATE, "canvas_stamp_mismatches_leave_the_held_press"),
    ("document guard dropped", CANVAS,
     "if incoming.document != b.document {return nil, false}", "",
     PRIVATE, "canvas_owner_guards_reject_a_matching_stale_stamp"),
    ("retired by slot alone", ATTACHMENT, "s.owner == frame", "s.owner.slot == frame.slot",
     BLOCKS, "editable_drawings_stay_pinned_until_retirement"),
]



def lines(*messages):
    return tuple(re.escape(message) for message in messages)


STORED = lines(*(f"expected is_red(sample(img, slot.x + {x}, slot.y + {y})) to be true"
                 for x, y in ((40, 40), (100, 40), (40, 70), (160, 100))))
PIXELS = lines(
    "expected is_red(sample(img, 80, 72)) to be true",
    "expected count(preview, stroke, is_blue) > 40 to be true",
    "expected count(committed, stroke, is_blue) > 40 to be true",
    "expected count(reopened, stroke, is_blue) > 40 to be true",
    "expected count(selected, outline, is_yellow) > 5 to be true",
    "expected is_red(sample(undone, 140, 72)) to be true")
# mutant -> the test file and, per procedure, every message it must produce there.
# Line numbers and elapsed times are not compared.
EXPECTED = {
    "swapped rect and ellipse": ("canvas_test.odin", {
        "public_toolbar_controls_draw_and_publish_only_changes": lines(
            "expected is_rect && rect.a == d.Pt{20, 20} && rect.b == d.Pt{60, 50} to be true",
            "expected is_oval && oval.a == d.Pt{90, 20} && oval.b == d.Pt{70, 60} && last.shape.fill.present to be true")}),
    "clipped origin": ("canvas_test.odin", {"expect_stored_rect": STORED, "pixels_at": PIXELS}),
    "scale applied twice": ("canvas_test.odin", {"expect_stored_rect": STORED, "pixels_at": PIXELS + lines(
        "expected count(committed, alias, is_blue) > 40 to be true")}),
    "wheel routed to text": ("canvas_test.odin", {
        "public_wheel_and_zoom_cells_clamp_without_scrolling": lines(
            "expected zoomed.handled && zoomed.redraw && !zoomed.changed to be true",
            "expected near(zoom_after_stroke(t, &s), 1.2) to be true",
            "expected ok && near(line.a.x, 20 / 1.2) && near(line.b.y, 60 / 1.2) to be true",
            "expected near(latest(t, &s).camera.zoom, 1.2) to be true",
            "expected zoom_after_stroke(t, &s) to be 4, got 1.2",
            "expected near(zoom_after_stroke(t, &s), 0.2) to be true",
            "expected near(zoom_after_stroke(t, &s), 0.4) to be true")}),
    "live camera saved": ("canvas_test.odin", {
        "public_export_keeps_the_camera_of_the_last_change": (
            r'expected export_bytes\(t, &s\) to be .*"camera":\{"panX":-20,"panY":10,"zoom":1\}.*, '
            r'got .*"camera":\{"panX":-30,"panY":10,"zoom":1\.2\}.*',)}),
    "history not published": ("canvas_test.odin", {
        "public_toolbar_controls_draw_and_publish_only_changes": lines(
            "expected click(&s, 1, UNDO).changed to be true",
            "expected click(&s, 1, REDO).changed to be true")}),
    "release reads cleared stamp": ("canvas_test.odin", {
        "canvas_release_snapshots_an_aliased_stamp": lines(
            "expected published && changed && err == .None to be true",
            "expected !gesture_live(p) && !previewing(&r.blocks) to be true",
            "expected shape_count(t, p) to be 1, got 0")}),
    "element equality dropped": ("canvas_test.odin", {
        "canvas_stamp_mismatches_leave_the_held_press": lines(
            "release field 3", *(f"held press, field {n}" for n in range(3, 9)),
            "expected send(p, .Up, to).changed to be true")}),
    "layout equality dropped": ("canvas_test.odin", {
        "canvas_stamp_mismatches_leave_the_held_press": lines(
            "release field 2", *(f"held press, field {n}" for n in range(2, 9)),
            "expected send(p, .Up, to).changed to be true",
            "expected shape_count(t, p) to be 1, got 0")}),
    "document guard dropped": ("canvas_test.odin", {
        "canvas_owner_guards_reject_a_matching_stale_stamp": lines(
            "guard 1", *(f"guard {n} changed the document" for n in range(1, 7)))}),
    "retired by slot alone": ("blocks_test.odin", {
        "editable_drawings_stay_pinned_until_retirement": lines(
            "expected close_blocks(&f.p) to be Busy, got None")}),
}
RUNNER_STARTED = "Starting test runner"
REPORT = re.compile(r"\[(?:ERROR|FATAL) *\] --- \[[^\]]*\] \[([^:\]]+):\d+:(\w*)\(\)\] (.*)")


def require(condition, message):
    """An explicit check: assert statements vanish under python -O."""
    if not condition:
        raise AssertionError(message)


def test_report(output):
    """The runner's report, its error lines and whether memory checks complained."""
    _, started, report = output.partition(RUNNER_STARTED)
    text = report.splitlines()
    errors = [line for line in text if line.startswith(("[ERROR", "[FATAL"))]
    memory = any(line.lstrip().startswith("+++ ") or "Memory failure" in line for line in text)
    return bool(started), report, errors, memory


def one_test(report, result):
    return re.search(rf"^Finished 1 test in [^\n]*\. The test {result}\.$", report, re.M) is not None


def clean_pass(code, output):
    started, report, errors, memory = test_report(output)
    return code == 0 and started and one_test(report, "was successful") and not errors and not memory


def intended_failure(label, suite, test, code, output):
    """Only the mutant's own diagnostics, all of them, in its own test."""
    source, procedures = EXPECTED[label]
    started, report, errors, memory = test_report(output)
    if code != 1 or not started or memory or not one_test(report, "failed"):
        return False
    if not re.search(rf"^ - {re.escape(suite[1])}\.{re.escape(test)}\s", report, re.M):
        return False
    missing = {(procedure, pattern) for procedure, patterns in procedures.items() for pattern in patterns}
    wanted = frozenset(missing)
    for line in errors:
        found = REPORT.fullmatch(line)
        if not found or found[1] != source:
            return False
        matched = [key for key in wanted if key[0] == found[2] and re.fullmatch(key[1], found[3])]
        if not matched:
            return False
        missing.difference_update(matched)
    return not missing


def build(work, suite, binary):
    """Compiles one package as a test binary. A failed build is an error, never a rejection."""
    done = subprocess.run(
        ["odin", "build", suite[0], "-build-mode:test", f"-o:{check_modes.modes()[0]}",
         "-define:ODIN_TEST_INLINE=true", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true",
         "-define:ODIN_TEST_FANCY=false", f"-out:{binary}"],
        cwd=work, capture_output=True, text=True, timeout=check_jobs.TIMEOUT)
    require(done.returncode == 0, f"{binary.name}: build failed\n{done.stdout}{done.stderr}")


def run_test(work, suite, binary, test):
    """Selects one test from an already compiled binary."""
    done = subprocess.run([str(binary), f"-tests:{suite[1]}.{test}"], cwd=work, capture_output=True,
                          text=True, timeout=check_jobs.TIMEOUT)
    return done.returncode, done.stdout + done.stderr


def main():
    with tempfile.TemporaryDirectory(prefix="canvas-mutants.") as private:
        work = Path(private)
        for tree in ("odin", "vendor", "tests/rich_editor"):
            shutil.copytree(ROOT / tree, work / tree, symlinks=True)
        baselines = {}
        for suite, test in dict.fromkeys((m[4], m[5]) for m in MUTANTS):
            if suite[0] not in baselines:
                baselines[suite[0]] = work / f"clean-{len(baselines)}"
                build(work, suite, baselines[suite[0]])
            code, output = run_test(work, suite, baselines[suite[0]], test)
            require(clean_pass(code, output), f"unmodified control failed: {test}\n{output}")
        for number, (label, source, old, new, suite, test) in enumerate(MUTANTS):
            path = work / source
            original = path.read_text()
            require(original.count(old) == 1, f"{label}: mutation site is not unique")
            binary = work / f"mutant-{number}"
            path.write_text(original.replace(old, new))
            try:
                build(work, suite, binary)
                code, output = run_test(work, suite, binary, test)
            finally:
                path.write_text(original)
            require(path.read_text() == original, f"{label}: {source} was not restored")
            require(intended_failure(label, suite, test, code, output),
                    f"{label} did not fail {test} as intended (exit {code})\n{output}")
            print(f"Rejected mutant: {label}", flush=True)


if __name__ == "__main__":
    if fault_controls.wanted("test:rich-editor", [row[:3] for row in MUTANTS]):
        main()
