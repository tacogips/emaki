#+build darwin
#+test
package rich_editor

import "core:testing"
import "core:fmt"
import "core:strings"
import rl "../rich_layout"

@(test)
fractional_wheel_reveals_each_wrapped_row :: proc(tt: ^testing.T) {
	body :: "one two three four five six seven eight nine ten eleven twelve thirteen fourteen"
	for scale in ([?]f64{1, 2, 3}) {
		f: Fixture
		if !fixture_init(tt, &f, body, scale) {return}
		defer fixture_destroy(tt, &f)
		const_height :: 31
		if !testing.expect_value(tt, configure(&f.p, test_viewport(scale, width = 90, height = const_height), f.style).err, Error.None) ||
		   !testing.expect_value(tt, layout(&f.p), Error.None) {return}
		initial, ok := view(&f.p)
		if !testing.expect(tt, ok && len(initial.rows) > 3) {return}
		row_count := len(initial.rows)
		for delta in ([?]f64{0.3, 0.125, 7.77}) {
			for i in 0 ..< row_count {
				if !testing.expect_value(tt, scroll_to_offset(&f.p, 0), Error.None) ||
				   !testing.expect_value(tt, layout(&f.p), Error.None) {return}
				unscrolled, ready := view(&f.p)
				if !testing.expect(tt, ready) {return}
				row := unscrolled.rows[i]
				byte := row.visual.bytes.from
				top := rl.row_top(unscrolled, i)
				height := row.height

				wheel := dispatch(&f.p, Event{kind = .Scroll, x = PANEL_X + 20, y = PANEL_Y + 10, dy = -delta, precise = true})
				if !testing.expect(tt, wheel.handled && wheel.err == .None) ||
				   !testing.expect_value(tt, state(&f.p).scroll_y, f32(delta)) {return}
				set_sel(&f, byte, byte)
				f.p.reveal = true
				if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
				want := clamp(f32(delta), top + height - const_height, top)
				testing.expectf(tt, abs(state(&f.p).scroll_y - want) < 1e-5,
					"scale %v, delta %v, row %v: scroll %v, want %v", scale, delta, i, state(&f.p).scroll_y, want)
				published, current := view(&f.p)
				if !testing.expect(tt, current) {return}
				y := rl.row_top(published, i)
				slack := f32(0.5 / scale) + 1e-5
				testing.expectf(tt, y >= -slack && y + height <= const_height + slack,
					"scale %v, delta %v, row %v: projected interval [%v, %v]", scale, delta, i, y, y + height)
			}
		}
	}
}

@(test)
click_at_snapped_glyph_pen_selects_its_byte :: proc(tt: ^testing.T) {
	f: Fixture
	body :: "abcdef\nsecond line\nthird line\nfourth line\nfifth line\nsixth line"
	if !fixture_init(tt, &f, body, 2) {return}
	defer fixture_destroy(tt, &f)
	wheel := dispatch(&f.p, Event{kind = .Scroll, x = PANEL_X + 20, y = PANEL_Y + 10, dy = -0.3, precise = true})
	if !testing.expect(tt, wheel.handled && wheel.err == .None) ||
	   !testing.expect_value(tt, layout(&f.p), Error.None) {return}

	published, ok := view(&f.p)
	if !testing.expect(tt, ok && len(published.rows) > 1) {return}
	testing.expect_value(tt, state(&f.p).scroll_y, f32(0.3))
	testing.expect_value(tt, rl.frame_scroll(published), f32(0.5))
	row := published.rows[1]
	if !testing.expect(tt, len(row.pieces) > 0 && len(row.pieces[0].glyphs) > 1) {return}
	piece := row.pieces[0]
	glyph := piece.glyphs[1]
	// This is the pen position consumed by the painter, in window points.
	point := rl.Point{
		f32(PANEL_X) + glyph.pen.x,
		f32(PANEL_Y) + rl.pen_y(rl.row_baseline(published, 1), glyph.pen.y, piece.rise),
	}
	unit, indexed := character_index(&f.p, point)
	testing.expect(tt, indexed)
	testing.expect_value(tt, unit, glyph.bytes.from) // ASCII, so byte and UTF-16 offsets coincide.
	ime, bounded := bounds_for_range(&f.p, {unit, unit + 1})
	testing.expect(tt, bounded && point.y >= ime.y && point.y < ime.y + ime.h)

	click := dispatch(&f.p, Event{kind = .Down, x = f64(point.x), y = f64(point.y)})
	if !testing.expect(tt, click.handled && click.err == .None) {return}
	_, head := endpoints(&f)
	testing.expect_value(tt, head, glyph.bytes.from)
	if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
	published, ok = view(&f.p)
	if !testing.expect(tt, ok) {return}
	caret := rl.row_caret(published, 1)
	testing.expect(tt, caret.present)
	testing.expect_value(tt, caret.value.y, rl.row_top(published, 1))
}

@(test)
wheel_inside_a_pixel_publishes_nothing :: proc(t: ^testing.T) {
	body, err := strings.repeat("one line of text\n", 200, context.temp_allocator)
	if !testing.expect_value(t, err, nil) {return}
	for scale in ([?]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, body, scale) {return}
		defer fixture_destroy(t, &f)
		if !testing.expect_value(t, ensure_layout(&f.p), Error.None) {return}
		initial, ok := view(&f.p)
		if !testing.expect(t, ok) {return}
		inputs := initial.inputs
		previous := f.p.plan.revision
		scroll := inputs.scroll_y
		redraws, revisions, expected: int
		for step in 1 ..= 16 {
			next := inputs
			next.scroll_y = scroll + f32(step) / 16
			expected += int(rl.frame_translation(next) != rl.frame_translation(inputs))
			inputs = next
			wheel := dispatch(&f.p, {kind = .Scroll, x = PANEL_X + 20, y = PANEL_Y + 10, dy = -1.0 / 16, precise = true})
			if !testing.expect(t, wheel.handled && wheel.err == .None) ||
			   !testing.expect_value(t, ensure_layout(&f.p), Error.None) {return}
			redraws += int(wheel.redraw)
			revisions += int(f.p.plan.revision != previous)
			previous = f.p.plan.revision
			after, current := view(&f.p)
			if !testing.expect(t, current) {return}
			testing.expect_value(t, rl.frame_scroll(after), f32(f64(inputs.viewport.y) - rl.frame_translation(inputs)))
		}
		fmt.printfln("scale %g: %d redraws, %d revisions, expected %d", scale, redraws, revisions, expected)
		testing.expect_value(t, redraws, expected)
		testing.expect_value(t, revisions, expected)
		testing.expect_value(t, f.p.scroll_y, scroll + 1)
	}
}
