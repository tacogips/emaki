#+build darwin
#+test
package rich_editor

// Round 6 regressions (review-r5.md R5-1 and R5-2): segment classes for justified blocks and
// font-size spans through the real painter, gutter plus scroll inverse hits with Metal readback
// at 1x and 2x, marker identity across undo/redo, clicking a visible media marker, identical
// preview revisions that must still invalidate geometry. The install_class atomicity case lives
// in window_test.odin (it needs the main-thread AppKit run) and the failed-acceptance cut and
// pointer sweeps in round2_test.odin.

import "core:fmt"
import "core:strings"
import "core:testing"
import rc "../rich_commands"
import rich "../rich"
import rl "../rich_layout"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"

TALL_H :: 150.0

// A panel at the fractional gpu rectangle, TALL_H points high, with an optional rich store and
// gutter.
tall_fixture :: proc(tt: ^testing.T, f: ^Fixture, text: string, store: ^rich.Rich_Store, scale: f64, height := TALL_H, gutter := false) -> bool {
	style, ok := test_style(tt)
	if !ok {
		return false
	}
	if gutter {
		style.gutter = rp.Gutter {
			enabled     = true,
			family      = "Helvetica",
			size        = 16,
			line_height = 20,
			background  = {0.85, 0.85, 0.85, 1},
			foreground  = {0, 0, 0.6, 1},
		}
	}
	f.style = style
	f.scale = scale
	if !testing.expect_value(tt, init(&f.p, text, store, style), Error.None) {
		return false
	}
	box := gpu.Rect{FRAC_X, FRAC_Y, FRAC_W, height}
	vp := Viewport{bounds = box, clip = box, metrics = test_metrics(scale, LOGICAL.x, LOGICAL.y), focused = true}
	if r := configure(&f.p, vp, style); !testing.expect_value(tt, r.err, Error.None) {
		destroy(&f.p)
		return false
	}
	return testing.expect_value(tt, layout(&f.p), Error.None)
}

// ---------------------------------------------------------------------------
// R5-1: derive_classes

run_classes_case :: proc(tt: ^testing.T, scale: f64) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(tt, &rig)

	text := "big\njust\nplain\npart"
	// bytes: big 0..3, just 4..8, plain 9..14, part 15..19
	st: rich.Rich_Store
	rich.store_init(&st)
	defer rich.store_destroy(&st)
	_, e1 := rich.add_span(&st, rich.Rich_Span{from = 0, to = 3, font_size = rich.Opt(f32){true, 28}}, uint(len(text)))
	_, e2 := rich.add_span(&st, rich.Rich_Span{from = 16, to = 18, font_size = rich.Opt(f32){true, 20}}, uint(len(text)))
	testing.expect(tt, e1 == .None && e2 == .None, "spans stored")

	f: Fixture
	if !tall_fixture(tt, &f, text, &st, scale) {
		return
	}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 5, 5)
	res := dispatch(&f.p, Event{kind = .Align, align = .Justify})
	testing.expect(tt, res.changed && res.err == .None, "line 1 justified")
	testing.expect_value(tt, layout(&f.p), Error.None)

	v, vok := view(&f.p)
	if !testing.expect(tt, vok, "current view") {
		return
	}
	classes, err := derive_classes(&f.p, v)
	if !testing.expect_value(tt, err, Error.None) {
		return
	}
	defer delete(classes)
	if !testing.expect_value(tt, len(classes), 4) {
		return
	}
	want := [4]bool{true, true, false, true} // font-size, justified, plain, partially overlapped
	for c, i in classes {
		testing.expectf(tt, c.line == uint(i), "class %d is for line %d", i, c.line)
		testing.expectf(tt, c.sized == want[i], "line %d sized=%v want %v", i, c.sized, want[i])
		if i > 0 {
			testing.expectf(tt, c.line > classes[i - 1].line, "strictly increasing at %d", i)
		}
	}
	// A span that only touches a segment edge does not size it: "big" ends at 3, the justified
	// line starts at 4, and the plain line stays plain although its neighbours are sized.
	testing.expect(tt, !classes[2].sized, "the plain segment is unsized")

	// The real painter accepts the classes (validate_meta) and draws.
	img, ok := render_panel(tt, &rig, &f)
	if ok {
		testing.expect(tt, ink_in(img, pixel_box(FRAC_X, FRAC_Y, FRAC_W, TALL_H, scale)) > 50, "ink for the sized and plain lines")
		grown := pixel_box(FRAC_X - 1, FRAC_Y - 1, FRAC_W + 2, TALL_H + 2, scale)
		testing.expect_value(tt, ink_outside(img, grown), 0)
	}
	testing.expect(tt, !state(&f.p).dirty, "the frame cleared the damage")
}

@(test)
gpu_derive_classes_1x :: proc(tt: ^testing.T) {
	run_classes_case(tt, 1)
}

@(test)
gpu_derive_classes_2x :: proc(tt: ^testing.T) {
	run_classes_case(tt, 2)
}

// ---------------------------------------------------------------------------
// R5-1: gutter plus scroll

run_gutter_case :: proc(tt: ^testing.T, scale: f64) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(tt, &rig)

	sb: strings.Builder
	strings.builder_init(&sb, context.temp_allocator)
	for i in 0 ..< 12 {
		fmt.sbprintf(&sb, "line%02d", i)
		if i < 11 {
			strings.write_byte(&sb, '\n')
		}
	}
	f: Fixture
	if !tall_fixture(tt, &f, strings.to_string(sb), nil, scale, FRAC_H, true) {
		return
	}
	defer fixture_destroy(tt, &f)

	res := dispatch(&f.p, Event{kind = .Scroll, x = FRAC_X + 60, y = FRAC_Y + 10, dy = -40, precise = true})
	testing.expect_value(tt, res.err, Error.None)
	testing.expect_value(tt, layout(&f.p), Error.None)
	testing.expect_value(tt, state(&f.p).scroll_y, 40)

	// Line 0 is scrolled off; line 2 ("line02", units 14..20) is the first visible row.
	_, off := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	testing.expect(tt, !off, "a scrolled-off row has no bounds")
	r, rok := bounds_for_range(&f.p, rc.UTF16_Range{14, 15})
	if !testing.expect(tt, rok, "the first visible row answers") {
		return
	}
	seam := f32(FRAC_X + rp.GUTTER_WIDTH)
	testing.expectf(tt, r.x >= seam - 0.01, "glyph x %v starts past the gutter seam %v", r.x, seam)
	testing.expectf(tt, r.y >= f32(FRAC_Y) - 0.01 && r.y + r.h <= f32(FRAC_Y + FRAC_H) + 0.01, "glyph y %v inside the panel", r.y)

	// Inverse hits: the scrolled glyph inverts to its own offset, the second glyph to the next.
	cy := r.y + r.h / 2
	idx, hit := character_index(&f.p, {r.x + 1, cy})
	testing.expect(tt, hit, "scrolled glyph hit")
	testing.expect_value(tt, idx, 14)
	r2, ok2 := bounds_for_range(&f.p, rc.UTF16_Range{16, 17})
	if testing.expect(tt, ok2, "a later glyph answers") {
		idx2, hit2 := character_index(&f.p, {r2.x + 1, r2.y + r2.h / 2})
		testing.expect(tt, hit2, "later glyph hit")
		testing.expect_value(tt, idx2, 16)
	}
	// A point inside the gutter band never inverts to a text offset.
	_, gutter_hit := character_index(&f.p, {f32(FRAC_X) + 10, cy})
	testing.expect(tt, !gutter_hit, "the gutter band is not text")
	// Down in the gutter does not start a drag.
	_ = dispatch(&f.p, Event{kind = .Up})
	dispatch(&f.p, Event{kind = .Down, x = FRAC_X + 10, y = f64(cy)})
	testing.expect(tt, !f.p.dragging, "a gutter press does not capture the pointer")

	img, ok := render_panel(tt, &rig, &f)
	if !ok {
		return
	}
	strip := pixel_box(FRAC_X, FRAC_Y, rp.GUTTER_WIDTH, FRAC_H, scale)
	grey := count_where(img, strip, proc(p: [4]int) -> bool {return abs(p[0] - 217) <= 2 && abs(p[1] - 217) <= 2 && abs(p[2] - 217) <= 2})
	area := (strip.r - strip.l) * (strip.b - strip.t)
	testing.expectf(tt, grey * 2 > area, "gutter background fills the strip: %d of %d", grey, area)
	testing.expect(tt, count_where(img, strip, bluish) > 0, "gutter numerals use the foreground")
	right := pixel_box(FRAC_X + rp.GUTTER_WIDTH, FRAC_Y, FRAC_W - rp.GUTTER_WIDTH, FRAC_H, scale)
	testing.expect(tt, ink_in(img, right) > 50, "text ink right of the seam")
	g := pixel_box(f64(r.x), f64(r.y), f64(r.w), f64(r.h), scale)
	testing.expect(tt, ink_in(img, g) > 0, "ink where the inverse hit says the glyph is")
	grown := pixel_box(FRAC_X - 1, FRAC_Y - 1, FRAC_W + 2, FRAC_H + 2, scale)
	testing.expect_value(tt, ink_outside(img, grown), 0)
}

@(test)
gpu_gutter_scroll_1x :: proc(tt: ^testing.T) {
	run_gutter_case(tt, 1)
}

@(test)
gpu_gutter_scroll_2x :: proc(tt: ^testing.T) {
	run_gutter_case(tt, 2)
}

// ---------------------------------------------------------------------------
// R5-2: marker identity across undo/redo

@(test)
marker_ids_survive_undo_redo :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "abc def") {return}
	defer fixture_destroy(tt, &f)
	set_sel(&f, 0, 3)
	dispatch(&f.p, Event{kind = .Toggle_Style, style = .Bold})
	if !testing.expect(tt, len(rc.spans(&f.p.cmds)) == 1, "one bold span") {return}
	bold := rc.spans(&f.p.cmds)[0]
	dispatch(&f.p, key("end"))
	dispatch(&f.p, Event{kind = .Insert_Element, media = rich.Custom{"k", "a"}})
	dispatch(&f.p, Event{kind = .Insert_Element, media = rich.Custom{"k", "b"}})
	els := rc.elements(&f.p.cmds)
	if !testing.expect_value(tt, len(els), 2) {return}
	id_a, pos_a := els[0].id, els[0].pos
	id_b, pos_b := els[1].id, els[1].pos
	testing.expect(tt, id_a != id_b, "distinct ids")
	next := rc.next_id(&f.p.cmds)

	dispatch(&f.p, key("z", {.Command}))
	testing.expect_value(tt, len(rc.elements(&f.p.cmds)), 1)
	testing.expect_value(tt, rc.elements(&f.p.cmds)[0].id, id_a)
	dispatch(&f.p, key("z", {.Command}))
	testing.expect_value(tt, len(rc.elements(&f.p.cmds)), 0)
	testing.expect_value(tt, rc.spans(&f.p.cmds)[0], bold)
	dispatch(&f.p, key("z", {.Command, .Shift}))
	if testing.expect_value(tt, len(rc.elements(&f.p.cmds)), 1) {
		e := rc.elements(&f.p.cmds)[0]
		testing.expect_value(tt, e.id, id_a)
		testing.expect_value(tt, e.pos, pos_a)
	}
	dispatch(&f.p, key("z", {.Command, .Shift}))
	if testing.expect_value(tt, len(rc.elements(&f.p.cmds)), 2) {
		e := rc.elements(&f.p.cmds)[1]
		testing.expect_value(tt, e.id, id_b)
		testing.expect_value(tt, e.pos, pos_b)
		testing.expect_value(tt, rc.elements(&f.p.cmds)[0].id, id_a)
	}
	testing.expect_value(tt, len(rc.spans(&f.p.cmds)), 1)
	testing.expect_value(tt, rc.spans(&f.p.cmds)[0], bold)
	testing.expect(tt, rc.next_id(&f.p.cmds) >= next, "ids never regress")
}

// ---------------------------------------------------------------------------
// R5-2: clicking a visible media marker

@(test)
media_marker_click_hits_the_marker :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "x") {return}
	defer fixture_destroy(tt, &f)
	dispatch(&f.p, key("end"))
	dispatch(&f.p, Event{kind = .Insert_Element, media = rich.Custom{"k", "p"}})
	testing.expect_value(tt, layout(&f.p), Error.None)
	v, vok := view(&f.p)
	if !testing.expect(tt, vok && len(v.media) == 1, "one visible media slot") {return}
	m := v.media[0]
	origin := window_origin(&f.p)
	pt := rl.Point{origin.x + f32(m.rect.x) + f32(m.rect.w) / 2, origin.y + f32(m.rect.y) + f32(m.rect.h) / 2}
	idx, hit := character_index(&f.p, pt)
	testing.expect(tt, hit, "the slot inverts")
	testing.expect_value(tt, idx, 1) // "x" is unit 0, the marker unit 1
	res := dispatch(&f.p, Event{kind = .Down, x = f64(pt.x), y = f64(pt.y)})
	testing.expect_value(tt, res.err, Error.None)
	testing.expect(tt, f.p.dragging, "the press captured the pointer")
	a, hd := endpoints(&f)
	testing.expect_value(tt, a, 1)
	testing.expect_value(tt, hd, 1)
	// Just past the slot the media route does not claim the point.
	_, claimed := media_hit(&f.p, rl.Point{origin.x + f32(m.rect.x + m.rect.w) + 1, pt.y})
	testing.expect(tt, !claimed, "a point outside the slot is not a media hit")
}

// ---------------------------------------------------------------------------
// R5-2: an identical-revision preview replacement still invalidates geometry

@(test)
identical_revision_preview_replacement_invalidates :: proc(tt: ^testing.T) {
	f: Fixture
	if !fixture_init(tt, &f, "ab") {return}
	defer fixture_destroy(tt, &f)
	dispatch(&f.p, key("end"))
	dispatch(&f.p, Event{kind = .Mark, text = "か"})
	if !testing.expect(tt, f.p.comp.active, "composing") {return}
	rev1 := rc.revision(&f.p.preview)
	serial1 := f.p.serial
	testing.expect_value(tt, layout(&f.p), Error.None)
	_, ok := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	testing.expect(tt, ok, "the first preview answers")

	// Replace the composition with an identical one in one step: the new preview has the same
	// revision and the same marked range, only the panel serial tells them apart.
	dispatch(&f.p, Event{kind = .Cancel})
	testing.expect(tt, !f.p.comp.active, "cancelled")
	dispatch(&f.p, Event{kind = .Mark, text = "か"})
	if !testing.expect(tt, f.p.comp.active, "composing again") {return}
	testing.expect_value(tt, rc.revision(&f.p.preview), rev1)
	testing.expect(tt, f.p.serial > serial1, "a new composition advances the serial")
	_, stale := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	_, vstale := view(&f.p)
	testing.expect(tt, !stale && !vstale, "the replaced preview never answers from the old plan")
	testing.expect_value(tt, layout(&f.p), Error.None)
	_, fresh := bounds_for_range(&f.p, rc.UTF16_Range{0, 1})
	testing.expect(tt, fresh, "answers after the rebuild")
}
