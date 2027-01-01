#+build darwin
package emaki_drawing_window

// The on-canvas toolbar painter. Real Gekko text (Core Text sprites) over contrasting
// quads, with visible active, pressed and disabled states, color chips, the status line and
// the mode indicator. One Toolbar_Payload belongs to one completion slot: it is built
// before encoding, owns its sprites until the slot is retired and is never shared with a
// slot that is still reachable by pending GPU work.

import controls "../controls"
import measure "../controls/measure"
import "base:runtime"
import "core:fmt"
import "core:strings"
import tools "../drawing_tools"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

// The clear color of the canvas background (a dark slate that the drawing view's grid and
// the swatch colors are designed against).
CANVAS_BACKGROUND :: [4]f64{0.18, 0.204, 0.251, 1}

COL_BAR :: [4]f32{0.09, 0.10, 0.13, 1}
COL_CELL :: [4]f32{0.22, 0.24, 0.30, 1}
COL_ACTIVE :: [4]f32{0.25, 0.47, 0.75, 1}
COL_PRESSED :: [4]f32{0.42, 0.62, 0.88, 1}
COL_DISABLED :: [4]f32{0.14, 0.15, 0.18, 1}
COL_TEXT :: [4]f32{0.93, 0.95, 0.97, 1}
COL_TEXT_OFF :: [4]f32{0.50, 0.52, 0.58, 1}
COL_WARN :: [4]f32{0.98, 0.80, 0.45, 1}

Toolbar_Payload :: struct {
	allocator: runtime.Allocator,
	quads:     [dynamic]gm.Quad,
	sprites:   [dynamic]^text.Sprite,
	draws:     [dynamic]text.Draw,
	live:      bool,
}

toolbar_release :: proc(tb: ^Toolbar_Payload) {
	if !tb.live {
		tb^ = {}
		return
	}
	for sp in tb.sprites {
		text.sprite_destroy(sp)
		free(sp, tb.allocator)
	}
	delete(tb.sprites)
	delete(tb.quads)
	delete(tb.draws)
	tb^ = {}
}

box_rect :: proc "contextless" (b: Box) -> gm.Rect {
	return gm.Rect{b.x, b.y, b.w, b.h}
}

add_quad :: proc(tb: ^Toolbar_Payload, b: Box, rgba: [4]f32, clip: Box) -> bool {
	_, err := append(&tb.quads, gm.Quad{bounds = box_rect(b), clip = box_rect(clip), rgba = rgba})
	return err == nil
}

@(private)
toolbar_spec :: proc(ctl: Ctl) -> controls.Spec {
	spec := controls.Spec{pad = controls.EDGE}
	if ctl == .Cyan || ctl == .Green || ctl == .Red {
		spec.icon = {controls.SWATCH_LARGE, controls.SWATCH_LARGE}
		spec.gap = controls.STANDARD_GAP
	}
	return spec
}

@(private)
toolbar_widths :: proc(allocator: runtime.Allocator) -> [CTL_COUNT]f64 {
	widths := ctl_min_widths()
	font: text.Font
	if text.font_init(&font, "", TEXT_PT, allocator) != .None do return widths
	defer text.font_destroy(&font)
	for ctl in Ctl {
		m, err := text.font_measure(&font, ctl_label(ctl))
		if err == .None {
			widths[int(ctl)] = controls.natural_width(m.advance, toolbar_spec(ctl), widths[int(ctl)])
		}
	}
	return widths
}

// lifetime: toolbar_fill owns font, tb owns the sprite on success, and line and bitmap own their data.
add_text :: proc(tb: ^Toolbar_Payload, tp: ^text.Painter, font: ^text.Font, scale: [2]f64, cap: int,
                 str: string, box: Box, rgba: [4]f32, spec: controls.Spec) -> (controls.Placed, bool) {
	if box.w <= 0 || box.h <= 0 do return {}, true
	bounds := controls.Rect{box.x, box.y, box.w, box.h}
	buf: [1024]u8
	shown, _, ok := measure.shorten(buf[:], font, str, controls.label_room(bounds, spec), tb.allocator, len(buf))
	if !ok do return {}, false
	if len(shown) == 0 do return controls.place(bounds, {}, spec, scale), true

	line: text.Line
	if text.line_init_font(&line, shown, font, tb.allocator) != .None do return {}, false
	defer text.line_destroy(&line)
	bm: text.Bitmap
	if text.rasterize(&bm, &line, rgba, scale, tb.allocator) != .None do return {}, false
	defer text.bitmap_destroy(&bm)
	m := measure.of_bitmap(text.line_metrics(&line), &bm, cap, rgba[3])
	p := controls.place(bounds, m, spec, scale)
	if text.bitmap_empty(&bm) do return p, true

	sp, alloc_err := new(text.Sprite, tb.allocator)
	if alloc_err != nil || sp == nil do return {}, false
	if text.upload(sp, tp, &bm) != .None {
		free(sp, tb.allocator)
		return {}, false
	}
	if _, e := append(&tb.sprites, sp); e != nil {
		text.sprite_destroy(sp)
		free(sp, tb.allocator)
		return {}, false
	}
	clip := box_rect(box)
	if !p.fits do clip = {p.clip.x, p.clip.y, p.clip.w, p.clip.h}
	_, derr := append(&tb.draws, text.Draw{sprite = sp, baseline = p.pen, clip = clip})
	return p, derr == nil
}

tool_name :: tools.tool_name
color_name :: tools.color_name

// The status line: active tool and color, width, zoom, mode, modified flag, then an
// actionable message when there is one. Allocated from the temp allocator.
status_line :: proc(f: Facts, message: string) -> string {
	sb := strings.builder_make(context.temp_allocator)
	if f.demo {
		strings.write_string(&sb, "Demo · changes are temporary")
	} else if f.read_only {
		strings.write_string(&sb, "Read-only")
	} else {
		strings.write_string(&sb, "Edit")
	}
	fmt.sbprintf(&sb, " · Tool %s · Color %s · Width %.1f · Zoom %d%%", tool_name(f.tool), color_name(f), f.width, int(f.zoom * 100 + 0.5))
	if f.dirty && !f.read_only {
		strings.write_string(&sb, " · Modified")
	}
	if len(message) > 0 {
		strings.write_string(&sb, " · ")
		strings.write_string(&sb, message)
	}
	return strings.to_string(sb)
}

// Builds every quad and glyph sprite of the toolbar for one frame. On failure the payload is
// released and false is returned.
toolbar_build :: proc(
	tb: ^Toolbar_Payload,
	allocator: runtime.Allocator,
	tp: ^text.Painter,
	target: paths.Target,
	l: ^Layout,
	f: Facts,
	pressed: Maybe(Ctl),
	message: string,
) -> bool {
	tb^ = {}
	tb.allocator = allocator
	tb.quads = make([dynamic]gm.Quad, 0, 64, allocator)
	tb.sprites = make([dynamic]^text.Sprite, 0, 24, allocator)
	tb.draws = make([dynamic]text.Draw, 0, 24, allocator)
	tb.live = true
	ok := toolbar_fill(tb, tp, target, l, f, pressed, message)
	if !ok {
		toolbar_release(tb)
	}
	return ok
}

toolbar_fill :: proc(tb: ^Toolbar_Payload, tp: ^text.Painter, target: paths.Target, l: ^Layout, f: Facts, pressed: Maybe(Ctl), message: string) -> bool {
	scale, sok := text.scale_for_target(target.logical.x, target.logical.y, target.pixels.x, target.pixels.y)
	if !sok do return false
	font: text.Font
	if text.font_init(&font, "", TEXT_PT, tb.allocator) != .None do return false
	defer text.font_destroy(&font)
	cap, cap_err := measure.cap_rows(&font, scale, tb.allocator)
	if cap_err != .None do return false
	bar := Box{0, 0, l.size.x, min(l.toolbar_h, l.size.y)}
	if !add_quad(tb, bar, COL_BAR, bar) {
		return false
	}
	pressed_ctl, has_pressed := pressed.?
	for ctl in Ctl {
		if !l.visible[ctl] {
			continue
		}
		cell := l.cells[ctl]
		st := ctl_state(f, ctl)
		col := COL_CELL
		txt := COL_TEXT
		switch {
		case !st.enabled:
			col = COL_DISABLED
			txt = COL_TEXT_OFF
		case has_pressed && pressed_ctl == ctl:
			col = COL_PRESSED
		case st.active:
			col = COL_ACTIVE
		}
		if !add_quad(tb, cell, col, bar) {
			return false
		}
		placed, ok := add_text(tb, tp, &font, scale, cap, ctl_label(ctl), cell, txt, toolbar_spec(ctl))
		if !ok do return false
		if placed.icon.w > 0 {
			rgba := swatch_rgba(ctl_swatch(ctl))
			icon := placed.icon
			if !add_quad(tb, {icon.x, icon.y, icon.w, icon.h}, {rgba[0], rgba[1], rgba[2], 1}, cell) do return false
		}
	}
	status := l.status
	if !add_quad(tb, status, COL_BAR, bar) {
		return false
	}
	scol := COL_TEXT
	if len(message) > 0 {
		scol = COL_WARN
	}
	_, ok := add_text(tb, tp, &font, scale, cap, status_line(f, message), status, scol, {align = .Start, pad = controls.EDGE})
	return ok
}

// Validates the sprite draws against the actual attachment before any encoder exists.
toolbar_validate :: proc(tb: ^Toolbar_Payload, tp: ^text.Painter, tex: ^gm.Target, logical: [2]f64) -> bool {
	return text.validate_draws(tp, tex, logical, tb.draws[:]) == .None
}

// Emits quads, then glyphs, into the borrowed encoder (full viewport, default raster state).
toolbar_emit :: proc(tb: ^Toolbar_Payload, renderer: ^gm.Renderer, tp: ^text.Painter, enc: ^gm.Encoder, tex: ^gm.Target, target: paths.Target) -> bool {
	if len(tb.quads) > 0 {
		gm.emit_quads(renderer, enc, target.logical, target.pixels, tb.quads[:], nil)
	}
	if len(tb.draws) > 0 {
		return text.emit_draws(tp, enc, tex, target.logical, tb.draws[:]) == .None
	}
	return true
}
