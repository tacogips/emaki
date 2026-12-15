package strip_layout_consumer

import "core:testing"
import layout ".."
import strip "../../strip"

@(test)
stack_donor_moves_first_and_preserves_other_weights :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {400, 400, 400}, 1200, 524, 0)
	defer view_destroy(&v)
	view_dispatch(&v, strip.cmd_focus_column(1))
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	set_weight(&v, 100, 3)
	set_weight(&v, 101, 5)
	set_weight(&v, 102, 7)
	donor, ok := strip.column_at(&v.s, 1)
	testing.expect(t, ok && donor.active == 1 && donor.panes == 2)
	view_dispatch(&v, strip.cmd_focus_column(0))
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	moved, found := strip.pane_at(&v.s, 0, 1)
	testing.expect(t, found && moved == 101)
	remaining, present := strip.pane_at(&v.s, 1, 0)
	testing.expect(t, present && remaining == 102)
	expect_approx(t, view_weight(&v, 101), 3)
	expect_approx(t, view_weight(&v, 102), 7)

	set_weight(&v, 101, 2)
	view_dispatch(&v, strip.cmd_expel_active_from_focused())
	view_dispatch(&v, strip.cmd_swap_columns(true))
	frame := view_frame(&v, 0)
	testing.expect_value(t, frame.status, layout.Status.Ok)
	testing.expect_value(t, len(frame.panes), 3)
	for id, i in ([3]u64{100, 102, 101}) {
		got, exists := strip.pane_at(&v.s, u64(i), 0)
		testing.expect(t, exists && got == id)
	}
	expect_approx(t, view_weight(&v, 100), 3)
	expect_approx(t, view_weight(&v, 101), 2)
	expect_approx(t, view_weight(&v, 102), 7)
}

@(test)
overview_during_join_projects_live_rectangles :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {600, 600}, 1200, 524, 1)
	defer view_destroy(&v)
	_ = view_frame(&v, 0)
	view_dispatch(&v, strip.cmd_consume_right_into_focused())
	_ = view_frame(&v, 0)
	half := view_frame(&v, 0.09)
	top, ok := pane_row(half, 100)
	testing.expect(t, ok && half.animating)
	expect_approx(t, top.display.h, 500 - 252 * 0.875)
	view_dispatch(&v, strip.cmd_toggle_overview(45))
	overview := view_frame(&v, 0)
	testing.expect(t, overview.status == .Ok && overview.overview && overview.animating)
	if !testing.expect(t, len(overview.headers) == 1 && len(overview.dividers) == 1) {
		return
	}
	header := overview.headers[0].rect
	divider := overview.dividers[0]
	expect_approx(t, header.w, 270)
	expect_approx(t, header.h, 24)
	testing.expect_value(t, divider.above, 100)
	expect_approx(t, divider.rect.y, top.display.y + top.display.h)
	expect_approx(t, divider.rect.w, 270)
	lower, found := pane_row(overview, 101)
	testing.expect(t, found)
	expect_approx(t, lower.display.x, 75 * 0.45)
	view_dispatch(&v, strip.cmd_toggle_overview(45))
	normal := view_frame(&v, 0.18)
	testing.expect(t, normal.status == .Ok && !normal.overview && !normal.animating)
	last, exists := pane_row(normal, 101)
	testing.expect(t, exists)
	expect_approx(t, last.display.x, 0)
	expect_approx(t, last.display.w, 600)
	expect_approx(t, last.display.y, 276)
}

@(test)
overview_exit_counts_trailing_gap_and_floors_half_extent :: proc(t: ^testing.T) {
	v: View
	cfg := strip.Config{min_width = 1, gap = 7, center = .Never}
	if !testing.expect_value(t, view_init(&v, cfg, CAP, 101, 524, 0), layout.Status.Ok) {
		return
	}
	defer view_destroy(&v)
	for id in 0 ..< 3 {
		view_dispatch(&v, strip.cmd_insert_column_after(u64(id), strip.fixed_width(100)))
	}
	view_dispatch(&v, strip.cmd_toggle_overview(50))
	// S = 3 * (100 + 7), E = 202, D = floor((202 - 101) / 2).
	limit, st := layout.overview_limit(&v.s, 101, 50)
	testing.expect_value(t, st, layout.Status.Ok)
	testing.expect_value(t, limit, 119)
	plan, status := layout.overview_exit(&v.s, 101, {whole = 118, frac = 0.75}, 2)
	testing.expect_value(t, status, layout.Status.Ok)
	testing.expect_value(t, plan.start.whole, 168)
	expect_approx(t, plan.start.frac, 0.75)
	clamped, end := layout.overview_exit(&v.s, 101, {whole = 120}, 2)
	testing.expect_value(t, end, layout.Status.Ok)
	testing.expect_value(t, clamped.start.whole, 169)
	expect_approx(t, clamped.start.frac, 0)
}

@(test)
invalid_strip_rejected_before_publication :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {200, 100}, 300, 524, 1)
	defer view_destroy(&v)
	stale := v.s
	for s in ([2]^strip.Strip{&stale, &v.s}) {
		if s == &v.s {
			strip.release(s)
		}
		cols: [2]layout.Overview_Column
		ids: [2]u64
		tiers: [2]layout.Tier
		cols[0].x, ids[0], tiers[0] = 33, 77, .Overscan
		_, _, _, a := layout.overview_geometry(s, 300, 50, 0, cols[:], ids[:])
		_, b := layout.overview_initial(s, 300, 50)
		_, c := layout.overview_limit(s, 300, 50)
		_, d := layout.overview_clamp(s, 300, 50, {})
		_, e := layout.overview_scroll(s, 300, 50, {}, 1)
		_, f := layout.overview_exit(s, 300, {}, 0)
		_, g := layout.column_tiers(s, 300, 0, 300, 1, tiers[:])
		_, h := layout.snap_target(s, 300, {})
		bank := v.l.active
		frame := layout.frame(&v.l, s, {viewport = 300, height = 524, camera = v.camera})
		for status in ([9]layout.Status{a, b, c, d, e, f, g, h, frame.status}) {
			testing.expect_value(t, status, layout.Status.Invalid_Strip)
		}
		testing.expect(t, cols[0].x == 33 && ids[0] == 77 && tiers[0] == .Overscan)
		testing.expect_value(t, v.l.active, bank)
	}
}

@(test)
last_visible_span_before_coordinate_saturation :: proc(t: ^testing.T) {
	v: View
	make_view(t, &v, {max(u64) - 10, 32, 20}, 30, 524, 0)
	defer view_destroy(&v)
	pos := layout.Position{whole = i128(max(u64)) - 9, frac = 0.25}
	testing.expect_value(t, layout.camera_set_position(&v.camera, pos), layout.Status.Ok)
	f := view_frame(&v, 0)
	testing.expect_value(t, f.status, layout.Status.Ok)
	testing.expect(t, f.end == max(u64) && f.total_width == max(u64))
	testing.expect(t, len(f.visible) == 1 && f.visible[0] == 1)
	last, ok := pane_row(f, 101)
	testing.expect(t, ok && last.tier == .Active && last.display.x == -1.25)
	collapsed, found := pane_row(f, 102)
	testing.expect(t, found && collapsed.tier == .Offscreen && collapsed.display.x == 8.75)
}

@(test)
large_visibility_radius_and_skewed_stack :: proc(t: ^testing.T) {
	N :: 1024
	s: strip.Strip
	testing.expect_value(t, strip.init(&s, {min_width = 1, gap = 0}, context.allocator), strip.Status.Ok)
	defer strip.release(&s)
	for i in 0 ..< N {
		r := strip.apply(&s, strip.cmd_insert_column_after(u64(i), strip.fixed_width(1)), N)
		if !testing.expect_value(t, r.status, strip.Status.Ok) {
			return
		}
	}
	tiers: [N]layout.Tier
	for start in ([2]u64{0, N - 1}) {
		n, status := layout.column_tiers(&s, N, start, N, max(u64), tiers[:])
		testing.expect(t, status == .Ok && n == N)
		for tier, i in tiers {
			testing.expect(t, tier == (.Active if u64(i) >= start else .Overscan))
		}
	}
	work := layout_work(t, N)
	defer delete_work(work)
	weights, heights: [N]f64
	weights[N - 1] = 1e300
	// Allocate 80 points per pane, four per divider and 37 extra points.
	testing.expect_value(t, layout.stack_heights(weights[:], 84 * N - 4 + 37, heights[:], work), layout.Status.Ok)
	for h, i in heights {
		expect_approx(t, h, 117 if i == N - 1 else 80)
	}
}
