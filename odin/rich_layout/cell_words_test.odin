#+build darwin
#+test
package rich_layout

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import r "../rich"
import typo "../typography"

cell_word_options :: proc() -> Options {
	opts := test_options()
	face, status := typo.named_font("Helvetica")
	assert(status == .Ok)
	opts.font.family = face
	return opts
}

word_test_pen :: proc(v: View, offset: uint) -> f32 {
	for p in v.rows[0].positions {
		if p.offset == offset && !p.secondary {return p.x}
	}
	return -1
}

build_test_cell :: proc(tt: ^testing.T, p: ^Plan, w: ^Workspace, body: string, width: f32,
	opts: Options, sized := false) -> bool {
	boxes := [1]Column_Box{{{0, uint(len(body))}, 0, width, .Left, true}}
	last := uint(len(body) - 1)
	spans := [1]r.Rich_Span{{from = last, to = last + 1, font_size = {true, opts.font.size}}}
	return testing.expect_value(tt, build_cached(p, w, {text = body, columns = boxes[:],
		spans = spans[:] if sized else nil}, opts), Error.None)
}

expect_word_rows :: proc(tt: ^testing.T, v: View, want: []string, width: f32 = max(f32)) {
	if !testing.expectf(tt, len(v.rows) == len(want), "%q: expected %d rows, got %d", v.text, len(want), len(v.rows)) {return}
	at: uint
	for row, i in v.rows {
		b := row.visual.bytes
		testing.expect_value(tt, b.from, at)
		testing.expect_value(tt, v.text[b.from:b.to], want[i])
		at = b.to
		lo, hi, ok := row_extent(v, i)
		testing.expectf(tt, ok && hi - lo <= width + 1.0/64, "row %d extent %v exceeds %v", i, hi-lo, width)
	}
	testing.expect_value(tt, at, uint(len(v.text)))
}

@(test)
core_text_agrees :: proc(tt: ^testing.T) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	chars := [?]string{"a", "5", "-", "/", ".", ",", "日", "あ", "ッ", "ー", "。", "「", "」", "（", "%"}
	opts := cell_word_options()
	unwrapped := opts
	unwrapped.inputs.wrap = false
	probed := 0
	for prefix in ([2]string{"a xa", "a x日"}) {
		for left in chars {
			for right in chars {
				buf: [32]u8
				end := copy(buf[:], prefix)
				end += copy(buf[end:], left)
				at := uint(end)
				end += copy(buf[end:], right)
				after := uint(end)
				end += copy(buf[end:], "a")
				body := string(buf[:end])
				if !typo.line_may_start(body, at) {continue}
				if !build_text(tt, &p, &w, body, unwrapped) {return}
				lo, hi := word_test_pen(view(&p), at), word_test_pen(view(&p), after)
				if !testing.expect(tt, hi > lo && lo > 0) {return}
				if !build_test_cell(tt, &p, &w, body, (lo + hi) * 0.5, opts) {return}
				testing.expectf(tt, view(&p).rows[0].visual.bytes.to == at,
					"%q: Core Text broke at %d, expected %d", body, view(&p).rows[0].visual.bytes.to, at)
				probed += 1
			}
		}
	}
	testing.expect(tt, probed > 20)
}

@(test)
a_broken_word_keeps_three :: proc(tt: ^testing.T) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init_with_cache(&w, context.allocator, context.allocator, 1 << 20), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	opts := cell_word_options()
	body := "Geostationary"
	if !build_text(tt, &p, &w, body, opts) {return}
	v := view(&p)
	short, full := word_test_pen(v, 12), word_test_pen(v, 13)
	// The ordinary paragraph and column have the same integral wrap width.
	width := i32((short + full) / 2)
	testing.expect(tt, f32(width) > short && f32(width) < full)
	narrow := opts
	narrow.inputs.wrap_width = width
	for turn in 0 ..< 4 {
		if turn == 1 || turn == 3 {
			if !build_test_cell(tt, &p, &w, body, f32(width), opts) {return}
			expect_word_rows(tt, view(&p), {"Geostation", "ary"}, f32(width))
		} else {
			if !testing.expect_value(tt, build_cached(&p, &w, {text = body}, narrow), Error.None) {return}
			expect_word_rows(tt, view(&p), {"Geostationar", "y"}, f32(width))
		}
	}
	stats := workspace_cache_stats(&w)
	testing.expect_value(tt, stats.layout_hits, u64(2))
	testing.expect_value(tt, stats.shape_hits, u64(3))
	if !build_test_cell(tt, &p, &w, "Geostationary orbit", f32(width), opts) {return}
	expect_word_rows(tt, view(&p), {"Geostation", "ary orbit"}, f32(width))

	if !build_text(tt, &p, &w, "mmmmm", opts) {return}
	m_width := (word_test_pen(view(&p), 4) + word_test_pen(view(&p), 5)) / 2
	for sized in ([2]bool{false, true}) {
		for c in ([5]struct{body: string, rows: []string}{
			{"mmmmm", {"mmmm", "m"}},
			{"mmmmmmmmm", {"mmm", "mmm", "mmm"}},
			{"mmmmmmmm\u0301m", {"mmm", "mmm", "mm\u0301m"}},
			{"mmmmmmmmmm", {"mmmm", "mmm", "mmm"}},
			{"mmmmmmmmmmmmm", {"mmmm", "mmm", "mmm", "mmm"}},
		}) {
			if !build_test_cell(tt, &p, &w, c.body, m_width, opts, sized) {return}
			expect_word_rows(tt, view(&p), c.rows, m_width)
		}
	}
}

@(test)
mixed_sizes_break_at_the_hyphen :: proc(tt: ^testing.T) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	opts := cell_word_options()
	if !build_text(tt, &p, &w, "synchronous2", opts) {return}
	width := word_test_pen(view(&p), len("synchronous2")) + 1.0/64
	if !build_test_cell(tt, &p, &w, "Sun-synchronous2", width, opts, true) {return}
	expect_word_rows(tt, view(&p), {"Sun-", "synchronous2"}, width)
	if !build_test_cell(tt, &p, &w, "日本語。日本", 48.1, opts, true) {return}
	for line in view(&p).rows {
		testing.expect(tt, !strings.has_prefix(view(&p).text[line.visual.bytes.from:], "。"))
	}
}

@(test)
japanese_cell_keeps_line_rules :: proc(tt: ^testing.T) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	opts := cell_word_options()
	body := "軌道は「楕円」です。周期はラーメンとFalcon9で、人々の"
	if !build_text(tt, &p, &w, "Falcon9", opts) {return}
	word_width := word_test_pen(view(&p), len("Falcon9"))
	for width in 48 ..= 200 {
		if !build_test_cell(tt, &p, &w, body, f32(width), opts) {return}
		at: uint
		found := false
		for row in view(&p).rows {
			b := row.visual.bytes
			testing.expect_value(tt, b.from, at)
			at = b.to
			line := body[b.from:b.to]
			first, _ := utf8.decode_rune_in_string(line)
			last, _ := utf8.decode_last_rune_in_string(line)
			testing.expectf(tt, !strings.contains_rune("、。，．」』）】〉》〕！？・ー々ぁぃぅぇぉっゃゅょァィゥェォッャュョ", first),
				"width %d: forbidden start %q", width, line)
			testing.expectf(tt, !strings.contains_rune("「『（【〈《〔", last), "width %d: forbidden end %q", width, line)
			found ||= strings.contains(line, "Falcon")
		}
		testing.expect_value(tt, at, uint(len(body)))
		if f32(width) > word_width + 0.1 {testing.expectf(tt, found, "width %d broke Falcon9", width)}
	}
}
