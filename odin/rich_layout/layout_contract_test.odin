#+test
package rich_layout

// Contract tests for crates/emaki-gpui/src/kit/layout.rs through the production
// rich_layout procedures: split_runs with a partial offset, empty and multibyte
// text, clip_rows, text and media targets, and plan freshness against live
// inputs. Expected values are worked out by hand from the Rust rules (a run is
// a maximal non-whitespace stretch, cut before an absolute boundary that lands
// on a scalar start), not read back from the Odin code.

import "base:runtime"
import "core:testing"

@(private = "file")
expect_runs :: proc(t: ^testing.T, got: []R, want: []R, loc := #caller_location) {
	if !testing.expect_value(t, len(got), len(want), loc = loc) {
		return
	}
	for expected, index in want {
		testing.expect_value(t, got[index], expected, loc = loc)
	}
}

// Records every live block with its size, so a second release of one address or a release with
// another size is counted. Fails the allocation whose ordinal is fail_at.
@(private = "file")
Clip_Track :: struct {
	backing: runtime.Allocator,
	fail_at: int,
	allocs:  int,
	bad:     int,
	live:    [8]struct {
		ptr:  rawptr,
		size: int,
	},
}

@(private = "file")
clip_track_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	state := (^Clip_Track)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		state.allocs += 1
		if state.allocs == state.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			for &block in state.live {
				if block.ptr == nil {
					block.ptr, block.size = raw_data(out), size
					break
				}
			}
		}
		return out, err
	case .Free:
		if old_memory == nil {
			return nil, nil
		}
		for &block in state.live {
			if block.ptr == old_memory {
				if block.size != old_size {
					state.bad += 1
				}
				block.ptr = nil
				return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, block.size, loc)
			}
		}
		// Unknown or already released: report it and keep the heap intact.
		state.bad += 1
		return nil, nil
	case:
		return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
}

// Two visible rows with one visible run each: three allocations, each of which may fail.
@(private = "file")
expect_clip_failures_release_once :: proc(t: ^testing.T) {
	rows := []Visual_Row {
		{0, 0, R{0, 1}, IRect{0, 0, 10, 10}, []Geom_Run{{R{0, 1}, IRect{0, 0, 10, 10}, false}}},
		{0, 1, R{1, 2}, IRect{0, 10, 10, 10}, []Geom_Run{{R{1, 2}, IRect{0, 10, 10, 10}, false}}},
	}
	for fail_at in 1 ..= 3 {
		track := Clip_Track{backing = context.allocator, fail_at = fail_at}
		a := runtime.Allocator{clip_track_proc, &track}
		out, err := clip_rows(rows, IRect{0, 0, 100, 100}, a)
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, out == nil)
		testing.expect_value(t, track.bad, 0)
		for block in track.live {
			testing.expect(t, block.ptr == nil, "nothing stays allocated after a failure")
		}
		// The same allocator succeeds once nothing is denied.
		track.fail_at = 0
		out, err = clip_rows(rows, IRect{0, 0, 100, 100}, a)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, len(out), 2)
		visual_rows_destroy(out, a)
		testing.expect_value(t, track.bad, 0)
		for block in track.live {
			testing.expect(t, block.ptr == nil, "the retry releases everything")
		}
	}
}

@(test)
split_runs_partial_offset_shifts_absolute_ranges_and_boundaries :: proc(t: ^testing.T) {
	a := context.allocator
	// "ab cd" starts at absolute byte 10, so the runs are 10..12 and 13..15.
	plain, plain_err := split_runs("ab cd", 10, nil, a)
	defer free_slice(plain, a)
	testing.expect_value(t, plain_err, Error.None)
	expect_runs(t, plain, []R{{10, 12}, {13, 15}})

	// Boundaries are absolute. 11 cuts before "b". Local offset 1 would not.
	cut, cut_err := split_runs("ab cd", 10, []uint{11}, a)
	defer free_slice(cut, a)
	testing.expect_value(t, cut_err, Error.None)
	expect_runs(t, cut, []R{{10, 11}, {11, 12}, {13, 15}})

	// A boundary on the first scalar, on the space, on the next run start and
	// outside the text cuts nothing.
	inert, inert_err := split_runs("ab cd", 10, []uint{1, 10, 12, 13, 15, 99}, a)
	defer free_slice(inert, a)
	testing.expect_value(t, inert_err, Error.None)
	expect_runs(t, inert, []R{{10, 12}, {13, 15}})

	// Unsorted and duplicate boundaries give the sorted answer and leave the
	// caller's slice alone.
	boundaries := []uint{14, 11, 14}
	both, both_err := split_runs("ab cd", 10, boundaries, a)
	defer free_slice(both, a)
	testing.expect_value(t, both_err, Error.None)
	expect_runs(t, both, []R{{10, 11}, {11, 12}, {13, 14}, {14, 15}})
	testing.expect_value(t, boundaries[0], uint(14))
	testing.expect_value(t, boundaries[1], uint(11))
}

@(test)
split_runs_empty_and_blank_input_yield_no_runs :: proc(t: ^testing.T) {
	a := context.allocator
	for text in ([]string{"", " ", " \t\n", "　 "}) {
		runs, err := split_runs(text, 7, []uint{7, 8}, a)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, len(runs), 0)
		free_slice(runs, a)
	}
}

@(test)
split_runs_multibyte_cuts_only_on_scalar_starts :: proc(t: ^testing.T) {
	a := context.allocator
	// 猫 is 3 bytes and 😀 is 4. At offset 100 they cover 100..103 and 103..107.
	text := "猫😀 x"
	whole, whole_err := split_runs(text, 100, nil, a)
	defer free_slice(whole, a)
	testing.expect_value(t, whole_err, Error.None)
	expect_runs(t, whole, []R{{100, 107}, {108, 109}})

	cut, cut_err := split_runs(text, 100, []uint{103}, a)
	defer free_slice(cut, a)
	testing.expect_value(t, cut_err, Error.None)
	expect_runs(t, cut, []R{{100, 103}, {103, 107}, {108, 109}})

	// Offsets inside a scalar never match a scalar start.
	inside, inside_err := split_runs(text, 100, []uint{101, 102, 105}, a)
	defer free_slice(inside, a)
	testing.expect_value(t, inside_err, Error.None)
	expect_runs(t, inside, []R{{100, 107}, {108, 109}})

	// Ideographic space and no-break space end a run like Rust is_whitespace.
	wide, wide_err := split_runs("猫　犬 x", 0, nil, a)
	defer free_slice(wide, a)
	testing.expect_value(t, wide_err, Error.None)
	expect_runs(t, wide, []R{{0, 3}, {6, 9}, {11, 12}})
}

@(test)
split_runs_rejects_invalid_utf8_and_offset_overflow :: proc(t: ^testing.T) {
	a := context.allocator
	bad, bad_err := split_runs("a\xffb", 0, nil, a)
	testing.expect_value(t, bad_err, Error.Invalid_Utf8)
	testing.expect(t, bad == nil)
	over, over_err := split_runs("ab", max(uint) - 1, nil, a)
	testing.expect_value(t, over_err, Error.Overflow)
	testing.expect(t, over == nil)
	// The largest offset that still fits is accepted.
	edge, edge_err := split_runs("ab", max(uint) - 2, nil, a)
	defer free_slice(edge, a)
	testing.expect_value(t, edge_err, Error.None)
	expect_runs(t, edge, []R{{max(uint) - 2, max(uint)}})
}

@(test)
clip_rows_keeps_visible_rows_without_runs_and_drops_touching_rows :: proc(t: ^testing.T) {
	a := context.allocator
	viewport := IRect{40, 0, 100, 30}
	runs := []Geom_Run{
		{R{0, 3}, IRect{150, -5, 10, 10}, false}, // right of the viewport
		{R{3, 4}, IRect{0, 0, 40, 10}, false}, // touches the left edge only
		{R{4, 6}, IRect{40, -5, 20, 10}, false}, // clips to y 0, height 5
	}
	rows := []Visual_Row{
		{0, 0, R{0, 6}, IRect{40, -5, 100, 10}, runs},
		{0, 1, R{6, 9}, IRect{40, 30, 100, 10}, nil}, // starts at the bottom edge
		{0, 2, R{9, 12}, IRect{40, -10, 100, 10}, nil}, // ends at the top edge
		{0, 3, R{12, 15}, IRect{40, 20, 100, 20}, []Geom_Run{{R{12, 13}, IRect{200, 20, 5, 5}, false}}},
	}
	clipped, err := clip_rows(rows, viewport, a)
	defer visual_rows_destroy(clipped, a)
	testing.expect_value(t, err, Error.None)
	if !testing.expect_value(t, len(clipped), 2) {
		return
	}
	testing.expect_value(t, clipped[0].rect, IRect{40, 0, 100, 5})
	testing.expect_value(t, len(clipped[0].runs), 1)
	if len(clipped[0].runs) == 1 {
		testing.expect_value(t, clipped[0].runs[0].bytes, R{4, 6})
		testing.expect_value(t, clipped[0].runs[0].rect, IRect{40, 0, 20, 5})
	}
	// A row that stays visible keeps its identity even when every run clips away.
	testing.expect_value(t, clipped[1].wrap_index, u32(3))
	testing.expect_value(t, clipped[1].rect, IRect{40, 20, 100, 10})
	testing.expect_value(t, len(clipped[1].runs), 0)
	// The input rows and runs were not changed.
	testing.expect_value(t, rows[0].rect, IRect{40, -5, 100, 10})
	testing.expect_value(t, runs[2].rect, IRect{40, -5, 20, 10})
	expect_clip_failures_release_once(t)
}

@(test)
clip_rows_saturates_and_rejects_empty_viewports :: proc(t: ^testing.T) {
	a := context.allocator
	rows := []Visual_Row{{0, 0, R{0, 1}, IRect{max(i32) - 5, 0, 100, 10}, []Geom_Run{{R{0, 1}, IRect{max(i32) - 5, 0, 100, 10}, false}}}}
	clipped, err := clip_rows(rows, IRect{0, 0, max(i32), 10}, a)
	defer visual_rows_destroy(clipped, a)
	testing.expect_value(t, err, Error.None)
	if testing.expect_value(t, len(clipped), 1) {
		testing.expect_value(t, clipped[0].rect, IRect{max(i32) - 5, 0, 5, 10})
		if testing.expect_value(t, len(clipped[0].runs), 1) {
			testing.expect_value(t, clipped[0].runs[0].rect, IRect{max(i32) - 5, 0, 5, 10})
		}
	}
	for viewport in ([]IRect{{0, 0, 0, 10}, {0, 0, 10, 0}, {0, 0, -5, 10}}) {
		none, none_err := clip_rows(rows, viewport, a)
		testing.expect_value(t, none_err, Error.None)
		testing.expect_value(t, len(none), 0)
		visual_rows_destroy(none, a)
	}
	empty, empty_err := clip_rows(nil, IRect{0, 0, 10, 10}, a)
	testing.expect_value(t, empty_err, Error.None)
	testing.expect_value(t, len(empty), 0)
	visual_rows_destroy(empty, a)
}

@(test)
media_clip_keeps_partial_blocks_and_drops_blocks_below_the_viewport :: proc(t: ^testing.T) {
	viewport := IRect{0, 0, 100, 50}
	// A 30 by 20 block at y 40 shows only its top 10 units.
	partial, partial_ok := clipped_media(IRect{0, 40, 30, 20}, viewport)
	testing.expect(t, partial_ok)
	testing.expect_value(t, partial, IRect{0, 40, 30, 10})
	// A block that starts at the bottom edge has no visible area.
	_, below_ok := clipped_media(IRect{0, 50, 30, 20}, viewport)
	testing.expect(t, !below_ok)
	_, left_ok := clipped_media(IRect{-30, 0, 30, 20}, viewport)
	testing.expect(t, !left_ok)
	_, flat_ok := clipped_media(IRect{0, 10, 30, 0}, viewport)
	testing.expect(t, !flat_ok)
}

@(test)
targets_cover_text_by_block_then_media_without_clipping_media :: proc(t: ^testing.T) {
	a := context.allocator
	rows := []Visual_Row {
		{0, 0, R{10, 20}, IRect{0, 0, 100, 10}, []Geom_Run{{R{10, 14}, IRect{0, 0, 40, 10}, false}}},
		{1, 0, R{30, 40}, IRect{0, 10, 100, 10}, []Geom_Run{{R{32, 40}, IRect{0, 10, 80, 10}, true}, {R{33, 35}, IRect{0, 10, 20, 10}, false}}},
	}
	blocks := []Block_Ref{{5, 10}, {6, 30}}
	media := []Media{{8, IRect{0, 20, 100, 40}}, {9, IRect{-4, -4, 10, 10}}}
	targets, err := snapshot_to_targets(rows, media, blocks, a)
	defer free_slice(targets, a)
	testing.expect_value(t, err, Error.None)
	if !testing.expect_value(t, len(targets), 4) {
		return
	}
	testing.expect_value(t, targets[0], Target{.Text, 5, R{0, 4}, IRect{0, 0, 40, 10}})
	testing.expect_value(t, targets[1], Target{.Text, 6, R{3, 5}, IRect{0, 10, 20, 10}})
	testing.expect_value(t, targets[2], Target{.Block, 8, R{}, IRect{0, 20, 100, 40}})
	testing.expect_value(t, targets[3], Target{.Block, 9, R{}, IRect{-4, -4, 10, 10}})
	testing.expect_value(t, to_hit_box(targets[2].rect), [4]i32{0, 20, 100, 60})

	// Media alone yields media targets and an empty row list needs no blocks.
	only, only_err := snapshot_to_targets(nil, media, nil, a)
	defer free_slice(only, a)
	testing.expect_value(t, only_err, Error.None)
	testing.expect_value(t, len(only), 2)

	// Every row asks for its block, so a run-free row with no block is invalid.
	missing, missing_err := snapshot_to_targets([]Visual_Row{{3, 0, R{0, 0}, IRect{0, 0, 10, 10}, nil}}, nil, blocks, a)
	testing.expect_value(t, missing_err, Error.Invalid_Data)
	testing.expect(t, missing == nil)

	// Clipping and targets compose. A clipped composing run produces no target.
	clipped, clip_err := clip_rows(rows, IRect{0, 0, 100, 15}, a)
	defer visual_rows_destroy(clipped, a)
	testing.expect_value(t, clip_err, Error.None)
	after, after_err := snapshot_to_targets(clipped, media, blocks, a)
	defer free_slice(after, a)
	testing.expect_value(t, after_err, Error.None)
	if testing.expect_value(t, len(after), 4) {
		testing.expect_value(t, after[1], Target{.Text, 6, R{3, 5}, IRect{0, 10, 20, 5}})
	}
}

@(test)
plan_freshness_follows_every_live_input_field :: proc(t: ^testing.T) {
	base := Inputs {
		doc_version = 1,
		fold_version = 2,
		font_key = 3,
		content_key = 4,
		viewport = IRect{40, 0, 100, 30},
		scroll_y = 0,
		wrap_width = 100,
		wrap = true,
	}
	plan := Plan{live = true}
	plan.data.view.inputs = base
	testing.expect(t, is_current(&plan, base))
	testing.expect(t, !is_current(nil, base))
	absent: Plan
	testing.expect(t, !is_current(&absent, base))

	changed: [10]Inputs
	for &item in changed {
		item = base
	}
	changed[0].doc_version += 1
	changed[1].fold_version += 1
	changed[2].font_key += 1
	changed[3].content_key += 1
	changed[4].viewport.w -= 1
	changed[5].scroll_y = 1
	changed[6].wrap_width -= 1
	changed[7].wrap = false
	changed[8].marked = Opt_Range{true, R{0, 1}}
	changed[9].selection.head = 1
	for item, index in changed {
		testing.expectf(t, !is_current(&plan, item), "changed field %d must invalidate the plan", index)
	}

	// Stale inputs fail every query that reads the frozen rows.
	_, hit_ok := hit_test(&plan, changed[5], Point{50, 5})
	testing.expect(t, !hit_ok)
	_, ime_ok := ime_bounds_window(&plan, changed[0], {0, 0}, Point{})
	testing.expect(t, !ime_ok)
	_, index_ok := character_index_window(&plan, changed[2], Point{50, 5}, Point{})
	testing.expect(t, !index_ok)

	// Only the wrap width and font key count as wrap metrics.
	testing.expect(t, !wrap_metrics_changed(&plan, 100, 3))
	testing.expect(t, wrap_metrics_changed(&plan, 99, 3))
	testing.expect(t, wrap_metrics_changed(&plan, 100, 4))
	testing.expect(t, wrap_metrics_changed(&absent, 100, 3))

	// A reversed UTF-16 range is refused even for the current inputs.
	_, reversed_ok := ime_bounds_window(&plan, base, {3, 1}, Point{})
	testing.expect(t, !reversed_ok)
}
