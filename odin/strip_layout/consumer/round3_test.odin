package strip_layout_consumer

// Round 3 regression tests: alias rejection on every path, close-and-reuse
// through the reducer, allocator capability, tiny snap fractions, gap-only
// tier intervals and exact display coordinates above 2^53.

import "base:runtime"
import "core:mem"
import "core:testing"
import layout ".."
import strip "../../strip"

@(test)
test_drag_divider_rejects_overlap_on_unchanged_paths :: proc(t: ^testing.T) {
	work := layout_work(t, 4)
	defer delete_work(work)
	ws := make([]f64, 4)
	defer delete(ws)
	ws[0], ws[1], ws[2], ws[3] = 1, 2, 3, 4
	// n == 1, k >= n - 1 and shifted overlaps all reject before copying.
	testing.expect_value(t, layout.drag_divider(ws[:1], 0, 10, 500, ws[:1], work), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.drag_divider(ws[:2], 1, 10, 500, ws[1:], work), layout.Status.Invalid_Input)
	testing.expect_value(t, layout.drag_divider(ws[:2], 5, 10, 500, ws, work), layout.Status.Invalid_Input)
	testing.expect_value(t, ws[0], 1)
	testing.expect_value(t, ws[1], 2)
	testing.expect_value(t, ws[2], 3)
	// Empty weights never overlap; disjoint unchanged paths still copy.
	testing.expect_value(t, layout.drag_divider(nil, 0, 1, 500, ws, work), layout.Status.Ok)
	out := make([]f64, 4)
	defer delete(out)
	testing.expect_value(t, layout.drag_divider(ws[:1], 0, 10, 500, out, work), layout.Status.Ok)
	testing.expect_value(t, out[0], 1)
	testing.expect_value(t, layout.drag_divider(ws[:2], 7, 10, 500, out, work), layout.Status.Ok)
	testing.expect_value(t, out[1], 2)
}

@(test)
test_overview_geometry_rejects_overlapping_outputs :: proc(t: ^testing.T) {
	cfg := strip.Config {
		min_width = 1,
	}
	s: strip.Strip
	testing.expect_value(t, strip.init(&s, cfg), strip.Status.Ok)
	defer strip.release(&s)
	for i in 0 ..< 3 {
		strip.apply(&s, strip.cmd_insert_column_after(u64(i), strip.fixed_width(600)), 600)
	}
	buf := make([]u64, 12) // Overview_Column is two f64: three columns span buf[0:6]
	defer delete(buf)
	cols := (cast([^]layout.Overview_Column)raw_data(buf))[:3]
	buf[7] = 99
	_, _, _, st := layout.overview_geometry(&s, 600, 50, 0, cols, buf[1:4])
	testing.expect_value(t, st, layout.Status.Invalid_Input)
	testing.expect_value(t, buf[7], 99) // nothing written
	n, nv, _, st2 := layout.overview_geometry(&s, 600, 50, 0, cols, buf[6:9])
	testing.expect_value(t, st2, layout.Status.Ok)
	testing.expect_value(t, n, 3)
	testing.expect(t, nv >= 1)
}

@(test)
test_close_and_reuse_through_dispatch_forgets_history_and_transition :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600, 600}, 1800, 524, 1)
	defer view_destroy(&v)
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	testing.expect_value(t, len(res.transitions), 0)

	// Closing the first pane moves the others: a transition set starts.
	testing.expect_value(t, view_dispatch(&v, strip.cmd_close_pane(100)).status, strip.Status.Ok)
	res = view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	has101 := false
	for tr in res.transitions {
		has101 ||= tr.id == 101
	}
	testing.expect(t, has101)

	// Close 101 while its transition is live and reuse the ID before the next
	// frame: the new pane inherits neither history nor transition.
	testing.expect_value(t, view_dispatch(&v, strip.cmd_close_pane(101)).status, strip.Status.Ok)
	testing.expect_value(t, view_dispatch(&v, strip.cmd_insert_column_after(101, strip.fixed_width(300))).status, strip.Status.Ok)
	res = view_frame(&v, 0.05)
	testing.expect_value(t, res.status, layout.Status.Ok)
	for tr in res.transitions {
		testing.expect(t, tr.id != 101)
	}
	reported := false
	for c in res.changes {
		reported ||= c.id == 101
	}
	testing.expect(t, reported)
	row, found := pane_row(res, 101)
	testing.expect(t, found)
	testing.expect_value(t, row.display.w, 300)
}

no_free_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	#partial switch mode {
	case .Query_Features:
		set := (^runtime.Allocator_Mode_Set)(old_memory)
		if set != nil {
			set^ = {.Alloc, .Query_Features}
		}
		return nil, nil
	}
	return nil, .Mode_Not_Implemented
}

@(test)
test_layout_init_rejects_allocator_without_free :: proc(t: ^testing.T) {
	l: layout.Layout
	a := runtime.Allocator {
		procedure = no_free_proc,
	}
	testing.expect_value(t, layout.layout_init(&l, CAP, a), layout.Status.Invalid_Input)
	testing.expect(t, !layout.layout_live(&l))
}

@(test)
test_snap_target_with_tiny_fraction :: proc(t: ^testing.T) {
	cfg := strip.Config {
		min_width = 1,
	}
	s: strip.Strip
	testing.expect_value(t, strip.init(&s, cfg), strip.Status.Ok)
	defer strip.release(&s)
	for i in 0 ..< 2 {
		strip.apply(&s, strip.cmd_insert_column_after(u64(i), strip.fixed_width(100)), 100)
	}
	// Centers 50 and 150 around the target 100 + frac. A representable
	// fraction breaks the tie toward column 1.
	idx, st := layout.snap_target(&s, 100, layout.Position{whole = 50, frac = 0.25})
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, idx, 1)
	// 0 < frac < 2^-54 cannot move the key's f64 fraction, so the distances
	// tie exactly (as in an f64 center comparison) and the first column wins.
	// The key fraction stays in [0, 1) instead of reaching 1.0.
	fracs := [3]f64{1e-20, 1e-300, 5e-324}
	for frac in fracs {
		idx, st = layout.snap_target(&s, 100, layout.Position{whole = 50, frac = frac})
		testing.expect_value(t, st, layout.Status.Ok)
		testing.expect_value(t, idx, 0)
	}
}

@(test)
test_gap_only_interval_has_no_active_columns :: proc(t: ^testing.T) {
	cfg := strip.Config {
		min_width = 1,
		gap       = 100,
	}
	s: strip.Strip
	testing.expect_value(t, strip.init(&s, cfg), strip.Status.Ok)
	defer strip.release(&s)
	for i in 0 ..< 3 {
		strip.apply(&s, strip.cmd_insert_column_after(u64(i), strip.fixed_width(600)), 600)
	}
	out: [3]layout.Tier
	// Columns span [0,600) [700,1300) [1400,2000); [600,700) is gap only.
	n, st := layout.column_tiers(&s, 600, 600, 700, 3, out[:])
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, n, 3)
	for i in 0 ..< n {
		testing.expect_value(t, out[i], layout.Tier.Offscreen)
	}
	// An interval straddling the gap activates exactly the columns it touches.
	_, st = layout.column_tiers(&s, 600, 599, 701, 0, out[:])
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, out[0], layout.Tier.Active)
	testing.expect_value(t, out[1], layout.Tier.Active)
	testing.expect_value(t, out[2], layout.Tier.Offscreen)
}

@(test)
test_frame_display_is_exact_above_2_pow_53 :: proc(t: ^testing.T) {
	big := u64(1) << 53
	v: View
	make_view(t, &v, {big, 600}, 600, 524, 1)
	defer view_destroy(&v)
	pos := layout.Position {
		whole = i128(big) + 1,
		frac  = 0.25,
	}
	testing.expect_value(t, layout.camera_set_position(&v.camera, pos), layout.Status.Ok)
	res := view_frame(&v, 0)
	testing.expect_value(t, res.status, layout.Status.Ok)
	row, found := pane_row(res, 101)
	testing.expect(t, found)
	// Column 1 starts at 2^53: one pixel and a quarter left of the camera,
	// exact because the whole parts subtract as integers.
	testing.expect_value(t, row.display.x, -1.25)
	testing.expect_value(t, row.display.w, 600)
}
