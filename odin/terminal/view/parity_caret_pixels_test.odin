#+test
#+build darwin
package terminal_view

// Rendered V1/V2 caret acceptance on the real Metal rig: aligned focused-vs-blurred
// readbacks at 1x and 2x for Bar (Insert), Block (Normal/Visual) and Underline
// (Operator-Pending; Replace maps to the same Underline paint case but has
// no entry key in this baseline) on transcript and prompt rows, at EOL and over a glyph,
// including a Visual selection under Block, a real shaped combining cluster and a
// real shaped RTL run. Focused carets must be visible, blurred carets absent,
// neighbor glyph stems must survive blur, and caret advances must not move.

import "core:fmt"
import "core:math"
import "core:testing"
import text "../../../vendor/gekko/text"
import "../../document"
import "../../vim"
import term ".."

@(private = "file")
caret_block_px :: proc(p: [4]int) -> bool { return near(p, BLOCK_CARET, 4) }

@(private = "file")
prompt_ink_px :: proc(p: [4]int) -> bool { return near(p, PROMPT_FG, 48) }

@(private = "file")
fg_ink_px :: proc(p: [4]int) -> bool { return near(p, FG, 6) }

// px_far_apart flags pixels whose focused/blurred values differ beyond the
// current-row background tint delta (AA edges over the tint stay below 40).
@(private = "file")
px_far_apart :: proc(a, b: [4]int) -> bool {
	return abs(a[0] - b[0]) > 40 || abs(a[1] - b[1]) > 40 || abs(a[2] - b[2]) > 40
}

@(private = "file")
not_shell_bg :: proc(p: [4]int) -> bool { return !near(p, SHELL_BG, 2) }

// caret_at_offset returns the entry containing abs and the logical caret x/top there.
// Package-visible (test files only) so parity_mark_reveal_test can reuse it.
caret_geo :: proc(g: ^Rig, abs: uint) -> (e: ^Row_Entry, x0, top, cx: f64, ok: bool) {
	e = view_row_entry(&g.v, document.document_line_at_offset(term.session_document(&g.s), abs))
	c, cok := view_content(&g.v)
	if e == nil || !cok {return}
	x0 = c.x - g.v.scroll_x
	row := document.document_line_at_offset(term.session_document(&g.s), abs)
	top = c.y + f64(row) * g.v.row_h - g.v.scroll_y
	cx = caret_x(e, int(abs - e.from))
	return e, x0, top, cx, true
}

@(private = "file")
check_caret_case :: proc(t: ^testing.T, g: ^Rig, scale: f64, abs: uint, shape_name: string) {
	e, x0, top, cx, ok := caret_geo(g, abs)
	if !testing.expect(t, ok, "caret row located") {return}
	local := int(abs - e.from)
	cluster_x, cw := caret_x(e, local), g.v.char_w
	if abs < e.from + uint(len(e.src)) {
		cluster_x, cw = caret_cluster_bounds(text.line_stops(&e.line), src_to_disp(&e.layout, local), cx, g.v.char_w)
	}
	h := g.v.row_h - ROW_GAP
	box_focused: Box
	switch shape_name {
	case "bar":     box_focused = box_of(x0 + cx, top, 2, h, scale)
	case "block":   box_focused = box_of(x0 + cluster_x, top, cw, h, scale)
	case "under":   box_focused = box_of(x0 + cluster_x, top + h - 2, cw, 2, scale)
	}
	area := max(1, (box_focused.r - box_focused.l) * (box_focused.b - box_focused.t))
	focused, fok := render(t, g, LW, LH, scale)
	if !testing.expect(t, fok, "focused caret frame") {return}
	testing.expect_value(t, outside_content(focused, scale), 0)
	// Advances are focus-invariant: snapshot every caret on this row.
	row_end := e.from + uint(len(e.src))
	before := make([dynamic]f64, 0, 16, context.temp_allocator)
	for off := e.from; off <= row_end; {
		append(&before, caret_x(e, int(off - e.from)))
		next := off + 1
		for next <= row_end && next > e.from && !utf8_boundary(term.session_text(&g.s), int(next)) {next += 1}
		if next <= off {break}
		off = next
	}
	term.session_set_focus(&g.s, false)
	blurred, bok := render(t, g, LW, LH, scale)
	term.session_set_focus(&g.s, true)
	if !testing.expect(t, bok, "blurred caret frame") {return}
	e2, _, _, _, ok2 := caret_geo(g, abs)
	testing.expect(t, ok2 && e2 == e, "same row entry after blur")
	i := 0
	for off := e.from; off <= row_end; {
		testing.expectf(t, caret_x(e, int(off - e.from)) == before[i], "advance moved on blur at %d: %v vs %v", off, caret_x(e, int(off - e.from)), before[i])
		next := off + 1
		for next <= row_end && next > e.from && !utf8_boundary(term.session_text(&g.s), int(next)) {next += 1}
		if next <= off {break}
		off = next
		i += 1
	}
	// Untouched neighbors: the glyph cells beside the caret quad keep their
	// ink across blur. Focus only repaints the caret quad and tints the
	// current row, so neighbor pixels may differ by at most the tint delta
	// (px_far_apart) on a small minority of AA-edge pixels. LTR-increasing
	// caret geometry only; RTL cases skip via the width guards.
	{
		doc_text := string(term.session_text(&g.s))
		check_neighbor :: proc(t: ^testing.T, focused, blurred: Shot, b: Box, on_prompt: bool, label: string, scale: f64, abs: uint) {
			cb := Box{max(b.l, 0), max(b.t, 0), min(b.r, blurred.w), min(b.b, blurred.h)}
			area := max(1, (cb.r - cb.l) * (cb.b - cb.t))
			ink := count(blurred, cb, not_shell_bg if on_prompt else not_bg)
			changed := 0
			for y in cb.t ..< cb.b {
				for x in cb.l ..< cb.r {
					if px_far_apart(pixel(focused, x, y), pixel(blurred, x, y)) {changed += 1}
				}
			}
			testing.expectf(t, changed <= max(4, area / 8), "neighbor %s changed=%d area=%d scale=%v abs=%d box=%v tol=max(4,area/8)", label, changed, area, scale, abs, cb)
			if ink > 0 {
				testing.expectf(t, ink > 2, "neighbor %s ink=%d scale=%v abs=%d", label, ink, scale, abs)
			}
			fmt.printf("caret_pixels neighbor=%s scale=%v abs=%d box=%v ink=%d changed=%d area=%d\n", label, scale, abs, cb, ink, changed, area)
		}
		if abs > e.from {
			prev := abs - 1
			for prev > e.from && !utf8_boundary(doc_text, int(prev)) {prev -= 1}
			prev_x := caret_x(e, int(prev - e.from))
			if cluster_x - prev_x > 0.5 {
				lb := box_of(x0 + prev_x, top, cluster_x - prev_x, h, scale)
				check_neighbor(t, focused, blurred, lb, e.prompt, "left", scale, abs)
			}
		}
		glyph_end_x := cluster_x + cw
		if glyph_end_x < caret_x(e, int(row_end - e.from)) - 0.01 {
			rb := box_of(x0 + glyph_end_x, top, g.v.char_w, h, scale)
			check_neighbor(t, focused, blurred, rb, e.prompt, "right", scale, abs)
		}
	}
	if shape_name == "block" {
		f := count(focused, box_focused, caret_block_px)
		b := count(blurred, box_focused, caret_block_px)
		testing.expectf(t, f > area / 4, "block caret %s scale=%v focused %d/%d", shape_name, scale, f, area)
		testing.expect_value(t, b, 0)
		fmt.printf("caret_pixels shape=block scale=%v abs=%d box=%v focused=%d blurred=%d area=%d cw=%v\n", scale, abs, box_focused, f, b, area, cw)
	} else {
		f := count(focused, box_focused, cyan)
		b := count(blurred, box_focused, cyan)
		testing.expectf(t, f > 3, "caret %s scale=%v focused cyan=%d box=%v", shape_name, scale, f, box_focused)
		testing.expect_value(t, b, 0)
		fmt.printf("caret_pixels shape=%v scale=%v abs=%d box=%v focused_cyan=%d blurred_cyan=%d cw=%v\n", shape_name, scale, abs, box_focused, f, b, cw)
		if shape_name == "under" {
			// The underline lives only in the bottom strip: no cyan in the top half.
			top_half := Box{box_focused.l, box_focused.t - int(2 * scale), box_focused.r, box_focused.t}
			testing.expect_value(t, count(focused, top_half, cyan), 0)
		}
	}
}

@(private = "file")
utf8_boundary :: proc(s: string, i: int) -> bool {
	return i >= len(s) || s[i] & 0xC0 != 0x80
}

check_carets :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	term.session_insert_text(&g.s, "e\u0301")
	if _, ok := render(t, &g, LW, LH, scale); !ok {return}
	prompt := term.session_prompt_start(&g.s)
	n := term.session_len(&g.s)
	red, rok := locate(&g, "red")
	if !testing.expect(t, rok) {return}

	// Bar (Insert): prompt EOL and over the first prompt glyph.
	testing.expect_value(t, term.session_cursor_shape(&g.s), vim.Cursor_Shape.Bar)
	term.session_select(&g.s, n, n)
	check_caret_case(t, &g, scale, n, "bar")
	term.session_select(&g.s, prompt, prompt)
	check_caret_case(t, &g, scale, prompt, "bar")
	// The glyph under the bar keeps its prompt stem in both focus states.
	{
		e, x0, top, _, ok := caret_geo(&g, prompt)
		if testing.expect(t, ok) {
			gw := caret_x(e, int(prompt + 1 - e.from)) - caret_x(e, int(prompt - e.from))
			b := box_of(x0 + caret_x(e, int(prompt - e.from)), top, gw, g.v.row_h - ROW_GAP, scale)
			focused, _ := render(t, &g, LW, LH, scale)
			term.session_set_focus(&g.s, false)
			blurred, _ := render(t, &g, LW, LH, scale)
			term.session_set_focus(&g.s, true)
			testing.expectf(t, count(focused, b, prompt_ink_px) > 2 && count(blurred, b, prompt_ink_px) > 2, "prompt glyph stem survives bar/blur at scale %v", scale)
		}
	}

	// Bar (Insert) on a transcript glyph: same quad, transcript ink under it.
	term.session_select(&g.s, red.off, red.off)
	check_caret_case(t, &g, scale, red.off, "bar")

	// Block (Normal): transcript glyph, prompt glyph, prompt EOL, combining cluster.
	term.session_key(&g.s, "escape", false)
	testing.expect_value(t, term.session_cursor_shape(&g.s), vim.Cursor_Shape.Block)
	term.session_select(&g.s, red.off, red.off)
	check_caret_case(t, &g, scale, red.off, "block")
	// Transcript glyph ink stays visible over the violet block.
	{
		_, x0, top, _, ok := caret_geo(&g, red.off)
		e := view_row_entry(&g.v, document.document_line_at_offset(term.session_document(&g.s), red.off))
		if testing.expect(t, ok && e != nil) {
			gw := caret_x(e, int(red.off + 1 - e.from)) - caret_x(e, int(red.off - e.from))
			b := box_of(x0 + caret_x(e, int(red.off - e.from)), top, gw, g.v.row_h - ROW_GAP, scale)
			focused, _ := render(t, &g, LW, LH, scale)
			red_ink := proc(p: [4]int) -> bool {return p[0] - max(p[1], p[2]) > 40}
			testing.expectf(t, count(focused, b, red_ink) > 2, "transcript red stem over block at scale %v", scale)
		}
	}
	term.session_select(&g.s, prompt, prompt)
	check_caret_case(t, &g, scale, prompt, "block")
	// Prompt-tint stem stays visible over the violet block on the prompt glyph.
	{
		e, x0, top, _, ok := caret_geo(&g, prompt)
		if testing.expect(t, ok && e != nil) {
			gw := caret_x(e, int(prompt + 1 - e.from)) - caret_x(e, int(prompt - e.from))
			b := box_of(x0 + caret_x(e, int(prompt - e.from)), top, gw, g.v.row_h - ROW_GAP, scale)
			focused, _ := render(t, &g, LW, LH, scale)
			testing.expectf(t, count(focused, b, prompt_ink_px) > 2, "prompt-tint stem over block at scale %v box=%v", scale, b)
			testing.expectf(t, count(focused, b, caret_block_px) > (b.r - b.l) * (b.b - b.t) / 4, "block fill behind prompt stem at scale %v", scale)
		}
	}
	term.session_select(&g.s, n, n)
	check_caret_case(t, &g, scale, n, "block")
	// Block at transcript EOL (end of the "plain" output row).
	{
		pg, pok := locate(&g, "plain")
		if testing.expect(t, pok, "transcript EOL row located") {
			term.session_select(&g.s, pg.to, pg.to)
			check_caret_case(t, &g, scale, pg.to, "block")
		}
	}
	// Combining cluster: head on 'e' of e+U+0301 in the prompt tail ("lse\u0301").
	comb := prompt + 2
	{
		e, _, _, _, ok := caret_geo(&g, comb)
		if testing.expect(t, ok) {
			stops := text.line_stops(&e.line)
			d0 := src_to_disp(&e.layout, int(comb - e.from))
			d1 := src_to_disp(&e.layout, int(comb + 3 - e.from)) // e + combining mark (3 bytes)
			xa, xb := caret_x(e, int(comb - e.from)), caret_x(e, int(comb + 3 - e.from))
			left, width := caret_cluster_bounds(stops, d0, xa, g.v.char_w)
			testing.expectf(t, width >= (xb - xa) - 0.01 && width > 0, "combining cluster width %v covers shaped span %v..%v", width, xa, xb)
			testing.expectf(t, math.abs(left - min(xa, xb)) < 0.01, "combining cluster left %v", left)
			fmt.printf("caret_pixels combining scale=%v stops=%d d=%d..%d width=%v\n", scale, len(stops), d0, d1, width)
		}
	}
	term.session_select(&g.s, comb, comb)
	check_caret_case(t, &g, scale, comb, "block")

	// Underline (Operator-Pending): prompt glyph and EOL. Blur cancels a
	// pending operator, and check_caret_case blurs/refocuses, so re-enter
	// Operator-Pending before each case. Replace shares this exact paint
	// case (mode_cursor_shape maps both to .Underline) but deliberately
	// has no entry key in this baseline (odin/vim/design.md), so it is
	// not entered here.
	term.session_key(&g.s, "d", false)
	testing.expect_value(t, term.session_cursor_shape(&g.s), vim.Cursor_Shape.Underline)
	term.session_select(&g.s, prompt, prompt)
	check_caret_case(t, &g, scale, prompt, "under")
	term.session_key(&g.s, "d", false)
	testing.expect_value(t, term.session_cursor_shape(&g.s), vim.Cursor_Shape.Underline)
	term.session_select(&g.s, n, n)
	check_caret_case(t, &g, scale, n, "under")
	// Underline (Operator-Pending) on a transcript glyph.
	term.session_key(&g.s, "d", false)
	testing.expect_value(t, term.session_cursor_shape(&g.s), vim.Cursor_Shape.Underline)
	term.session_select(&g.s, red.off, red.off)
	check_caret_case(t, &g, scale, red.off, "under")
	term.session_key(&g.s, "escape", false)

	// Visual selection under a Block caret: the directed selection is
	// reversed (anchor right, head at prompt) so the selection interval
	// [prompt, prompt+2) actually contains the head glyph under the block.
	term.session_key(&g.s, "v", false)
	testing.expect_value(t, term.session_cursor_shape(&g.s), vim.Cursor_Shape.Block)
	anchor := prompt + 2
	head := prompt
	term.session_select(&g.s, anchor, head)
	testing.expectf(t, document.selection_from(term.session_selection(&g.s)) <= head && head < document.selection_to(term.session_selection(&g.s)), "head inside visual selection anchor=%d head=%d", anchor, head)
	{
		focused, fok := render(t, &g, LW, LH, scale)
		if testing.expect(t, fok) {
			_, x0, top, _, ok := caret_geo(&g, prompt)
			e := view_row_entry(&g.v, document.document_line_at_offset(term.session_document(&g.s), prompt))
			if testing.expect(t, ok && e != nil) {
				xa := caret_x(e, int(prompt - e.from))
				xb := caret_x(e, int(prompt + 2 - e.from))
				sb := box_of(x0 + xa, top, xb - xa, g.v.row_h - ROW_GAP, scale)
				testing.expectf(t, count(focused, sb, bluish) > 8, "visual selection fill at scale %v", scale)
				// Block fill inside the selection box proves the block paints
				// over (under the glyph stem of) the selection quad.
				gw := caret_x(e, int(prompt + 1 - e.from)) - xa
				bb := box_of(x0 + xa, top, gw, g.v.row_h - ROW_GAP, scale)
				testing.expectf(t, count(focused, bb, caret_block_px) > (bb.r - bb.l) * (bb.b - bb.t) / 4, "block over selection at scale %v box=%v", scale, bb)
				// Selection fill remains visible beside the block (second glyph cell).
				rest := Box{bb.r, sb.t, sb.r, sb.b}
				testing.expectf(t, count(focused, rest, bluish) > 4, "selection beside block at scale %v", scale)
			}
		}
	}
	check_caret_case(t, &g, scale, head, "block")
	term.session_select(&g.s, n, n)
}

@(test)
parity_caret_pixels_1x :: proc(t: ^testing.T) { check_carets(t, 1) }

@(test)
parity_caret_pixels_2x :: proc(t: ^testing.T) { check_carets(t, 2) }

// Real shaped RTL: the Hebrew run's stops span its visual width, caret_at
// anchors both logical ends at the run's left edge, and the Block caret covers
// the shaped cluster of the first Hebrew glyph, on transcript and prompt.
check_rtl_caret :: proc(t: ^testing.T, scale: f64) {
	g: Rig
	if !rig_open(t, &g, transcript = "ab שלום cd\nsecond\n") {return}
	defer rig_close(t, &g)
	term.session_insert_text(&g.s, "שלום")
	if _, ok := render(t, &g, LW, LH, scale); !ok {return}
	term.session_key(&g.s, "escape", false)
	testing.expect_value(t, term.session_cursor_shape(&g.s), vim.Cursor_Shape.Block)
	// The prompt needle must be searched from the prompt start: plain
	// locate would find the transcript run again and never exercise the
	// prompt row. The two cases must land on distinct row entries.
	prompt_start := term.session_prompt_start(&g.s)
	cases := [2]struct{needle: string, from: uint}{{"שלום cd", 0}, {"שלום", prompt_start}}
	first_e: ^Row_Entry
	for kase, ci in cases {
		needle := kase.needle
		geo, found := locate_from(&g, needle, kase.from)
		if !testing.expect(t, found, "RTL run located") {continue}
		if ci == 0 {
			first_e = geo.e
		} else {
			testing.expectf(t, geo.off >= prompt_start && geo.e != first_e, "prompt RTL case is on the prompt row: off=%d prompt=%d", geo.off, prompt_start)
		}
		he := geo.off + uint(len("שלום"))
		x_first := caret_x(geo.e, int(geo.off - geo.e.from))
		x_last := caret_x(geo.e, int(he - geo.e.from))
		// Gekko stops are byte-ordered but RTL caret positions move left in
		// byte order: the run's first caret sits at its visual right edge and
		// its last at the left edge, with a distinct stop per glyph.
		// Gekko's caret_at anchors both logical ends of an RTL run at the
		// run's visual left edge (paint.odin anchors the caret quad there);
		// the run's width is proven by the stops' own primary positions.
		testing.expectf(t, x_last == x_first, "RTL caret anchored at left edge: %v..%v", x_first, x_last)
		stops := text.line_stops(&geo.e.line)
		lo, hi := max(f64), -max(f64)
		inside := 0
		for st in stops {
			if st.byte_offset > int(geo.off - geo.e.from) && st.byte_offset < int(he - geo.e.from) {inside += 1}
			if st.byte_offset >= int(geo.off - geo.e.from) && st.byte_offset <= int(he - geo.e.from) {
				lo = min(lo, st.primary)
				hi = max(hi, st.primary)
				if st.has_secondary {
					lo = min(lo, st.secondary)
					hi = max(hi, st.secondary)
				}
			}
		}
		testing.expectf(t, hi - lo > 2 * g.v.char_w && math.abs(x_first - lo) <= 1, "RTL stops span %v..%v around left-edge caret %v", lo, hi, x_first)
		testing.expectf(t, inside >= 3, "shaped stops inside RTL run %q: %d", needle, inside)
		_, width := caret_cluster_bounds(stops, src_to_disp(&geo.e.layout, int(geo.off - geo.e.from)), x_first, g.v.char_w)
		testing.expectf(t, width > 0, "RTL cluster width %v", width)
		fmt.printf("caret_pixels rtl scale=%v needle=%q x_first=%v x_last=%v width=%v stops=%d\n", scale, needle, x_first, x_last, width, len(stops))
		term.session_select(&g.s, geo.off, geo.off)
		check_caret_case(t, &g, scale, geo.off, "block")
	}
}

@(test)
parity_caret_rtl_shaped_1x :: proc(t: ^testing.T) { check_rtl_caret(t, 1) }

@(test)
parity_caret_rtl_shaped_2x :: proc(t: ^testing.T) { check_rtl_caret(t, 2) }
