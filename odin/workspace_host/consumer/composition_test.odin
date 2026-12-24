#+test
#+build darwin
package main

// The underline of uncommitted text, read back from offscreen frames. Each
// marked frame is compared with a frame of the same committed text, selection
// and scroll, so every differing pixel is composition ink. The session calls
// are the production ones the native selectors use.

import "core:math"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import ed "emaki:editor"
import hl "emaki:highlight"
import host "emaki:workspace_host"
import "emaki:workspace_host/code_ime"
import "emaki:code_editor"
import sw "emaki:strip_window"
import gtext "../../../vendor/gekko/text"
import ime "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"

INK_PANE :: 0
// Rules are 1.5 points high. Allow the rows a partly covered pixel can touch.
INK_BAND :: 2.0

// A marked byte span of one document line.
Marked_Row :: struct {
	line:     uint,
	from, to: int,
}

Ink_Case :: struct {
	seed:     string,
	payload:  string,
	replace:  ime.Range, // UTF-16 units of the seed
	expected: string,
	rows:     []Marked_Row,
	slack:    f64, // points, for rows painted as several syntax runs
}

@(test)
marked_code_pixels_at_1x :: proc(t: ^testing.T) {marked_code_pixels(t, 1)}

@(test)
marked_code_pixels_at_2x :: proc(t: ^testing.T) {marked_code_pixels(t, 2)}

marked_code_pixels :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	plain := []Ink_Case{
		// A, an emoji, a decomposed e and Z. The decomposed pair becomes Japanese.
		{"A\U0001F600e\u0301Z", "かな", {3, 2}, "A\U0001F600かなZ", {{0, 5, 11}}, 1},
		// Two rows around a blank one.
		{"alpha\nbeta\n\ngamma", "日本\n\nご", {3, 0}, "alp日本\n\nごha\nbeta\n\ngamma", {{0, 3, 9}, {2, 0, 3}}, 1},
		// The mark itself holds a decomposed pair and an emoji.
		{"ab", "e\u0301\U0001F600", {1, 0}, "ae\u0301\U0001F600b", {{0, 1, 8}}, 1},
	}
	run_ink(t, scale, .PlainText, plain)
	run_ink(t, scale, .Rust, {
		{"let n = 1;", "fn あ", {0, 3}, "fn あ n = 1;", {{0, 0, 6}}, 2},
	})
	scrolled_ink(t, scale)
}

@(test)
hop_code_badges_at_1x :: proc(t: ^testing.T) {hop_code_badges(t, 1)}

@(test)
hop_code_badges_at_2x :: proc(t: ^testing.T) {hop_code_badges(t, 2)}

HOP_SEED :: "ab cd ef"

// Word starts 3 and 6 of the seed. The nearest one takes the first Rust label.
HOP_TARGETS := [2]struct {at: int, label: string}{{3, "a"}, {6, "s"}}

hop_code_badges :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	s, b, ok := ink_stage(t, scale, .PlainText)
	if !ok {return}
	defer stage_close(t, s)
	set_code(t, b, HOP_SEED, {})
	stage_refresh(t, s)
	before := stage_frame(t, s)
	defer delete(before)
	testing.expect_value(t, badge_pixels(before), 0)

	_ = host.code_hop_start(b)
	testing.expect(t, host.code_hop_active(b))
	shown := stage_frame(t, s)
	defer delete(shown)
	testing.expect(t, host.code_hop_active(b))
	if !testing.expect(t, len(b.rows) > 0) {return}

	k := s.m.scale
	size := f64(ed.engine_font_size(&b.eng))
	style := code_editor.hop_style_default()
	row := b.rows[0]
	Box :: struct {x0, y0, x1, y1: f64}
	boxes: [2]Box
	for target, i in HOP_TARGETS {
		x := b.body.x + host.CODE_GUTTER + shaped_x(t, row.text, target.at, size)
		y := b.body.y + f64(row.top)
		width := shaped_x(t, target.label, len(target.label), size) + 2 * style.pad_x
		boxes[i] = {x * k, y * k, (x + width) * k, (y + f64(row.height)) * k}
	}
	lo, hi := body_pixels(s, b)
	stray := 0
	for y in lo.y ..< hi.y {
		for x in lo.x ..< hi.x {
			i := (y * s.m.pixel_w + x) * 4
			if string(before[i:i+4]) == string(shown[i:i+4]) {continue}
			inside := false
			for box in boxes {
				if f64(x) + 1 > box.x0 && f64(x) < box.x1 && f64(y) + 1 > box.y0 && f64(y) < box.y1 {inside = true}
			}
			if !inside {stray += 1}
		}
	}
	testing.expect_value(t, stray, 0)
	inked := 0
	for box, index in boxes {
		filled := 0
		x0, x1 := int(math.ceil(box.x0)), int(math.floor(box.x1))
		y0, y1 := int(math.ceil(box.y0)), int(math.floor(box.y1))
		for y in y0 ..< y1 {
			for x in x0 ..< x1 {
				if badge_colored(shown, (y * s.m.pixel_w + x) * 4) {filled += 1}
			}
		}
		testing.expectf(t, filled * 2 > (x1 - x0) * (y1 - y0), "badge %d covers %d pixels", index, filled)
		testing.expectf(t, filled < (x1 - x0) * (y1 - y0), "badge %d has no label ink", index)
		inked += filled
	}
	// Fill ink exists only at the two measured targets.
	testing.expect(t, badge_pixels(shown) <= inked + 4 * int(k) * int(boxes[0].y1 - boxes[0].y0))

	// Jump.
	_, owned := host.code_hop_text(b, "a")
	testing.expect(t, owned && !host.code_hop_active(b))
	testing.expect_value(t, ed.engine_selection(&b.eng).head, uint(HOP_TARGETS[0].at))
	expect_no_badges(t, s)

	// Escape.
	hop_again(t, s, b)
	s.now += 100
	testing.expect(t, sw.host_key(&s.app.host, {code = window.KEY_ESCAPE}, s.now))
	testing.expect(t, !host.code_hop_active(b))
	expect_no_badges(t, s)

	// Blur.
	hop_again(t, s, b)
	s.now += 100
	sw.host_focus(&s.app.host, false, s.now)
	expect_no_badges(t, s)
	testing.expect(t, !host.code_hop_active(b))
	s.now += 100
	sw.host_focus(&s.app.host, true, s.now)
	// Blur revoked the fixture's IME publication.
	code_ime.publish(&b.ime)

	// A direct edit leaves the session to the paint gate.
	hop_again(t, s, b)
	_, err := ed.engine_insert_text(&b.eng, "x")
	testing.expect_value(t, err, ed.Error.None)
	testing.expect(t, host.code_hop_active(b))
	expect_no_badges(t, s)
	testing.expect(t, !host.code_hop_active(b))

	// Composition.
	set_code(t, b, HOP_SEED, {})
	hop_again(t, s, b)
	mark_code(t, b, "か", {})
	testing.expect(t, host.code_composing(b))
	expect_no_badges(t, s)
	testing.expect(t, host.code_rollback(b))
}

hop_again :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box) {
	ed.engine_set_selection(&b.eng, {0, 0})
	_ = host.code_hop_start(b)
	px := stage_frame(t, s)
	defer delete(px)
	testing.expect(t, host.code_hop_active(b) && badge_pixels(px) > 0)
}

expect_no_badges :: proc(t: ^testing.T, s: ^Stage) {
	px := stage_frame(t, s)
	defer delete(px)
	testing.expect_value(t, badge_pixels(px), 0)
}

// The amber fill. The caret is a lighter yellow with more blue.
badge_colored :: proc(px: []u8, i: int) -> bool {
	blue, green, red := int(px[i]), int(px[i+1]), int(px[i+2])
	return red > 200 && green > 150 && blue < 70
}

badge_pixels :: proc(px: []u8) -> int {
	count := 0
	for i := 0; i + 3 < len(px); i += 4 {
		if badge_colored(px, i) {count += 1}
	}
	return count
}

ink_stage :: proc(t: ^testing.T, scale: int, language: hl.Language_Id) -> (s: ^Stage, b: ^host.Pane_Box, ok: bool) {
	specs, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs[INK_PANE].code_text, specs[INK_PANE].language = "", language
	s, ok = stage_open(t, specs[:], scale)
	if !ok {return}
	b = stage_focus(t, s, INK_PANE)
	ok = testing.expect(t, code_ime.init(&b.ime, &b.eng, b, {}, b.allocator) == .None)
	code_ime.publish(&b.ime)
	return
}

run_ink :: proc(t: ^testing.T, scale: int, language: hl.Language_Id, cases: []Ink_Case) {
	s, b, ok := ink_stage(t, scale, language)
	if !ok {return}
	defer stage_close(t, s)
	for c in cases {
		set_code(t, b, c.seed, {})
		mark_code(t, b, c.payload, c.replace)
		testing.expect_value(t, ed.engine_text(host.code_engine(b)), c.expected)
		check_ink(t, s, b, c.rows, c.slack)

		// Relocating the mark over itself with other text moves the rule.
		set_code(t, b, c.seed, {})
		mark_code(t, b, c.payload, c.replace)
		mark_code(t, b, "ね", {})
		relocated := strings.clone(ed.engine_text(host.code_engine(b)), context.temp_allocator)
		testing.expect(t, relocated != c.expected && strings.contains(relocated, "ね"))
		at := strings.index(relocated, "ね")
		line_start := strings.last_index_byte(relocated[:at], '\n') + 1
		line := uint(strings.count(relocated[:at], "\n"))
		check_ink(t, s, b, {{line, at - line_start, at - line_start + len("ね")}}, c.slack)

		// Unmarking and committing keep the text and drop the rule.
		before := b.ime.projection
		testing.expect_value(t, code_ime.unmark(&b.ime, code_ime.capture(&b.ime)), code_ime.Refusal.None)
		settle(t, s, b, before)
		mark_code(t, b, c.payload, {})
		before = b.ime.projection
		testing.expect_value(t, code_ime.insert(&b.ime, code_ime.capture(&b.ime), c.payload, ime.MISSING), code_ime.Refusal.None)
		settle(t, s, b, before)

		// Cancel, an empty mark and owner loss leave no rule.
		for ending in 0 ..< 3 {
			set_code(t, b, c.seed, {})
			mark_code(t, b, c.payload, c.replace)
			before = b.ime.projection
			switch ending {
			case 0:
				testing.expect_value(t, code_ime.cancel(&b.ime, code_ime.capture(&b.ime)), code_ime.Refusal.None)
			case 1:
				mark_code(t, b, "", {ime.NOT_FOUND, 0})
			case 2:
				testing.expect(t, host.code_rollback(b))
			}
			testing.expect(t, !host.code_composing(b))
			settle(t, s, b, before)
		}
	}
}

// Sixty marked lines, scrolled by a part of a line, so the first and the last
// visible rows are partial and clipped to the body.
scrolled_ink :: proc(t: ^testing.T, scale: int) {
	s, b, ok := ink_stage(t, scale, .PlainText)
	if !ok {return}
	defer stage_close(t, s)
	payload := strings.repeat("かな ab\n", 60, context.temp_allocator)
	set_code(t, b, "", {})
	mark_code(t, b, payload, {0, 0})
	stage_refresh(t, s)
	ed.engine_scroll_by(host.code_engine(b), -133.5)
	rows: [60]Marked_Row
	for &row, i in rows {row = {uint(i), 0, len("かな ab")}}
	check_ink(t, s, b, rows[:], 1)
}

set_code :: proc(t: ^testing.T, b: ^host.Pane_Box, content: string, sel: [2]uint) {
	ed.engine_select_all(&b.eng)
	_, err := ed.engine_insert_text(&b.eng, content)
	testing.expect(t, err == .None)
	ed.engine_set_selection(&b.eng, {sel.x, sel.y})
	clear(&b.rows)
}

// The zero range means the current mark or selection.
mark_code :: proc(t: ^testing.T, b: ^host.Pane_Box, payload: string, replace: ime.Range) {
	before := b.ime.projection
	range := ime.MISSING if replace == (ime.Range{}) && host.code_composing(b) else replace
	testing.expect_value(t, code_ime.mark(&b.ime, code_ime.capture(&b.ime), payload, ime.MISSING, range), code_ime.Refusal.None)
	_ = host.code_projected(b, before)
}

// After a settlement or rollback no mark-colored pixel remains in the body.
settle :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box, before: u64) {
	_ = host.code_projected(b, before)
	px := stage_frame(t, s)
	defer delete(px)
	lo, hi := body_pixels(s, b)
	count := 0
	for y in lo.y ..< hi.y {
		for x in lo.x ..< hi.x {
			if mark_colored(px, s, x, y) {count += 1}
		}
	}
	testing.expect_value(t, count, 0)
}

body_pixels :: proc(s: ^Stage, b: ^host.Pane_Box) -> (lo, hi: [2]int) {
	k, r := s.m.scale, b.body_clip
	return {int(math.floor(r.x * k)), int(math.floor(r.y * k))}, {int(math.ceil((r.x + r.w) * k)), int(math.ceil((r.y + r.h) * k))}
}

// The rule color, including a partly covered pixel. Text, selection, caret and
// background never combine this much red over green with this much blue.
mark_colored :: proc(px: []u8, s: ^Stage, x, y: int) -> bool {
	i := (y * s.m.pixel_w + x) * 4
	blue, green, red := int(px[i]), int(px[i+1]), int(px[i+2])
	return red > 150 && blue > 110 && red - green > 70
}

caret_colored :: proc(px: []u8, s: ^Stage, x, y: int) -> bool {
	i := (y * s.m.pixel_w + x) * 4
	blue, green, red := int(px[i]), int(px[i+1]), int(px[i+2])
	return red > 180 && green > 140 && blue < 120
}

// The pen offset of a byte, shaped from the whole line by the test itself.
shaped_x :: proc(t: ^testing.T, text: string, at: int, size: f64) -> f64 {
	line: gtext.Line
	if !testing.expect(t, gtext.line_init(&line, text, "", size) == .None) {return 0}
	defer gtext.line_destroy(&line)
	for stop in line.stops {
		if stop.byte_offset == at {return stop.primary}
	}
	testing.expectf(t, false, "no caret stop at %d of %q", at, text)
	return 0
}

// Ink lies only under the expected spans and reaches across every span whose
// rule is inside the body. The comparison cancels the composition and leaves
// the committed engine holding the plain twin of the marked text.
check_ink :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box, spans: []Marked_Row, slack: f64) {
	marked_px := stage_frame(t, s)
	defer delete(marked_px)
	eng := host.code_engine(b)
	content := strings.clone(ed.engine_text(eng), context.temp_allocator)
	sel := ed.engine_selection(eng)
	scroll := ed.engine_scroll_top(eng)
	size := f64(ed.engine_font_size(eng))
	Box :: struct {x0, y0, x1, y1: f64}
	boxes := make([dynamic]Box, context.temp_allocator)
	for row in b.rows {
		for span in spans {
			if span.line != row.index {continue}
			origin := b.body.x + host.CODE_GUTTER
			bottom := b.body.y + f64(row.top) + f64(row.height)
			append(&boxes, Box{
				origin + shaped_x(t, row.text, span.from, size), bottom - INK_BAND,
				origin + shaped_x(t, row.text, span.to, size), bottom,
			})
		}
	}
	testing.expect(t, len(boxes) > 0)

	before := b.ime.projection
	testing.expect_value(t, code_ime.cancel(&b.ime, code_ime.capture(&b.ime)), code_ime.Refusal.None)
	_ = host.code_projected(b, before)
	set_code(t, b, content, {sel.anchor, sel.head})
	stage_refresh(t, s)
	ed.engine_scroll_to(&b.eng, scroll)
	plain_px := stage_frame(t, s)
	defer delete(plain_px)

	k := s.m.scale
	lo, hi := body_pixels(s, b)
	stray := 0
	for y in lo.y ..< hi.y {
		for x in lo.x ..< hi.x {
			i := (y * s.m.pixel_w + x) * 4
			if string(marked_px[i:i+4]) == string(plain_px[i:i+4]) {continue}
			inside := false
			for box in boxes {
				if f64(x) + 1 > (box.x0 - slack) * k && f64(x) < (box.x1 + slack) * k &&
				   f64(y) + 1 > box.y0 * k && f64(y) < box.y1 * k {inside = true}
			}
			if !inside {stray += 1}
		}
	}
	testing.expect_value(t, stray, 0)
	for box in boxes {
		if box.y1 > b.body_clip.y + b.body_clip.h || box.y0 < b.body_clip.y {continue}
		gaps := 0
		for x in int(math.ceil((box.x0 + slack) * k)) ..< int(math.floor((box.x1 - slack) * k)) {
			found := false
			for y in int(math.floor(box.y0 * k)) ..< int(math.ceil(box.y1 * k)) {
				// The caret is painted over the rule.
				if mark_colored(marked_px, s, x, y) || caret_colored(marked_px, s, x, y) {found = true}
			}
			if !found {gaps += 1}
		}
		testing.expectf(t, gaps == 0, "rule %v of %q has %d uncovered columns", box, content, gaps)
	}
}
