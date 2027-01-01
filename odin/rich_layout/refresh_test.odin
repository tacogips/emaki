#+build darwin
#+test
package rich_layout

// Refresh checks, run from the selection and failure tests: every refreshed
// view equals an uncached build from an independent workspace and plan.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:strings"
import "core:testing"
import dec "../decor"
import c "../rich_commands"
import r "../rich"

@(private = "file")
REFRESH_TEXT :: "alpha beta gamma delta epsilon zeta eta theta\n" +
	"a\tb\tc tabs\tthat wrap around here\n" +
	"שלום עולם abc مرحبا بالعالم mixed bidi wrapping line\n" +
	"\n" +
	"justify justify words justify words justify words justify\n" +
	"centered 𝒳 supplementary\n" +
	"tall span, marked span and highlight\n"

// The independent comparison of one published or pending view.
@(private = "file")
oracle_equal :: proc(tt: ^testing.T, rig: ^Rig, got: View, editor: ^c.Rich_Commands, options: Options, label: string) -> bool {
	if !testing.expect_value(tt, build(&rig.oracle_plan, &rig.oracle, content(editor), options), Error.None) {return false}
	return views_equal(tt, got, view(&rig.oracle_plan), label)
}

@(private = "file")
refresh_fixture :: proc(tt: ^testing.T, editor: ^c.Rich_Commands, media: bool) -> bool {
	if !testing.expect_value(tt, c.init(editor, REFRESH_TEXT), c.Error.None) {return false}
	length := uint(len(REFRESH_TEXT))
	tall := uint(strings.index(REFRESH_TEXT, "tall"))
	marked := uint(strings.index(REFRESH_TEXT, "highlight"))
	spans := [?]r.Rich_Span {
		{from = tall, to = tall + 9, font_size = {true, 30}, underline = {true, true}, strike = {true, true}},
		{from = 6, to = 70, highlight = {true, Color{1, 1, 0, 1}}},
		{from = marked, to = marked + 9, highlight = {true, Color{0, 1, 0, 1}}, color = {true, Color{1, 0, 0, 1}}},
	}
	for span in spans {
		_, err := r.add_span(&editor.store, span, length)
		if !testing.expect_value(tt, err, r.Error.None) {return false}
	}
	source := string(REFRESH_TEXT)
	justify := uint(strings.count(source[:strings.index(source, "justify")], "\n"))
	testing.expect_value(tt, r.set_block(&editor.store, justify, {align = .Justify}), r.Error.None)
	testing.expect_value(tt, r.set_block(&editor.store, justify + 1, {align = .Center}), r.Error.None)
	if media {
		// Two adjacent boxes inside a line and one far below the first viewport.
		for at in ([?]uint{uint(strings.index(REFRESH_TEXT, "gamma")), uint(strings.index(REFRESH_TEXT, "gamma")) + 3, uint(strings.index(REFRESH_TEXT, "centered"))}) {
			c.set_selection(editor, {at, at})
			applied, err := c.insert_element(editor, r.Image{"a", "b"})
			if !testing.expect(tt, applied && err == .None) {return false}
		}
	}
	return true
}

// The public queries of two publications of the same inputs answer alike.
@(private = "file")
queries_equal :: proc(tt: ^testing.T, got, want: ^Plan, label: string) -> bool {
	live := view(got).inputs
	if !testing.expectf(tt, inputs_equal(live, view(want).inputs), "%s: query inputs differ", label) {return false}
	viewport := live.viewport
	origin := Point{3, 5}
	// Points across the viewport, its edges and outside it.
	for row in -1 ..= 12 {
		for column in -1 ..= 8 {
			point := Point{f32(viewport.x) + f32(column) * f32(viewport.w) / 7.5, f32(viewport.y) + f32(row) * f32(viewport.h) / 11.5}
			a, a_ok := hit_test(got, live, point)
			b, b_ok := hit_test(want, live, point)
			at, at_ok := character_index_window(got, live, {point.x + origin.x, point.y + origin.y}, origin)
			other, other_ok := character_index_window(want, live, {point.x + origin.x, point.y + origin.y}, origin)
			if !testing.expectf(tt, a == b && a_ok == b_ok && at == other && at_ok == other_ok, "%s: hit or character index differs at %v", label, point) {return false}
		}
	}
	units := want.data.scalar_units[len(want.data.scalar_units) - 1]
	for from: uint = 0; from <= units + 1; from += 3 {
		for length in ([?]uint{0, 1, 9}) {
			range := c.UTF16_Range{from, from + length}
			a, a_ok := ime_bounds_window(got, live, range, origin)
			b, b_ok := ime_bounds_window(want, live, range, origin)
			if !testing.expectf(tt, a == b && a_ok == b_ok, "%s: UTF-16 bounds differ for %v", label, range) {return false}
		}
	}
	left, left_present, left_err := plan_frame(got, live, context.allocator)
	defer frame_destroy(&left)
	right, right_present, right_err := plan_frame(want, live, context.allocator)
	defer frame_destroy(&right)
	if !testing.expectf(tt, left_err == .None && right_err == .None && left_present == right_present && same(left.targets, right.targets), "%s: frame targets differ", label) {return false}
	lines := u64(len(view(want).heights))
	for id in 0 ..= lines {
		a, a_ok := line_text(got, live, got.revision, id)
		b, b_ok := line_text(want, live, want.revision, id)
		if !testing.expectf(tt, a == b && a_ok == b_ok && a_ok == (id < lines), "%s: line %d differs", label, id) {return false}
	}
	return true
}

// A box far below the first viewport is absent at the top, present with its
// exact identity and rectangle once scrolled to, and absent again on return.
@(private = "file")
media_enters_and_leaves :: proc(tt: ^testing.T, rig: ^Rig, editor: ^c.Rich_Commands, base: Options, media: bool) -> bool {
	options := base
	options.inputs.scroll_y = 0
	c.set_selection(editor, {0, 0})
	if !testing.expect_value(tt, build_commands(&rig.cached_plan, &rig.cached, editor, options), Error.None) {return false}
	cold := view(&rig.cached_plan)
	viewport := options.inputs.viewport
	id := u64(2)
	height := i32(25)
	top: f32
	if media {
		element := c.elements(editor)[2]
		id, height = element.id, i32(math.ceil(element.metrics.height))
		for row, i in cold.rows {
			if row.block.present && row.block.value == id {top = row_top(cold, i) - f32(viewport.y)}
		}
	} else {
		line := strings.count(c.text(editor)[:options.previews[1].at], "\n")
		top = cold.line_offsets[line] + cold.heights[line] - f32(height)
	}
	if !testing.expect(tt, top > f32(viewport.h), "the far box starts below the viewport") {return false}
	for scroll, step in ([?]f32{0, top, 0}) {
		options.inputs.scroll_y = scroll
		stamp := rig.cached_plan.revision
		invalidate(&rig.cached_plan)
		pending: Pending_Build
		defer pending_discard(&pending)
		if !testing.expect_value(tt, stage_refreshed_commands(&pending, &rig.cached_plan, stamp, &rig.cached, editor, options), Error.None) {return false}
		if !testing.expect_value(tt, pending_commit(&pending, &rig.cached_plan), Error.None) {return false}
		found := false
		for item in view(&rig.cached_plan).media {
			if item.id != id {continue}
			found = true
			if step == 1 {
				// The box starts at the viewport top, give or take the floor of a fraction.
				testing.expect(tt, item.rect.x == viewport.x && item.rect.w == viewport.w && abs(item.rect.y - viewport.y) <= 1)
				testing.expect(tt, abs(item.rect.h - min(height, viewport.h)) <= 1)
			}
		}
		if !testing.expectf(tt, found == (step == 1), "media=%v box %d present=%v at scroll %v", media, id, found, scroll) {return false}
	}
	return true
}

// Each broken retained prefix table is refused by both stagings, which leave
// the owner and its revocation alone, and the restored owner stages again.
@(private = "file")
prefix_guard_rejects :: proc(tt: ^testing.T, rig: ^Rig, editor: ^c.Rich_Commands, options: Options) -> bool {
	if !testing.expect_value(tt, build_commands(&rig.cached_plan, &rig.cached, editor, options), Error.None) {return false}
	p := &rig.cached_plan
	stamp := p.revision
	invalidate(p)
	bytes, units := &p.data.scalar_bytes, &p.data.scalar_units
	count := len(bytes)
	last := bytes[count - 1]
	for broken in 0 ..< 5 {
		switch broken {
		case 0:
			(^runtime.Raw_Dynamic_Array)(bytes).len = 0
			(^runtime.Raw_Dynamic_Array)(units).len = 0
		case 1:
			(^runtime.Raw_Dynamic_Array)(units).len = count - 1
		case 2:
			bytes[0] = 1
		case 3:
			units[0] = 1
		case 4:
			bytes[count - 1] = last + 1
		}
		pending: Pending_Build
		refreshed := stage_refreshed_commands(&pending, p, stamp, &rig.cached, editor, options)
		empty := pending.source == nil && !pending.data.ready
		retained := stage_retained_commands(&pending, p, stamp, &rig.cached, editor, options)
		empty = empty && pending.source == nil && !pending.data.ready
		pending_discard(&pending)
		// Restore before any return so the owner stays destroyable.
		(^runtime.Raw_Dynamic_Array)(bytes).len = count
		(^runtime.Raw_Dynamic_Array)(units).len = count
		bytes[0], units[0], bytes[count - 1] = 0, 0, last
		if !testing.expectf(tt, refreshed == .Invalid_Data && retained == .Invalid_Data && empty, "prefix condition %d: %v %v", broken, refreshed, retained) {return false}
		testing.expect(tt, p.revision == stamp && p.invalidated)
	}
	pending: Pending_Build
	defer pending_discard(&pending)
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, p, stamp, &rig.cached, editor, options), Error.None) {return false}
	return testing.expect_value(tt, pending_commit(&pending, p), Error.None)
}

// Records every live block of the clipping reference, counts a free that states
// another size and refuses the allocation or resize whose ordinal is fail_at.
@(private = "file")
Sized_Track :: struct {
	backing: runtime.Allocator,
	live:    map[rawptr]int, // on the backing allocator, not counted
	count:   int,
	fail_at: int,
	short:   int,
}

@(private = "file")
sized_track_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	state := (^Sized_Track)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.count == state.fail_at {return nil, .Out_Of_Memory}
	}
	held, known := state.live[old_memory]
	if old_memory != nil && (!known || held != old_size) {state.short += 1}
	out, err := state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, held if known else old_size, loc)
	if err != nil {return out, err}
	#partial switch mode {
	case .Free:
		delete_key(&state.live, old_memory)
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		delete_key(&state.live, old_memory)
		if out != nil {state.live[raw_data(out)] = size}
	}
	return out, err
}

// The linear reference releases every block at the size it took, stops at each
// refusal holding nothing, and succeeds on the retry.
@(test)
the_clipping_reference_frees_exactly_and_unwinds_refusals :: proc(tt: ^testing.T) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	if !build_text(tt, &p, &w, "x\ny\nz", test_options()) {return}

	// lifetime: track and its map outlive every block the reference takes from it.
	track := Sized_Track{backing = context.allocator}
	track.live = make(map[rawptr]int)
	defer delete(track.live)
	a := runtime.Allocator{sized_track_proc, &track}
	{
		context.allocator = a
		testing.expect(tt, clip_matches_linearly(tt, &p, "tracked", 3))
	}
	testing.expectf(tt, track.short == 0, "%d blocks were freed at another size", track.short)
	testing.expect_value(tt, len(track.live), 0)

	track.count = 0
	expected, ok := clip_reference(view(&p), a)
	total := track.count
	clip_reference_destroy(&expected)
	if !testing.expect(tt, ok && total > 0) {return}
	for ordinal in 1 ..= total {
		track.count, track.fail_at = 0, ordinal
		refused, built := clip_reference(view(&p), a)
		track.fail_at = 0
		testing.expectf(tt, !built && raw_data(refused) == nil, "refusal %d of %d built a reference", ordinal, total)
		testing.expectf(tt, len(track.live) == 0, "refusal %d left %d blocks", ordinal, len(track.live))
		retry, again := clip_reference(view(&p), a)
		testing.expect(tt, again && len(retry) == 3)
		clip_reference_destroy(&retry)
	}
	testing.expect_value(tt, track.short, 0)
	testing.expect_value(tt, len(track.live), 0)
}

// The visible rows and runs derived by intersecting every placed row and run in
// order, sharing nothing with the candidate search. Each row owns an exact copy
// of its runs; a refused allocation releases all of them and reports false.
@(private = "file")
clip_reference :: proc(v: View, a: runtime.Allocator) -> ([dynamic]Visual_Row, bool) {
	expected: [dynamic]Visual_Row
	expected.allocator = a
	for i in 0 ..< len(v.rows) {
		if !clip_reference_row(&expected, v, i, a) {
			clip_reference_destroy(&expected)
			return nil, false
		}
	}
	return expected, true
}

// Appends the visible part of one row; a refusal leaves the rows as they were.
@(private = "file")
clip_reference_row :: proc(expected: ^[dynamic]Visual_Row, v: View, i: int, a: runtime.Allocator) -> bool {
	row := v.rows[i].visual
	viewport := v.inputs.viewport
	rect := intersect(row_rect(v, i), viewport)
	if is_empty(rect) {return true}
	count := 0
	for _, j in row.runs {
		if !is_empty(intersect(row_run_rect(v, i, j), viewport)) {count += 1}
	}
	runs, err := make([]Geom_Run, count, a)
	if err != nil {return false}
	at := 0
	for run, j in row.runs {
		visible := intersect(row_run_rect(v, i, j), viewport)
		if is_empty(visible) {continue}
		runs[at] = Geom_Run{run.bytes, visible, run.composing}
		at += 1
	}
	visual := Visual_Row{row.line, row.wrap_index, row.bytes, rect, runs}
	if !push(expected, visual) {
		delete(runs, a)
		return false
	}
	return true
}

@(private = "file")
clip_reference_destroy :: proc(expected: ^[dynamic]Visual_Row) {
	for row in expected {delete(row.runs, expected.allocator)}
	delete(expected^)
}

// Visible rows, runs and targets of one publication against the linear reference.
@(private = "file")
clip_matches_linearly :: proc(tt: ^testing.T, p: ^Plan, label: string, want_rows: int) -> bool {
	v := view(p)
	expected, built := clip_reference(v, context.allocator)
	defer clip_reference_destroy(&expected)
	if !testing.expect(tt, built) {return false}
	blocks := make([dynamic]Block_Ref)
	defer delete(blocks)
	from: uint
	for line in 0 ..< len(v.heights) {
		if !testing.expect(tt, push(&blocks, Block_Ref{u64(line), from})) {return false}
		to, _ := next_line(v.text, from)
		from = to + 1
	}
	if !testing.expectf(tt, len(expected) == want_rows, "%s: fixture has %d visible rows, not %d", label, len(expected), want_rows) {return false}
	if !testing.expectf(tt, len(v.visible) == len(expected), "%s: %d visible rows, want %d", label, len(v.visible), len(expected)) {return false}
	for row, i in v.visible {
		want := expected[i]
		if !testing.expectf(tt, row.line == want.line && row.wrap_index == want.wrap_index && row.bytes == want.bytes && row.rect == want.rect && same(row.runs, want.runs), "%s: visible row %d is %v, want %v", label, i, row, want) {return false}
	}
	targets, target_err := snapshot_to_targets(expected[:], nil, blocks[:], context.allocator)
	defer delete(targets)
	frame, present, err := plan_frame(p, v.inputs, context.allocator)
	defer frame_destroy(&frame)
	return testing.expectf(tt, target_err == .None && err == .None && present && same(frame.targets, targets), "%s: frame targets %v, want %v", label, frame.targets, targets)
}

// Builds `text` through build, build_commands and a staged selection change,
// and checks each publication against the linear reference.
@(private = "file")
clipped_publications :: proc(tt: ^testing.T, rig: ^Rig, editor: ^c.Rich_Commands, options: Options, label: string, want_rows: int) -> bool {
	ok := true
	c.set_selection(editor, {0, 0})
	if !testing.expect_value(tt, build(&rig.oracle_plan, &rig.oracle, content(editor), options), Error.None) {return false}
	ok = clip_matches_linearly(tt, &rig.oracle_plan, fmt.tprintf("%s uncached", label), want_rows) && ok
	p := &rig.cached_plan
	if !testing.expect_value(tt, build_commands(p, &rig.cached, editor, options), Error.None) {return false}
	ok = clip_matches_linearly(tt, p, fmt.tprintf("%s command", label), want_rows) && ok
	stamp := p.revision
	invalidate(p)
	c.set_selection(editor, {0, 1})
	pending: Pending_Build
	defer pending_discard(&pending)
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, p, stamp, &rig.cached, editor, options), Error.None) {return false}
	if !testing.expect_value(tt, pending_commit(&pending, p), Error.None) {return false}
	return clip_matches_linearly(tt, p, fmt.tprintf("%s refresh", label), want_rows) && ok
}

// Placed integer rectangles decide visibility where f32 sums lose precision.
@(private = "file")
clipping_uses_placed_rows :: proc(tt: ^testing.T, rig: ^Rig) {
	single: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&single, "x"), c.Error.None) {return}
	defer c.destroy(&single)
	Case :: struct {
		y:      i32,
		scroll: f32,
		rows:   int,
	}
	// The two edge touches have a row ending at the top and starting at the bottom.
	for item in ([?]Case{{0, 0, 1}, {1 << 30, 0, 1}, {min(i32), 1024, 1}, {0, 20, 0}, {0, -300, 0}}) {
		options := test_options(200)
		options.inputs.viewport = IRect{0, item.y, 400, 300}
		options.inputs.scroll_y = item.scroll
		clipped_publications(tt, rig, &single, options, fmt.tprintf("y=%d scroll=%v", item.y, item.scroll), item.rows)
	}

	// The exact tops are 2^30 + {25, 45, 82.5, 102.5, 140}. At this
	// magnitude f32 preserves two distinct tops, spaced 128 points apart.
	body := "a\nB\nc\nD\ne"
	mixed: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&mixed, body), c.Error.None) {return}
	defer c.destroy(&mixed)
	for at in ([?]uint{2, 6}) {
		_, err := r.add_span(&mixed.store, {from = at, to = at + 1, font_size = {true, 30}}, uint(len(body)))
		if !testing.expect_value(tt, err, r.Error.None) {return}
	}
	options := test_options(200)
	options.inputs.viewport = IRect{0, 1 << 30 + 25, 400, 300}
	if !clipped_publications(tt, rig, &mixed, options, "repeated tops", 4) {return}
	rows := view(&rig.cached_plan).rows
	if !testing.expect_value(tt, len(rows), 5) {return}
	for row, i in rows {
		expected := i32(1 << 30) + (128 if i >= 2 else 0)
		testing.expect_value(tt, row_rect(view(&rig.cached_plan), i).y, expected)
		testing.expect(tt, (row.visual.box.h > 25) == (i == 1 || i == 3))
	}
}

// refresh_matches_uncached_build chains selection and scroll refreshes of one
// owner and compares each against a cold uncached build.
refresh_matches_uncached_build :: proc(tt: ^testing.T, rig: ^Rig) {
	clipping_uses_placed_rows(tt, rig)
	for media in ([2]bool{true, false}) {
		editor: c.Rich_Commands
		if !refresh_fixture(tt, &editor, media) {return}
		defer c.destroy(&editor)
		body := c.text(&editor)
		mark_from := uint(strings.index(body, "beta"))
		editor.mark = {true, {mark_from, mark_from + 12}}
		formats := [?]dec.Resolved_Line_Format{{line = 1, style = {background = Color{0, 0, 1, 1}}}, {line = 5, style = {background = Color{0, 1, 1, 1}}}}
		marks := [?]dec.Mark{{from = 2, to = 60, style = {background = Color{1, 0, 1, 1}}}}
		previews := [?]Line_Preview{{at = 2, height = 40.5}, {at = uint(strings.index(body, "centered")), height = 25}}
		options := test_options(150)
		options.inputs.viewport = IRect{3, 7, 170, 90}
		options.formats = formats[:]
		options.marks = marks[:]
		if !media {options.previews = previews[:]}
		if !testing.expect_value(tt, build_commands(&rig.cached_plan, &rig.cached, &editor, options), Error.None) {return}
		if !oracle_equal(tt, rig, view(&rig.cached_plan), &editor, options, "refresh cold") {return}

		ends := make([dynamic]uint)
		defer delete(ends)
		// Every line and box edge, and every seventh scalar between them.
		scalars := 0
		for _, index in body {
			edge := index == 0 || body[index] == '\n' || body[index - 1] == '\n' || strings.has_prefix(body[index:], PLACEHOLDER) || strings.has_suffix(body[:index], PLACEHOLDER)
			if edge || scalars % 7 == 0 {
				if !testing.expect(tt, push(&ends, uint(index))) {return}
			}
			scalars += 1
		}
		if !testing.expect(tt, push(&ends, uint(len(body)))) {return}
		scrolls := [?]f32{0, 2.5, 33.3, 147.7, 401.25, 100000, 0.1}
		cursors := [?]Cursor{.Bar, .Block, .Underline}
		lines, probe := rig.cached.audit_lines, rig.cached.seg.probe
		entered_media := false
		cold_media := len(view(&rig.cached_plan).media)
		step := 0
		for cursor in cursors {
			// The cursor shape is a full layout input, never a refresh input.
			options.cursor = cursor
			if !testing.expect_value(tt, build_commands(&rig.cached_plan, &rig.cached, &editor, options), Error.None) {return}
			lines, probe = rig.cached.audit_lines, rig.cached.seg.probe
			for head, at in ends {
				anchors := [?]uint{head, 0, uint(len(body)), ends[(at + 7) % len(ends)]}
				c.set_selection(&editor, {anchors[step % len(anchors)], head})
				options.inputs.scroll_y = scrolls[(step / 3) % len(scrolls)]
				step += 1
				label := fmt.tprintf("refresh media=%v cursor=%v head=%d selection=%v scroll=%v", media, cursor, head, c.selection(&editor), options.inputs.scroll_y)
				stamp := rig.cached_plan.revision
				// lifetime: the frame owns its targets beyond the publication it read.
				held, held_present, held_err := plan_frame(&rig.cached_plan, view(&rig.cached_plan).inputs, context.allocator)
				defer frame_destroy(&held)
				if !testing.expect(tt, held_present && held_err == .None) {return}
				// lifetime: an independent copy of the held targets, freed below.
				held_copy, copied := exact_copy(held.targets, context.allocator)
				defer delete(held_copy)
				if !testing.expect(tt, copied) {return}
				invalidate(&rig.cached_plan)
				_, revoked_text := line_text(&rig.cached_plan, view(&rig.cached_plan).inputs, stamp, 0)
				testing.expect(tt, !revoked_text)
				pending: Pending_Build
				defer pending_discard(&pending)
				if !testing.expect_value(tt, stage_refreshed_commands(&pending, &rig.cached_plan, stamp, &rig.cached, &editor, options), Error.None) {return}
				if step % 5 == 0 {
					// A discarded stage leaves the owner able to stage again.
					pending_discard(&pending)
					if !testing.expect_value(tt, stage_refreshed_commands(&pending, &rig.cached_plan, stamp, &rig.cached, &editor, options), Error.None) {return}
				}
				if !oracle_equal(tt, rig, pending_view(&pending), &editor, options, label) {return}
				if !testing.expect_value(tt, pending_commit(&pending, &rig.cached_plan), Error.None) {return}
				if !testing.expect_value(tt, rig.cached_plan.revision, stamp + 1) {return}
				if !views_equal(tt, view(&rig.cached_plan), view(&rig.oracle_plan), label) {return}
				got, want := view(&rig.cached_plan), view(&rig.oracle_plan)
				ime_ok := len(got.rows) == len(want.rows)
				if ime_ok {
					for row, i in got.rows {
						expected := want.rows[i].ime
						ime_ok = ime_ok && row_ime_rect(got, i) == row_ime_rect(want, i) &&
							same(row.ime.stops, expected.stops) && same(row.ime.glyphs, expected.glyphs)
					}
				}
				if !testing.expectf(tt, ime_ok, "%s: published ime rows differ", label) {return}
				if !queries_equal(tt, &rig.cached_plan, &rig.oracle_plan, label) {return}
				testing.expect(tt, same(held.targets, held_copy))
				_, old_text := line_text(&rig.cached_plan, view(&rig.cached_plan).inputs, stamp, 0)
				testing.expect(tt, !old_text)
				entered_media = entered_media || len(view(&rig.cached_plan).media) != cold_media
				free_all(context.temp_allocator)
			}
			testing.expect_value(tt, rig.cached.audit_lines, lines)
			testing.expect(tt, rig.cached.seg.probe == probe, "a refresh does no native shaping")
		}
		testing.expect(tt, entered_media, "scrolling changed the visible media set")
		if !media_enters_and_leaves(tt, rig, &editor, options, media) {return}
		if !prefix_guard_rejects(tt, rig, &editor, options) {return}

		// Changed layout inputs are refused and stage nothing.
		stamp := rig.cached_plan.revision
		invalidate(&rig.cached_plan)
		pending: Pending_Build
		defer pending_discard(&pending)
		for change in 0 ..< 3 {
			changed := options
			switch change {
			case 0:
				changed.inputs.wrap_width += 1
			case 1:
				changed.inputs.viewport.h += 1
			case 2:
				changed.inputs.font_key += 1
			}
			testing.expect_value(tt, stage_refreshed_commands(&pending, &rig.cached_plan, stamp, &rig.cached, &editor, changed), Error.Invalid_Data)
		}
		editor.mark = {}
		testing.expect_value(tt, stage_refreshed_commands(&pending, &rig.cached_plan, stamp, &rig.cached, &editor, options), Error.Invalid_Data)
		testing.expect(tt, pending.source == nil && rig.cached_plan.revision == stamp)

		// The public uncached build keeps no measurements and cannot be refreshed.
		m := &rig.oracle_plan.data.measures
		testing.expect(tt, !m.complete && cap(m.rows) == 0 && cap(m.boxes) == 0 && cap(m.stops) == 0 && cap(m.bounds) == 0 &&
			cap(m.pen_bounds) == 0 && cap(m.row_glyphs) == 0 && cap(m.row_runs) == 0 && cap(m.order) == 0 && cap(m.lines) == 0)
		oracle_stamp := rig.oracle_plan.revision
		invalidate(&rig.oracle_plan)
		testing.expect_value(tt, stage_refreshed_commands(&pending, &rig.oracle_plan, oracle_stamp, &rig.oracle, &editor, options), Error.Invalid_Data)
	}
}

// A discarded frame leaves the current publication readable. Repeating the
// stage and committing must keep the same slabs and advance the stamp once.
@(test)
scroll_borrows_document_until_discard_or_commit :: proc(tt: ^testing.T) {
	editor: c.Rich_Commands
	if !refresh_fixture(tt, &editor, true) {return}
	defer c.destroy(&editor)
	c.set_selection(&editor, {2, 120})
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	owner, cold: Plan
	defer plan_destroy(&owner)
	defer plan_destroy(&cold)
	options := test_options(150)
	palette := dec.Palette{selection = DEFAULT_SELECTION}
	options.palette = &palette
	if !testing.expect_value(tt, build_commands(&owner, &work, &editor, options), Error.None) ||
	   !testing.expect_value(tt, build_commands(&cold, &work, &editor, options), Error.None) {return}

	stamp := owner.revision
	rows, pieces := raw_data(owner.data.rows), raw_data(owner.data.pieces)
	invalidate(&owner)
	options.inputs.scroll_y = 12.5
	pending: Pending_Build
	defer pending_discard(&pending)
	for pass in 0 ..< 2 {
		if !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, stamp, &work, &editor, options), Error.None) ||
		   !testing.expect(tt, pending.borrows_document && pending.borrows_selection && raw_data(pending_view(&pending).rows) == rows) {return}
		if pass == 0 {
			pending_discard(&pending)
			if !views_equal(tt, view(&owner), view(&cold), "discarded scroll") {return}
		}
	}
	if !testing.expect_value(tt, pending_commit(&pending, &owner), Error.None) ||
	   !testing.expect(tt, owner.revision == stamp + 1 && !owner.invalidated &&
		raw_data(owner.data.rows) == rows && raw_data(owner.data.pieces) == pieces) {return}
	if !testing.expect_value(tt, build_commands(&cold, &work, &editor, options), Error.None) ||
	   !views_equal(tt, view(&owner), view(&cold), "committed scroll") {return}

	// Changing the palette while scrolling must repaint the selection from
	// the new colour, even though the caret, selection and viewport agree.
	stamp = owner.revision
	invalidate(&owner)
	palette.selection = {0.8, 0.2, 0.1, 0.5}
	options.inputs.scroll_y += 3.5
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, stamp, &work, &editor, options), Error.None) ||
	   !testing.expect_value(tt, build_commands(&cold, &work, &editor, options), Error.None) ||
	   !views_equal(tt, pending_view(&pending), view(&cold), "palette change while scrolling") {return}
	testing.expect(tt, pending.borrows_document && !pending.borrows_selection)
}

// refresh_failures_keep_the_owner fails every allocation of a measuring build
// and of a refresh. Each must report Out_Of_Memory and leave the owner as it was.
refresh_failures_keep_the_owner :: proc(tt: ^testing.T, w: ^Workspace, state: ^Fail_State) {
	editor: c.Rich_Commands
	if !refresh_fixture(tt, &editor, true) {return}
	defer c.destroy(&editor)
	c.set_selection(&editor, {2, 120})
	p: Plan
	defer plan_destroy(&p)
	options := test_options(150)
	// Uncached, so no allocation is optional. The growth of every measurement
	// buffer is among them.
	data := content(&editor)
	// Warm the workspace so both counts see the same scratch capacity.
	if !testing.expect_value(tt, build_with(&p, w, data, options, nil, capture = true), Error.None) {return}
	state.count = 0
	if !testing.expect_value(tt, build_with(&p, w, data, options, nil), Error.None) {return}
	plain := state.count
	before_capture := w.whole_counts
	state.count = 0
	if !testing.expect_value(tt, build_with(&p, w, data, options, nil, capture = true), Error.None) {return}
	measured := state.count
	after_capture := w.whole_counts
	m := &p.data.measures
	testing.expect(tt, m.complete && len(m.rows) == len(p.data.rows) && len(m.boxes) == 3 && len(m.stops) > 0 &&
		len(m.bounds) > 0 && len(m.pen_bounds) == len(p.data.pieces) &&
		len(m.row_glyphs) > 0 && len(m.row_runs) > 0 && len(m.order) == len(m.row_runs) &&
		len(m.lines) == len(p.data.heights))
	testing.expect(tt, measured > plain)
	rows := raw_data(view(&p).rows)
	stops := raw_data(m.stops[:])
	lines := raw_data(m.lines[:])
	stamp := p.revision
	for ordinal in 1 ..= measured {
		// Replay the measured allocation path with the same reservation history.
		w.whole_counts = before_capture
		state.count, state.fail_at = 0, ordinal
		err := build_with(&p, w, data, options, nil, capture = true)
		state.fail_at = 0
		if !testing.expectf(tt, err == .Out_Of_Memory, "capture allocation %d returned %v", ordinal, err) {return}
		testing.expect(tt, p.revision == stamp && raw_data(view(&p).rows) == rows && raw_data(p.data.measures.stops[:]) == stops && raw_data(p.data.measures.lines[:]) == lines)
		testing.expect_value(tt, w.whole_counts, before_capture)
	}
	w.whole_counts = after_capture

	invalidate(&p)
	options.inputs.scroll_y = 12.5
	pending: Pending_Build
	defer pending_discard(&pending)
	state.count = 0
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &p, stamp, w, &editor, options), Error.None) {return}
	reached := state.count
	pending_discard(&pending)
	testing.expect(tt, reached > 0)
	for ordinal in 1 ..= reached {
		state.count, state.fail_at = 0, ordinal
		err := stage_refreshed_commands(&pending, &p, stamp, w, &editor, options)
		state.fail_at = 0
		if !testing.expectf(tt, err == .Out_Of_Memory, "refresh allocation %d returned %v", ordinal, err) {return}
		testing.expect(tt, pending.source == nil && p.invalidated && p.revision == stamp)
		testing.expect(tt, raw_data(view(&p).rows) == rows && raw_data(p.data.measures.stops[:]) == stops && p.data.measures.complete)
		if !testing.expect_value(tt, stage_refreshed_commands(&pending, &p, stamp, w, &editor, options), Error.None) {return}
		pending_discard(&pending)
	}
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &p, stamp, w, &editor, options), Error.None) {return}
	testing.expect_value(tt, pending_commit(&pending, &p), Error.None)
	testing.expect(tt, p.revision == stamp + 1 && raw_data(p.data.measures.stops[:]) == stops && p.data.measures.complete)
	fmt.printf("refresh faults: measuring build=%d (plain %d) refresh=%d\n", measured, plain, reached)
}

@(test)
scroll_refresh_respects_the_bits_of_selection_colour :: proc(tt: ^testing.T) {
	editor: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&editor, "selected text"), c.Error.None) {return}
	defer c.destroy(&editor)
	c.set_selection(&editor, {0, 8})
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	owner: Plan
	defer plan_destroy(&owner)
	palette := dec.Palette{selection = {0, 0.25, 0.75, 0.5}}
	options := test_options(150)
	options.palette = &palette
	if !testing.expect_value(tt, build_commands(&owner, &work, &editor, options), Error.None) {return}

	stamp := owner.revision
	invalidate(&owner)
	options.inputs.scroll_y = 3.25
	palette.selection[0] = transmute(f32)u32(0x80000000)
	pending: Pending_Build
	defer pending_discard(&pending)
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, stamp, &work, &editor, options), Error.None) {return}
	v := pending_view(&pending)
	if !testing.expect_value(tt, len(v.backgrounds), 1) {return}
	testing.expect_value(tt, transmute([4]u32)v.backgrounds[0].color, transmute([4]u32)palette.selection)
}

@(test)
selection_stage_discard_and_commit :: proc(tt: ^testing.T) {
	editor: c.Rich_Commands
	if !refresh_fixture(tt, &editor, true) {return}
	defer c.destroy(&editor)
	c.set_selection(&editor, {1, 1})
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	palette := dec.Palette{selection = DEFAULT_SELECTION}
	options := test_options(150)
	options.palette = &palette
	owner, cold: Plan
	defer plan_destroy(&owner)
	defer plan_destroy(&cold)
	if !testing.expect_value(tt, build_commands(&owner, &w, &editor, options), Error.None) {return}
	if _, has_caret := caret_row(view(&owner)); !testing.expect(tt, has_caret) {return}
	before := view(&owner)
	rows := raw_data(before.rows)
	c.set_selection(&editor, {2, 120})
	pending: Pending_Build
	defer pending_discard(&pending)
	stamp := owner.revision
	invalidate(&owner)
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, stamp, &w, &editor, options), Error.None) {return}
	pending_discard(&pending)
	if !testing.expect(tt, owner.invalidated && owner.revision == stamp &&
		raw_data(view(&owner).backgrounds) == raw_data(before.backgrounds)) ||
	   !views_equal(tt, view(&owner), before, "discarded selection") {return}

	for event in 0 ..< 6 {
		switch event {
		case 0: // The same selection, staged again after discard.
		case 1: options.inputs.scroll_y = 12.5
		case 2: palette.selection = {0.8, 0.2, 0.1, 0.5}
		case 3: c.set_selection(&editor, {4, 4})
		case 4: options.cursor = .Underline
		case 5: options.inputs.scroll_y = 1.25
		}
		borrow := event == 1 || event == 5
		stamp = owner.revision
		invalidate(&owner)
		if !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, stamp, &w, &editor, options), Error.None) ||
		   !testing.expect(tt, pending.borrows_document && pending.borrows_selection == borrow &&
			raw_data(pending_view(&pending).rows) == rows) {return}
		selection_rows := raw_data(pending_view(&pending).selection_rows)
		if !testing.expect_value(tt, pending_commit(&pending, &owner), Error.None) ||
		   !testing.expect(tt, owner.revision == stamp + 1 && raw_data(view(&owner).rows) == rows &&
			raw_data(owner.data.selection_part.rows) == selection_rows) ||
		   !testing.expect_value(tt, build_commands(&cold, &w, &editor, options), Error.None) ||
		   !views_equal(tt, view(&owner), view(&cold), "committed selection or frame") {return}
	}
}

@(test)
selection_stage_faults_preserve_published_caret :: proc(tt: ^testing.T) {
	editor: c.Rich_Commands
	if !refresh_fixture(tt, &editor, true) {return}
	defer c.destroy(&editor)
	c.set_selection(&editor, {1, 1})
	state := Fail_State{backing = context.allocator}
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, fail_allocator(&state)), Error.None) {return}
	defer workspace_destroy(&w)
	owner: Plan
	defer plan_destroy(&owner)
	options := test_options(150)
	if !testing.expect_value(tt, build_commands(&owner, &w, &editor, options), Error.None) {return}
	if _, has_caret := caret_row(view(&owner)); !testing.expect(tt, has_caret) {return}
	prior := view(&owner)
	stamp := owner.revision
	c.set_selection(&editor, {2, 120})
	invalidate(&owner)
	pending: Pending_Build
	defer pending_discard(&pending)
	state.count = 0
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, stamp, &w, &editor, options), Error.None) {return}
	count := state.count
	pending_discard(&pending)
	if !testing.expect(tt, count > 0) {return}
	for ordinal in 1 ..= count {
		state.count, state.fail_at = 0, ordinal
		err := stage_refreshed_commands(&pending, &owner, stamp, &w, &editor, options)
		state.fail_at = 0
		if !testing.expectf(tt, err == .Out_Of_Memory, "selection allocation %d returned %v", ordinal, err) ||
		   !testing.expect(tt, owner.invalidated && owner.revision == stamp && pending.source == nil &&
			raw_data(view(&owner).rows) == raw_data(prior.rows) && raw_data(view(&owner).backgrounds) == raw_data(prior.backgrounds)) ||
		   !views_equal(tt, view(&owner), prior, "failed selection stage") ||
		   !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, stamp, &w, &editor, options), Error.None) {return}
		pending_discard(&pending)
	}
	if !testing.expect_value(tt, stage_refreshed_commands(&pending, &owner, stamp, &w, &editor, options), Error.None) {return}
	testing.expect_value(tt, pending_commit(&pending, &owner), Error.None)
}
