#+build darwin
#+test
package rich_layout

// Size spans over shaped ligature, CJK and RTL runs. The expected values come
// from the original sized_shape.rs row_height rule, max(base_height,
// size * base_height / base_size), and from the span ranges themselves.

import "core:math"
import "core:slice"
import "core:testing"
import "core:unicode/utf8"
import r "../rich"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"

Size_Case :: struct {
	spans:  []r.Rich_Span,
	height: f32,
}

@(test)
size_spans_inside_shaped_runs_scale_faces_and_row_height :: proc(tt: ^testing.T) {
	// ffi is bytes 0 to 3, the CJK scalar 3 to 6 and the three Hebrew scalars 6 to 12.
	text := "ffi猫אבג"
	grow := []r.Rich_Span {
		{from = 0, to = 3, font_size = r.Opt(f32){true, 32}},
		{from = 3, to = 6, font_size = r.Opt(f32){true, 24}},
		{from = 6, to = 12, font_size = r.Opt(f32){true, 8}},
	}
	shrink := []r.Rich_Span {
		{from = 0, to = 3, font_size = r.Opt(f32){true, 8}},
		{from = 6, to = 12, font_size = r.Opt(f32){true, 12}},
	}
	cases := [2]Size_Case{{grow, 40}, {shrink, 20}}
	for c in cases {
		w: Workspace
		p: Plan
		testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
		defer workspace_destroy(&w)
		defer plan_destroy(&p)
		err := build(&p, &w, Content{text = text, spans = c.spans}, test_options(600, false))
		if !testing.expect_value(tt, err, Error.None) {
			return
		}
		v := view(&p)
		if !testing.expect_value(tt, len(v.rows), 1) {
			return
		}
		// Base 16 with line height 20 gives 32 * 20 / 16 = 40 and smaller sizes keep 20.
		testing.expect_value(tt, v.rows[0].height, c.height)
		glyphs := 0
		for piece in v.rows[0].pieces {
			for g in piece.glyphs {
				glyphs += 1
				if !testing.expect(tt, int(g.face) < len(v.faces)) {
					return
				}
				want := f32(16)
				straddles := false
				for s in c.spans {
					inside := g.bytes.from >= s.from && g.bytes.to <= s.to
					touches := g.bytes.from < s.to && s.from < g.bytes.to
					if inside {
						want = s.font_size.value
					}
					if touches && !inside {
						straddles = true
					}
				}
				testing.expect(tt, !straddles)
				testing.expect_value(tt, v.faces[g.face].size, want)
			}
		}
		testing.expect(tt, glyphs > 0)
		testing.expect(tt, all_on_scalars(text, &p))
	}
}

// ct_witness_widths shapes the whole text as one direct CoreText typesetter
// line with one scaled system UI font per size segment, then sums the CTRun
// advances of the runs that start inside each segment. It shares no layout code
// with build and keeps the shaping context across segment cuts, as the
// original sized_shape.rs line did. The cases use BMP text only, so one scalar
// is one UTF-16 unit and a cut position counts runes.
ct_witness_widths :: proc(text: string, cuts: []uint, sizes: []f32, out: []f32) -> bool {
	cf_text := cf_utf8(text)
	if cf_text == nil {
		return false
	}
	defer cf_release(cf_text)
	base := create_base_font("", 16)
	if base == nil {
		return false
	}
	defer cf_release(base)
	count := CF.StringGetLength(CF.StringRef(cf_text))
	mutable := CF.AttributedStringCreateMutable(nil, 0)
	if cf_made(rawptr(mutable)) == nil {
		return false
	}
	defer cf_release(rawptr(mutable))
	CF.AttributedStringReplaceString(mutable, CF_Range{0, 0}, CF.StringRef(cf_text))
	units := make([]int, len(cuts))
	defer delete(units)
	for cut, i in cuts {
		units[i] = utf8.rune_count_in_string(text[:cut])
	}
	for size, i in sizes {
		font := cf_made(rawptr(CT.FontCreateCopyWithAttributes(CT.FontRef(base), CG.Float(size), nil, nil)))
		if font == nil {
			return false
		}
		CF.AttributedStringSetAttribute(mutable, CF_Range{CF.Index(units[i]), CF.Index(units[i + 1] - units[i])}, CT.kFontAttributeName, font)
		cf_release(font)
	}
	typesetter := cf_made(ct_typesetter_create(rawptr(mutable), nil))
	if typesetter == nil {
		return false
	}
	defer cf_release(typesetter)
	line := cf_made(ct_typesetter_line(typesetter, CF_Range{0, count}))
	if line == nil {
		return false
	}
	defer cf_release(line)
	runs := CT.LineGetGlyphRuns(CT.LineRef(line))
	if runs == nil {
		return false
	}
	for i in 0 ..< len(out) {
		out[i] = 0
	}
	for run_index in 0 ..< int(CF.ArrayGetCount(runs)) {
		run := CF.ArrayGetValueAtIndex(runs, CF.Index(run_index))
		if run == nil {
			continue
		}
		glyphs := int(CT.RunGetGlyphCount(CT.RunRef(run)))
		if glyphs <= 0 {
			continue
		}
		advances := make([]CG_Size, glyphs)
		defer delete(advances)
		ct_run_advances(run, CF_Range{0, 0}, raw_data(advances))
		start := int(ct_run_string_range(run).location)
		for i in 0 ..< len(sizes) {
			if start >= units[i] && start < units[i + 1] {
				for advance in advances {
					out[i] += f32(advance.width)
				}
			}
		}
	}
	return true
}

// advance_sum adds the glyph advances of every glyph whose bytes lie in [from, to).
advance_sum :: proc(v: View, from, to: uint) -> f32 {
	sum: f32
	for row in v.rows {
		for piece in row.pieces {
			for g in piece.glyphs {
				if g.bytes.from >= from && g.bytes.to <= to {
					sum += g.advance.x
				}
			}
		}
	}
	return sum
}

Witness_Case :: struct {
	text:       string,
	span_sizes: []f32,
	cuts:       []uint,
}

// Each uniformly sized segment must advance by what a direct CoreText line
// measures for that segment at that size within the same mixed size line. This
// covers ligature, CJK and RTL text unsized, and the sized_shape.rs size cuts
// between those runs.
@(test)
glyph_advances_match_direct_coretext_lines_per_size_segment :: proc(tt: ^testing.T) {
	cases := [?]Witness_Case {
		{"ffi fl", {16}, {0, 6}},
		{"日本語", {16}, {0, 9}},
		{"אבג", {16}, {0, 6}},
		{"ffi猫אבג", {32, 24, 8}, {0, 3, 6, 12}},
		{"ffi猫אבג", {12, 24, 36}, {0, 3, 6, 12}},
		{"ffiflאבג", {8, 40}, {0, 5, 11}},
		{"日本語猫", {20, 11}, {0, 9, 12}},
	}
	for c in cases {
		spans := make([]r.Rich_Span, len(c.span_sizes))
		defer delete(spans)
		for size, i in c.span_sizes {
			spans[i] = {from = c.cuts[i], to = c.cuts[i + 1], font_size = r.Opt(f32){true, size}}
		}
		w: Workspace
		p: Plan
		testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
		defer workspace_destroy(&w)
		defer plan_destroy(&p)
		if !testing.expect_value(tt, build(&p, &w, Content{text = c.text, spans = spans}, test_options(2000, false)), Error.None) {
			return
		}
		v := view(&p)
		wants := make([]f32, len(c.span_sizes))
		defer delete(wants)
		if !testing.expect(tt, ct_witness_widths(c.text, c.cuts, c.span_sizes, wants)) {
			return
		}
		for size, i in c.span_sizes {
			got := advance_sum(v, c.cuts[i], c.cuts[i + 1])
			testing.expectf(tt, abs(got - wants[i]) < 0.05, "%q [%d,%d) at %v: got %v want %v", c.text, c.cuts[i], c.cuts[i + 1], size, got, wants[i])
		}
	}
}

// ct_witness_positions lists the CTRun glyph x positions and advances of one
// direct typesetter line over the text at one uniform size, in visual order.
ct_witness_positions :: proc(text: string, size: f32, xs, advs: ^[dynamic]f32) -> bool {
	cf_text := cf_utf8(text)
	if cf_text == nil {
		return false
	}
	defer cf_release(cf_text)
	base := create_base_font("", 16)
	if base == nil {
		return false
	}
	defer cf_release(base)
	font := cf_made(rawptr(CT.FontCreateCopyWithAttributes(CT.FontRef(base), CG.Float(size), nil, nil)))
	if font == nil {
		return false
	}
	defer cf_release(font)
	count := CF.StringGetLength(CF.StringRef(cf_text))
	mutable := CF.AttributedStringCreateMutable(nil, 0)
	if cf_made(rawptr(mutable)) == nil {
		return false
	}
	defer cf_release(rawptr(mutable))
	CF.AttributedStringReplaceString(mutable, CF_Range{0, 0}, CF.StringRef(cf_text))
	CF.AttributedStringSetAttribute(mutable, CF_Range{0, count}, CT.kFontAttributeName, font)
	typesetter := cf_made(ct_typesetter_create(rawptr(mutable), nil))
	if typesetter == nil {
		return false
	}
	defer cf_release(typesetter)
	line := cf_made(ct_typesetter_line(typesetter, CF_Range{0, count}))
	if line == nil {
		return false
	}
	defer cf_release(line)
	runs := CT.LineGetGlyphRuns(CT.LineRef(line))
	for run_index in 0 ..< int(CF.ArrayGetCount(runs)) {
		run := CF.ArrayGetValueAtIndex(runs, CF.Index(run_index))
		n := int(CT.RunGetGlyphCount(CT.RunRef(run)))
		if n <= 0 {
			continue
		}
		pos := make([]CG_Point, n)
		adv := make([]CG_Size, n)
		defer delete(pos)
		defer delete(adv)
		ct_run_positions(run, CF_Range{0, 0}, raw_data(pos))
		ct_run_advances(run, CF_Range{0, 0}, raw_data(adv))
		for i in 0 ..< n {
			append(xs, f32(pos[i].x))
			append(advs, f32(adv[i].width))
		}
	}
	return true
}

// Glyph x positions and advances of one unwrapped row must equal the direct
// CoreText line for ligature, CJK, right to left and mixed text, in visual order.
@(test)
glyph_positions_match_direct_coretext_line :: proc(tt: ^testing.T) {
	texts := [?]string{"ffi fl ffi", "日本語猫", "אבג דהו", "ffi אבג 日本"}
	for text in texts {
		w: Workspace
		p: Plan
		testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
		defer workspace_destroy(&w)
		defer plan_destroy(&p)
		if !testing.expect_value(tt, build(&p, &w, Content{text = text}, test_options(2000, false)), Error.None) {
			return
		}
		v := view(&p)
		if !testing.expect_value(tt, len(v.rows), 1) {
			return
		}
		xs, advs: [dynamic]f32
		defer delete(xs)
		defer delete(advs)
		if !testing.expect(tt, ct_witness_positions(text, 16, &xs, &advs)) {
			return
		}
		got: [dynamic][2]f32
		defer delete(got)
		for piece in v.rows[0].pieces {
			for g in piece.glyphs {
				append(&got, [2]f32{g.pen.x, g.advance.x})
			}
		}
		want: [dynamic][2]f32
		defer delete(want)
		for x, i in xs {
			append(&want, [2]f32{x, advs[i]})
		}
		// Pieces may be stored in logical order, so order both sides by x. Each
		// glyph keeps its own advance and no origin is subtracted, so a shifted
		// or mispaired glyph fails.
		less := proc(a, b: [2]f32) -> bool {
			return a[0] < b[0] || (a[0] == b[0] && a[1] < b[1])
		}
		slice.sort_by(got[:], less)
		slice.sort_by(want[:], less)
		if !testing.expectf(tt, len(got) == len(want), "%q glyphs got %d want %d", text, len(got), len(want)) {
			continue
		}
		for i in 0 ..< len(want) {
			testing.expectf(tt, abs(got[i][0] - want[i][0] - v.rows[0].origin_x) < 0.05, "%q glyph %d x got %v want %v", text, i, got[i][0], want[i][0] + v.rows[0].origin_x)
			testing.expectf(tt, abs(got[i][1] - want[i][1]) < 0.05, "%q glyph %d advance got %v want %v", text, i, got[i][1], want[i][1])
		}
	}
}

// Size cuts strictly inside one shaped ligature run and inside one Hebrew run
// must keep scalar aligned glyphs, a taller row and the direct CoreText advance
// sums, and the per run boxes must stay positive and disjoint.
@(test)
size_cuts_inside_shaped_runs_match_direct_coretext :: proc(tt: ^testing.T) {
	cases := [?]Witness_Case {
		{"ffi ffi", {12, 20, 12}, {0, 1, 2, 7}},
		{"אבג דהו", {14, 24, 14}, {0, 2, 4, 13}},
		{"ffi אבג", {12, 22, 12}, {0, 2, 4, 10}},
	}
	for c in cases {
		spans := make([]r.Rich_Span, len(c.span_sizes))
		defer delete(spans)
		for size, i in c.span_sizes {
			spans[i] = {from = c.cuts[i], to = c.cuts[i + 1], font_size = r.Opt(f32){true, size}}
		}
		w: Workspace
		p: Plan
		testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
		defer workspace_destroy(&w)
		defer plan_destroy(&p)
		if !testing.expect_value(tt, build(&p, &w, Content{text = c.text, spans = spans}, test_options(2000, false)), Error.None) {
			return
		}
		v := view(&p)
		if !testing.expect_value(tt, len(v.rows), 1) {
			return
		}
		testing.expect(tt, all_on_scalars(c.text, &p))
		testing.expect(tt, v.rows[0].height > 20)
		wants := make([]f32, len(c.span_sizes))
		defer delete(wants)
		if !testing.expect(tt, ct_witness_widths(c.text, c.cuts, c.span_sizes, wants)) {
			return
		}
		for i in 0 ..< len(c.span_sizes) {
			got := advance_sum(v, c.cuts[i], c.cuts[i + 1])
			testing.expectf(tt, abs(got - wants[i]) < 0.05, "%q [%d,%d): got %v want %v", c.text, c.cuts[i], c.cuts[i + 1], got, wants[i])
		}
		runs := v.rows[0].visual.runs
		for a, i in runs {
			testing.expect(tt, a.box.w > 0)
			for b, j in runs {
				if i < j {
					testing.expectf(tt, a.box.x + a.box.w <= b.box.x || b.box.x + b.box.w <= a.box.x, "%q runs %d and %d overlap", c.text, i, j)
				}
			}
		}
	}
}

// ct_witness_offsets lists the direct CoreText line offset of every UTF-16
// index of the text at one uniform size, from 0 through the length.
ct_witness_offsets :: proc(text: string, size: f32, out: ^[dynamic]f32) -> bool {
	cf_text := cf_utf8(text)
	if cf_text == nil {
		return false
	}
	defer cf_release(cf_text)
	base := create_base_font("", 16)
	if base == nil {
		return false
	}
	defer cf_release(base)
	font := cf_made(rawptr(CT.FontCreateCopyWithAttributes(CT.FontRef(base), CG.Float(size), nil, nil)))
	if font == nil {
		return false
	}
	defer cf_release(font)
	count := CF.StringGetLength(CF.StringRef(cf_text))
	mutable := CF.AttributedStringCreateMutable(nil, 0)
	if cf_made(rawptr(mutable)) == nil {
		return false
	}
	defer cf_release(rawptr(mutable))
	CF.AttributedStringReplaceString(mutable, CF_Range{0, 0}, CF.StringRef(cf_text))
	CF.AttributedStringSetAttribute(mutable, CF_Range{0, count}, CT.kFontAttributeName, font)
	typesetter := cf_made(ct_typesetter_create(rawptr(mutable), nil))
	if typesetter == nil {
		return false
	}
	defer cf_release(typesetter)
	line := cf_made(ct_typesetter_line(typesetter, CF_Range{0, count}))
	if line == nil {
		return false
	}
	defer cf_release(line)
	for index in 0 ..= int(count) {
		secondary: CG.Float
		append(out, f32(CT.LineGetOffsetForStringIndex(CT.LineRef(line), CF.Index(index), &secondary)))
	}
	return true
}

floor_at :: proc(origin: i32, x: f32) -> i32 {
	return origin + i32(math.floor(x))
}

// A marked tab span covers the spaces the tab expands to. The marked rectangle,
// the composing visual run, the IME stops and the IME glyph must land on the
// direct CoreText offsets of the expanded line "a   b", with the integer boxes
// floored the way row_geometry.rs floors them.
@(test)
marked_tab_span_matches_direct_coretext_offsets :: proc(tt: ^testing.T) {
	// split_runs in layout.rs skips whitespace, so a marked tab has no composing
	// run and no target. It keeps its expanded marked rectangle, caret stops and
	// IME glyph. Marking the non-whitespace "b" must yield one composing run.
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	off: [dynamic]f32
	defer delete(off)
	if !testing.expect(tt, ct_witness_offsets("a   b", 16, &off)) {
		return
	}
	if !testing.expect_value(tt, len(off), 6) {
		return
	}
	box_a := IRect{floor_at(0, off[0]), 0, max(floor_at(0, off[1] - off[0]), 1), 20}
	box_b := IRect{floor_at(0, off[4]), 0, max(floor_at(0, off[5] - off[4]), 1), 20}
	testing.expect(tt, floor_at(0, off[5] - off[4]) > 0)
	// Display columns of source offsets 0 to 3.
	display := [4]int{0, 1, 4, 5}
	marks := [2]R{{1, 2}, {2, 3}}
	for mark, pass in marks {
		if !testing.expect_value(tt, build(&p, &w, Content{text = "a\tb", marked = Opt_Range{true, mark}}, test_options(2000, false)), Error.None) {
			return
		}
		v := view(&p)
		if !testing.expect_value(tt, len(v.rows), 1) {
			return
		}
		row := v.rows[0]
		testing.expect_value(tt, row_rect(v, 0), IRect{0, 0, 400, 20})
		if !testing.expect_value(tt, len(row.visual.runs), 2) {
			return
		}
		runs := [2]Geom_Run{}
		for &run, i in runs {
			source := row.visual.runs[i]
			run = {source.bytes, row_run_rect(v, 0, i), source.composing}
		}
		testing.expect_value(tt, runs[0], Geom_Run{R{0, 1}, box_a, false})
		testing.expect_value(tt, runs[1], Geom_Run{R{2, 3}, box_b, pass == 1})

		targets, target_err := snapshot_to_targets([]Visual_Row{{row.visual.line, row.visual.wrap_index, row.visual.bytes, row_rect(v, 0), runs[:]}}, nil, []Block_Ref{{id = 7, start = 0}}, context.allocator)
		defer delete(targets)
		testing.expect_value(tt, target_err, Error.None)
		if !testing.expect_value(tt, len(targets), 2 if pass == 0 else 1) {
			return
		}
		testing.expect_value(tt, targets[0], Target{.Text, 7, R{0, 1}, box_a})
		if pass == 1 {
			continue
		}
		testing.expect_value(tt, targets[1], Target{.Text, 7, R{2, 3}, box_b})

		if testing.expect_value(tt, len(row.marked_local), 1) {
			marked := row_marked_rect(v, 0, 0)
			testing.expect(tt, off[4] - off[1] > 0)
			testing.expectf(tt, abs(marked.x - off[1]) < 0.05, "marked x got %v want %v", marked.x, off[1])
			testing.expectf(tt, abs(marked.x + marked.w - off[4]) < 0.05, "marked right got %v want %v", marked.x + marked.w, off[4])
			testing.expectf(tt, abs(marked.w - (off[4] - off[1])) < 0.05, "marked width got %v want %v", marked.w, off[4] - off[1])
			testing.expectf(tt, abs(marked.y) < 0.05, "marked y got %v want 0", marked.y)
			testing.expectf(tt, abs(marked.h - 20) < 0.05, "marked height got %v want 20", marked.h)
		}
		if !testing.expect_value(tt, len(row.ime.stops), 4) {
			return
		}
		for stop, i in row.ime.stops {
			testing.expect_value(tt, stop, Ime_Stop{uint(i), floor_at(0, off[display[i]])})
		}
		if !testing.expect_value(tt, len(row.ime.glyphs), 3) {
			return
		}
		for glyph, i in row.ime.glyphs {
			want := Ime_Glyph{R{uint(i), uint(i) + 1}, floor_at(0, off[display[i]]), floor_at(0, off[display[i + 1]])}
			testing.expect_value(tt, glyph, want)
		}
	}
}

// A viewport that cuts two lines and starts at the second glyph must clip the
// visible rows, their runs and the IME box by rectangle intersection, with the
// unclipped x edges taken from the direct CoreText offsets.
@(test)
partially_clipped_lines_match_direct_coretext_edges :: proc(tt: ^testing.T) {
	// Moving the viewport also moves the layout origin, so the page is cut by a
	// real scroll, and the horizontal cut is a separate clip_rows window over the
	// unmoved page. Every expectation comes from direct CoreText offsets.
	off: [2][dynamic]f32
	defer {
		delete(off[0])
		delete(off[1])
	}
	words := [2]string{"ab", "cd"}
	for word, i in words {
		if !testing.expect(tt, ct_witness_offsets(word, 16, &off[i])) {
			return
		}
		if !testing.expect_value(tt, len(off[i]), 3) {
			return
		}
	}
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	options := test_options(2000, false)
	options.inputs.viewport = IRect{0, 0, 400, 20}
	options.inputs.scroll_y = 10
	if !testing.expect_value(tt, build(&p, &w, Content{text = "ab\ncd\nef"}, options), Error.None) {
		return
	}
	v := view(&p)
	if !testing.expect_value(tt, len(v.rows), 3) {
		return
	}
	raw: [3]Visual_Row
	run_storage: [3]Geom_Run
	ime_rows: [3]Ime_Row
	for row, i in v.rows {
		testing.expect_value(tt, row_rect(v, i), IRect{0, i32(i) * 20 - 10, 400, 20})
		testing.expect_value(tt, len(row.visual.runs), 1)
		run := row.visual.runs[0]
		run_storage[i] = {run.bytes, row_run_rect(v, i, 0), run.composing}
		raw[i] = {row.visual.line, row.visual.wrap_index, row.visual.bytes, row_rect(v, i), run_storage[i:i+1]}
		ime_rows[i] = {row_ime_rect(v, i), row.ime.stops, row.ime.glyphs}
	}
	if !testing.expect_value(tt, len(v.visible), 2) {
		return
	}

	// Rows span [-10,10) and [10,30) inside the page window [0,20).
	tops := [2]i32{0, 10}
	ranges := [2]R{{0, 2}, {3, 5}}
	left := floor_at(0, off[0][1])
	window := IRect{left, 0, 4, 20}
	clipped, clip_err := clip_rows(raw[:], window, context.allocator)
	defer visual_rows_destroy(clipped, context.allocator)
	testing.expect_value(tt, clip_err, Error.None)
	if !testing.expect_value(tt, len(clipped), 2) {
		return
	}
	for bytes, i in ranges {
		run_x := floor_at(0, off[i][0])
		run_w := max(floor_at(0, off[i][2] - off[i][0]), 1)

		full := v.visible[i]
		testing.expect_value(tt, full.line, uint(i))
		testing.expect_value(tt, full.bytes, bytes)
		testing.expect_value(tt, full.rect, IRect{0, tops[i], 400, 10})
		if !testing.expect_value(tt, len(full.runs), 1) {
			return
		}
		testing.expect_value(tt, full.runs[0], Geom_Run{bytes, IRect{run_x, tops[i], run_w, 10}, false})

		cut := clipped[i]
		testing.expect_value(tt, cut.line, uint(i))
		testing.expect_value(tt, cut.bytes, bytes)
		testing.expect_value(tt, cut.rect, IRect{left, tops[i], 4, 10})
		if !testing.expect_value(tt, len(cut.runs), 1) {
			return
		}
		cut_x := max(run_x, left)
		cut_w := min(run_x + run_w, left + 4) - cut_x
		testing.expect(tt, cut_w > 0)
		testing.expect_value(tt, cut.runs[0], Geom_Run{bytes, IRect{cut_x, tops[i], cut_w, 10}, false})

		ime_left, ime_right := floor_at(0, off[i][0]), floor_at(0, off[i][2])
		whole, whole_ok := ime_bounds(ime_rows[:], options.inputs.viewport, bytes)
		testing.expect(tt, whole_ok)
		testing.expect(tt, ime_right > ime_left)
		testing.expect_value(tt, whole, IRect{ime_left, tops[i], ime_right - ime_left, 10})

		narrow, narrow_ok := ime_bounds(ime_rows[:], window, bytes)
		narrow_x := max(ime_left, left)
		narrow_w := min(ime_right, left + 4) - narrow_x
		testing.expect(tt, narrow_ok)
		testing.expect(tt, narrow_w > 0)
		testing.expect_value(tt, narrow, IRect{narrow_x, tops[i], narrow_w, 10})
	}
	// The third line starts at y = 30, outside both windows.
	_, full_hit := ime_bounds(ime_rows[:], options.inputs.viewport, R{6, 8})
	testing.expect(tt, !full_hit)
	_, narrow_hit := ime_bounds(ime_rows[:], window, R{6, 8})
	testing.expect(tt, !narrow_hit)
}
