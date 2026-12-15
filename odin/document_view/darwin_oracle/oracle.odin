#+build darwin
// Package darwin_oracle compares the document_view frame with the real layout
// pipeline. It is a Darwin-only child: it imports rich_layout and the
// lasso/layout adapter, which the headless parent package never does.
//
// The same row/run/media geometry and the same viewport go through
//   (a) document_view.publish -> frame (headless), and
//   (b) rich_layout.clip_rows + clipped_media + snapshot_to_targets, then the
//       real lasso/layout adapter convert.
// The test file asserts that both produce identical lasso.Target lists.
//
// The text is the stream "ab", "😀c\n猫": entry 1 owns line 0 (bytes 0..2),
// entry 2 starts at byte 3 and owns lines 1 and 2 ("😀c" 3..8, "猫" 9..12).
package darwin_oracle

import dv ".."
import lasso "../../lasso"
import ll "../../lasso/layout"
import rl "../../rich_layout"
import stream "../../stream"

feed := [2]stream.Entry_View {
	{id = 1, role = .User, content = "ab"},
	{id = 2, role = .Assistant, content = "😀c\n猫", streaming = true},
}

// Geometry as boxes; both pipelines are built from these same numbers.
Geo_Run :: struct {
	from, to:  uint,
	box:       lasso.Box,
	composing: bool,
}

Geo_Row :: struct {
	line: uint,
	from: uint,
	to:   uint,
	box:  lasso.Box,
	runs: []Geo_Run,
}

irect :: proc(b: lasso.Box) -> rl.IRect {
	return rl.IRect{b.x0, b.y0, b.x1 - b.x0, b.y1 - b.y0}
}

geometry_runs0 := [1]Geo_Run{{0, 2, {0, 0, 50, 20}, false}}
geometry_runs1 := [3]Geo_Run{{3, 7, {0, 20, 30, 40}, false}, {7, 8, {30, 20, 60, 40}, false}, {7, 8, {60, 20, 80, 40}, true}}
geometry_runs2 := [1]Geo_Run{{9, 12, {0, 40, 40, 60}, false}}

geometry_rows := [3]Geo_Row {
	{0, 0, 2, {0, 0, 100, 20}, geometry_runs0[:]},
	{1, 3, 8, {0, 20, 100, 40}, geometry_runs1[:]},
	{2, 9, 12, {0, 40, 100, 60}, geometry_runs2[:]},
}

geometry_media := [3]dv.Media{{id = 3, box = {70, 0, 100, 30}}, {id = 4, box = {150, 0, 190, 30}}, {id = 5, box = {80, 40, 88, 48}}}

// The block of each line, as the document_view owner derives it.
blocks := [3]rl.Block_Ref{{id = 1, start = 0}, {id = 2, start = 3}, {id = 2, start = 3}}

make_live :: proc(v: ^dv.View, vp: lasso.Box, serial: u64) -> dv.Live {
	sel, _ := dv.selection(v)
	top, _ := dv.scroll_top(v)
	return dv.Live {
		lifetime_id = 1,
		text_revision = 1,
		pass_serial = serial,
		generation = dv.generation(v),
		scroll_y = top,
		viewport = vp,
		wrap = true,
		wrap_width = 200,
		selection = sel,
	}
}

// real_pipeline is (b). Everything it allocates is freed before it returns a
// copy in the caller's allocator.
real_pipeline :: proc(vp: lasso.Box, revision: u64, a: lasso.Allocator) -> (out: []lasso.Target, ok: bool) {
	view := irect(vp)
	rows: [3]rl.Visual_Row
	runs: [3][3]rl.Geom_Run
	for r, i in geometry_rows {
		for run, j in r.runs {
			runs[i][j] = rl.Geom_Run{bytes = rl.R{run.from, run.to}, rect = irect(run.box), composing = run.composing}
		}
		rows[i] = rl.Visual_Row {
			line  = r.line,
			bytes = rl.R{r.from, r.to},
			rect  = irect(r.box),
			runs  = runs[i][:len(r.runs)],
		}
	}
	clipped, cerr := rl.clip_rows(rows[:], view, a)
	if cerr != .None {
		return nil, false
	}
	defer rl.visual_rows_destroy(clipped, a)
	media := make([dynamic]rl.Media, 0, 3, a)
	defer delete(media)
	for m in geometry_media {
		if rect, visible := rl.clipped_media(irect(m.box), view); visible {
			append(&media, rl.Media{m.id, rect})
		}
	}
	// snapshot_to_targets indexes blocks by line.
	src, serr := rl.snapshot_to_targets(clipped, media[:], blocks[:], a)
	if serr != .None {
		return nil, false
	}
	defer rl.free_slice(src, a)
	conv, err := ll.convert(ll.Frame_Source{revision, src}, a)
	if err != .None {
		return nil, false
	}
	defer ll.converted_destroy(&conv)
	out = make([]lasso.Target, len(conv.frame.targets), a)
	copy(out, conv.frame.targets)
	return out, true
}

// publish_geometry is (a): the same geometry through document_view.publish.
// The returned frame borrows the view's current pair.
publish_geometry :: proc(v: ^dv.View, vp: lasso.Box, serial: u64) -> (fr: lasso.Frame, rev: u64, err: dv.Error) {
	rows: [3]dv.Layout_Row
	runs: [3][3]dv.Run
	for r, i in geometry_rows {
		for run, j in r.runs {
			runs[i][j] = dv.Run{run.from, run.to, run.box, run.composing}
		}
		rows[i] = dv.Layout_Row {
			line = r.line,
			from = r.from,
			to   = r.to,
			box  = r.box,
			runs = runs[i][:len(r.runs)],
		}
	}
	l := make_live(v, vp, serial)
	rev, err = dv.publish(v, l, dv.Pass{live = l, rows = rows[:], media = geometry_media[:]})
	if err != .None {
		return {}, 0, err
	}
	ok: bool
	fr, ok = dv.frame(v, l)
	if !ok {
		return {}, rev, .Unavailable
	}
	return fr, rev, .None
}
