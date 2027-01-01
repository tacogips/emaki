#!/usr/bin/env python3
"""Run focused control tests, archive readback evidence and reject layout faults."""
import importlib.util
from pathlib import Path
import shutil
import struct
import sys
import zlib

TESTS = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location("hand4_check", TESTS / "hand4" / "check.py")
runner = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(runner)
import fault_controls

SUITES = {
    "controls": ("emaki_controls", ("example_placement", "natural_width_fits", "degenerate_room")),
    "controls/measure": ("emaki_control_measure", ("label_rests", "shorten_clusters", "edge_agreement", "caps_allocation_sweep")),
    "controls/inkcheck": ("emaki_control_inkcheck", ("centred_bar",)),
    "sprite_cache": ("emaki_sprite_cache", ("native_label_measurements", "native_make_needs_a_ready_painter_and_maps_stages")),
    "strip_window": ("emaki_strip_window", ("label_cases", "overlay_rollback", "title_refusal_keeps_the_panes")),
    "workspace_host/tool_band": ("workspace_tool_band", ("rows_by_hand", "short_pane_has_no_band", "wide_cell_is_hidden")),
    "workspace_host/consumer": ("main", (
        "control_pixels_at_1x", "control_pixels_at_2x", "chrome_shortens", "control_edges", "control_hits",
        "canvas_tools_pixels_at_1x", "canvas_tools_pixels_at_2x",
        "lasso_chrome_yields_in_the_first_composition_frame", "lasso_chrome_crops_with_a_panned_pane",
    )),
    "drawing_window": ("emaki_drawing_window", ("control_pixels", "control_widths")),
    "terminal/view": ("terminal_view", ("control_pixels",)),
    "rich_editor": ("rich_editor", ("canvas_tool_pixels",)),
    "document_host/native": ("document_host_native", ("action_pixels", "ink_pixels")),
    "bento_view/tests/render_consumer": ("render_consumer", ("control_pixels",)),
    "chart_view/tests/render_consumer": ("render_consumer", ("control_pixels",)),
}

PICTURE_SUITES = (
    "workspace_host/consumer", "drawing_window", "terminal/view", "rich_editor",
    "document_host/native", "bento_view/tests/render_consumer", "chart_view/tests/render_consumer",
)

CONTROLS = {
    "shifted-label": ("odin/controls/place.odin", "return (n - k) >> 1", "return (n - k) >> 1 + 2",
                      "workspace_host/consumer", "control_pixels_at_2x"),
    "fixed-width": ("odin/controls/place.odin", "return max(math.ceil(2*s.pad + icon + advance - 1e-6), minimum)",
                    "_ = icon\n\treturn max(60, minimum)", "controls", "natural_width_fits"),
    "no-ellipsis": ("odin/strip_window/label.odin", "if entry == nil || entry.advance > room + 1e-6 {",
                    "if entry == nil || (false && entry.advance > room + 1e-6) {",
                    "workspace_host/consumer", "chrome_shortens"),
    "no-cap-height": ("odin/controls/place.odin", "t.cap if t.cap > 0 else length(t.ascent - t.descent, scale)",
                      "length(t.ascent - t.descent, scale)", "controls/measure", "label_rests"),
    "old-hit-area": ("odin/workspace_host/book_tools.odin", "book_button(b,i)",
                     "dec.Rect{b.chrome.x+78+f64(i)*64,b.chrome.y+2,60,max(b.chrome.h-4,0)}",
                     "workspace_host/consumer", "control_hits"),
}


def chunk(kind, data):
    return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))


def png(ppm, destination):
    magic, size, depth, pixels = ppm.read_bytes().split(b"\n", 3)
    width, height = map(int, size.split())
    stride = 3 * width
    if magic != b"P6" or depth != b"255" or len(pixels) != stride * height:
        raise ValueError(f"bad PPM {ppm}")
    rows = b"".join(b"\0" + pixels[i:i + stride] for i in range(0, len(pixels), stride))
    destination.write_bytes(b"\x89PNG\r\n\x1a\n" +
                            chunk(b"IHDR", struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)) +
                            chunk(b"IDAT", zlib.compress(rows)) + chunk(b"IEND", b""))


def pictures(out):
    output = out / "pictures"
    output.mkdir()
    table = ["| Image | Window | Control | Scale | Box | Ink | Left top right bottom | Verdict | Note |",
             "|---|---|---|---:|---|---|---|---|---|"]
    passed = True
    for package in PICTURE_SUITES:
        for mode in runner.check_modes.modes():
            suite = out / f'{package.replace("/", "-")}-{mode}' / "pictures"
            if not list(suite.glob("*.ppm")):
                print(f"missing pictures in {suite}", flush=True)
                passed = False
    for ppm in sorted(out.glob("*/pictures/*.ppm")):
        name = f"{ppm.parent.parent.name}-{ppm.stem}.png"
        tsv = ppm.with_suffix(".tsv")
        try:
            png(ppm, output / name)
            lines = tsv.read_text().splitlines()[1:]
            if not lines:
                raise ValueError(f"empty measurement table {tsv}")
            shutil.copyfile(tsv, output / (name.removesuffix(".png") + ".tsv"))
            for line in lines:
                cells = [cell.replace("|", r"\|") for cell in line.split("\t")]
                if len(cells) != 8:
                    raise ValueError(f"invalid measurement row in {tsv}: {line!r}")
                table.append("| " + " | ".join([f"[{ppm.stem}](pictures/{name})", *cells]) + " |")
        except (OSError, ValueError) as error:
            print(error, flush=True)
            passed = False
    (out / "table.md").write_text("\n".join(table) + "\n")
    print(f"control images: {output}\ncontrol measurements: {out / 'table.md'}", flush=True)
    return passed


def main():
    out = Path(sys.argv[1]).resolve()
    out.mkdir(parents=True, exist_ok=True)
    controls = fault_controls.wanted("verify:control-layout", [(name, row[0], row[1]) for name, row in CONTROLS.items()])
    runner.SUITES = SUITES
    runner.CONTROLS = CONTROLS
    result = 1
    try:
        result = runner.run_all(out, controls)
    finally:
        captured = pictures(out)
    return result or int(not captured)


if __name__ == "__main__":
    sys.exit(main())
