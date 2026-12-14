#+build darwin
package emaki_drawing_window

// The on-canvas toolbar painter. Real Gekko text (Core Text sprites) over contrasting
// quads, with visible active, pressed and disabled states, color chips, the status line and
// the mode indicator. One Toolbar_Payload belongs to one completion slot: it is built
// before encoding, owns its sprites until the slot is retired and is never shared with a
// slot that is still reachable by pending GPU work.

import "base:runtime"
import "core:fmt"
import "core:strings"
import d "../drawing"
import gm "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import MTL "vendor:darwin/Metal"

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

// One line of text in `box`, clipped to it. Centered on the box or left aligned with a
// small inset. Empty text and a fully transparent bitmap add nothing.
add_text :: proc(tb: ^Toolbar_Payload, tp: ^text.Painter, target: paths.Target, str: string, box: Box, rgba: [4]f32, center: bool) -> bool {
	if len(str) == 0 || box.w <= 0 || box.h <= 0 {
		return true
	}
	scale, sok := text.scale_for_target(target.logical.x, target.logical.y, target.pixels.x, target.pixels.y)
	if !sok {
		return false
	}
	line: text.Line
	if text.line_init(&line, str, "", TEXT_PT, tb.allocator) != .None {
		return false
	}
	defer text.line_destroy(&line)
	m := text.line_metrics(&line)
	bm: text.Bitmap
	if text.rasterize(&bm, &line, rgba, scale, tb.allocator) != .None {
		return false
	}
	defer text.bitmap_destroy(&bm)
	if text.bitmap_empty(&bm) {
		return true
	}
	sp := new(text.Sprite, tb.allocator)
	if sp == nil {
		return false
	}
	if text.upload(sp, tp, &bm) != .None {
		free(sp, tb.allocator)
		return false
	}
	if _, e := append(&tb.sprites, sp); e != nil {
		text.sprite_destroy(sp)
		free(sp, tb.allocator)
		return false
	}
	pen := box.x + 6
	if center {
		pen = text.centered_pen_x(m, box.x + box.w / 2)
	}
	_, derr := append(&tb.draws, text.Draw{sprite = sp, baseline = {pen, text.baseline_y(m, box.y, box.h)}, clip = box_rect(box)})
	return derr == nil
}

tool_name :: proc(t: d.Draw_Tool) -> string {
	switch t {
	case .Select:
		return "Select"
	case .Pen:
		return "Pen"
	case .Rect:
		return "Rect"
	case .Ellipse:
		return "Ellipse"
	case .Line:
		return "Line"
	case .Arrow:
		return "Arrow"
	}
	return "?"
}

color_name :: proc(f: Facts) -> string {
	switch {
	case swatch_matches(f.color, .Cyan):
		return "Cyan"
	case swatch_matches(f.color, .Green):
		return "Green"
	case swatch_matches(f.color, .Red):
		return "Red"
	}
	return "Custom"
}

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
		label_box := cell
		switch ctl {
		case .Cyan, .Green, .Red:
			// A chip in the swatch color on the left, the name in the remaining width.
			rgba := swatch_rgba(ctl_swatch(ctl))
			chip := Box{cell.x + 6, cell.y + 8, 14, 14}
			if !add_quad(tb, chip, {rgba[0], rgba[1], rgba[2], 1}, cell) {
				return false
			}
			label_box = Box{cell.x + 22, cell.y, cell.w - 22, cell.h}
		case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus, .Undo, .Redo, .Save:
		}
		if !add_text(tb, tp, target, ctl_label(ctl), label_box, txt, true) {
			return false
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
	return add_text(tb, tp, target, status_line(f, message), status, scol, false)
}

// Validates the sprite draws against the actual attachment before any encoder exists.
toolbar_validate :: proc(tb: ^Toolbar_Payload, tp: ^text.Painter, tex: ^MTL.Texture, logical: [2]f64) -> bool {
	return text.validate_draws(tp, tex, logical, tb.draws[:]) == .None
}

// Emits quads, then glyphs, into the borrowed encoder (full viewport, default raster state).
toolbar_emit :: proc(tb: ^Toolbar_Payload, renderer: ^gm.Renderer, tp: ^text.Painter, enc: ^MTL.RenderCommandEncoder, tex: ^MTL.Texture, target: paths.Target) -> bool {
	if len(tb.quads) > 0 {
		gm.emit_quads(renderer, enc, target.logical, target.pixels, tb.quads[:], nil)
	}
	if len(tb.draws) > 0 {
		return text.emit_draws(tp, enc, tex, target.logical, tb.draws[:]) == .None
	}
	return true
}
