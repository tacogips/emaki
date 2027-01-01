#+build darwin
#+test
package rich_layout

// Surface publication (layout.rs SurfaceState). Synthetic geometry below is
// taken from the pinned Rust tests and is independent of fonts. The publication
// limit and failure cases use real builds.

import "core:testing"
import c "../rich_commands"
import NS "core:sys/darwin/Foundation"

@(private = "file")
surface_inputs :: proc() -> Inputs {
	return Inputs{doc_version = 1, viewport = IRect{40, 0, 100, 30}, wrap = true, wrap_width = 100}
}

// A Plan with hand-written geometry. It owns no slab, so it is never destroyed.
@(private = "file")
synthetic :: proc(text: string, visible: []Visual_Row, media: []Media) -> Plan {
	p := Plan{live = true, revision = 1}
	p.data.view = View{text = text, inputs = surface_inputs(), visible = visible, media = media}
	return p
}

@(test)
frame_matches_the_rust_wrapped_fixture :: proc(t: ^testing.T) {
	a := context.allocator
	text := "猫😀\t。犬。"
	ranges, ranges_err := split_runs(text, 0, []uint{3, 11}, a)
	defer free_slice(ranges, a)
	testing.expect_value(t, ranges_err, Error.None)
	if testing.expect_value(t, len(ranges), 4) {
		testing.expect_value(t, ranges[0], R{0, 3})
		testing.expect_value(t, ranges[1], R{3, 7})
		testing.expect_value(t, ranges[2], R{8, 11})
		testing.expect_value(t, ranges[3], R{11, 17})
	}

	rows := []Visual_Row {
		{0, 0, R{0, 11}, IRect{40, -5, 100, 10}, []Geom_Run {
			{R{0, 7}, IRect{40, -5, 20, 10}, false},
			{R{8, 11}, IRect{150, -5, 10, 10}, false},
		}},
		{0, 1, R{11, 17}, IRect{40, 5, 100, 10}, []Geom_Run{{R{11, 17}, IRect{40, 5, 10, 10}, false}}},
	}
	live := surface_inputs()
	clipped, clip_err := clip_rows(rows, live.viewport, a)
	defer visual_rows_destroy(clipped, a)
	testing.expect_value(t, clip_err, Error.None)
	picture, shown := clipped_media(IRect{30, 20, 30, 40}, live.viewport)
	testing.expect(t, shown)
	_, touching := clipped_media(IRect{40, 30, 10, 10}, live.viewport)
	testing.expect(t, !touching)
	media := []Media{{7, picture}}

	p := synthetic(text, clipped, media)
	out, present, err := plan_frame(&p, live, a)
	defer frame_destroy(&out)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, present)
	testing.expect_value(t, out.revision, u64(1))
	if testing.expect_value(t, len(out.targets), 3) {
		testing.expect_value(t, out.targets[0], Target{.Text, 0, R{0, 7}, IRect{40, 0, 20, 5}})
		testing.expect_value(t, out.targets[1], Target{.Text, 0, R{11, 17}, IRect{40, 5, 10, 10}})
		testing.expect_value(t, out.targets[2], Target{.Block, 7, R{}, IRect{40, 20, 20, 10}})
		testing.expect_value(t, to_hit_box(out.targets[0].rect), [4]i32{40, 0, 60, 5})
		testing.expect_value(t, to_hit_box(out.targets[1].rect), [4]i32{40, 5, 50, 15})
	}

	// A composing run yields no target. Stale inputs yield no frame and no error.
	clipped[1].runs[0].composing = true
	composing, composing_present, composing_err := plan_frame(&p, live, a)
	defer frame_destroy(&composing)
	testing.expect_value(t, composing_err, Error.None)
	testing.expect(t, composing_present)
	testing.expect_value(t, len(composing.targets), 2)
	changed := live
	changed.scroll_y = 1
	stale, stale_present, stale_err := plan_frame(&p, changed, a)
	testing.expect(t, !stale_present && stale_err == .None && stale.targets == nil)
}

@(test)
frame_saturates_and_distinguishes_empty_from_absent :: proc(t: ^testing.T) {
	a := context.allocator
	live := surface_inputs()
	media := []Media{{9, IRect{max(i32) - 5, min(i32), 100, 10}}}
	p := synthetic("", nil, media)
	out, present, err := plan_frame(&p, live, a)
	defer frame_destroy(&out)
	testing.expect(t, present && err == .None)
	if testing.expect_value(t, len(out.targets), 1) {
		testing.expect_value(t, to_hit_box(out.targets[0].rect), [4]i32{max(i32) - 5, min(i32), max(i32), min(i32) + 10})
	}

	bare := synthetic("ab", []Visual_Row{{0, 0, R{0, 2}, IRect{40, 0, 100, 10}, nil}}, nil)
	empty, empty_present, empty_err := plan_frame(&bare, live, a)
	testing.expect(t, empty_present && empty_err == .None)
	testing.expect_value(t, len(empty.targets), 0)
	testing.expect_value(t, empty.revision, u64(1))

	zero: Plan
	_, zero_present, zero_err := plan_frame(&zero, live, a)
	testing.expect(t, !zero_present && zero_err == .None)
	_, nil_present, _ := plan_frame(nil, live, a)
	testing.expect(t, !nil_present)
	_, stamped := current_revision(&zero, live)
	testing.expect(t, !stamped)
	_, texted := line_text(&zero, live, 0, 0)
	testing.expect(t, !texted)
	_, bounded := revision_ime_bounds(&zero, live, 0, R{0, 0})
	testing.expect(t, !bounded)
}

@(test)
frame_allocation_failures_leave_nothing_behind :: proc(t: ^testing.T) {
	live := surface_inputs()
	rows := []Visual_Row{{1, 0, R{2, 3}, IRect{40, 0, 10, 10}, []Geom_Run{{R{2, 3}, IRect{40, 0, 10, 10}, false}}}}
	p := synthetic("a\nb", rows, nil)
	// The line table and the target slice are the only two allocations.
	for ordinal in 1 ..= 2 {
		state := Fail_State{backing = context.allocator, fail_at = ordinal}
		out, present, err := plan_frame(&p, live, fail_allocator(&state))
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, !present && out.targets == nil)
		testing.expect(t, is_revision_current(&p, 1, live))
	}
	state := Fail_State{backing = context.allocator}
	out, present, err := plan_frame(&p, live, fail_allocator(&state))
	defer frame_destroy(&out)
	testing.expect(t, present && err == .None)
	testing.expect_value(t, state.count, 2)
	if testing.expect_value(t, len(out.targets), 1) {
		testing.expect_value(t, out.targets[0], Target{.Text, 1, R{0, 1}, IRect{40, 0, 10, 10}})
	}
}

@(test)
line_text_follows_the_builder_line_rule :: proc(t: ^testing.T) {
	live := surface_inputs()
	p := synthetic("猫\n\nb\n", nil, nil)
	for want, id in ([]string{"猫", "", "b", ""}) {
		got, ok := line_text(&p, live, 1, u64(id))
		testing.expect(t, ok)
		testing.expect_value(t, got, want)
	}
	_, past := line_text(&p, live, 1, 4)
	testing.expect(t, !past)
	_, huge := line_text(&p, live, 1, max(u64))
	testing.expect(t, !huge)
	_, old := line_text(&p, live, 0, 0)
	testing.expect(t, !old)
	// A mismatched read never revokes the owner.
	testing.expect(t, is_revision_current(&p, 1, live))
	invalidate(&p)
	invalidate(&p)
	_, revoked := line_text(&p, live, 1, 0)
	testing.expect(t, !revoked)
	testing.expect_value(t, view(&p).text, "猫\n\nb\n")
}

// Frame ids and line-local bytes across a blank and a trailing empty line.
@(test)
frame_line_starts_follow_the_builder_line_rule :: proc(t: ^testing.T) {
	a := context.allocator
	live := surface_inputs()
	box := IRect{40, 0, 10, 10}
	rows := []Visual_Row {
		{0, 0, R{0, 3}, box, []Geom_Run{{R{0, 3}, box, false}}},
		{2, 0, R{5, 6}, box, []Geom_Run{{R{5, 6}, box, false}}},
		{3, 0, R{7, 7}, box, []Geom_Run{{R{7, 7}, box, false}}},
	}
	p := synthetic("猫\n\nb\n", rows, nil)
	out, present, err := plan_frame(&p, live, a)
	defer frame_destroy(&out)
	testing.expect(t, present && err == .None)
	if testing.expect_value(t, len(out.targets), 3) {
		testing.expect_value(t, out.targets[0], Target{.Text, 0, R{0, 3}, box})
		testing.expect_value(t, out.targets[1], Target{.Text, 2, R{0, 1}, box})
		testing.expect_value(t, out.targets[2], Target{.Text, 3, R{0, 0}, box})
	}
}

@(test)
ime_bounds_match_the_rust_wrapped_rows ::proc(t: ^testing.T) {
	live := surface_inputs()
	p := synthetic("abcdef", nil, nil)
	rows := [?]Row{
		{visual = {box = {40, 100, 10}}, content_top = -5 * TOP_UNIT,
		 ime = {[]Ime_Stop{{0, 45}}, []Ime_Glyph{{R{0, 1}, 45, 50}, {R{1, 2}, 50, 55}}}},
		{visual = {box = {40, 100, 10}}, content_top = 5 * TOP_UNIT,
		 ime = {[]Ime_Stop{{2, 47}}, []Ime_Glyph{
			{R{1, 2}, 40, 47},
			{R{2, 6}, 47, 60},
			{R{6, 7}, 80, 70}, // reversed edges
			{R{7, 8}, 150, 160}, // right of the viewport
		}}},
	}
	p.data.view.rows = rows[:]
	p.data.viewport_rows = {0, len(rows)}
	expect :: proc(tt: ^testing.T, plan: ^Plan, bytes: R, want: IRect, loc := #caller_location) {
		got, ok := revision_ime_bounds(plan, Inputs{doc_version = 1, viewport = IRect{40, 0, 100, 30}, wrap = true, wrap_width = 100}, 1, bytes)
		testing.expect(tt, ok, loc = loc)
		testing.expect_value(tt, got, want, loc = loc)
	}
	expect(t, &p, R{1, 2}, IRect{50, 0, 5, 5}) // first visible row wins
	expect(t, &p, R{2, 6}, IRect{47, 5, 13, 10})
	expect(t, &p, R{2, 2}, IRect{47, 5, 0, 10})
	expect(t, &p, R{6, 7}, IRect{70, 5, 10, 10})
	for bytes in ([]R{{2, 1}, {7, 8}, {3, 3}, {8, 9}}) {
		_, ok := revision_ime_bounds(&p, live, 1, bytes)
		testing.expectf(t, !ok, "%v must miss", bytes)
	}
	_, old := revision_ime_bounds(&p, live, 2, R{2, 2})
	testing.expect(t, !old)
	changed := live
	changed.scroll_y = 1
	_, drifted := revision_ime_bounds(&p, changed, 1, R{2, 2})
	testing.expect(t, !drifted)
	invalidate(&p)
	_, revoked := revision_ime_bounds(&p, live, 1, R{2, 2})
	testing.expect(t, !revoked)
}

@(private = "file")
revoked_candidate_cannot_be_published :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: Workspace
	if !testing.expect_value(t, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p, candidate: Plan
	defer plan_destroy(&p)
	defer plan_destroy(&candidate)
	options := test_options()
	if !build_text(t, &p, &w, "old", options) {return}
	if !build_text(t, &candidate, &w, "candidate", options) {return}
	live := view(&p).inputs
	rows := raw_data(view(&p).rows)
	stamp := p.revision
	invalidate(&candidate)
	testing.expect_value(t, publish_candidate(&p, &candidate), Error.Invalid_Data)
	testing.expect_value(t, p.revision, stamp)
	testing.expect(t, is_revision_current(&p, stamp, live))
	testing.expect(t, raw_data(view(&p).rows) == rows)
	testing.expect_value(t, view(&p).text, "old")
	testing.expect(t, candidate.live && candidate.invalidated)
}

@(test)
publication_stamps_stop_at_the_limit :: proc(t: ^testing.T) {
	revoked_candidate_cannot_be_published(t)
	NS.scoped_autoreleasepool()
	w: Workspace
	testing.expect_value(t, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	options := test_options()
	if !build_text(t, &p, &w, "one", options) {return}
	p.revision = max(u64) - 1
	if !build_text(t, &p, &w, "two", options) {return}
	live := view(&p).inputs
	testing.expect(t, is_revision_current(&p, max(u64), live))
	rows := raw_data(view(&p).rows)

	testing.expect_value(t, build(&p, &w, Content{text = "three"}, options), Error.Overflow)
	testing.expect(t, is_revision_current(&p, max(u64), live))
	testing.expect(t, raw_data(view(&p).rows) == rows)
	testing.expect_value(t, view(&p).text, "two")

	invalidate(&p)
	testing.expect_value(t, build(&p, &w, Content{text = "three"}, options), Error.Overflow)
	testing.expect(t, !is_current(&p, live))
	testing.expect_value(t, p.revision, max(u64))
	testing.expect_value(t, view(&p).text, "two")

	// A pending build is bound to one owner and its original stamp.
 plan_destroy(&p)
 editor: c.Rich_Commands
 if !testing.expect_value(t, c.init(&editor, "first 😀 second\nthird"), c.Error.None) {return}
 defer c.destroy(&editor)
 if !testing.expect_value(t, build_commands(&p, &w, &editor, options), Error.None) {return}
 other: Plan
 defer plan_destroy(&other)
 if !testing.expect_value(t, build_commands(&other, &w, &editor, options), Error.None) {return}
 p.revision, other.revision = max(u64) - 1, max(u64) - 1
 live = view(&p).inputs
 // lifetime: p owns the slab behind rows and other the one behind other_rows; both stay
 // published until the commit that replaces them, after the last comparison.
 rows = raw_data(view(&p).rows)
 other_rows := raw_data(view(&other).rows)
 invalidate(&p)
 invalidate(&other)
 pending: Pending_Build
 testing.expect_value(t, stage_retained_commands(&pending, &p, max(u64) - 2, &w, &editor, options), Error.Invalid_Data)
 if !testing.expect_value(t, stage_retained_commands(&pending, &p, max(u64) - 1, &w, &editor, options), Error.None) {return}
 testing.expect_value(t, pending_commit(&pending, &other), Error.Invalid_Data)
 // A rejected commit writes neither Plan, whichever it named.
 testing.expect(t, other.invalidated && other.revision == max(u64) - 1 && raw_data(view(&other).rows) == other_rows)
 testing.expect(t, p.invalidated && p.revision == max(u64) - 1 && raw_data(view(&p).rows) == rows)
 p.revision = max(u64) - 2
 testing.expect_value(t, pending_commit(&pending, &p), Error.Invalid_Data)
 testing.expect(t, p.invalidated && p.revision == max(u64) - 2 && raw_data(view(&p).rows) == rows)
 testing.expect(t, other.invalidated && other.revision == max(u64) - 1 && raw_data(view(&other).rows) == other_rows)
 p.revision = max(u64) - 1
 _, current := current_revision(&p, live)
 _, frame_ok, frame_err := plan_frame(&p, live, context.allocator)
 _, line_ok := line_text(&p, live, p.revision, 0)
 _, ime_ok := revision_ime_bounds(&p, live, p.revision, R{6, 8})
 testing.expect(t, !current && !frame_ok && frame_err == .None && !line_ok && !ime_ok)
 testing.expect_value(t, view(&p).text, "first 😀 second\nthird")
 testing.expect_value(t, pending_commit(&pending, &p), Error.None)
 pending_discard(&pending)
 testing.expect(t, !is_revision_current(&p, max(u64) - 1, view(&p).inputs))
 testing.expect(t, is_revision_current(&p, max(u64), view(&p).inputs))
 invalidate(&p)
 rows = raw_data(view(&p).rows)
 testing.expect_value(t, stage_retained_commands(&pending, &p, max(u64), &w, &editor, options), Error.Overflow)
 testing.expect(t, p.invalidated && p.revision == max(u64) && raw_data(view(&p).rows) == rows)
 pending_discard(&pending)

	// Destroying ends the lifetime and a new one starts at 1.
	plan_destroy(&p)
	if !build_text(t, &p, &w, "four", options) {return}
	testing.expect(t, is_revision_current(&p, 1, view(&p).inputs))
}

@(test)
failed_publication_keeps_stamp_validity_and_borrows :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	state := Fail_State{backing = context.allocator}
	w: Workspace
	testing.expect_value(t, workspace_init(&w, fail_allocator(&state)), Error.None)
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	options := test_options()
	if !build_text(t, &p, &w, "keep", options) {return}
	live := view(&p).inputs
	stamp := u64(1)
	for revoked in ([]bool{false, true}) {
		if revoked {invalidate(&p)}
		rows := raw_data(view(&p).rows)
		bad := options
		bad.font.size = 0
		testing.expect_value(t, build(&p, &w, Content{text = "keep"}, bad), Error.Invalid_Data)
		failures := 0
		succeeded := false
		// Some allocations are optional, so walk ordinals until one build commits.
		for ordinal in 1 ..= 4000 {
			state.count, state.fail_at = 0, ordinal
			err := build(&p, &w, Content{text = "keep"}, options)
			state.fail_at = 0
			if err == .None {
				succeeded = true
				break
			}
			failures += 1
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect_value(t, p.revision, stamp)
			testing.expect_value(t, is_current(&p, live), !revoked)
			testing.expect(t, raw_data(view(&p).rows) == rows)
		}
		testing.expect(t, succeeded && failures > 0)
		stamp += 1
		testing.expect(t, is_revision_current(&p, stamp, live))
	}
}
