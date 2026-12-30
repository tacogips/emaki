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
	check_full_document(tt, false, false)
}

@(test)
fractional_origins_keep_the_row_window :: proc(tt: ^testing.T) {
	check_full_document(tt, true, false)
}

@(test)
struck_text_keeps_the_row_window :: proc(tt: ^testing.T) {
	check_full_document(tt, false, true)
}

@(test)
range_refused_counts_only_rejected_hints :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	if !testing.expect(tt, pool != nil) {return}
	defer pool->drain()
	work: rl.Workspace
	if !testing.expect_value(tt, rl.workspace_init(&work, context.allocator), rl.Error.None) {return}
	defer rl.workspace_destroy(&work)
	plan: rl.Plan
	defer rl.plan_destroy(&plan)
	options := rl.Options{
		inputs = {viewport = {0, 0, 500, 704}},
		font = {size = 14, weight = 400, line_height = 22},
		foreground = {0, 0, 0, 1},
	}
	if !testing.expect_value(tt, rl.build(&plan, &work, {text = "short note"}, options), rl.Error.None) {return}
	view := rl.view(&plan)
	hint, has_hint := view.paint_reach.?
	if !testing.expect(tt, has_hint && hint.rows == [2]int{0, len(view.rows)}) {return}
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{500, 704}
	frame, opened := open_frame(tt, &rig, logical, 1)
	if !opened {return}
	defer close_frame(&rig, frame)

	for scenario in 0 ..< 3 {
		candidate := view
		params := default_params(candidate, logical)
		switch scenario {
		case 1: candidate.inputs.viewport.h -= 1
		case 2: params.origin.y = f64(1 << 32) + 0.25
		}
		before := painter_stats(&rig.painter).range_refused
		_, err := prepare_panel(&rig.painter, frame.frame, candidate, &params)
		// The out-of-range origin also exceeds the painter's glyph pen limit.
		expected := Error.Bad_Input if scenario == 2 else Error.None
		testing.expect_value(tt, err, expected)
		refused := painter_stats(&rig.painter).range_refused - before
		testing.expect_value(tt, refused, u64(0 if scenario == 0 else 1))
	}
}

// lifetime: tt belongs to the testing runner.
check_full_document :: proc(tt: ^testing.T, fractional, struck: bool) {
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
	strikes := [?]r.Rich_Span{
		{from = 0, to = 5, strike = {true, true}},
		{from = 2047 * 41, to = 2047 * 41 + 5, strike = {true, true}},
	}
	if struck {content.spans = strikes[:]}
	if !testing.expect_value(tt, rl.build(&plan, &work, content, options), rl.Error.None) {return}
	view := rl.view(&plan)
	if !testing.expect_value(tt, len(view.rows), 2048) {return}

	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{540, 32 * 22}
	if fractional {logical += {128, 64}}
	for k in 0 ..< (200 if fractional else 1) {
		origin := [2]f64{}
		if fractional {origin = {100 + f64(k)/10, 33 + f64(k)/10}}
		if !check_full_document_frame(tt, &rig, view, logical, origin, !fractional && !struck) {return}
	}
}

// lifetime: the test owns the rig and view, and the runner owns tt.
check_full_document_frame :: proc(tt: ^testing.T, rig: ^Rig, view: rl.View, logical, origin: [2]f64, malformed: bool) -> bool {
	of, ok := open_frame(tt, rig, logical, 1)
	if !ok {return false}
	defer close_frame(rig, of)
	params := default_params(view, logical)
	params.origin = origin
	params.gutter = {enabled = true, family = "Helvetica", size = 13, line_height = 22, foreground = {0, 0, 0, 1}}
	before := painter_stats(&rig.painter)
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	if !testing.expect_value(tt, err, Error.None) {return false}
	stats := painter_stats(&rig.painter)
	glyphs, rows := stats.glyphs_walked - before.glyphs_walked, stats.rows_walked - before.rows_walked
	refused := stats.range_refused - before.range_refused
	if origin == {} || origin == ([2]f64{100.2, 33.2}) || refused != 0 {
		log.infof("origin %v: refused %d; glyph visits %d; row visits %d", origin, refused, glyphs, rows)
	}
	passed := testing.expectf(tt, refused == 0 && glyphs <= 2560 && rows <= 192,
		"origin %v: refused %d; glyph visits %d; row visits %d", origin, refused, glyphs, rows)
	if !passed || !malformed {return passed}

	if malformed {
		if !check_classification_window(tt, rig, of.frame, view, params) {return false}
		ascents := make([]f64, len(view.face_ascents)) or_else nil
		if !testing.expect(tt, len(ascents) > 0) {return false}
		defer delete(ascents)
		for ascent, i in view.face_ascents {ascents[i] = ascent * 2}
		wrong := view
		wrong.face_ascents = ascents
		mismatches := painter_stats(&rig.painter).ascent_mismatches
		_, mismatch := prepare_panel(&rig.painter, of.frame, wrong, &params)
		testing.expect_value(tt, mismatch, Error.Bad_Face)
		testing.expect_value(tt, painter_stats(&rig.painter).ascent_mismatches - mismatches, u64(1))
	}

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
	return true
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
	body: [61 * 7]u8
	strikes: [7]r.Rich_Span
	for line in 0 ..< 61 {
		copy(body[line * 7:], "strike\n")
		if line % 10 == 0 {
			start := uint(line * 7)
			strikes[line / 10] = {from = start, to = start + 6, strike = {true, true}}
		}
	}
	strike_shifts := [?]rl.Baseline_Shift{{{70, 72}, 16, 6}, {{74, 76}, 16, -6}}
	fixtures := [?]rl.Content{
		{text = "first\nsecond\nthird\nfourth\nfifth\nsixth\nlast", selection = {25, 25}, marked = {true, {6, 12}}},
		{text = "wrapping text wraps around the viewport\nnext wrapped line", selection = {12, 12}},
		{text = "ab￼cd\nrow after the media\nlast", elements = elements[:], selection = {2, 2}},
		{text = "small\nTALL 2\nstrike\nlast", spans = spans[:], shifts = shifts[:]},
		{text = ""},
		{text = string(body[:len(body)-1]), spans = strikes[:], shifts = strike_shifts[:]},
	}
	options := rl.Options{
		inputs = {viewport = {40, 0, 94, 49}, wrap_width = 94},
		font = {family = family, size = 16, weight = 400, line_height = 20},
		cursor = .Underline,
		foreground = {0, 0, 0, 1},
	}
	origins := [3][2]f64{{0.25, 0.5}, {100.2, 33.2}, {-13.6, -7.4}}
	for fixture, kind in fixtures {
		options.inputs.wrap = kind == 1
		for step in 0 ..< 200 {
			options.inputs.scroll_y = f32(step) * 3.25 - 130.5
			if !testing.expect_value(tt, rl.build(&plan, &work, fixture, options), rl.Error.None) {return}
			v := rl.view(&plan)
			for origin in origins {
				if !row_window_matches(tt, &ranged, &full, v, step % 2 == 0, kind, origin) {return}
			}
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
	row_window_matches(tt, &ranged, &full, v, true, len(fixtures), {0.25, 0.5})
}

// lifetime: the testing runner owns tt and the test owns both rigs and the view borrow.
row_window_matches :: proc(tt: ^testing.T, ranged, full: ^Rig, v: rl.View, gutter: bool, kind: int, origin: [2]f64) -> bool {
	logical := [2]f64{136 + max(0, origin.x), 52 + max(0, origin.y)}
	ranged_frame, ok := open_frame(tt, ranged, logical, 2)
	if !ok {return false}
	defer close_frame(ranged, ranged_frame)
	full_frame, full_ok := open_frame(tt, full, logical, 2)
	if !full_ok {return false}
	defer close_frame(full, full_frame)
	params := default_params(v, logical)
	params.origin = origin
	params.gutter = {enabled = gutter, family = "Helvetica", size = 13, line_height = 22, foreground = {0, 0, 0, 1}}
	store: r.Rich_Store
	r.store_init(&store)
	defer r.store_destroy(&store)
	window, range_err := panel_row_range(&ranged.painter, ranged_frame.frame, v, &params)
	if !testing.expect_value(tt, range_err, Error.None) {return false}
	lo, hi := window[0], window[1]
	if lo < hi && !v.rows[lo].block.present {
		status := r.set_block(&store, v.rows[lo].visual.line, {align = .Justify})
		if !testing.expect_value(tt, status, r.Error.None) {return false}
	}
	if lo + 1 < hi {
		last := v.rows[hi - 1]
		if !last.block.present && last.segment.from < last.segment.to {
			added, status := r.add_span(&store,
				{from = last.segment.from, to = last.segment.to, font_size = {true, 24}}, uint(len(v.text)))
			if !testing.expect(tt, added) || !testing.expect_value(tt, status, r.Error.None) {return false}
		}
	}
	classes, class_err := classify_rows(&store, v.rows[lo:hi], context.allocator)
	if !testing.expect_value(tt, class_err, Error.None) {return false}
	defer delete(classes)
	params.meta.classes = classes[:]
	params.media.draw = proc(_: rawptr, _: ^gpu.Encoder, _: ^Media_Draw) -> bool {return true}

	_, e := prepare_panel(&ranged.painter, ranged_frame.frame, v, &params)
	if !testing.expect_value(tt, e, Error.None) {return false}
	without := v
	without.paint_reach = nil
	full_classes, full_err := classify_rows(&store, v.rows, context.allocator)
	if !testing.expect_value(tt, full_err, Error.None) {return false}
	defer delete(full_classes)
	params.meta.classes = full_classes[:]
	_, e = prepare_panel(&full.painter, full_frame.frame, without, &params)
	if !testing.expect_value(tt, e, Error.None) {return false}

	a, b := frame_slabs(ranged, ranged_frame), frame_slabs(full, full_frame)
	match := slice.equal(a.quads[:], b.quads[:]) && slice.equal(a.draws[:], b.draws[:]) &&
	         slice.equal(a.medias[:], b.medias[:]) && slice.equal(a.spans[:], b.spans[:])
	if !testing.expectf(tt, match, "fixture %d scroll %v gutter %v: quads %d/%d draws %d/%d media %d/%d spans %d/%d",
		kind, v.inputs.scroll_y, gutter, len(a.quads), len(b.quads), len(a.draws), len(b.draws),
		len(a.medias), len(b.medias), len(a.spans), len(b.spans)) {return false}
	got, want := painter_stats(&ranged.painter), painter_stats(&full.painter)
	got.rows_walked, got.glyphs_walked, got.range_refused = 0, 0, 0
	want.rows_walked, want.glyphs_walked = 0, 0
	return testing.expect_value(tt, got, want)
}

// lifetime: the runner owns tt and the fixture owns rig and view.
check_classification_window :: proc(tt: ^testing.T, rig: ^Rig, frame: Frame_Handle, view: rl.View, input: Panel_Params) -> bool {
	params := input
	store: r.Rich_Store
	r.store_init(&store)
	defer r.store_destroy(&store)
	for i in 0 ..< 64 {
		from := view.rows[i].segment.from
		added, status := r.add_span(&store, {from = from, to = from + 5, font_size = {true, 20}}, uint(len(view.text)))
		if !testing.expect(tt, added) || !testing.expect_value(tt, status, r.Error.None) {return false}
	}
	base_audit: Class_Audit
	base_classes, base_err := classify_rows_counted(&store, view.rows, context.allocator, &base_audit)
	if !testing.expect_value(tt, base_err, Error.None) {return false}
	defer delete(base_classes)
	window, err := panel_row_range(&rig.painter, frame, view, &params)
	if !testing.expect_value(tt, err, Error.None) {return false}
	audit: Class_Audit
	classes, class_err := classify_rows_counted(&store, view.rows[window[0]:window[1]], context.allocator, &audit)
	if !testing.expect_value(tt, class_err, Error.None) {return false}
	defer delete(classes)
	log.infof("classification segments %d to %d; span tests %d to %d",
		base_audit.segments, audit.segments, base_audit.span_tests, audit.span_tests)
	testing.expect_value(tt, base_audit.segments, 2048)
	testing.expect(tt, audit.segments <= 64 && audit.span_tests <= 4096)
	if !testing.expect(tt, len(classes) > 1) {return false}
	short, short_err := classify_rows(&store, view.rows[window[0] + 1:window[1]], context.allocator)
	if !testing.expect_value(tt, short_err, Error.None) {return false}
	defer delete(short)
	params.meta.classes = short[:]
	_, missing := prepare_panel(&rig.painter, frame, view, &params)
	return testing.expect_value(tt, missing, Error.Bad_Meta)
}
