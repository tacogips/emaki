#+build darwin
#+test
package document_host_native

// Djot presentation through the published Surface. Expected positions come from Helvetica
// advances (digit .556, H .722, O .778, space .278, x .5 em) at 16 pt in 20 pt rows, not
// from a previous run of this code.

import "core:strings"
import "core:testing"
import host ".."
import dv "../../document_view"
import "../../lasso"
import mv "../../markup_view"
import rl "../../rich_layout"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"

Djot_Stage :: struct {h: host.Host, m: mv.View, s: Surface, f: gt.Fixture, tp: text.Painter}
DJOT :: "H~2~O x^2^ {+ins+} {=mark=} {-x^2^-}\n\n| ab | n | 日本 |\n|:--|--:|:-:|\n| 日本 | 2 | z |\n| | 222 | a |\n\nx[^n]\n\n[^n]: note 日本^二^\n"
DJOT_TEXT :: "H2O x2 ins mark x2\n\nab  |  n  |  日本\n日本  |  2  |  z\n222  |  a\n\nx[n]\n\n[n] note 日本二"

djot_open :: proc(t: ^testing.T, src: string, w, h: i32) -> ^Djot_Stage {
	d := new(Djot_Stage)
	testing.expect_value(t, host.host_init(&d.h), host.Error.None)
	owned := strings.clone(src)
	testing.expect_value(t, bind_djot(&d.h, &d.m, {owned, {text = [4]f32{0, 0, 0, 1}}}, context.allocator), host.Error.None)
	for &c in transmute([]u8)owned {c = 'Z'}
	delete(owned)
	testing.expect_value(t, gt.init(&d.f), gt.Status.Ok)
	testing.expect(t, text.painter_init(&d.tp, gt.renderer(&d.f)) == .None)
	testing.expect_value(t, surface_init(&d.s, &d.h), Error.None)
	testing.expect_value(t, surface_set_markup(&d.s, &d.m), Error.None)
	testing.expect_value(t, surface_attach(&d.s, gt.renderer(&d.f), &d.tp), Error.None)
	djot_prepare(t, d, w, h, 1)
	return d
}

djot_prepare :: proc(t: ^testing.T, d: ^Djot_Stage, w, h: i32, scale: int) {
	testing.expect_value(t, surface_resize(&d.s, w, h, f32(scale)), Error.None)
	_, e := surface_prepare_published(&d.s)
	testing.expect_value(t, e, Error.None)
}

djot_close :: proc(t: ^testing.T, d: ^Djot_Stage) {
	testing.expect_value(t, surface_destroy(&d.s), Error.None)
	host.host_destroy(&d.h)
	mv.destroy(&d.m)
	text.painter_destroy(&d.tp)
	testing.expect_value(t, gt.destroy(&d.f), gt.Status.Ok)
	free(d)
}

// Inclusive ink box, in points, of the pixels in a box given in points.
djot_ink :: proc(img: Image, scale, x0, x1, y0, y1: int) -> (box: [4]f32) {
	a, b, c, e := max(int), -1, max(int), -1
	for y in y0 * scale ..< y1 * scale {
		for x in x0 * scale ..< x1 * scale {
			if !is_clear(img, x, y) {a, b, c, e = min(a, x), max(b, x), min(c, y), max(e, y)}
		}
	}
	k := f32(scale)
	return {f32(a) / k, f32(b + 1) / k, f32(c) / k, f32(e + 1) / k}
}

djot_near :: proc(t: ^testing.T, got, want, tolerance: f32, name: string, loc := #caller_location) {
	testing.expectf(t, abs(got - want) <= tolerance, "%s: got %v, want %v", name, got, want, loc = loc)
}

@(test)
djot_scripts_and_marks_paint :: proc(t: ^testing.T) {
	d := djot_open(t, DJOT, 300, 260)
	defer djot_close(t, d)
	b, _ := host.text(&d.h)
	testing.expect_value(t, b, DJOT_TEXT)
	for scale in 1 ..= 2 {
		djot_prepare(t, d, 300, 260, scale)
		img, ok := render_surface(t, &d.f, &d.s, 300, 260, scale)
		if !ok {return}
		// Digit height .71 em. Baseline 14.32, size 10.4, so 7.4 pt tall digits.
		sub, sup := djot_ink(img, scale, 12, 17, 0, 20), djot_ink(img, scale, 43, 48, 0, 20)
		djot_near(t, sub[3], 14.32 + 2.4, 1, "subscript bottom")
		djot_near(t, sub[2], 14.32 + 2.4 - 7.4, 1, "subscript top")
		djot_near(t, sup[3], 14.32 - 5.6, 1, "superscript bottom")
		djot_near(t, sup[2], 14.32 - 5.6 - 7.4, 1, "superscript top")
		// Underline one point below the baseline over the whole inserted word.
		row := int(15.8 * f32(scale))
		line, left, right := 0, max(int), -1
		for x in 50 * scale ..< 77 * scale {
			if !is_clear(img, x, row) {line += 1; left = min(left, x); right = max(right, x)}
		}
		testing.expect(t, line >= 18 * scale && line == right - left + 1, "insert underline")
		// The strike of the raised "2" (x 125.35 to 131.1) crosses its own middle:
		// 14.32 - 5.6 - .35 * .77 * 10.4, not the middle of the row's text.
		struck := false
		for y in int(5.0 * f32(scale)) ..= int(6.5 * f32(scale)) {
			full := true
			for x in 126 * scale ..< 131 * scale {full &&= !is_clear(img, x, y)}
			struck ||= full
		}
		testing.expect(t, struck, "raised strike")
		// Corner of the marked word, above every glyph.
		o := 4 * ((1 * scale) * img.w + 90 * scale)
		want := mv.HIGHLIGHT
		for k in 0 ..< 3 {testing.expect(t, abs(int(img.px[o + k]) - int(want[k] * 255 + 0.5)) <= 1, "highlight color")}
	}
}

@(test)
djot_columns_line_up :: proc(t: ^testing.T) {
	d := djot_open(t, DJOT, 300, 260)
	defer djot_close(t, d)
	for scale in 1 ..= 2 {
		djot_prepare(t, d, 300, 260, scale)
		img, ok := render_surface(t, &d.f, &d.s, 300, 260, scale)
		if !ok {return}
		// Column 1 is 日本 (32), separator 21.94, column 2 is 222 (26.69): right edge 80.63.
		for y in 2 ..< 5 {djot_near(t, djot_ink(img, scale, 60, 86, y * 20, y * 20 + 20)[1], 80, 1, "right edge")}
	}
}

@(test)
djot_queries_follow_glyphs :: proc(t: ^testing.T) {
	d := djot_open(t, DJOT, 300, 260)
	defer djot_close(t, d)
	shaped := d.s.shaped_lines
	i, ok := surface_index_at_point(&d.s, 46, 10)
	testing.expect(t, ok && i == 6)
	// "222" begins line 4. Bytes and UTF-16 offsets differ after 日本.
	at := strings.index(DJOT_TEXT, "222")
	u16 := byte_to_units16(&d.h, uint(at))
	x0, y0, _, _, _, bok := surface_bounds16(&d.s, {u16, 3})
	testing.expect(t, bok && y0 == 80)
	testing.expect_value(t, x0, 53) // 53.94 in whole points
	i, ok = surface_index_at_point(&d.s, 66, 90)
	testing.expect(t, ok && (i == int(u16) + 1 || i == int(u16) + 2))
	testing.expect_value(t, host.set_selection16(&d.h, {u16, 9}, false).err, host.Error.None)
	picked, _ := host.selected_text(&d.h)
	testing.expect_value(t, picked, "222  |  a")
	_, e := surface_prepare_published(&d.s)
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, d.s.shaped_lines, shaped)
	hits, _ := host.search(&d.h, "[n]")
	testing.expect_value(t, hits, 2)
	mark, mok := host.mark_at(&d.h, .Search, 1)
	testing.expect(t, mok && mark.from == uint(strings.last_index(DJOT_TEXT, "[n]")) && mark.to == mark.from + 3)
	_, e = surface_prepare_published(&d.s)
	testing.expect_value(t, e, Error.None)
	testing.expect_value(t, host.lasso_start(&d.h, {-4, 2}).err, host.Error.None)
	for p in ([?]lasso.Point{{200, 2}, {200, 17}, {-4, 17}}) {testing.expect_value(t, host.lasso_move(&d.h, p).err, host.Error.None)}
	r := host.lasso_release(&d.h, {-4, 17})
	defer lasso.selection_destroy(&r.event.selection)
	testing.expect_value(t, r.event.selection.text, "H2O x2 ins mark x2")
}

@(test)
djot_loan_ends_with_its_source :: proc(t: ^testing.T) {
	d := djot_open(t, DJOT, 300, 260)
	defer djot_close(t, d)
	// Same bytes as plain text: the old shifts and pads must not survive.
	testing.expect_value(t, host.bind(&d.h, dv.Text_Source{text = DJOT_TEXT}).err, host.Error.None)
	djot_prepare(t, d, 300, 260, 1)
	u16 := byte_to_units16(&d.h, uint(strings.index(DJOT_TEXT, "222")))
	x0, _, _, _, _, ok := surface_bounds16(&d.s, {u16, 3})
	testing.expect(t, ok && x0 == 0)
	testing.expect_value(t, host.bind(&d.h, dv.Text_Source{text = "other"}).err, host.Error.None)
	testing.expect_value(t, surface_set_markup(&d.s, &d.m), Error.Bad_Input)
}

// The quote prefix consumes 13.8 points. The narrower pane keeps the first cell's
// right edge and wraps the second column.
@(test)
djot_quoted_table_counts_its_marker :: proc(t: ^testing.T) {
	d := djot_open(t, "> | 222 | a |\n> |--:|---|\n> | 2 | aaaa |", 90, 100)
	defer djot_close(t, d)
	for width in ([?]i32{90, 120}) {
		djot_prepare(t, d, width, 100, 1)
		short := rl.view(&d.s.layout.plans[1])
		x: f32
		ok := false
		for row in short.rows {
			if len(short.rows) > 1 && row.segment.from != 2 {continue}
			if x, ok = position_x(row, 2); ok {break}
		}
		testing.expect(t, ok)
		djot_near(t, x, 31.6, 0.1, "quoted first cell")
	}
}

@(test)
narrow_djot_table_wraps_in_columns :: proc(t: ^testing.T) {
	d := djot_open(t, DJOT, 130, 260)
	defer djot_close(t, d)
	v := rl.view(&d.s.layout.plans[2])
	testing.expect(t, v.heights[0] > LINE_HEIGHT)
	want: [2]f32
	for li in 2 ..= 4 {
		view := rl.view(&d.s.layout.plans[li])
		row_info := d.m.rows[li - 2]
		cell := d.m.cells[row_info.cells[0] + 1 - row_info.skipped]
		found := false
		for row in view.rows {
			if row.segment.from == cell.from - row_info.from && row.segment.to == cell.to - row_info.from {
				if li == 2 {want = row.column}
				testing.expect_value(t, row.column, want)
				found = row.column[1] > row.column[0]
				break
			}
		}
		testing.expect(t, found)
	}
	djot_prepare(t, d, 300, 260, 1)
	last := rl.view(&d.s.layout.plans[4])
	x, ok := position_x(last.rows[0], 0)
	testing.expect(t, ok)
	djot_near(t, x, 53.94, 0.1, "aligned after widening")
}
