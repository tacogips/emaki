#+test
#+build darwin
package main

// Tabs, soft wrap, marks and line styles of the Code pane as pixels on offscreen
// frames, and the lasso over wrapped rows.

import "core:fmt"
import "core:math"
import "core:slice"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import "emaki:decor"
import ed "emaki:editor"
import "emaki:heightmap"
import hl "emaki:highlight"
import host "emaki:workspace_host"
import gtext "../../../vendor/gekko/text"

@(test)
code_pane_pixels_at_1x :: proc(t: ^testing.T) {code_pane_pixels_case(t, 1)}

@(test)
code_pane_pixels_at_2x :: proc(t: ^testing.T) {code_pane_pixels_case(t, 2)}

@(test)
wrapped_lasso_boxes_at_1x :: proc(t: ^testing.T) {wrapped_lasso_case(t, 1)}

@(test)
wrapped_lasso_boxes_at_2x :: proc(t: ^testing.T) {wrapped_lasso_case(t, 2)}

code_stage :: proc(t: ^testing.T, scale: int, text: string) -> (s: ^Stage, b: ^host.Pane_Box, ok: bool) {
	specs, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs[LASSO_CODE].code_text, specs[LASSO_CODE].language = text, hl.Language_Id.PlainText
	s, ok = stage_open(t, specs[:], scale)
	if !ok {return}
	b = stage_focus(t, s, LASSO_CODE)
	// The caret stays at the end of the first line, clear of the tested ink.
	end := uint(strings.index_byte(text, '\n'))
	ed.engine_set_selection(&b.eng, {end, end})
	ed.engine_scroll_to(&b.eng, 0)
	stage_refresh(t, s)
	return s, b, true
}

// A window point rectangle in pixels of one frame.
Ink_Box :: struct {
	x0, y0, x1, y1: int,
}

ink_box :: proc(s: ^Stage, x0, y0, x1, y1: f64) -> Ink_Box {
	k := s.m.scale
	return {int(math.ceil(x0 * k)), int(math.ceil(y0 * k)), int(math.floor(x1 * k)), int(math.floor(y1 * k))}
}

pixel :: proc(s: ^Stage, px: []u8, x, y: int) -> [3]int {
	i := (y * s.m.pixel_w + x) * 4
	return {int(px[i + 2]), int(px[i + 1]), int(px[i])}
}

// Pixels of the box that differ clearly from the ground color.
ink :: proc(s: ^Stage, px: []u8, box: Ink_Box, ground: [3]int) -> (count, first, last: int) {
	first, last = max(int), min(int)
	for y in box.y0 ..< box.y1 {
		for x in box.x0 ..< box.x1 {
			c := pixel(s, px, x, y)
			if abs(c.r - ground.r) + abs(c.g - ground.g) + abs(c.b - ground.b) > 60 {
				count += 1
				first, last = min(first, x), max(last, x)
			}
		}
	}
	return
}

shaped_width :: proc(t: ^testing.T, b: ^host.Pane_Box, text: string) -> f64 {
	line: gtext.Line
	if !testing.expect_value(t, gtext.line_init(&line, text, "", f64(ed.engine_font_size(&b.eng))), gtext.Error.None) {return 0}
	defer gtext.line_destroy(&line)
	return gtext.line_metrics(&line).advance
}

code_row_height :: proc(b: ^host.Pane_Box) -> f64 {
	return f64(heightmap.line_height(ed.engine_heightmap(&b.eng)))
}

code_pane_pixels_case :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	long := strings.repeat("mmmm ", 60, context.temp_allocator)
	text := fmt.tprintf("\tX\nabcdefgh\nsecond ROW line\n%s\n", long)
	s, b, ok := code_stage(t, scale, text)
	if !ok {return}
	defer stage_close(t, s)
	key := s.ws.dec_keys[LASSO_CODE]
	lh := code_row_height(b)
	left := b.body.x + host.CODE_GUTTER
	right := b.body.x + b.body.w
	row :: proc(s: ^Stage, b: ^host.Pane_Box, index: int, lh, x0, x1: f64) -> Ink_Box {
		top := b.body.y + f64(index) * lh
		return ink_box(s, x0, top, x1, top + lh)
	}
	plain := stage_frame(t, s)
	defer delete(plain)
	if len(plain) == 0 {return}
	// An empty stretch far right of the second line is the ground color.
	gx, gy := int((right - 4) * s.m.scale), int((b.body.y + lh * 1.5) * s.m.scale)
	ground := pixel(s, plain, gx, gy)

	// The X after a tab starts at the fourth column.
	stop := shaped_width(t, b, "    ")
	count, first, _ := ink(s, plain, row(s, b, 0, lh, left, right), ground)
	want := (left + stop) * s.m.scale
	testing.expectf(t, count > 0 && f64(first) >= want - 1 && f64(first) <= want + 3 * s.m.scale, "tab ink starts at %d, stop %v", first, want)

	// A mark background covers its range only.
	// "defg" of the second line, which starts at byte 3.
	testing.expect_value(t, host.set_code_marks(&s.ws, key, "test", {{from = 6, to = 10, style = {background = [4]f32{1, 0, 0, 1}}}}), host.Error.None)
	marked := stage_frame(t, s)
	defer delete(marked)
	red_in, red_out := 0, 0
	red_bounds := Ink_Box{max(int), max(int), min(int), min(int)}
	from := left + shaped_width(t, b, "abc")
	upto := left + shaped_width(t, b, "abcdefg")
	inside := row(s, b, 1, lh, from, upto)
	lo, hi := ink_box(s, b.body.x, b.body.y, right, b.body.y + b.body.h), inside
	for y in lo.y0 ..< lo.y1 {
		for x in lo.x0 ..< lo.x1 {
			c := pixel(s, marked, x, y)
			if c.r > 200 && c.g < 60 && c.b < 60 {
				if !(x >= hi.x0 - 1 && x <= hi.x1 && y >= hi.y0 - 1 && y <= hi.y1) {red_bounds = {min(red_bounds.x0, x), min(red_bounds.y0, y), max(red_bounds.x1, x), max(red_bounds.y1, y)}}
				if x >= hi.x0 - 1 && x <= hi.x1 && y >= hi.y0 - 1 && y <= hi.y1 {red_in += 1} else {red_out += 1}
			}
		}
	}
	testing.expectf(t, red_in > 0 && red_out == 0, "mark pixels inside %d outside %d (%v, inside %v)", red_in, red_out, red_bounds, hi)
	testing.expect_value(t, host.clear_code_marks(&s.ws, key, "test"), host.Error.None)

	// Every line style and mark style changes pixels of its own row only.
	line2 := uint(len("\tX\nabcdefgh\n"))
	line2_end := line2 + uint(len("second ROW line"))
	band := row(s, b, 2, lh, b.body.x, right)
	changed :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box, before, after: []u8, band: Ink_Box, name: string) {
		all := ink_box(s, b.body.x, b.body.y, b.body.x + b.body.w, b.body.y + b.body.h)
		inside, outside := 0, 0
		for y in all.y0 ..< all.y1 {
			for x in all.x0 ..< all.x1 {
				if pixel(s, before, x, y) == pixel(s, after, x, y) {continue}
				if y >= band.y0 - 1 && y <= band.y1 {inside += 1} else {outside += 1}
			}
		}
		testing.expectf(t, inside > 0 && outside == 0, "%s: %d pixels inside the row, %d outside", name, inside, outside)
	}
	formats := [?]struct {
		name:  string,
		style: decor.Line_Format_Style,
	}{
		{"line background", {background = [4]f32{0, 0.4, 0, 1}}},
		{"line color", {color = [4]f32{1, 0.2, 0.2, 1}}},
		{"line bold", {weight = decor.Font_Weight.Bold}},
		{"line italic", {font_style = decor.Font_Style.Italic}},
		{"line opacity", {opacity = f32(0.3)}},
	}
	for f in formats {
		testing.expect_value(t, host.set_code_line_formats(&s.ws, key, "test", {{pos = line2, style = f.style}}), host.Error.None)
		px := stage_frame(t, s)
		changed(t, s, b, plain, px, band, f.name)
		delete(px)
		testing.expect_value(t, host.clear_code_line_formats(&s.ws, key, "test"), host.Error.None)
	}
	marks := [?]struct {
		name:  string,
		style: decor.Mark_Style,
	}{
		{"underline", {underline = decor.Underline{color = {1, 1, 0, 1}, thickness = 2}}},
		{"strike", {strike = [4]f32{1, 0, 1, 1}}},
		{"mark opacity", {opacity = f32(0.3)}},
		{"mark bold", {weight = decor.Font_Weight.Bold}},
		{"mark color", {color = [4]f32{0.2, 1, 0.2, 1}}},
	}
	for m in marks {
		testing.expect_value(t, host.set_code_marks(&s.ws, key, "test", {{from = line2, to = line2_end, style = m.style}}), host.Error.None)
		px := stage_frame(t, s)
		changed(t, s, b, plain, px, band, m.name)
		delete(px)
		testing.expect_value(t, host.clear_code_marks(&s.ws, key, "test"), host.Error.None)
	}

	// Wrap off: the long line runs on one row. Wrap on: it continues below and
	// stays inside the pane.
	// The strip draws the focus edge in the last points of the body.
	second := row(s, b, 4, lh, left, right - 3)
	off_count, _, _ := ink(s, plain, second, ground)
	testing.expect_value(t, off_count, 0)
	testing.expect_value(t, host.set_code_wrap(&s.ws, key, true), host.Error.None)
	wrapped := stage_frame(t, s)
	defer delete(wrapped)
	on_count, _, on_last := ink(s, wrapped, second, ground)
	testing.expectf(t, on_count > 0 && f64(on_last) < (right - 3) * s.m.scale, "second row ink %d up to %d", on_count, on_last)
	// No wrapped word of the long line reaches the last points before that edge.
	edge := row(s, b, 3, lh, right - 6, right - 3)
	edge_count, _, _ := ink(s, wrapped, edge, ground)
	testing.expect_value(t, edge_count, 0)
	testing.expect(t, ed.engine_text(&b.eng) == text)
}

wrapped_lasso_case :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	s, b, ok := code_stage(t, scale, "x\n")
	if !ok {return}
	// The first sentence fills one row: one more word would not fit.
	width := b.body.w - host.CODE_GUTTER
	words := 0
	for shaped_width(t, b, fmt.tprintf("%send. ", strings.repeat("aaaa ", words + 1, context.temp_allocator))) <= width {words += 1}
	first := fmt.tprintf("%send. ", strings.repeat("aaaa ", words, context.temp_allocator))
	SECOND :: "Second row is this sentence."
	text := fmt.tprintf("%s%s\nshort line.\n", first, SECOND)
	stage_close(t, s)
	s, b, ok = code_stage(t, scale, text)
	if !ok {return}
	defer stage_close(t, s)
	key := s.ws.dec_keys[LASSO_CODE]
	testing.expect_value(t, host.set_code_wrap(&s.ws, key, true), host.Error.None)
	stage_refresh(t, s)
	plain := stage_frame(t, s)
	defer delete(plain)
	ground := pixel(s, plain, int((b.body.x + b.body.w - 2) * s.m.scale), int((b.body.y + code_row_height(b) * 5) * s.m.scale))

	click_button(t, s, b, 1)
	if !testing.expect(t, b.lasso.up && b.lasso.on) {return}
	frame, _, live := host.lasso_frame(&s.ws, {key, b.lasso.att.lifetime})
	if !testing.expect(t, live) {return}
	// Every box holds ink of its own run.
	for target in frame.targets {
		if target.kind != .Text {continue}
		box := ink_box(s, b.body.x + f64(target.box.x0), b.body.y + f64(target.box.y0), b.body.x + f64(target.box.x1), b.body.y + f64(target.box.y1))
		count, _, _ := ink(s, plain, box, ground)
		testing.expectf(t, count > 0 || strings.trim_space(text[int(target.from):int(target.to)]) == "", "box %v holds no ink", target.box)
	}
	// The sentence starts after the period, with the blank before it.
	want := Lasso_Want{LASSO_CODE, 0, uint(len(first)) - 1, uint(len(first) + len(SECOND)), " " + SECOND, "Lasso:  " + SECOND}
	corners, found := stroke_corners(t, s, b, want)
	if !found {return}
	// The stroke lies on the second visual row.
	testing.expectf(t, corners[0].y >= b.body.y + code_row_height(b), "stroke at %v", corners[0].y)
	drag(s, corners, 2)
	stage_refresh(t, s)
	expect_result(t, b, want)

	// A line without a break has the boxes of the unwrapped pane.
	short_boxes :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box) -> [][4]i32 {
		f, _, live := host.lasso_frame(&s.ws, {s.ws.dec_keys[LASSO_CODE], b.lasso.att.lifetime})
		testing.expect(t, live)
		out := make([dynamic][4]i32, context.temp_allocator)
		for target in f.targets {
			if target.kind == .Text && target.id == 1 {append(&out, [4]i32{target.box.x0, target.box.y0, target.box.x1, target.box.y1})}
		}
		slice.sort_by(out[:], proc(a, z: [4]i32) -> bool {return a.x < z.x})
		return out[:]
	}
	on := slice.clone(short_boxes(t, s, b), context.temp_allocator)
	testing.expect_value(t, host.set_code_wrap(&s.ws, key, false), host.Error.None)
	stage_refresh(t, s)
	stage_refresh(t, s)
	off := short_boxes(t, s, b)
	if testing.expectf(t, len(on) > 0 && len(on) == len(off), "boxes %v and %v", on, off) {
		// Wrapping adds one row above the line.
		shift := on[0].y - off[0].y
		testing.expectf(t, f64(shift) >= code_row_height(b) - 1 && f64(shift) <= code_row_height(b) + 1, "shift %d", shift)
		for box, i in on {
			want_box := off[i] + {0, shift, 0, shift}
			d := box - want_box
			// The unwrapped plan measures each run for itself and ends up to
			// two points from the drawn text.
			testing.expectf(t, abs(d.x) <= 2 && abs(d.y) <= 1 && abs(d.z) <= 2 && abs(d.w) <= 1, "box %v, unwrapped %v", box, off[i])
		}
	}
}
