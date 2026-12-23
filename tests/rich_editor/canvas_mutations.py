"""Require isolated canvas mutants to fail their test after a successful build.

The sources are copied into a private directory under TMPDIR. The checkout is never edited.
Every selected test must first pass unmodified, and a mutant that does not build is an error.
"""
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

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


def build_and_run(work, suite, test):
    package, name, _ = suite
    binary = work / "mutant-test"
    binary.unlink(missing_ok=True)
    build = subprocess.run(
        ["odin", "build", package, "-build-mode:test", "-define:ODIN_TEST_INLINE=true",
         "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true", "-define:ODIN_TEST_FANCY=false",
         f"-define:ODIN_TEST_NAMES={name}.{test}", f"-out:{binary}"],
        cwd=work, capture_output=True, text=True, timeout=600)
    assert build.returncode == 0, f"{test}: build failed\n{build.stdout}{build.stderr}"
    run = subprocess.run([binary], cwd=work, capture_output=True, text=True, timeout=180)
    output = run.stdout + run.stderr
    assert re.search(r"Finished 1 test\b", output), f"{test}: selector did not run one test\n{output}"
    return run.returncode, output


def main():
    with tempfile.TemporaryDirectory(prefix="canvas-mutants.") as private:
        work = Path(private)
        for tree in ("odin", "vendor", "tests/render_frame", "tests/rich_editor"):
            shutil.copytree(ROOT / tree, work / tree, symlinks=True)
        for suite, test in dict.fromkeys((m[4], m[5]) for m in MUTANTS):
            code, output = build_and_run(work, suite, test)
            assert code == 0, f"unmodified control failed: {test}\n{output}"
        for label, source, old, new, suite, test in MUTANTS:
            path = work / source
            original = path.read_text()
            assert original.count(old) == 1, f"{label}: mutation site is not unique"
            path.write_text(original.replace(old, new))
            code, output = build_and_run(work, suite, test)
            path.write_text(original)
            assert code == 1 and suite[2] in output, f"{label} survived {test} (exit {code})\n{output}"
            print(f"Rejected mutant: {label}")


if __name__ == "__main__":
    main()
