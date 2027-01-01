#+build darwin
#+test
package rich_paint

// Round 3 gap tests: begin_frame rejection, sized/justified ordering, mixed point sizes and
// caret / composition / decoration readback. Each test renders offscreen on the real device.

import "core:testing"
import CT "core:sys/darwin/CoreText"
import CG "core:sys/darwin/CoreGraphics"
import "core:mem"
import "base:runtime"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"
import NS "core:sys/darwin/Foundation"

@(test)
begin_frame_rejects_bad_arguments_and_busy_slots_without_leaking :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	limits := DEFAULT_LIMITS
	limits.max_frames = 1
	rig: Rig
	if !rig_init(tt, &rig, limits) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{100, 40}
	tr, ok := make_target(tt, &rig, logical, 1)
	if !ok {return}
	defer release_target(tr)
	rpd, cmd := tr.pass, tr.cmd
	p := &rig.painter
	clear_color := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}

	_, e0 := begin_frame(p, nil, rpd, tr.target, logical, true, clear_color)
	testing.expect_value(tt, e0, Error.Bad_Input)
	_, e1 := begin_frame(p, cmd, nil, tr.target, logical, true, clear_color)
	testing.expect_value(tt, e1, Error.Bad_Input)
	_, e2 := begin_frame(p, cmd, rpd, nil, logical, true, clear_color)
	testing.expect_value(tt, e2, Error.Bad_Input)
	_, e3 := begin_frame(p, cmd, rpd, tr.target, {0, 40}, true, clear_color)
	testing.expect(tt, e3 != .None, "a zero logical width must be rejected")
	// None of the failures reserved the single frame slot.
	testing.expect(tt, ledger_idle(&p.ledger))

	frame, e5 := begin_frame(p, cmd, rpd, tr.target, logical, true, clear_color)
	if !testing.expect_value(tt, e5, Error.None) {return}
	_, e6 := begin_frame(p, cmd, rpd, tr.target, logical, true, clear_color)
	testing.expect_value(tt, e6, Error.Busy)
	testing.expect_value(tt, abort(p, frame), Error.None)
	testing.expect_value(tt, abort(p, frame), Error.Stale) // retired exactly once
	frame2, e7 := begin_frame(p, cmd, rpd, tr.target, logical, true, clear_color)
	testing.expect_value(tt, e7, Error.None)
	testing.expect_value(tt, abort(p, frame2), Error.None)
	testing.expect(tt, ledger_safe(&p.ledger))
}

@(test)
sized_rows_draw_after_ordinary_rows_keeping_order_inside_each_class :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "AAAA\nBBBB", 0, 200, 60)
	if !built {return}
	if !testing.expect_value(tt, len(view.rows), 2) {return}
	logical := [2]f64{200, 60}
	of, ok := open_frame(tt, &rig, logical, 1)
	if !ok {return}
	defer close_frame(&rig, of)
	fr := frame_slabs(&rig, of)

	// Natural order: line 0 (higher on the screen) then line 1.
	params := default_params(view, logical)
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None)
	n0 := len(fr.draws)
	if !testing.expect(tt, n0 >= 2, "both rows must draw glyphs") {return}
	testing.expect(tt, fr.draws[0].origin.y < fr.draws[n0 - 1].origin.y, "ordinary rows keep row order")

	// Row 0 is a sized fragment: it moves behind row 1; nothing else is reordered.
	r0, r1 := view.rows[0], view.rows[1]
	classes := []Segment_Class{{line = r0.visual.line, bytes = r0.segment, sized = true}, {line = r1.visual.line, bytes = r1.segment, sized = false}}
	params2 := default_params(view, logical)
	params2.meta.classes = classes
	_, err = prepare_panel(&rig.painter, of.frame, view, &params2)
	testing.expect_value(tt, err, Error.None)
	second := fr.draws[n0:]
	if !testing.expect_value(tt, len(second), n0) {return}
	testing.expect(tt, second[0].origin.y > second[len(second) - 1].origin.y, "the sized row must come last")
	// Same multiset of sprites, only regrouped: the first half now belongs to row 1.
	half := len(second) / 2
	for i in 0 ..< half {
		testing.expect(tt, second[i].origin.y > fr.draws[i].origin.y, "row 1 sprites come first")
	}
	for i in 1 ..< half {
		testing.expect(tt, second[i].origin.x >= second[i - 1].origin.x, "glyph order inside a row is preserved")
	}

	// Classes that miss a row are rejected rather than guessed.
	params3 := default_params(view, logical)
	params3.meta.classes = classes[:1]
	_, err = prepare_panel(&rig.painter, of.frame, view, &params3)
	testing.expect_value(tt, err, Error.Bad_Meta)
}

@(test)
mixed_point_sizes_resolve_one_font_per_face_and_scale_the_raster :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	base, built := layout_build(tt, &lay, "A", 0, 100, 40)
	if !built {return}
	if !testing.expect(tt, len(base.rows) == 1 && len(base.rows[0].pieces) == 1 && len(base.rows[0].pieces[0].glyphs) == 1 && len(base.faces) >= 1) {return}
	gid := base.rows[0].pieces[0].glyphs[0].id
	name := base.faces[0].postscript_name

	g_small := rl.Glyph {
		id      = gid,
		face    = 0,
		pen     = rl.Point{10, 0},
		advance = rl.Point{10, 0},
	}
	g_large := rl.Glyph {
		id      = gid,
		face    = 1,
		pen     = rl.Point{40, 0},
		advance = rl.Point{20, 0},
	}
	piece := rl.Piece {
		glyphs = []rl.Glyph{g_small, g_large},
	}
	piece.style.color = rl.Color{0, 0, 0, 1}
	row := rl.Row {
		height   = 40,
		baseline_offset = {0, 30},
		pieces   = []rl.Piece{piece},
	}
	view := synthetic_view(rl.IRect{0, 0, 100, 40}, []rl.Row{row}, nil)
	view.faces = []rl.Face{{name, 12}, {name, 24}}
	logical := [2]f64{100, 40}
	params := default_params(view, logical)

	of, ok := open_frame(tt, &rig, logical, 1)
	if !ok {return}
	fr := frame_slabs(&rig, of)
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, len(fr.draws), 2)
	if len(fr.draws) == 2 {
		testing.expect(tt, fr.draws[1].size.y > fr.draws[0].size.y, "the 24 pt glyph must have the taller raster")
		testing.expect(tt, fr.draws[1].size.x > fr.draws[0].size.x, "the 24 pt glyph must have the wider raster")
	}
	testing.expect_value(tt, len(rig.painter.fonts), 2)
	close_frame(&rig, of)

	for scale in SCALES {
		img, rok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !rok {continue}
		s := int(scale)
		small := ink_in(img, gpu.Pixel_Box{0, 0, 30 * s, img.h})
		large := ink_in(img, gpu.Pixel_Box{30 * s, 0, img.w, img.h})
		testing.expect(tt, small > 0, "small glyph must leave ink")
		testing.expect(tt, large > small, "large glyph must leave more ink")
		// Nothing is drawn above the tallest glyph or below the baseline plus descent.
		testing.expect_value(tt, ink_in(img, gpu.Pixel_Box{0, 0, img.w, 4 * s}), 0)
	}
	testing.expect_value(tt, len(rig.painter.fonts), 2) // resolved once, reused by every frame
}

count_where :: proc(img: Image, box: gpu.Pixel_Box, pred: proc(p: [4]int) -> bool) -> (n: int) {
	for y in max(box.top, 0) ..< min(box.bottom, img.h) {
		for x in max(box.left, 0) ..< min(box.right, img.w) {
			if pred(pixel(img, x, y)) {
				n += 1
			}
		}
	}
	return
}

is_red :: proc(p: [4]int) -> bool {
	return p[0] > 200 && p[1] < 60 && p[2] < 60
}

is_blue :: proc(p: [4]int) -> bool {
	return p[2] > 200 && p[0] < 60 && p[1] < 60
}

is_black :: proc(p: [4]int) -> bool {
	return p[0] < 20 && p[1] < 20 && p[2] < 20
}

@(test)
caret_composition_and_decorations_land_on_their_exact_pixels :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	base, built := layout_build(tt, &lay, "A", 0, 100, 40)
	if !built {return}
	if !testing.expect(tt, len(base.faces) >= 1) {return}
	name := base.faces[0].postscript_name

	// An invisible glyph carries the decorations: its alpha is zero, only the strips paint.
	glyph := rl.Glyph {
		id      = 0,
		face    = 0,
		pen     = rl.Point{10, 0},
		advance = rl.Point{30, 0},
	}
	piece := rl.Piece {
		glyphs = []rl.Glyph{glyph},
	}
	piece.style.underline.present = true
	piece.style.underline.value = rl.Decoration {
		color     = Color{0, 0, 1, 1},
		thickness = 2,
	}
	piece.style.strike.present = true
	piece.style.strike.value = rl.Decoration {
		color     = Color{1, 0, 0, 1},
		thickness = 2,
	}
	marked := []rl.Rect{{60, 0, 20, 20}}
	row := rl.Row {
		height   = 40,
		baseline_offset = {0, 30},
		pieces   = []rl.Piece{piece},
		marked_local = marked,
	}
	row.caret_local.present = true
	row.caret_local.value = rl.Rect{50, 4, 2, 24}
	view := synthetic_view(rl.IRect{0, 0, 100, 40}, []rl.Row{row}, nil)
	view.faces = []rl.Face{{name, 16}}
	logical := [2]f64{100, 40}
	params := default_params(view, logical)
	params.composition = Color{0, 0, 1, 1}
	params.cursor = Color{0, 0, 0, 1}

	for scale in SCALES {
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {continue}
		s := int(scale)
		// Caret: a solid black column of the exact width, nothing beside it.
		testing.expect(tt, is_black(pixel(img, 50 * s + 1, 16 * s)), "caret column")
		testing.expect(tt, is_clear(img, 50 * s - 2, 16 * s), "left of the caret stays clear")
		testing.expect(tt, is_clear(img, 52 * s + 1, 16 * s), "right of the caret stays clear")
		testing.expect(tt, is_clear(img, 50 * s + 1, 2 * s), "above the caret stays clear")
		testing.expect(tt, is_clear(img, 50 * s + 1, 29 * s), "below the caret stays clear")
		// Composition strip over Row.marked: blue just under the baseline, only inside the rect.
		comp_row := 31 * s
		testing.expect(tt, is_blue(pixel(img, 70 * s, comp_row)), "composition strip")
		testing.expect(tt, is_clear(img, 70 * s, 20 * s), "composition is a strip, not a box")
		testing.expect(tt, is_clear(img, 58 * s - 1, comp_row), "composition stays inside its rect (left)")
		testing.expect(tt, is_clear(img, 80 * s + 1, comp_row), "composition stays inside its rect (right)")
		// Underline blue under the glyph advance interval [10, 40); strike red above the baseline.
		under := count_where(img, gpu.Pixel_Box{10 * s, 30 * s, 40 * s, 36 * s}, is_blue)
		testing.expect(tt, under >= 20 * s * s, "underline strip below the baseline")
		strike := count_where(img, gpu.Pixel_Box{10 * s, 12 * s, 40 * s, 29 * s}, is_red)
		testing.expect(tt, strike >= 20 * s * s, "strike strip above the baseline")
		testing.expect_value(tt, count_where(img, gpu.Pixel_Box{0, 0, 10 * s - 1, img.h}, is_red), 0)
		testing.expect_value(tt, count_where(img, gpu.Pixel_Box{40 * s + 1, 0, 49 * s, img.h}, is_red), 0)
		testing.expect(tt, is_black(pixel(img, 50 * s, 16 * s)), "caret left edge")
	}
}

// A refused pixel allocation on an inked miss publishes nothing and strands nothing; the same
// painter then draws the glyph, hits it and releases every byte through its own allocator.
@(test)
refused_glyph_pixels_publish_nothing_and_the_retry_is_cached :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fa := Fail_Alloc{backing = mem.tracking_allocator(&track)}
	rig: Rig
	if !rig_init(tt, &rig, DEFAULT_LIMITS, runtime.Allocator{fail_alloc_proc, &fa}) {return}
	p := &rig.painter
	id, ferr := font_resolve(p, "Helvetica", 13, "")
	chars := [?]u16{'H'}
	glyphs: [len(chars)]CG.Glyph
	if testing.expect_value(tt, ferr, Error.None) &&
	   testing.expect(tt, bool(CT.FontGetGlyphsForCharacters(CT.FontRef(p.fonts[id].ref), &chars[0], &glyphs[0], len(chars)))) {
		live := len(track.allocation_map)
		fa.armed, fa.countdown = true, 1
		e, err := cache_glyph(p, id, u16(glyphs[0]), {1, 2}, {2, 2}, Color{0, 0, 0, 1})
		fa.armed = false
		testing.expect_value(tt, fa.failed, 1)
		testing.expect_value(tt, err, Error.Out_Of_Memory)
		testing.expect(tt, e == nil)
		testing.expect_value(tt, len(p.index), 0)
		testing.expect_value(tt, len(track.allocation_map), live)
		first, rerr := cache_glyph(p, id, u16(glyphs[0]), {1, 2}, {2, 2}, Color{0, 0, 0, 1})
		testing.expect_value(tt, rerr, Error.None)
		hits := p.stats.glyph_hits
		again, herr := cache_glyph(p, id, u16(glyphs[0]), {1, 2}, {2, 2}, Color{0, 0, 0, 1})
		testing.expect_value(tt, herr, Error.None)
		testing.expect(tt, first != nil && first == again && first.width > 0)
		testing.expect_value(tt, p.stats.glyph_hits, hits + 1)
		testing.expect_value(tt, len(p.index), 1)
		cache_release_holds(p)
	}
	rig_destroy(tt, &rig)
	testing.expect_value(tt, len(track.allocation_map), 0)
	testing.expect_value(tt, len(track.bad_free_array), 0)
}
