#+build darwin
#+test
package rich_paint

import "core:testing"
import "core:slice"
import "core:log"
import gpu "../../vendor/gekko/gpu"
import r "../rich"
import NS "core:sys/darwin/Foundation"
import rl "../rich_layout"
import typ "../typography"

@(test)
full_document_paints_only_nearby_rows :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	if !testing.expect(tt, pool != nil) {return}
	defer pool->drain()

	body: [2048 * 41]u8
	for i in 0 ..< 2048 {
		copy(body[i * 41:], "0123456789012345678901234567890123456789\n")
	}
	family, status := typ.named_font("Helvetica")
	if !testing.expect_value(tt, status, typ.Status.Ok) {return}
	work: rl.Workspace
	if !testing.expect_value(tt, rl.workspace_init(&work, context.allocator), rl.Error.None) {return}
	defer rl.workspace_destroy(&work)
	plan: rl.Plan
	defer rl.plan_destroy(&plan)
	options := rl.Options{
		inputs = {viewport = {40, 0, 500, 32 * 22}, scroll_y = 1024 * 22, wrap_width = 500},
		font = {family = family, size = 14, weight = 400, line_height = 22},
		foreground = {0, 0, 0, 1},
	}
	content := rl.Content{text = string(body[:len(body)-1])}
	if !testing.expect_value(tt, rl.build(&plan, &work, content, options), rl.Error.None) {return}
	view := rl.view(&plan)
	if !testing.expect_value(tt, len(view.rows), 2048) {return}

	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	of, ok := open_frame(tt, &rig, {540, 32 * 22}, 1)
	if !ok {return}
	defer close_frame(&rig, of)
	params := default_params(view, {540, 32 * 22})
	params.gutter = {enabled = true, family = "Helvetica", size = 13, line_height = 22, foreground = {0, 0, 0, 1}}
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	if !testing.expect_value(tt, err, Error.None) {return}
	stats := painter_stats(&rig.painter)
	log.infof("glyph visits: %d; row visits: %d", stats.glyphs_walked, stats.rows_walked)
	testing.expectf(tt, stats.glyphs_walked <= 64 * 40, "glyph visits: %d", stats.glyphs_walked)
	testing.expectf(tt, stats.rows_walked <= 3 * 64, "row visits: %d", stats.rows_walked)

	// A malformed gutter row is still rejected when it is walked. The
	// viewport hint permits the documented change for an out-of-reach row.
	view.rows[0].visual.line = max(uint)
	_, err = prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None)
	without := view
	without.paint_reach = nil
	_, err = prepare_panel(&rig.painter, of.frame, without, &params)
	testing.expect_value(tt, err, Error.Overflow)
	params.gutter.size = 48
	_, err = prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.Overflow)
	params.gutter.size = 13
	cropped := view
	cropped.inputs.viewport.h -= 1
	_, err = prepare_panel(&rig.painter, of.frame, cropped, &params)
	testing.expect_value(tt, err, Error.Overflow)
	cropped = view
	cropped.rows = cropped.rows[:len(cropped.rows) - 1]
	_, err = prepare_panel(&rig.painter, of.frame, cropped, &params)
	testing.expect_value(tt, err, Error.Overflow)
	view.rows[1024].visual.line = max(uint)
	_, err = prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.Overflow)
}

@(test)
row_window_preserves_full_walk_operations :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	if !testing.expect(tt, pool != nil) {return}
	defer pool->drain()
	family, status := typ.named_font("Helvetica")
	if !testing.expect_value(tt, status, typ.Status.Ok) {return}
	work: rl.Workspace
	if !testing.expect_value(tt, rl.workspace_init(&work, context.allocator), rl.Error.None) {return}
	defer rl.workspace_destroy(&work)
	plan: rl.Plan
	defer rl.plan_destroy(&plan)
	ranged, full: Rig
	if !rig_init(tt, &ranged) {return}
	defer rig_destroy(tt, &ranged)
	if !rig_init(tt, &full) {return}
	defer rig_destroy(tt, &full)

	spans := [?]r.Rich_Span{
		{from = 6, to = 10, font_size = {true, 32}, underline = {true, true}},
		{from = 11, to = 12, font_size = {true, 10}},
		{from = 13, to = 19, strike = {true, true}},
	}
	shifts := [?]rl.Baseline_Shift{{{11, 12}, 16, 6}}
	elements := [?]r.Rich_Element{
		{id = 9, pos = 2, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 60, height = 34}},
	}
	fixtures := [?]rl.Content{
		{text = "first\nsecond\nthird\nfourth\nfifth\nsixth\nlast", selection = {25, 25}, marked = {true, {6, 12}}},
		{text = "wrapping text wraps around the viewport\nnext wrapped line", selection = {12, 12}},
		{text = "ab￼cd\nrow after the media\nlast", elements = elements[:], selection = {2, 2}},
		{text = "small\nTALL 2\nstrike\nlast", spans = spans[:], shifts = shifts[:]},
		{text = ""},
	}
	options := rl.Options{
		inputs = {viewport = {40, 0, 94, 49}, wrap_width = 94},
		font = {family = family, size = 16, weight = 400, line_height = 20},
		cursor = .Underline,
		foreground = {0, 0, 0, 1},
	}
	for fixture, kind in fixtures {
		options.inputs.wrap = kind == 1
		for step in 0 ..< 200 {
			options.inputs.scroll_y = f32(step) * 3.25 - 130.5
			if !testing.expect_value(tt, rl.build(&plan, &work, fixture, options), rl.Error.None) {return}
			v := rl.view(&plan)
			if !row_window_matches(tt, &ranged, &full, v, step % 2 == 0, kind) {return}
		}
	}
	// A single reachable row contains actual ink. Removing one row from
	// either end of this range must change the emitted operations.
	options.font.line_height = 180
	options.inputs.scroll_y = 260.25
	options.inputs.viewport.h = 32
	if !testing.expect_value(tt, rl.build(&plan, &work, {text = "first\nsecond\nthird"}, options), rl.Error.None) {return}
	v := rl.view(&plan)
	hint, known := v.paint_reach.?
	if !testing.expect(tt, known) || !testing.expect_value(tt, hint.rows, [2]int{1, 2}) {return}
	row_window_matches(tt, &ranged, &full, v, true, len(fixtures))
}

// lifetime: the testing runner owns tt and the test owns both rigs and the view borrow.
row_window_matches :: proc(tt: ^testing.T, ranged, full: ^Rig, v: rl.View, gutter: bool, kind: int) -> bool {
	logical := [2]f64{136, 52}
	ranged_frame, ok := open_frame(tt, ranged, logical, 2)
	if !ok {return false}
	defer close_frame(ranged, ranged_frame)
	full_frame, full_ok := open_frame(tt, full, logical, 2)
	if !full_ok {return false}
	defer close_frame(full, full_frame)
	params := default_params(v, logical)
	params.origin = {0.25, 0.5}
	params.gutter = {enabled = gutter, family = "Helvetica", size = 13, line_height = 22, foreground = {0, 0, 0, 1}}
	classes: [4]Segment_Class
	if kind == 3 {
		if !testing.expect_value(tt, len(v.rows), len(classes)) {return false}
		for row, index in v.rows {
			classes[index] = {line = row.visual.line, bytes = row.segment, sized = index == 1}
		}
		params.meta.classes = classes[:]
	}
	params.media.draw = proc(_: rawptr, _: ^gpu.Encoder, _: ^Media_Draw) -> bool {return true}

	_, e := prepare_panel(&ranged.painter, ranged_frame.frame, v, &params)
	if !testing.expect_value(tt, e, Error.None) {return false}
	without := v
	without.paint_reach = nil
	_, e = prepare_panel(&full.painter, full_frame.frame, without, &params)
	if !testing.expect_value(tt, e, Error.None) {return false}

	a, b := frame_slabs(ranged, ranged_frame), frame_slabs(full, full_frame)
	match := slice.equal(a.quads[:], b.quads[:]) && slice.equal(a.draws[:], b.draws[:]) &&
	         slice.equal(a.medias[:], b.medias[:]) && slice.equal(a.spans[:], b.spans[:])
	if !testing.expectf(tt, match, "fixture %d scroll %v gutter %v: quads %d/%d draws %d/%d media %d/%d spans %d/%d",
		kind, v.inputs.scroll_y, gutter, len(a.quads), len(b.quads), len(a.draws), len(b.draws),
		len(a.medias), len(b.medias), len(a.spans), len(b.spans)) {return false}
	got, want := painter_stats(&ranged.painter), painter_stats(&full.painter)
	got.rows_walked, got.glyphs_walked = 0, 0
	want.rows_walked, want.glyphs_walked = 0, 0
	return testing.expect_value(tt, got, want)
}
