#!/usr/bin/env python3
"""Keep shared geometry and key names in Gekko (run: mise run verify:gekko-geometry).

1. Scan production Odin for private copies of what Gekko owns: rectangle overlap, half-open
   hit tests, segment clipping and hand-made key code constants. ALLOWED names every copy
   that stays and why; an entry that no longer matches fails too.
2. Run the adoption tests in every selected mode.
3. Mutation controls: the scan must reject deleted code put back, and each behaviour mutant
   must build and then fail in the named test.

Logs and private copies stay in a unique gekko-geometry.* in the Raven output directory.
"""
import concurrent.futures
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "scripts"))
import fault_controls
import raven_home
import check_jobs  # noqa: E402
import check_modes  # noqa: E402

ROOT = Path(__file__).resolve().parents[2]
NAME = r"([A-Za-z_][\w.]*)"
RULES = {
    # max(a.x, b.x): the near edge of an overlap of two rectangles
    "overlap": re.compile(rf"\bmax\({NAME}\.(x|left|x0|min_x), {NAME}\.\2\)"),
    # p >= r.x && p < r.x + r.w
    "hit": re.compile(rf"{NAME} >= {NAME}\.(x|left) && \1 < \2\.\3 \+ \2\.(?:w|width)\b"),
    "segment": re.compile(r"\bclip_t\b"),
    "key": re.compile(r"(?m)^[ \t]*(?:KEY|KC)_\w+\s*::\s*(?:u16\()?\s*(?:0x[0-9A-Fa-f]+|\d+)\b"),
}
ALLOWED = {
    # The package may not import Gekko, or only the listed part of it; its own check says so.
    ("hit", "odin/bento_grid/frame.odin", "frame_hit_cell"): "headless package",
    ("hit", "odin/bento_grid/frame.odin", "frame_hit_row"): "headless package",
    ("hit", "odin/drawing_window/layout.odin", "box_contains"): "tests/drawing-layout/check.py forbids gekko/ui",
    ("overlap", "odin/pdf_embed/gpu.odin", "gfx_intersect"): "odin/pdf_embed/check.py lists the allowed imports",
    ("key", "odin/mac/hop_route/route.odin", "KEY_ESCAPE"): "gekko/window links AppKit",
    ("key", "odin/vim_policy/policy.odin", "KEY_BACKSPACE"): "gekko/window links AppKit",
    ("key", "odin/vim_policy/policy.odin", "KEY_ESCAPE"): "gekko/window links AppKit",
    ("key", "odin/vim_policy/policy.odin", "KEY_KEYPAD_ENTER"): "gekko/window links AppKit",
    ("key", "odin/vim_policy/policy.odin", "KEY_RETURN"): "gekko/window links AppKit",
    ("key", "odin/vim_policy/policy.odin", "KEY_TAB"): "gekko/window links AppKit",
    # Integer or overflow-checked boxes, or closed document rectangles: ui.area_* is for floats, half open.
    ("overlap", "odin/document_host/geometry.odin", "visible_intersection"): "integer cells",
    ("overlap", "odin/document_pdf/geometry.odin", "irect_intersect"): "integer pixels",
    ("overlap", "odin/document_view/snapshot.odin", "clip"): "integer boxes",
    ("overlap", "odin/rich_layout/clip.odin", "intersect"): "saturating i32",
    ("overlap", "odin/rich_layout/clip.odin", "clipped_media"): "saturating i32",
    ("overlap", "odin/rich_paint/geometry.odin", "box_intersect"): "integer pixels",
    ("overlap", "odin/video_pass/geometry.odin", "narrow"): "integer pixels",
    ("overlap", "odin/widgets/layout_geometry.odin", "intersect_ticks"): "integer ticks",
    ("overlap", "odin/pdf_embed/coords.odin", "page_rect_to_content"): "normalized page rectangle",
    ("overlap", "odin/pdf_embed/coords.odin", "rect_intersect"): "normalized page rectangle",
    ("overlap", "odin/pdf_embed/crop.odin", "project_highlights"): "normalized page rectangle",
    ("overlap", "odin/pdf_source/geometry.odin", "rect_intersect"): "PDF page rectangle, headless",
    ("overlap", "odin/pdf_source/images.odin", "clip_bounds"): "PDF page rectangle, headless",
    ("overlap", "odin/drawing_view/geometry.odin", "box_intersect"): "closure of drawing_window, see box_contains",
    # Not an overlap of two rectangles, or an overlap with another rule.
    ("overlap", "odin/page/text_place.odin", "layer_words_same_line"): "signed overlap of two u16 intervals against half the smaller extent",
    ("overlap", "odin/catalog_view/view.odin", "rect_intersect"): "snapshot reports the extent of an empty clip",
    ("hit", "odin/hop/controller.odin", "ctx_anchor"): "one axis only",
    ("overlap", "odin/metalview/caret_shape.odin", "shaped_caret"): "keeps a zero-width caret",
    ("overlap", "odin/mac/smoke.odin", "selection_quad_emitted"): "smoke measures painted area",
    ("overlap", "odin/composer/native/embedded.odin", "underline"): "orders two points",
    ("overlap", "odin/drawing/drawing.odin", "bbox_from_corners"): "orders two points",
    ("overlap", "odin/drawing_view/build.odin", "build_kind"): "orders two points",
    ("overlap", "odin/drawing_view/build.odin", "path_point"): "bounds of a path",
    ("overlap", "odin/lasso/geometry.odin", "on_segment"): "orders two points",
    ("overlap", "odin/page/selection.odin", "in_segment_box"): "orders two points",
    ("overlap", "odin/pdf_reader/geometry.odin", "drag_rect_polygon"): "orders two points",
    ("overlap", "odin/pdf_source/images.odin", "do_form"): "bounds of transformed corners",
    ("overlap", "odin/space_editor/frame.odin", "quad_of"): "bounds of transformed corners",
}
# test package -> tests that must run
TESTS = {
    "odin/bento_view/interaction": (
        "bento_interaction.test_tooltip_flips_above_and_fits_a_short_window",
        "bento_interaction.test_shared_edge_belongs_to_one_rectangle",
    ),
    "odin/bento_view/tests/render_consumer": (
        "render_consumer.test_panel_edges_fill_whole_device_pixels",
        "render_consumer.test_badge_pixels",
    ),
    "odin/terminal/app": ("main.test_key_names_match_the_physical_keys",),
    "odin/document_host/native": ("document_host_native.selected_outline_covers_all_four_edges",),
}
# label: (file, old, new, test package, failing test as an index in TESTS, file that must report it)
MUTANTS = {
    "tooltip-never-flips": (
        "odin/bento_view/interaction/route.odin", "flip = .Always", "flip = .Never",
        "odin/bento_view/interaction", 0, "shared_geometry_test.odin"),
    "closed-right-edge": (
        "odin/bento_view/interaction/geom.odin", "rect_contains :: ui.area_contains",
        "rect_contains :: proc \"contextless\" (r: Rect, x, y: f32) -> bool {\n"
        "\treturn x >= r.x && x <= r.x + r.w && y >= r.y && y <= r.y + r.h\n}",
        "odin/bento_view/interaction", 1, "shared_geometry_test.odin"),
    "unsnapped-panel": (
        "odin/bento_view/build.odin", "n, ok := 0, b.scale.x == b.scale.y", "n, ok := 0, b.scale.x < 0",
        "odin/bento_view/tests/render_consumer", 0, "panel_test.odin"),
    "delete-is-backspace": (
        "odin/terminal/app/host.odin", "case window.KEY_FORWARD_DELETE:\n\t\treturn \"delete\"",
        "case window.KEY_FORWARD_DELETE:\n\t\treturn \"backspace\"",
        "odin/terminal/app", 0, "key_name_test.odin"),
    "lost-outline-strip": (
        "odin/document_host/native/providers.odin", "in strips[:n]", "in strips[:n - 1]",
        "odin/document_host/native", 0, "outline_test.odin"),
}
# deleted code, put back in one file: (rule, file, text)
RETURNED = (
    ("overlap", "odin/hop/controller.odin",
     "private_meet :: proc(a, b: ui.Rect) -> f64 {\n\treturn max(a.x, b.x)\n}\n"),
    ("hit", "odin/strip_window/routing.odin",
     "private_hit :: proc(r: Rect, x: f64) -> bool {\n\treturn x >= r.x && x < r.x + r.width\n}\n"),
    ("segment", "odin/document_host/native/overlay.odin",
     "clip_t :: proc(p, q: f32) -> bool {\n\treturn p < q\n}\n"),
    ("key", "odin/drawing_window/plan.odin", "KEY_ESCAPE :: 53\n"),
)


def fail(message):
    raise SystemExit(f"verify:gekko-geometry: {message}")


def production():
    for folder, dirs, files in os.walk(ROOT / "odin"):
        here = Path(folder)
        dirs[:] = [d for d in dirs if d not in ("tests", "replay", "proofs") and not (here / d).is_symlink()]
        for name in files:
            if name.endswith(".odin") and not name.endswith("_test.odin"):
                yield here / name


def findings(rel, text):
    """(rule, file, enclosing top-level name) for each private copy; comments do not count."""
    text = re.sub(r"(?m)//.*$", "", text)
    if text.lstrip().startswith("#+test"):
        return set()
    # A file-level `when` block indents its declarations by one tab.
    blocks = [m.span() for m in re.finditer(r"(?ms)^when [^\n]*\{\n.*?^\}", text)]
    names = [(m.start(), m.group(2)) for m in re.finditer(r"(?m)^(\t?)(\w+)\s*::", text)
             if not m.group(1) or any(a < m.start() < b for a, b in blocks)]
    out = set()
    for rule, pattern in RULES.items():
        for m in pattern.finditer(text):
            if rule == "overlap" and m.group(1) == m.group(3):
                continue
            at = m.start() + len(m.group(0)) - len(m.group(0).lstrip())
            owner = [n for pos, n in names if pos <= at]
            out.add((rule, rel, owner[-1] if owner else ""))
    return out


def scan():
    found = set()
    for path in production():
        found |= findings(str(path.relative_to(ROOT)), path.read_text())
    extra, stale = sorted(found - ALLOWED.keys()), sorted(ALLOWED.keys() - found)
    if extra:
        fail("use vendor/gekko/ui or vendor/gekko/window instead of:\n" + "\n".join(map(str, extra)))
    if stale:
        fail("ALLOWED entries match nothing, remove them:\n" + "\n".join(map(str, stale)))
    for rule, rel, text in RETURNED:
        source = (ROOT / rel).read_text()
        new = findings(rel, source + "\n" + text) - findings(rel, source)
        if [n[0] for n in new] != [rule]:
            fail(f"control {rule}: returned code gave {new}")
        print(f"control {rule}: returned code rejected")
    print(f"scan: {len(found)} recorded copies, no other")


def test(root, package, tests, mode, out, label):
    log = out / f"{label}.log"
    flags = ["-vet", f"-collection:emaki={root / 'odin'}", f"-o:{mode}", "-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true"]
    code, text = check_jobs.test_binary(root / package, out / label, tests, flags, cwd=ROOT,
                                        env=dict(os.environ, MTL_DEBUG_LAYER="1", MISE_JOBS="1"))
    log.write_text(text + f"\nexit {code}\n")
    return code, text, log


def clean(out, package, mode):
    tests = TESTS[package]
    label = f"{package.replace('/', '-')}-{mode}"
    code, text, log = test(ROOT, package, tests, mode, out, label)
    count = f"Finished {len(tests)} test{'s' if len(tests) > 1 else ''} in"
    if code or count not in text or "successful" not in text:
        fail(f"{label}: exit {code}, see {log}")
    return f"{label}: {len(tests)} passed"


def mutant(out, label):
    rel, old, new, package, index, reporter = MUTANTS[label]
    name = TESTS[package][index]
    root = out / "copy" / label
    shutil.copytree(ROOT / "odin", root / "odin", symlinks=True, ignore=shutil.ignore_patterns("*.md", "proofs", "*.json"))
    (root / "tests").mkdir()
    (root / "vendor").symlink_to(ROOT / "vendor", target_is_directory=True)
    source = (root / rel).read_text()
    if source.count(old) != 1:
        fail(f"control {label}: {old!r} is not once in {rel}")
    (root / rel).write_text(source.replace(old, new))
    code, text, log = test(root, package, (name,), "none", out, f"mutant-{label}")
    # A build failure is not detection: the named test itself must report it.
    reported = re.search(rf"(?m)^\[ERROR\].*\[{re.escape(reporter)}:\d+:", text)
    if code == 0 or not reported or not re.search(r"Finished 1 test in .*The test failed", text):
        fail(f"control {label}: not rejected by {name}, exit {code}, see {log}")
    return f"control {label}: rejected by {name}"


def main():
    enabled = fault_controls.wanted("verify:gekko-geometry", [(label, *row[:2]) for label, row in MUTANTS.items()])
    scan()
    out = Path(tempfile.mkdtemp(prefix="gekko-geometry.", dir=raven_home.output_dir()))
    print("evidence", out, flush=True)
    with concurrent.futures.ThreadPoolExecutor(check_jobs.workers()) as pool:
        jobs = [pool.submit(clean, out, p, m) for p in TESTS for m in check_modes.modes()]
        if enabled:
            jobs += [pool.submit(mutant, out, label) for label in MUTANTS]
        errors = []
        for job in concurrent.futures.as_completed(jobs):
            try:
                print(job.result(), flush=True)
            except (SystemExit, subprocess.TimeoutExpired) as error:
                errors.append(str(error))
    if errors:
        fail("\n".join(errors))
    print("verify:gekko-geometry passed")


if __name__ == "__main__":
    main()
