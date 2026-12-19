#+test
#+build darwin
package terminal_view

// Real offscreen Metal at 1x and 2x: the actual View (row cache, ANSI pieces, selection,
// caret, Hop badges, IME underline, header) is encoded by `view_encode` into a BGRA target,
// committed, waited on and read back. The transcript is built from a fixed completion
// value through the core session; no process, shell or window is involved. A missing
// Metal device fails the tests: a skipped GPU check never passes.

import "core:math"
import "core:strings"
import "core:testing"
import "../../document"
import gt "../../../vendor/gekko/gputest"
import "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"
import NS "core:sys/darwin/Foundation"
import term ".."

LW :: 400.0
LH :: 300.0

// The fixed transcript: ANSI red, Japanese and plain text on one output row.
OUTPUT :: "\x1b[31mred\x1b[0m 日本語 plain\nsecond\n"

Rig :: struct {
	gpu: gt.Fixture,
	s:   term.Session,
	v:   View,
	rev: u64,
}

Shot :: struct {
	w, h: int,
	px:   []u8, // RGBA, temp allocated
}

Box :: struct {
	l, t, r, b: int,
}

// rig_open builds the renderer, the session (one completed command and a typed prompt) and
// the view with its Metal painter. `lines` extra output rows follow the fixed output.
rig_open :: proc(t: ^testing.T, g: ^Rig, lines := 0, transcript := OUTPUT) -> bool {
	if !testing.expect_value(t, gt.init(&g.gpu), gt.Status.Ok) {
		return false
	}
	if e := term.session_init(&g.s, term.Config{cwd = "/work/proj", home = "/home/u", generation = 1}); !testing.expect_value(t, e, term.Error.None) {
		testing.expect_value(t, gt.destroy(&g.gpu), gt.Status.Ok)
		return false
	}
	term.session_set_focus(&g.s, true)
	term.session_insert_text(&g.s, "echo hi")
	req, st, _ := term.session_submit(&g.s, 1)
	if !testing.expect_value(t, st, term.Submit_Status.Dispatched) {
		term.session_destroy(&g.s)
		testing.expect_value(t, gt.destroy(&g.gpu), gt.Status.Ok)
		return false
	}
	out := transcript
	if lines > 0 {
		sb := strings.builder_make(context.temp_allocator)
		strings.write_string(&sb, transcript)
		for i in 0 ..< lines {
			strings.write_string(&sb, "line ")
			strings.write_int(&sb, i)
			strings.write_byte(&sb, '\n')
		}
		out = strings.to_string(sb)
	}
	cs, _ := term.session_complete(&g.s, term.Completion{generation = req.generation, serial = req.serial, kind = req.kind, stdout = out})
	testing.expect_value(t, cs, term.Complete_Status.Applied)
	term.request_destroy(&req)
	term.session_insert_text(&g.s, "ls")
	if !testing.expect(t, view_init(&g.v, &g.s)) {
		term.session_destroy(&g.s)
		testing.expect_value(t, gt.destroy(&g.gpu), gt.Status.Ok)
		return false
	}
	if !testing.expect(t, view_attach_renderer(&g.v, gt.renderer(&g.gpu)), "view_attach_renderer (font)") {
		view_destroy(&g.v)
		term.session_destroy(&g.s)
		testing.expect_value(t, gt.destroy(&g.gpu), gt.Status.Ok)
		return false
	}
	return true
}

rig_close :: proc(t: ^testing.T, g: ^Rig) {
	testing.expect(t, view_destroy(&g.v)) // the GPU is drained: every frame was waited on
	term.session_destroy(&g.s)
	testing.expect_value(t, gt.destroy(&g.gpu), gt.Status.Ok)
}

// render encodes one frame of the real view into a private BGRA texture, waits for the
// command buffer, settles the retire list and reads the pixels back as RGBA.
render :: proc(t: ^testing.T, g: ^Rig, lw, lh, scale: f64) -> (img: Shot, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pw, ph := int(math.round(lw * scale)), int(math.round(lh * scale))
	g.rev += 1
	m := window.Metrics {
		width    = lw,
		height   = lh,
		scale    = scale,
		pixel_w  = pw,
		pixel_h  = ph,
		revision = g.rev,
	}
	if !testing.expect(t, view_resize(&g.v, m), "view_resize") {
		return
	}
	size := [2]int{pw, ph}
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&g.gpu, &color, size, .Private), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	cmd: gt.Command
	if !testing.expect_value(t, gt.begin(&g.gpu, &cmd, &color, size), gt.Status.Ok) {return}
	submitted := false
	defer {
		if submitted {
			testing.expect_value(t, gt.close(&cmd), gt.Status.Ok)
		} else {
			testing.expect_value(t, gt.discard(&cmd), gt.Status.Ok)
		}
	}
	pass, st := gt.pass(&cmd, .Clear)
	if !testing.expect_value(t, st, gt.Status.Ok) ||
	   !testing.expect(t, view_encode(&g.v, gt.handle(&cmd), pass, lw, lh), "view_encode") ||
	   !testing.expect_value(t, gt.stage_bgra(&cmd, size), gt.Status.Ok) ||
	   !testing.expect_value(t, gt.commit(&cmd), gt.Status.Ok) {
		return
	}
	submitted = true
	if !testing.expect_value(t, gt.wait(&cmd), gt.Status.Ok) {return}
	// Collect only after the submitted frame has finished using pinned images.
	view_collect(&g.v, window.Gpu_Snapshot{settled = true})
	bytes, read := gt.take_bgra(&cmd, context.temp_allocator)
	if !testing.expect_value(t, read, gt.Status.Ok) || !testing.expect_value(t, len(bytes), pw*ph*4) {
		return
	}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i+2] = bytes[i+2], bytes[i]
	}
	img = Shot{pw, ph, bytes}
	return img, true
}

// ---------------------------------------------------------------------------
// Pixel helpers

pixel :: proc(s: Shot, x, y: int) -> [4]int {
	o := 4 * (y * s.w + x)
	return {int(s.px[o]), int(s.px[o + 1]), int(s.px[o + 2]), int(s.px[o + 3])}
}

byte_of :: proc(c: Rgba) -> [3]int {
	return {int(math.round(f64(c.r) * 255)), int(math.round(f64(c.g) * 255)), int(math.round(f64(c.b) * 255))}
}

near :: proc(p: [4]int, c: Rgba, tol := 3) -> bool {
	w := byte_of(c)
	return abs(p[0] - w[0]) <= tol && abs(p[1] - w[1]) <= tol && abs(p[2] - w[2]) <= tol
}

// The device-pixel box of a logical rectangle: outward rounding on every edge.
box_of :: proc(x, y, w, h, scale: f64) -> Box {
	return Box{int(math.floor(x * scale)), int(math.floor(y * scale)), int(math.ceil((x + w) * scale)), int(math.ceil((y + h) * scale))}
}

count :: proc(s: Shot, b: Box, pred: proc(p: [4]int) -> bool) -> int {
	n := 0
	for y in max(b.t, 0) ..< min(b.b, s.h) {
		for x in max(b.l, 0) ..< min(b.r, s.w) {
			if pred(pixel(s, x, y)) {
				n += 1
			}
		}
	}
	return n
}

not_bg :: proc(p: [4]int) -> bool {
	return !near(p, BG, 2)
}

not_header :: proc(p: [4]int) -> bool {
	return !near(p, HEADER_BG, 2)
}

bright :: proc(p: [4]int) -> bool {
	return p[0] > 120 && p[1] > 120 && p[2] > 120
}

reddish :: proc(p: [4]int) -> bool {
	return p[0] - max(p[1], p[2]) > 60
}

bluish :: proc(p: [4]int) -> bool {
	return p[2] - p[0] > 30
}

cyan :: proc(p: [4]int) -> bool {
	return p[1] - p[0] > 40 && p[2] - p[0] > 40
}

yellow :: proc(p: [4]int) -> bool {
	return p[0] > 200 && p[1] > 170 && p[1] < 225 && p[2] > 100 && p[2] < 175
}

// ---------------------------------------------------------------------------
// Row geometry taken from the view after a frame

Row_Geo :: struct {
	e:       ^Row_Entry,
	x0:      f64, // logical origin of the row text
	top:     f64, // logical top of the row
	off, to: uint, // absolute offsets of the needle
}

locate :: proc(g: ^Rig, needle: string) -> (geo: Row_Geo, ok: bool) {
	return locate_from(g, needle, 0)
}

// locate_from finds the first needle at or after byte offset `from`. Use it
// when the same text appears earlier (e.g. an RTL run in both the transcript
// and the prompt): plain locate would silently re-find the earlier row.
locate_from :: proc(g: ^Rig, needle: string, from: uint) -> (geo: Row_Geo, ok: bool) {
	txt := term.session_text(&g.s)
	if int(from) > len(txt) {
		return {}, false
	}
	rel := strings.index(txt[from:], needle)
	if rel < 0 {
		return {}, false
	}
	i := int(from) + rel
	row := document.document_line_at_offset(term.session_document(&g.s), uint(i))
	e := view_row_entry(&g.v, row)
	c, cok := view_content(&g.v)
	if e == nil || !cok {
		return {}, false
	}
	return Row_Geo{e = e, x0 = c.x - g.v.scroll_x, top = c.y + f64(row) * g.v.row_h - g.v.scroll_y, off = uint(i), to = uint(i + len(needle))}, true
}

// span_box is the device box of a needle on its row: from its first to its last caret.
span_box :: proc(g: ^Rig, geo: Row_Geo, scale: f64) -> Box {
	xa := caret_x(geo.e, int(geo.off - geo.e.from))
	xb := caret_x(geo.e, int(geo.to - geo.e.from))
	// RTL runs have decreasing caret x in byte order: span from min to max.
	return box_of(geo.x0 + min(xa, xb), geo.top, abs(xb - xa), g.v.row_h - ROW_GAP, scale)
}

// outside_content counts non-background pixels in the pads around the content clip: the
// sentinel strips must stay untouched by row ink, selection and carets.
outside_content :: proc(img: Shot, scale: f64) -> int {
	c, _ := content_rect(LW, LH)
	n := 0
	n += count(img, box_of(LW - PAD + 0.5, c.y, PAD, c.h, scale), not_bg) // right pad (half a point of slack)
	n += count(img, box_of(0, c.y, PAD - 0.5, c.h, scale), not_bg) // left pad
	n += count(img, box_of(0, c.y + c.h + 0.5, LW, LH - c.y - c.h - 0.5, scale), not_bg) // below
	return n
}

// ---------------------------------------------------------------------------
// Scene: header, ANSI, Japanese, prompt row

check_scene :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g) {
		return
	}
	defer rig_close(t, &g)
	img, ok := render(t, &g, LW, LH, scale)
	if !ok {
		return
	}
	testing.expect_value(t, img.w, int(LW * scale))
	testing.expect(t, near(pixel(img, 2, 2), HEADER_BG), "header strip is the header background")
	testing.expect(t, near(pixel(img, img.w - 3, img.h - 3), BG), "empty content is the clear color")
	testing.expect(t, count(img, box_of(0, 0, LW / 2, HEADER_H, scale), not_header) > 30, "header mode label and hint have ink")
	testing.expect_value(t, outside_content(img, scale), 0)

	red, rok := locate(&g, "red")
	if testing.expect(t, rok, "output row located") {
		testing.expect(t, count(img, span_box(&g, red, scale), reddish) > 15, "ANSI red ink on the red run")
	}
	jp, jok := locate(&g, "日本語")
	if testing.expect(t, jok, "Japanese run located") {
		testing.expect(t, count(img, span_box(&g, jp, scale), bright) > 30, "Japanese ink in the run's own box")
		testing.expect(t, jp.e.line_ok && g.v.stats.rows_shaped > 0 && g.v.stats.sprites_made > 0)
	}
	// The prompt row is painted differently from the (empty) rows below it: its right edge
	// is not the clear color.
	prompt_row := document.document_line_at_offset(term.session_document(&g.s), term.session_prompt_start(&g.s))
	c, _ := view_content(&g.v)
	top := c.y + f64(prompt_row) * g.v.row_h - g.v.scroll_y
	edge := pixel(img, int((c.x + c.w - 3) * scale), int((top + 2) * scale))
	testing.expect(t, not_bg(edge), "prompt row background reaches the content edge")
}

@(test)
gpu_scene_1x :: proc(t: ^testing.T) {
	check_scene(t, 1)
}

@(test)
gpu_scene_2x :: proc(t: ^testing.T) {
	check_scene(t, 2)
}

// ---------------------------------------------------------------------------
// Selection and caret

check_selection_and_caret :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g) {
		return
	}
	defer rig_close(t, &g)
	base, ok := render(t, &g, LW, LH, scale)
	if !ok {
		return
	}
	run, rok := locate(&g, "red 日本語")
	if !testing.expect(t, rok) {
		return
	}
	b := span_box(&g, run, scale)
	testing.expect_value(t, count(base, b, bluish), 0) // no selection yet
	term.session_select(&g.s, run.off, run.to)
	sel, sok := render(t, &g, LW, LH, scale)
	if !sok {
		return
	}
	run, _ = locate(&g, "red 日本語")
	b = span_box(&g, run, scale)
	testing.expect(t, count(sel, b, bluish) > 30, "selection fill over the selected run")
	testing.expect_value(t, outside_content(sel, scale), 0)

	// Caret: a focused cursor at the prompt head, absent on blur.
	term.session_select(&g.s, term.session_len(&g.s), term.session_len(&g.s))
	focused, fok := render(t, &g, LW, LH, scale)
	if !fok {
		return
	}
	prompt_row := document.document_line_at_offset(term.session_document(&g.s), term.session_prompt_start(&g.s))
	e := view_row_entry(&g.v, prompt_row)
	c, _ := view_content(&g.v)
	cx := c.x - g.v.scroll_x + caret_x(e, int(term.session_len(&g.s) - e.from))
	top := c.y + f64(prompt_row) * g.v.row_h - g.v.scroll_y
	cb := box_of(cx - 1, top, g.v.char_w + 2, g.v.row_h - ROW_GAP, scale)
	testing.expect(t, count(focused, cb, cyan) > 3, "focused caret")
	term.session_set_focus(&g.s, false)
	blurred, bok := render(t, &g, LW, LH, scale)
	if bok {
		testing.expect_value(t, count(blurred, cb, cyan), 0)
	}
}

@(test)
gpu_selection_and_caret_1x :: proc(t: ^testing.T) {
	check_selection_and_caret(t, 1)
}

@(test)
gpu_selection_and_caret_2x :: proc(t: ^testing.T) {
	check_selection_and_caret(t, 2)
}

// ---------------------------------------------------------------------------
// Clip sentinel: a prompt line far wider than the view never leaves the content clip.

check_clip :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g) {
		return
	}
	defer rig_close(t, &g)
	long, _ := strings.repeat("W日", 60, context.temp_allocator)
	term.session_insert_text(&g.s, long)
	img, ok := render(t, &g, LW, LH, scale)
	if !ok {
		return
	}
	testing.expect(t, g.v.widest > LW, "the row really is wider than the view")
	testing.expect_value(t, outside_content(img, scale), 0)
	// The header strip is above the content clip and unaffected by row ink.
	testing.expect(t, near(pixel(img, 2, 2), HEADER_BG))
}

@(test)
gpu_long_row_stays_inside_the_clip_1x :: proc(t: ^testing.T) {
	check_clip(t, 1)
}

@(test)
gpu_long_row_stays_inside_the_clip_2x :: proc(t: ^testing.T) {
	check_clip(t, 2)
}

// ---------------------------------------------------------------------------
// Long scrollback shapes only the visible rows (plus the cache margin).

@(test)
gpu_long_scrollback_shapes_visible_rows_only :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, 3000) {
		return
	}
	defer rig_close(t, &g)
	img, ok := render(t, &g, LW, LH, 1)
	if !ok {
		return
	}
	rows := view_rows(&g.v)
	testing.expect(t, rows > 3000)
	visible := g.v.end - g.v.first
	testing.expect(t, visible > 3 && visible < 40, "a window of rows is visible")
	bound := u64(visible) + 2 * EVICT_MARGIN + 4
	testing.expectf(t, g.v.stats.rows_shaped <= bound, "shaped %d rows, bound %d", g.v.stats.rows_shaped, bound)
	c, _ := view_content(&g.v)
	testing.expect(t, count(img, box_of(c.x, c.y, c.w, c.h, 1), bright) > 50, "scrollback tail has ink")
	testing.expect(t, g.v.end == rows, "the view follows the bottom after new output")
}

// ---------------------------------------------------------------------------
// Scale change retires and rebuilds the images; zero-size frames recover.

@(test)
gpu_scale_change_rebuilds_ink :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {
		return
	}
	defer rig_close(t, &g)
	one, ok1 := render(t, &g, LW, LH, 1)
	if !ok1 {
		return
	}
	made := g.v.stats.sprites_made
	two, ok2 := render(t, &g, LW, LH, 2)
	if !ok2 {
		return
	}
	testing.expect_value(t, two.w, 2 * one.w)
	testing.expect(t, g.v.stats.sprites_retired > 0, "the 1x images were retired")
	testing.expect(t, g.v.stats.sprites_made > made, "2x images were rasterized")
	jp, jok := locate(&g, "日本語")
	if testing.expect(t, jok) {
		testing.expect(t, count(two, span_box(&g, jp, 2), bright) > 30, "Japanese ink after the scale change")
	}
	testing.expect_value(t, outside_content(two, 2), 0)
	testing.expect_value(t, len(g.v.retired), 0) // settled GPU: nothing stays pinned
	back, ok3 := render(t, &g, LW, LH, 1)
	if ok3 {
		jp, jok = locate(&g, "日本語")
		testing.expect(t, jok && count(back, span_box(&g, jp, 1), bright) > 30, "ink after returning to 1x")
	}
}

@(test)
gpu_zero_size_frame_clears_and_recovers :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {
		return
	}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {
		return
	}
	tiny, ok := render(t, &g, 20, LH, 1) // narrower than the padding: suspended
	if !ok {
		return
	}
	testing.expect_value(t, g.v.stats.zero_size_frames, u64(1))
	testing.expect_value(t, count(tiny, Box{0, 0, tiny.w, tiny.h}, not_bg), 0) // only the clear color
	back, bok := render(t, &g, LW, LH, 1)
	if bok {
		jp, jok := locate(&g, "日本語")
		testing.expect(t, jok && count(back, span_box(&g, jp, 1), bright) > 30, "ink recovers after a zero-size frame")
		testing.expect(t, near(pixel(back, 2, 2), HEADER_BG))
	}
}

// ---------------------------------------------------------------------------
// Hop badges and the IME underline

// Inspect the encoded frame rather than the cache, which retains both hints.
@(private = "file")
header_drawn :: proc(v: ^View, prefix: string) -> bool {
	for key, label in v.labels {
		if !strings.has_prefix(key, prefix) {
			continue
		}
		for draw in v.draws {
			if draw.sprite == &label.sprite {
				return true
			}
		}
	}
	return false
}

check_hop :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g) {
		return
	}
	defer rig_close(t, &g)
	term.session_key(&g.s, "escape", false) // Normal mode: the core grants Hop
	c, _ := content_rect(LW, LH)
	area := box_of(c.x, c.y, c.w, c.h, scale)
	base, ok := render(t, &g, LW, LH, scale)
	if !ok {
		return
	}
	testing.expect_value(t, count(base, area, yellow), 0)
	testing.expect(t, header_drawn(&g.v, "TERM: "))
	testing.expect(t, header_drawn(&g.v, HINT_TEXT))
	testing.expect(t, count(base, box_of(PAD, 0, 72, HEADER_H, scale), cyan) > 500)
	testing.expect_value(t, view_hop_start(&g.v, .Word), Hop_Outcome.Started)
	testing.expect_value(t, term.session_owner(&g.s), term.Owner.Hop)
	hop, hok := render(t, &g, LW, LH, scale)
	if hok {
		testing.expect(t, header_drawn(&g.v, "HOP ACTIVE ("))
		testing.expect(t, !header_drawn(&g.v, HINT_TEXT))
		testing.expect(t, count(hop, area, yellow) > 20, "opaque Hop badges")
		testing.expect_value(t, outside_content(hop, scale), 0)
	}
	view_hop_cancel(&g.v)
	testing.expect(t, term.session_owner(&g.s) != term.Owner.Hop)
	after, aok := render(t, &g, LW, LH, scale)
	if aok {
		testing.expect(t, !header_drawn(&g.v, "HOP ACTIVE ("))
		testing.expect(t, header_drawn(&g.v, HINT_TEXT))
		testing.expect_value(t, count(after, area, yellow), 0)
	}
}

@(test)
gpu_hop_badges_1x :: proc(t: ^testing.T) {
	check_hop(t, 1)
}

@(test)
gpu_hop_badges_2x :: proc(t: ^testing.T) {
	check_hop(t, 2)
}

check_preedit :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g) {
		return
	}
	defer rig_close(t, &g)
	if !testing.expect(t, view_proj_start(&g.v)) {
		return
	}
	p := view_ime_session(&g.v)
	c, _ := content_rect(LW, LH)
	area := box_of(c.x, c.y, c.w, c.h, scale)
	base, ok := render(t, &g, LW, LH, scale)
	if !ok {
		return
	}
	testing.expect_value(t, count(base, area, yellow), 0)
	testing.expect(t, ime.mark_text(p, "にほん", ime.Range{3, 0}, ime.MISSING) == .None)
	testing.expect(t, g.v.proj.composing)
	marked, mok := render(t, &g, LW, LH, scale)
	if mok {
		testing.expect(t, count(marked, area, yellow) > 8, "preedit underline")
		testing.expect_value(t, outside_content(marked, scale), 0)
	}
	ime.cancel(p)
	after, aok := render(t, &g, LW, LH, scale)
	if aok {
		testing.expect_value(t, count(after, area, yellow), 0)
	}
}

@(test)
gpu_preedit_underline_1x :: proc(t: ^testing.T) {
	check_preedit(t, 1)
}

@(test)
gpu_preedit_underline_2x :: proc(t: ^testing.T) {
	check_preedit(t, 2)
}

@(test)
ime_geometry_defers_projection_reset_during_screen_conversion :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {
		return
	}
	defer rig_close(t, &g)
	if !testing.expect(t, view_proj_start(&g.v)) {
		return
	}
	_, ok := render(t, &g, LW, LH, 2)
	if !ok {
		return
	}
	Probe :: struct {
		v: ^View,
		depth: int,
	}
	probe := Probe{v = &g.v}
	convert :: proc(user: rawptr, x, y, w, h: f64) -> (f64, f64, f64, f64, bool) {
		p := (^Probe)(user)
		p.depth = p.v.proj.in_hook
		p.v.proj.dirty = true
		view_proj_flush(p.v)
		return x, y, w, h, true
	}
	g.v.screen_user = &probe
	g.v.to_screen, g.v.from_screen = convert, convert
	s := view_ime_session(&g.v)
	rect, _, found := ime.first_rect(s, ime.Range{0, 0})
	testing.expect(t, found)
	testing.expect_value(t, probe.depth, 1)
	testing.expect_value(t, g.v.proj.in_hook, 0)
	testing.expect(t, g.v.proj.dirty)
	view_proj_flush(&g.v)
	probe.depth = 0
	testing.expect_value(t, ime.index_for_point(s, ime.Point{rect.x, rect.y}), uint(0))
	testing.expect_value(t, probe.depth, 1)
	testing.expect_value(t, g.v.proj.in_hook, 0)
	testing.expect(t, g.v.proj.dirty)
	view_proj_flush(&g.v)
	testing.expect(t, view_proj_valid(&g.v))
}

// Use the same six glyphs at the same horizontal origin for all weight comparisons.
// Sum coverage above the clear color to avoid depending on antialiasing thresholds.
check_ansi_ink :: proc(t: ^testing.T, scale: f64) {
	sample :: "MMMMMM"
	output :: "MMMMMM normal\n" +
	          "\x1b[1mMMMMMM\x1b[0m bold\n" +
	          "\x1b[2mMMMMMM\x1b[0m dim\n" +
	          "\x1b[8mMMMMMM\x1b[0m concealed\n" +
	          "\x1b[38;2;224;48;64;48;2;32;192;80mWWWW normal\x1b[0m\n" +
	          "\x1b[38;2;224;48;64;48;2;32;192;80;7mWWWW reversed\x1b[0m\n"
	g: Rig
	if !rig_open(t, &g, transcript = output) {
		return
	}
	defer rig_close(t, &g)
	img, ok := render(t, &g, LW, LH, scale)
	if !ok {
		return
	}
	weights: [4]int
	for suffix, i in ([?]string{" normal", " bold", " dim", " concealed"}) {
		row, found := locate(&g, strings.concatenate({sample, suffix}, context.temp_allocator))
		if !testing.expect(t, found) {
			return
		}
		row.to = row.off + len(sample)
		b := span_box(&g, row, scale)
		for y in b.t ..< b.b {
			for x in b.l ..< b.r {
				weights[i] += max(0, pixel(img, x, y)[0] - byte_of(BG)[0])
			}
		}
	}
	testing.expect(t, weights[0] > 0)
	testing.expect(t, weights[1] > weights[0], "bold must increase coverage")
	testing.expect(t, weights[0] * 4 < weights[2] * 10 && weights[2] * 10 < weights[0] * 6, "dim halves the contrast")
	testing.expect_value(t, weights[3], 0)
	for needle, i in ([?]string{"WWWW normal", "WWWW reversed"}) {
		row, found := locate(&g, needle)
		if !testing.expect(t, found) {
			return
		}
		b := span_box(&g, row, scale)
		red := count(img, b, proc(p: [4]int) -> bool {return p[0] > p[1] + 40})
		green := count(img, b, proc(p: [4]int) -> bool {return p[1] > p[0] + 40})
		testing.expect(t, min(red, green) > 20, "foreground and background both visible")
		testing.expect_value(t, red > green, i == 1)
	}
}

@(test)
gpu_ansi_ink_1x :: proc(t: ^testing.T) {
	check_ansi_ink(t, 1)
}

@(test)
gpu_ansi_ink_2x :: proc(t: ^testing.T) {
	check_ansi_ink(t, 2)
}
