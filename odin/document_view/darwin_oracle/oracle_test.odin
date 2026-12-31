#+test
#+build darwin
package darwin_oracle

import "core:testing"
import dv ".."
import lasso "../../lasso"
import rl "../../rich_layout"
import ty "../../typography"

check_viewport :: proc(t: ^testing.T, vp: lasso.Box, want_targets: int) {
	v: dv.View
	testing.expect_value(t, dv.init(&v), dv.Error.None)
	defer dv.destroy(&v)
	_, serr := dv.set_source(&v, feed[:])
	testing.expect_value(t, serr, dv.Error.None)
	fr, rev, perr := publish_geometry(&v, vp, 1)
	testing.expect_value(t, perr, dv.Error.None)
	a := context.allocator
	want, ok := real_pipeline(vp, rev, a)
	testing.expect(t, ok, "the real rich_layout pipeline and adapter succeed")
	defer delete(want, a)
	testing.expect_value(t, fr.revision, rev)
	testing.expect_value(t, len(fr.targets), want_targets)
	testing.expect_value(t, len(want), want_targets)
	if len(fr.targets) == len(want) {
		for i in 0 ..< len(want) {
			testing.expect_value(t, fr.targets[i], want[i])
		}
	}
}

// Nonzero viewport origin with partially visible rows, runs and media: "ab"
// (clipped), "😀" and "c" runs, the composing run omitted, "猫" clipped at the
// bottom, media 3 clipped on the right and media 5 fully inside; media 4 lies
// outside.
@(test)
frame_matches_real_layout_and_adapter_at_nonzero_origin :: proc(t: ^testing.T) {
	check_viewport(t, lasso.Box{10, 5, 90, 50}, 6)
}

// The whole surface.
@(test)
frame_matches_real_layout_and_adapter_full_viewport :: proc(t: ^testing.T) {
	check_viewport(t, lasso.Box{0, 0, 200, 200}, 7)
}

// Rust snapshot.rs reference: media (90, 90, 20, 20) in a 100x100 viewport is
// clipped to right and bottom 100 by both pipelines.
@(test)
media_clip_to_viewport_matches_rust_reference :: proc(t: ^testing.T) {
	vp := lasso.Box{0, 0, 100, 100}
	rect, vis := rl.clipped_media(rl.IRect{90, 90, 20, 20}, irect(vp))
	testing.expect(t, vis)
	testing.expect_value(t, rect, rl.IRect{90, 90, 10, 10})
	v: dv.View
	testing.expect_value(t, dv.init(&v), dv.Error.None)
	defer dv.destroy(&v)
	_, serr := dv.set_source(&v, feed[:])
	testing.expect_value(t, serr, dv.Error.None)
	l := make_live(&v, vp, 1)
	media := [1]dv.Media{{id = 7, box = {90, 90, 110, 110}}}
	_, perr := dv.publish(&v, l, dv.Pass{live = l, media = media[:]})
	testing.expect_value(t, perr, dv.Error.None)
	fr, ok := dv.frame(&v, l)
	testing.expect(t, ok)
	testing.expect_value(t, len(fr.targets), 1)
	if len(fr.targets) == 1 {
		testing.expect_value(t, fr.targets[0], lasso.Target{box = {90, 90, 100, 100}, kind = .Media, id = 7})
	}
}

// Zero area: both pipelines publish no target.
@(test)
frame_matches_real_layout_and_adapter_zero_area :: proc(t: ^testing.T) {
	check_viewport(t, lasso.Box{20, 20, 20, 60}, 0)
}

box_of :: proc(r: rl.IRect) -> lasso.Box {
	return lasso.Box{r.x, r.y, r.x + r.w, r.y + r.h}
}

// Rust layout.rs wrapped_geometry_clipping_and_freshness: the real
// rich_layout.clip_rows clips the first row to y >= 0 and drops the run at
// x = 150 outside the viewport (40, 0, 100, 30); document_view.publish gets
// the same unclipped rows and must publish the same two target boxes.
@(test)
wrapped_japanese_rows_match_clip_rows_and_rust_reference :: proc(t: ^testing.T) {
	text := "猫😀\t。犬。"
	runs0 := [2]rl.Geom_Run {
		{bytes = rl.R{0, 7}, rect = rl.IRect{40, -5, 20, 10}},
		{bytes = rl.R{8, 11}, rect = rl.IRect{150, -5, 10, 10}},
	}
	runs1 := [1]rl.Geom_Run{{bytes = rl.R{11, 17}, rect = rl.IRect{40, 5, 10, 10}}}
	rows := [2]rl.Visual_Row {
		{line = 0, wrap_index = 0, bytes = rl.R{0, 11}, rect = rl.IRect{40, -5, 100, 10}, runs = runs0[:]},
		{line = 0, wrap_index = 1, bytes = rl.R{11, 17}, rect = rl.IRect{40, 5, 100, 10}, runs = runs1[:]},
	}
	vp := lasso.Box{40, 0, 140, 30}
	clipped, cerr := rl.clip_rows(rows[:], irect(vp), context.allocator)
	testing.expect_value(t, cerr, rl.Error.None)
	defer rl.visual_rows_destroy(clipped, context.allocator)
	if len(clipped) != 2 {
		testing.expect_value(t, len(clipped), 2)
		return
	}
	testing.expect_value(t, len(clipped[0].runs), 1)
	testing.expect_value(t, clipped[0].runs[0].rect, rl.IRect{40, 0, 20, 5})

	v: dv.View
	testing.expect_value(t, dv.init(&v), dv.Error.None)
	defer dv.destroy(&v)
	_, serr := dv.set_source(&v, dv.Text_Source{text = text})
	testing.expect_value(t, serr, dv.Error.None)
	l := make_live(&v, vp, 1)
	dr0 := [2]dv.Run{{0, 7, {40, -5, 60, 5}, false}, {8, 11, {150, -5, 160, 5}, false}}
	dr1 := [1]dv.Run{{11, 17, {40, 5, 50, 15}, false}}
	drows := [2]dv.Layout_Row {
		{line = 0, wrap_index = 0, from = 0, to = 11, box = {40, -5, 140, 5}, runs = dr0[:]},
		{line = 0, wrap_index = 1, from = 11, to = 17, box = {40, 5, 140, 15}, runs = dr1[:]},
	}
	_, perr := dv.publish(&v, l, dv.Pass{live = l, rows = drows[:]})
	testing.expect_value(t, perr, dv.Error.None)
	fr, ok := dv.frame(&v, l)
	testing.expect(t, ok)
	testing.expect_value(t, len(fr.targets), 2)
	if len(fr.targets) == 2 {
		testing.expect_value(t, fr.targets[0].box, box_of(clipped[0].runs[0].rect))
		testing.expect_value(t, fr.targets[1].box, box_of(clipped[1].runs[0].rect))
		testing.expect_value(t, fr.targets[1], lasso.Target{box = {40, 5, 50, 15}, kind = .Text, id = 0, from = 11, to = 17})
	}
}

// Rust layout.rs ime_geometry_clips_and_tracks_wrapped_rows through the real
// rich_layout.ime_bounds, including the zero-width caret stop at x = 47.
@(test)
ime_bounds_match_the_rust_reference_rows :: proc(t: ^testing.T) {
	stops0 := [1]rl.Ime_Stop{{0, 45}}
	glyphs0 := [2]rl.Ime_Glyph{{rl.R{0, 1}, 45, 50}, {rl.R{1, 2}, 50, 55}}
	stops1 := [1]rl.Ime_Stop{{2, 47}}
	glyphs1 := [2]rl.Ime_Glyph{{rl.R{1, 2}, 40, 47}, {rl.R{2, 6}, 47, 60}}
	rows := [2]rl.Ime_Row {
		{rect = rl.IRect{40, -5, 100, 10}, stops = stops0[:], glyphs = glyphs0[:]},
		{rect = rl.IRect{40, 5, 100, 10}, stops = stops1[:], glyphs = glyphs1[:]},
	}
	vp := rl.IRect{40, 0, 100, 30}
	got, ok := rl.ime_bounds(rows[:], vp, rl.R{1, 2})
	testing.expect(t, ok)
	testing.expect_value(t, got, rl.IRect{50, 0, 5, 5})
	got, ok = rl.ime_bounds(rows[:], vp, rl.R{2, 6})
	testing.expect(t, ok)
	testing.expect_value(t, got, rl.IRect{47, 5, 13, 10})
	got, ok = rl.ime_bounds(rows[:], vp, rl.R{2, 2})
	testing.expect(t, ok)
	testing.expect_value(t, got, rl.IRect{47, 5, 0, 10})
	_, ok = rl.ime_bounds(rows[:], vp, rl.R{3, 2})
	testing.expect(t, !ok)
	_, ok = rl.ime_bounds(rows[:], vp, rl.R{3, 3})
	testing.expect(t, !ok)
}

// pass_rows converts the visible rows of a real plan into a document_view
// pass. Both returned slices are owned by the caller.
pass_rows :: proc(vis: []rl.Visual_Row) -> (rows: []dv.Layout_Row, flat: []dv.Run) {
	n := 0
	for r in vis {
		n += len(r.runs)
	}
	flat = make([]dv.Run, n)
	rows = make([]dv.Layout_Row, len(vis))
	k := 0
	for r, i in vis {
		first := k
		for gr in r.runs {
			flat[k] = dv.Run{gr.bytes.from, gr.bytes.to, box_of(gr.rect), gr.composing}
			k += 1
		}
		rows[i] = dv.Layout_Row {
			line       = r.line,
			wrap_index = uint(r.wrap_index),
			from       = r.bytes.from,
			to         = r.bytes.to,
			box        = box_of(r.rect),
			runs       = flat[first:k],
		}
	}
	return rows, flat
}

// Text input stays with the text surface: a real rich_layout plan answers
// is_current, hit_test and ime_bounds_window identically before and after
// document_view publishes a frame from its rows, and the published pair
// survives the plan being destroyed.
@(test)
text_surface_queries_are_untouched_by_publication_and_plan_destruction :: proc(t: ^testing.T) {
	w: rl.Workspace
	p: rl.Plan
	if !testing.expect_value(t, rl.workspace_init(&w, context.allocator), rl.Error.None) {
		return
	}
	defer rl.workspace_destroy(&w)
	plan_live := true
	defer if plan_live {
		rl.plan_destroy(&p)
	}
	text := "hello world"
	options := rl.Options {
		inputs = rl.Inputs{viewport = rl.IRect{0, 0, 400, 300}, wrap_width = 200, wrap = true},
		font = ty.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
		foreground = rl.Color{0, 0, 0, 1},
	}
	if !testing.expect_value(t, rl.build(&p, &w, rl.Content{text = text}, options), rl.Error.None) {
		return
	}
	view := rl.view(&p)
	live := view.inputs
	if !testing.expect(t, len(view.rows) > 0 && len(view.visible) > 0) {
		return
	}
	row := view.rows[0]
	if !testing.expect(t, len(row.positions) > 0) {
		return
	}
	pos := row.positions[len(row.positions) / 2]
	at := rl.Point{pos.x, rl.row_top(view, 0) + row.height / 2}
	ime_before, ime_before_ok := rl.ime_bounds_window(&p, live, {1, 3}, rl.Point{})
	hit_before, hit_before_ok := rl.hit_test(&p, live, at)
	testing.expect(t, ime_before_ok)
	testing.expect(t, hit_before_ok)
	testing.expect(t, rl.is_current(&p, live))

	v: dv.View
	testing.expect_value(t, dv.init(&v), dv.Error.None)
	defer dv.destroy(&v)
	_, serr := dv.set_source(&v, dv.Text_Source{text = text})
	testing.expect_value(t, serr, dv.Error.None)
	rows, flat := pass_rows(view.visible)
	defer delete(rows)
	defer delete(flat)
	dl := make_live(&v, lasso.Box{0, 0, 400, 300}, 1)
	rev, perr := dv.publish(&v, dl, dv.Pass{live = dl, rows = rows})
	testing.expect_value(t, perr, dv.Error.None)
	fr, fok := dv.frame(&v, dl)
	testing.expect(t, fok)
	if !testing.expect(t, len(fr.targets) > 0) {
		return
	}

	// publication did not move any text-surface answer
	ime_after, ime_after_ok := rl.ime_bounds_window(&p, live, {1, 3}, rl.Point{})
	hit_after, hit_after_ok := rl.hit_test(&p, live, at)
	testing.expect(t, ime_after_ok && hit_after_ok)
	testing.expect_value(t, ime_after, ime_before)
	testing.expect_value(t, hit_after, hit_before)
	testing.expect(t, rl.is_current(&p, live))
	stale := live
	stale.scroll_y += 1
	testing.expect(t, !rl.is_current(&p, stale))

	// the plan goes away; the published pair does not depend on it
	count := len(fr.targets)
	first := fr.targets[0]
	rl.plan_destroy(&p)
	plan_live = false
	testing.expect(t, !rl.is_current(&p, live))
	_, gone := rl.hit_test(&p, live, at)
	testing.expect(t, !gone)
	fr2, ok2 := dv.frame(&v, dl)
	testing.expect(t, ok2)
	testing.expect_value(t, fr2.revision, rev)
	testing.expect_value(t, len(fr2.targets), count)
	if len(fr2.targets) == count {
		testing.expect_value(t, fr2.targets[0], first)
	}
	block, bok := dv.block_text(&v, dl, rev, 0)
	testing.expect(t, bok)
	testing.expect_value(t, block, text)
}
