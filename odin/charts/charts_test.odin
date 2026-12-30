#+test
package charts

import "base:runtime"
import "core:math"
import "core:fmt"
import "core:mem"
import "core:testing"
import "core:time"

NAN_F32 := transmute(f32)u32(0x7fc00000)
INF_F32 := transmute(f32)u32(0x7f800000)
NINF_F32 := transmute(f32)u32(0xff800000)
NEG_ZERO_F32 := transmute(f32)u32(0x80000000)
NAN_F64 := transmute(f64)u64(0x7ff8000000000000)
INF_F64 := transmute(f64)u64(0x7ff0000000000000)
NEG_ZERO_F64 := transmute(f64)u64(0x8000000000000000)

// ---------------------------------------------------------------------------
// Helpers

begin_guard :: proc(g: ^mem.Tracking_Allocator) -> runtime.Allocator {
	mem.tracking_allocator_init(g, context.allocator)
	return mem.tracking_allocator(g)
}

end_guard :: proc(t: ^testing.T, g: ^mem.Tracking_Allocator) {
	testing.expect_value(t, len(g.allocation_map), 0)
	testing.expect_value(t, len(g.bad_free_array), 0)
	mem.tracking_allocator_destroy(g)
}

near :: proc(a, b, tol: f32) -> bool {
	d := a - b
	if d < 0 {
		d = -d
	}
	return d < tol
}

bits32 :: proc(x: f32) -> u32 {
	return transmute(u32)x
}

bits64 :: proc(x: f64) -> u64 {
	return transmute(u64)x
}

expect_fmt :: proc(t: ^testing.T, v: f64, want: string, loc := #caller_location) {
	buf: [320]u8
	got, ok := format_compact_value(v, buf[:])
	testing.expect(t, ok, "format failed", loc = loc)
	testing.expect_value(t, got, want, loc)
}

expect_hit :: proc(t: ^testing.T, layout: ^StackedBarLayout, x, y: f32, want: int, want_ok: bool, loc := #caller_location) {
	idx, ok := hit_test_bar_column(layout, Point2{x, y})
	testing.expect_value(t, ok, want_ok, loc)
	if want_ok {
		testing.expect_value(t, idx, want, loc)
	}
}

base_metrics :: proc(rw: []RowWidths, rl: []u64) -> TooltipContentMetrics {
	for i in 0 ..< len(rw) {
		rw[i] = RowWidths{40, 30}
	}
	for i in 0 ..< len(rl) {
		rl[i] = 1
	}
	return TooltipContentMetrics {
		header_width = 60,
		header_lines = 1,
		row_widths = rw,
		row_lines = rl,
		total_row_width = RowWidths{32, 36},
		total_lines = 1,
		line_height = 14,
		padding_x = 10,
		padding_y = 8,
		row_gap = 4,
		swatch_and_gap = 12,
		col_gap = 8,
		divider_height = 1,
		anchor_gap = 8,
	}
}

// Failing allocator: allows the first `allowed` growth requests.
Fail_Alloc :: struct {
	backing: runtime.Allocator,
	allowed: int,
	seen:    int,
}

fail_alloc_proc :: proc(
	allocator_data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Alloc)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.seen >= f.allowed {
			return nil, .Out_Of_Memory
		}
		f.seen += 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Ported Rust tests (names omit the charts_ prefix)

@(test)
test_rect2_geometry_and_contains :: proc(t: ^testing.T) {
	r := Rect2{10, 20, 100, 50}
	testing.expect_value(t, left(r), f32(10))
	testing.expect_value(t, right(r), f32(110))
	testing.expect_value(t, top(r), f32(20))
	testing.expect_value(t, bottom(r), f32(70))
	testing.expect(t, contains(r, Point2{10, 20}))
	testing.expect(t, contains(r, Point2{110, 70}))
	testing.expect(t, contains(r, Point2{10, 70}))
	testing.expect(t, contains(r, Point2{110, 20}))
	testing.expect(t, !contains(r, Point2{9.99, 20}))
	testing.expect(t, !contains(r, Point2{110.01, 20}))
	testing.expect(t, !contains(r, Point2{10, 19.99}))
	testing.expect(t, !contains(r, Point2{10, 70.01}))
	testing.expect(t, !contains(r, Point2{NAN_F32, 30}))
	testing.expect(t, !contains(r, Point2{30, NAN_F32}))
	testing.expect(t, !contains(r, Point2{INF_F32, 30}))
	testing.expect(t, !contains(rect_zero(), Point2{0, 0}))

	// Constructors.
	testing.expect_value(t, rect_zero(), Rect2{})
	testing.expect_value(t, rect_from_size(Size2{7, 9}), Rect2{0, 0, 7, 9})

	// Invalid dimensions and fields.
	testing.expect(t, !contains(Rect2{0, 0, -1, 5}, Point2{0, 0}))
	testing.expect(t, !contains(Rect2{0, 0, 5, 0}, Point2{0, 0}))
	testing.expect(t, !contains(Rect2{NAN_F32, 0, 5, 5}, Point2{0, 0}))
	testing.expect(t, !contains(Rect2{0, 0, INF_F32, 5}, Point2{0, 0}))

	// Overflowing edge: right becomes +inf; point at the max is still contained.
	big := Rect2{math.F32_MAX, 0, math.F32_MAX, 10}
	testing.expect_value(t, right(big), INF_F32)
	testing.expect(t, contains(big, Point2{math.F32_MAX, 5}))
}

@(test)
test_sanitizers_guard_non_finite_and_bounds :: proc(t: ^testing.T) {
	testing.expect_value(t, bits64(sanitize_non_negative(NAN_F64)), u64(0))
	testing.expect_value(t, bits64(sanitize_non_negative(INF_F64)), u64(0))
	testing.expect_value(t, bits64(sanitize_non_negative(-INF_F64)), u64(0))
	testing.expect_value(t, bits64(sanitize_non_negative(-5)), u64(0))
	testing.expect_value(t, bits64(sanitize_non_negative(NEG_ZERO_F64)), u64(0))
	testing.expect_value(t, sanitize_non_negative(12.5), 12.5)
	testing.expect_value(t, sanitize_non_negative(5e-324), 5e-324)
	testing.expect_value(t, sanitize_non_negative(math.F64_MAX), math.F64_MAX)

	testing.expect_value(t, bits32(sanitize_non_negative_f32(NAN_F32)), u32(0))
	testing.expect_value(t, bits32(sanitize_non_negative_f32(-1)), u32(0))
	testing.expect_value(t, bits32(sanitize_non_negative_f32(NEG_ZERO_F32)), u32(0))
	testing.expect_value(t, bits32(sanitize_non_negative_f32(INF_F32)), u32(0))
	testing.expect_value(t, sanitize_non_negative_f32(3.5), f32(3.5))
	testing.expect_value(t, bits32(sanitize_non_negative_f32(transmute(f32)u32(1))), u32(1))

	testing.expect_value(t, sanitize_percent(NAN_F32), f32(0))
	testing.expect_value(t, sanitize_percent(-10), f32(0))
	testing.expect_value(t, sanitize_percent(150), f32(100))
	testing.expect_value(t, sanitize_percent(42.5), f32(42.5))
	testing.expect_value(t, sanitize_percent(INF_F32), f32(0))
	testing.expect_value(t, sanitize_percent(100), f32(100))
	testing.expect_value(t, sanitize_percent(transmute(f32)u32(0x42c80001)), f32(100))
	testing.expect_value(t, bits32(sanitize_percent(NEG_ZERO_F32)), u32(0))

	testing.expect_value(t, sanitize_fraction(INF_F32), f32(0))
	testing.expect_value(t, sanitize_fraction(-0.2), f32(0))
	testing.expect_value(t, sanitize_fraction(1.5), f32(1))
	testing.expect_value(t, sanitize_fraction(0.75), f32(0.75))
	testing.expect_value(t, sanitize_fraction(NAN_F32), f32(0))
	testing.expect_value(t, sanitize_fraction(1), f32(1))
	// Signed zero canonicalizes to +0.0; 1.0 +- 1 ULP keeps the below-one value
	// and saturates the above-one value.
	testing.expect_value(t, bits32(sanitize_fraction(NEG_ZERO_F32)), u32(0))
	testing.expect_value(t, bits32(sanitize_fraction(transmute(f32)u32(0x3f7fffff))), u32(0x3f7fffff))
	testing.expect_value(t, bits32(sanitize_fraction(transmute(f32)u32(0x3f800001))), u32(0x3f800000))
}

// Odin side of the Lean witnesses in proofs/Charts.lean section 4 (halved
// coordinates: plot 0..100, width 14, gap 4).
@(test)
test_x_axis_labels_gap_boundary_matches_lean_witnesses :: proc(t: ^testing.T) {
	guard: mem.Tracking_Allocator
	s: Storage
	init_storage(&s, begin_guard(&guard))
	defer end_guard(t, &guard)
	defer destroy_storage(&s)

	w := [2]f32{14, 14}
	eq := [2]f32{10, 28}
	out, st := compute_x_axis_labels(eq[:], w[:], 0, 100, 4, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(out), 2)
	testing.expect_value(t, out[0].left_x, f32(3))
	testing.expect_value(t, out[1].left_x, f32(21))

	near_c := [2]f32{10, 27.5}
	out, st = compute_x_axis_labels(near_c[:], w[:], 0, 100, 4, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].bucket_index, 0)

	skip := [4]f32{10, 30, 25, 50}
	sw := [4]f32{14, 0, 14, 14}
	out, st = compute_x_axis_labels(skip[:], sw[:], 0, 100, 4, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(out), 2)
	testing.expect_value(t, out[0].bucket_index, 0)
	testing.expect_value(t, out[1].bucket_index, 3)
	testing.expect_value(t, out[1].left_x, f32(43))
}

@(test)
test_prepare_overflow_and_missing_allocator_guards :: proc(t: ^testing.T) {
	// White-box: element-count and byte-product overflow return Overflow and
	// leave an empty, still usable array without touching any allocator.
	guard: mem.Tracking_Allocator
	alloc := begin_guard(&guard)
	defer end_guard(t, &guard)

	arr: [dynamic]f64
	set_array_allocator(&arr, alloc)
	defer delete(arr)
	testing.expect_value(t, prepare(&arr, 3), Status.Ok)
	testing.expect_value(t, len(arr), 3)
	testing.expect_value(t, prepare(&arr, max(int)), Status.Overflow)
	testing.expect_value(t, len(arr), 0)
	testing.expect_value(t, prepare(&arr, max(int) / size_of(f64) + 1), Status.Overflow)
	testing.expect_value(t, prepare(&arr, -1), Status.Overflow)
	testing.expect_value(t, prepare(&arr, 5), Status.Ok)
	testing.expect_value(t, len(arr), 5)

	// A zero allocator must fail growth instead of using context.allocator, and
	// stay quiet when no growth is needed.
	ctx_guard: mem.Tracking_Allocator
	context.allocator = begin_guard(&ctx_guard)
	defer end_guard(t, &ctx_guard)

	var_zero: Storage
	ticks, st := nice_y_ticks(10, 4, &var_zero)
	testing.expect_value(t, st, Status.Allocation_Failed)
	testing.expect_value(t, len(ticks.ticks), 0)

	init_storage(&var_zero, runtime.Allocator{})
	_, st = nice_y_ticks(10, 4, &var_zero)
	testing.expect_value(t, st, Status.Allocation_Failed)

	centers := [2]f32{10, 50}
	widths := [2]f32{8, 8}
	out, lst := compute_x_axis_labels(centers[:], widths[:], 0, 100, 2, &var_zero)
	testing.expect_value(t, lst, Status.Allocation_Failed)
	testing.expect_value(t, len(out), 0)

	buckets := [][]f64{{1, 2}, {3}}
	layout, bst := compute_stacked_bar_layout(buckets, nil, Rect2{0, 0, 100, 50}, default_stacked_bar_layout_params(), &var_zero)
	testing.expect_value(t, bst, Status.Allocation_Failed)
	testing.expect_value(t, len(layout.columns), 0)

	empty_out, est := compute_x_axis_labels(nil, nil, 0, 100, 2, &var_zero)
	testing.expect_value(t, est, Status.Ok)
	testing.expect_value(t, len(empty_out), 0)
	destroy_storage(&var_zero)
	testing.expect_value(t, len(ctx_guard.allocation_map), 0)
}

@(test)
test_format_compact_value_cases :: proc(t: ^testing.T) {
	expect_fmt(t, 0, "0")
	expect_fmt(t, 0.5, "0.5")
	expect_fmt(t, 42, "42")
	expect_fmt(t, 1_250, "1.25K")
	expect_fmt(t, 3_500_000, "3.5M")
	expect_fmt(t, 2_100_000_000, "2.1B")
	expect_fmt(t, -3, "0")
	expect_fmt(t, NAN_F64, "0")
	expect_fmt(t, INF_F64, "0")
	expect_fmt(t, NEG_ZERO_F64, "0")

	// Boundaries and precision tiers.
	expect_fmt(t, 0.01, "0.01")
	expect_fmt(t, 0.005, "0.005")
	expect_fmt(t, 0.00004, "0")
	expect_fmt(t, 1e-9, "0")
	expect_fmt(t, 5e-324, "0")
	expect_fmt(t, 9.999, "10")
	expect_fmt(t, 10, "10")
	expect_fmt(t, 999.9, "1000")
	expect_fmt(t, 1000, "1K")
	expect_fmt(t, 1500, "1.5K")
	expect_fmt(t, 12_345, "12.3K")
	expect_fmt(t, 99_999, "100K")
	expect_fmt(t, 999_999, "1000K")
	expect_fmt(t, 1e6, "1M")
	expect_fmt(t, 1e9, "1B")
	// Exact ties round to even.
	expect_fmt(t, 0.125, "0.12")
	expect_fmt(t, 0.375, "0.38")
	expect_fmt(t, 10.5, "10")
	expect_fmt(t, 11.5, "12")
	expect_fmt(t, 2.5, "2.5")

	// MAX never uses exponent notation: 300 integer digits plus the suffix.
	buf: [320]u8
	got, ok := format_compact_value(math.F64_MAX, buf[:])
	testing.expect(t, ok)
	testing.expect_value(t, len(got), 301)
	testing.expect_value(t, got[len(got) - 1], u8('B'))
	testing.expect_value(t, got[:14], "17976931348623")

	// Short destinations: exact fit works, one byte short writes nothing.
	exact: [5]u8
	got, ok = format_compact_value(1250, exact[:])
	testing.expect(t, ok)
	testing.expect_value(t, got, "1.25K")
	short: [4]u8 = {'x', 'x', 'x', 'x'}
	got, ok = format_compact_value(1250, short[:])
	testing.expect(t, !ok)
	testing.expect_value(t, len(got), 0)
	testing.expect_value(t, short, [4]u8{'x', 'x', 'x', 'x'})
	got, ok = format_compact_value(1250, nil)
	testing.expect(t, !ok)
}

@(test)
test_nice_y_ticks_edge_and_scale_cases :: proc(t: ^testing.T) {
	guard: mem.Tracking_Allocator
	s: Storage
	init_storage(&s, begin_guard(&guard))
	defer end_guard(t, &guard)
	defer destroy_storage(&s)

	bad_values := [4]f64{0, -5, NAN_F64, INF_F64}
	for bad in bad_values {
		scale, st := nice_y_ticks(bad, 4, &s)
		testing.expect_value(t, st, Status.Ok)
		testing.expect(t, len(scale.ticks) >= 2)
		testing.expect_value(t, bits64(scale.ticks[0]), u64(0))
		testing.expect_value(t, scale.max, 1.0)
		testing.expect_value(t, scale.min, 0.0)
		testing.expect_value(t, len(scale.ticks), 3)
		testing.expect_value(t, scale.ticks[1], 0.5)
		testing.expect_value(t, scale.ticks[2], 1.0)
	}

	inputs := [5]f64{0.003, 1, 7, 42, 1_234_567}
	for input in inputs {
		scale, st := nice_y_ticks(input, 4, &s)
		testing.expect_value(t, st, Status.Ok)
		testing.expect(t, len(scale.ticks) >= 2)
		testing.expect_value(t, scale.ticks[0], 0.0)
		testing.expect(t, scale.max >= input)
		for i in 1 ..< len(scale.ticks) {
			testing.expect(t, scale.ticks[i - 1] < scale.ticks[i])
		}
		testing.expect_value(t, scale.ticks[len(scale.ticks) - 1], scale.max)
	}

	scale, st := nice_y_ticks(42, 4, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, scale.step, 20.0)
	testing.expect_value(t, len(scale.ticks), 4)
	testing.expect_value(t, scale.ticks[3], 60.0)
	testing.expect_value(t, scale.ticks[2], 40.0)

	scale, st = nice_y_ticks(7, 4, &s)
	testing.expect_value(t, scale.step, 5.0)
	testing.expect_value(t, scale.max, 10.0)
	testing.expect_value(t, len(scale.ticks), 3)

	scale, st = nice_y_ticks(1_234_567, 4, &s)
	testing.expect_value(t, scale.step, 500_000.0)
	testing.expect_value(t, scale.max, 1_500_000.0)

	for target in ([3]u64{0, 1, max(u64)}) {
		scale, st = nice_y_ticks(42, target, &s)
		testing.expect(t, len(scale.ticks) >= 2)
		testing.expect(t, scale.max >= 42)
	}
	scale, st = nice_y_ticks(42, 0, &s)
	testing.expect_value(t, scale.max, 50.0)
	testing.expect_value(t, len(scale.ticks), 2)
	scale, st = nice_y_ticks(42, 50, &s)
	testing.expect_value(t, scale.max, 45.0)
	testing.expect_value(t, len(scale.ticks), 10)

	// Overflow of the final multiple falls back to a single step.
	scale, st = nice_y_ticks(math.F64_MAX, 4, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, scale.max, math.F64_MAX)
	testing.expect_value(t, len(scale.ticks), 2)
	testing.expect_value(t, scale.ticks[1], math.F64_MAX)

	// Underflow: a denormal maximum still produces a covering scale.
	scale, st = nice_y_ticks(5e-324, 4, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect(t, scale.max >= 5e-324)
	testing.expect(t, len(scale.ticks) >= 2)
	scale, st = nice_y_ticks(1e-310, 4, &s)
	testing.expect(t, scale.max >= 1e-310)
}

@(test)
test_stacked_bar_layout_cases :: proc(t: ^testing.T) {
	guard: mem.Tracking_Allocator
	s: Storage
	init_storage(&s, begin_guard(&guard))
	defer end_guard(t, &guard)
	defer destroy_storage(&s)

	plot := Rect2{0, 0, 200, 100}
	params := default_stacked_bar_layout_params()
	testing.expect_value(t, params.target_y_ticks, u64(4))
	testing.expect_value(t, params.bar_gap_ratio, f32(0.28))
	testing.expect_value(t, params.max_bar_width, OptionalF32{44, true})
	testing.expect_value(t, params.min_bar_width, f32(2))

	// Empty buckets: valid plot still gets one gridline per tick.
	layout, st := compute_stacked_bar_layout(nil, nil, plot, params, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(layout.columns), 0)
	testing.expect_value(t, layout.scale.max, 1.0)
	testing.expect_value(t, len(layout.gridlines), len(layout.scale.ticks))
	testing.expect(t, len(layout.gridlines) > 0)
	testing.expect_value(t, layout.gridlines[0].y, f32(100))
	testing.expect_value(t, layout.gridlines[len(layout.gridlines) - 1].y, f32(0))

	// Single bucket respects max_bar_width and centers.
	single_row := []f64{10, 20}
	single_buckets := [][]f64{single_row}
	layout, st = compute_stacked_bar_layout(single_buckets, []bool{true, true}, plot, params, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(layout.columns), 1)
	col := layout.columns[0]
	testing.expect_value(t, col.bar_width, f32(44))
	testing.expect_value(t, col.bar_x, f32((200.0 - 44.0) * 0.5))
	testing.expect_value(t, col.slot_x, f32(0))
	testing.expect_value(t, col.slot_width, f32(200))
	testing.expect_value(t, len(col.segments), 2)
	testing.expect(t, near(bottom(col.segments[1].rect), top(col.segments[0].rect), 1e-4))
	testing.expect(t, !col.segments[0].is_topmost)
	testing.expect(t, col.segments[1].is_topmost)
	testing.expect_value(t, col.total, 30.0)
	testing.expect_value(t, col.stack_top_y, top(col.segments[1].rect))
	testing.expect_value(t, col.segments[0].series_index, 0)
	testing.expect_value(t, col.segments[1].series_index, 1)

	// Hidden series rescales the Y axis.
	hide_row := []f64{10, 90}
	hide_buckets := [][]f64{hide_row}
	layout, st = compute_stacked_bar_layout(hide_buckets, []bool{true, true}, plot, params, &s)
	full_max := layout.scale.max
	layout, st = compute_stacked_bar_layout(hide_buckets, []bool{true, false}, plot, params, &s)
	testing.expect(t, layout.scale.max < full_max)
	testing.expect_value(t, len(layout.columns[0].segments), 1)
	testing.expect(t, layout.columns[0].segments[0].is_topmost)

	// All hidden / zero / negative / NaN: zero-segment columns with valid slots.
	bad_a := []f64{0, -5, NAN_F64}
	bad_b := []f64{10, 20}
	bad_buckets := [][]f64{bad_a, bad_b}
	layout, st = compute_stacked_bar_layout(bad_buckets, []bool{false, false, false}, plot, params, &s)
	testing.expect_value(t, len(layout.columns), 2)
	for c in layout.columns {
		testing.expect_value(t, len(c.segments), 0)
		testing.expect_value(t, c.slot_width, f32(100))
		testing.expect_value(t, c.stack_top_y, f32(100))
		testing.expect_value(t, c.total, 0.0)
	}

	// Dense slots clamp bar_width <= slot_width.
	dense_row := []f64{5}
	many := make([][]f64, 150)
	defer delete(many)
	for &r in many {
		r = dense_row
	}
	layout, st = compute_stacked_bar_layout(many, []bool{true}, plot, params, &s)
	testing.expect_value(t, len(layout.columns), 150)
	for c in layout.columns {
		testing.expect(t, c.bar_width <= c.slot_width + 1e-6)
	}

	// Non-positive plot: empty columns and gridlines, scale for zero.
	inv_row := []f64{10}
	inv_buckets := [][]f64{inv_row}
	invalid_plots := [5]Rect2{{0, 0, 0, 100}, {0, 0, 100, -1}, {NAN_F32, 0, 100, 100}, {0, 0, INF_F32, 100}, {0, INF_F32, 1, 1}}
	for ip in invalid_plots {
		layout, st = compute_stacked_bar_layout(inv_buckets, []bool{true}, ip, params, &s)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, len(layout.columns), 0)
		testing.expect_value(t, len(layout.gridlines), 0)
		testing.expect_value(t, layout.scale.max, 1.0)
		testing.expect_value(t, bits32(layout.plot_rect.x), bits32(ip.x))
	}

	// Ragged rows and short visibility flags (missing flags mean visible).
	rag_a := []f64{1}
	rag_b := []f64{1, 2, 3}
	rag_buckets := [][]f64{rag_a, rag_b}
	layout, st = compute_stacked_bar_layout(rag_buckets, []bool{true}, plot, params, &s)
	testing.expect_value(t, layout.scale.max, 6.0)
	testing.expect_value(t, len(layout.columns[0].segments), 1)
	testing.expect_value(t, len(layout.columns[1].segments), 3)
	testing.expect_value(t, layout.columns[1].segments[2].series_index, 2)
	testing.expect_value(t, layout.columns[1].segments[1].value, 2.0)
	testing.expect_value(t, layout.columns[1].total, 6.0)
	testing.expect_value(t, layout.columns[1].stack_top_y, f32(0))
	testing.expect_value(t, layout.columns[1].bucket_index, 1)

	// NaN gap ratio behaves like the 0.28 default; caps and minimums.
	two_a := []f64{1}
	two_buckets := [][]f64{two_a, two_a}
	uncapped := params
	uncapped.max_bar_width = {}
	layout, st = compute_stacked_bar_layout(two_buckets, nil, plot, uncapped, &s)
	ref_width := layout.columns[0].bar_width
	uncapped.bar_gap_ratio = NAN_F32
	layout, st = compute_stacked_bar_layout(two_buckets, nil, plot, uncapped, &s)
	testing.expect_value(t, bits32(layout.columns[0].bar_width), bits32(ref_width))
	uncapped.bar_gap_ratio = 5 // clamps to 0.8
	layout, st = compute_stacked_bar_layout(two_buckets, nil, plot, uncapped, &s)
	wide_gap: f32 = 0.8
	one_f32: f32 = 1.0
	testing.expect_value(t, layout.columns[0].bar_width, f32(100) * (one_f32 - wide_gap))
	conflicting := params
	conflicting.max_bar_width = {1, true}
	conflicting.min_bar_width = 10
	layout, st = compute_stacked_bar_layout(two_buckets, nil, plot, conflicting, &s)
	testing.expect_value(t, layout.columns[0].bar_width, f32(1))
	tiny_slot := Rect2{0, 0, 3, 100}
	layout, st = compute_stacked_bar_layout(two_buckets, nil, tiny_slot, uncapped, &s)
	testing.expect_value(t, layout.columns[0].bar_width, f32(1.5)) // min 2 raised, then capped by slot

	// Overflowing sums keep inf totals and scale for 1.
	ov_row := []f64{math.F64_MAX, math.F64_MAX}
	ov_buckets := [][]f64{ov_row}
	layout, st = compute_stacked_bar_layout(ov_buckets, nil, plot, params, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, layout.scale.max, 1.0)
	testing.expect_value(t, layout.columns[0].total, INF_F64)
	testing.expect_value(t, len(layout.columns[0].segments), 2)

	// Collapsed heights keep zero-height segments.
	col_row := []f64{1e-300, 1}
	col_buckets := [][]f64{col_row}
	layout, st = compute_stacked_bar_layout(col_buckets, nil, plot, params, &s)
	testing.expect_value(t, len(layout.columns[0].segments), 2)
	testing.expect_value(t, layout.columns[0].segments[0].rect.height, f32(0))
	testing.expect_value(t, layout.columns[0].total, 1.0)
}

@(test)
test_hit_test_bar_column_boundaries :: proc(t: ^testing.T) {
	guard: mem.Tracking_Allocator
	s: Storage
	init_storage(&s, begin_guard(&guard))
	defer end_guard(t, &guard)
	defer destroy_storage(&s)

	plot := Rect2{10, 20, 120, 80}
	r1 := []f64{1}
	r2 := []f64{2}
	r3 := []f64{3}
	buckets := [][]f64{r1, r2, r3}
	layout, st := compute_stacked_bar_layout(buckets, []bool{true}, plot, default_stacked_bar_layout_params(), &s)
	testing.expect_value(t, st, Status.Ok)
	expect_hit(t, &layout, 10, 50, 0, true)
	expect_hit(t, &layout, 49.9, 50, 0, true)
	expect_hit(t, &layout, 50, 50, 1, true)
	expect_hit(t, &layout, 130, 50, 2, true) // right edge maps to final column
	expect_hit(t, &layout, 9.9, 50, 0, false)
	expect_hit(t, &layout, 130.1, 50, 0, false)
	expect_hit(t, &layout, 50, 19.9, 0, false)
	expect_hit(t, &layout, 50, 100.1, 0, false)
	expect_hit(t, &layout, NAN_F32, 50, 0, false)
	expect_hit(t, &layout, 50, NAN_F32, 0, false)
	expect_hit(t, &layout, INF_F32, 50, 0, false)
	// Exact vertical edges are inclusive.
	expect_hit(t, &layout, 50, 20, 1, true)
	expect_hit(t, &layout, 50, 100, 1, true)
	// Gap between bars still hits the slot.
	expect_hit(t, &layout, 49, 50, 0, true)
	expect_hit(t, &layout, 89.99, 50, 1, true)
	expect_hit(t, &layout, 90, 50, 2, true)

	empty, st2 := compute_stacked_bar_layout(nil, nil, plot, default_stacked_bar_layout_params(), &s)
	testing.expect_value(t, st2, Status.Ok)
	expect_hit(t, &empty, 50, 50, 0, false)

	// Overlapping custom slots: the first matching column in order wins.
	custom_columns := [3]BarColumn{{bucket_index = 7, slot_x = 0, slot_width = 50}, {bucket_index = 8, slot_x = 25, slot_width = 50}, {bucket_index = 9, slot_x = 200, slot_width = 1}}
	custom := StackedBarLayout {
		plot_rect = Rect2{0, 0, 100, 100},
		columns   = custom_columns[:],
	}
	expect_hit(t, &custom, 30, 10, 7, true)
	expect_hit(t, &custom, 60, 10, 8, true)
	// A crack past every slot inside the plot falls through to the final column.
	expect_hit(t, &custom, 90, 10, 9, true)
}

@(test)
test_x_axis_labels_compact_and_roomy_regressions :: proc(t: ^testing.T) {
	guard: mem.Tracking_Allocator
	s: Storage
	init_storage(&s, begin_guard(&guard))
	defer end_guard(t, &guard)
	defer destroy_storage(&s)

	// Compact date regression: only label 0 survives, left aligned.
	compact_centers := [5]f32{10, 30, 50, 70, 90}
	wide := [5]f32{56, 56, 56, 56, 56}
	out, st := compute_x_axis_labels(compact_centers[:], wide[:], 0, 100, 6, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].bucket_index, 0)
	testing.expect_value(t, out[0].left_x, f32(0))
	testing.expect_value(t, out[0].max_width, f32(56))
	testing.expect_value(t, out[0].alignment, LabelAnchorAlignment.Left)
	testing.expect_value(t, out[0].center_x, f32(10))

	// Compact short labels: all five, centered, gap respected.
	narrow := [5]f32{14, 14, 14, 14, 14}
	out, st = compute_x_axis_labels(compact_centers[:], narrow[:], 0, 100, 4, &s)
	testing.expect_value(t, len(out), 5)
	for p, i in out {
		testing.expect_value(t, p.bucket_index, i)
		testing.expect_value(t, p.alignment, LabelAnchorAlignment.Center)
	}
	for i in 1 ..< len(out) {
		testing.expect(t, out[i - 1].left_x + out[i - 1].max_width + 4 <= out[i].left_x)
	}

	// Roomy dates: all five.
	roomy_centers := [5]f32{34, 102, 170, 238, 306}
	out, st = compute_x_axis_labels(roomy_centers[:], wide[:], 0, 340, 6, &s)
	testing.expect_value(t, len(out), 5)
	for i in 1 ..< len(out) {
		testing.expect(t, out[i - 1].left_x + out[i - 1].max_width + 6 <= out[i].left_x)
	}

	// Oversized label capped to the plot width.
	out, st = compute_x_axis_labels([]f32{40}, []f32{120}, 0, 80, 6, &s)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].left_x, f32(0))
	testing.expect_value(t, out[0].max_width, f32(80))

	// Zero width skipped without blocking the next label.
	out, st = compute_x_axis_labels([]f32{10, 50}, []f32{0, 20}, 0, 100, 6, &s)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].bucket_index, 1)

	// Missing widths are zero; Right alignment at the far edge.
	out, st = compute_x_axis_labels([]f32{10, 50}, []f32{20}, 0, 100, 6, &s)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].bucket_index, 0)
	out, st = compute_x_axis_labels([]f32{95}, []f32{20}, 0, 100, 6, &s)
	testing.expect_value(t, out[0].alignment, LabelAnchorAlignment.Right)
	testing.expect_value(t, out[0].left_x, f32(80))

	// Exactly equal to the required gap is accepted.
	out, st = compute_x_axis_labels([]f32{10, 26}, []f32{10, 10}, 0, 100, 6, &s)
	testing.expect_value(t, len(out), 2)
	out, st = compute_x_axis_labels([]f32{10, 25.9}, []f32{10, 10}, 0, 100, 6, &s)
	testing.expect_value(t, len(out), 1)

	// Reversed centers keep input order and skip overlaps.
	out, st = compute_x_axis_labels([]f32{90, 10}, []f32{10, 10}, 0, 100, 0, &s)
	// Rust walks forward, so the second left edge cannot precede the first right edge.
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].bucket_index, 0)
	testing.expect_value(t, out[0].left_x, f32(85))
	out, st = compute_x_axis_labels([]f32{90, 10}, []f32{10, 10}, 0, 100, 100, &s)
	testing.expect_value(t, len(out), 1)

	// Non-finite centers and invalid plots.
	out, st = compute_x_axis_labels([]f32{NAN_F32, INF_F32, 20}, []f32{10, 10, 10}, 0, 100, 0, &s)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].bucket_index, 2)
	out, st = compute_x_axis_labels([]f32{10}, []f32{10}, NAN_F32, 100, 0, &s)
	testing.expect_value(t, len(out), 0)
	out, st = compute_x_axis_labels([]f32{10}, []f32{10}, 0, 0, 0, &s)
	testing.expect_value(t, len(out), 0)
	out, st = compute_x_axis_labels([]f32{10}, []f32{10}, 0, INF_F32, 0, &s)
	testing.expect_value(t, len(out), 0)
	out, st = compute_x_axis_labels(nil, nil, 0, 100, 0, &s)
	testing.expect_value(t, len(out), 0)
	testing.expect_value(t, st, Status.Ok)
}

@(test)
test_donut_ring_geometry_guards_and_stroke_clamp :: proc(t: ^testing.T) {
	_, ok := compute_donut_ring_geometry(rect_zero(), 8)
	testing.expect(t, !ok)
	_, ok = compute_donut_ring_geometry(Rect2{0, 0, -10, 80}, 8)
	testing.expect(t, !ok)
	_, ok = compute_donut_ring_geometry(Rect2{0, 0, NAN_F32, 80}, 8)
	testing.expect(t, !ok)
	_, ok = compute_donut_ring_geometry(Rect2{INF_F32, 0, 10, 80}, 8)
	testing.expect(t, !ok)

	geom: DonutRingGeometry
	geom, ok = compute_donut_ring_geometry(Rect2{10, 20, 100, 80}, 60)
	testing.expect(t, ok)
	testing.expect_value(t, geom.center, Point2{60, 60})
	testing.expect(t, near(geom.stroke_width, 80.0 * 0.48, 1e-4))
	testing.expect(t, near(geom.radius, (80.0 - geom.stroke_width) * 0.5, 1e-4))

	// Tiny side: the upper bound wins even below one.
	geom, ok = compute_donut_ring_geometry(Rect2{0, 0, 1, 1}, 8)
	testing.expect(t, ok)
	testing.expect_value(t, geom.stroke_width, f32(1) * f32(0.48))
	testing.expect(t, geom.radius > 0)

	// Non-finite stroke falls back to one; small strokes raise to one.
	geom, ok = compute_donut_ring_geometry(Rect2{0, 0, 100, 80}, NAN_F32)
	testing.expect(t, ok)
	testing.expect_value(t, geom.stroke_width, f32(1))
	testing.expect_value(t, geom.radius, f32(39.5))
	geom, ok = compute_donut_ring_geometry(Rect2{0, 0, 100, 80}, INF_F32)
	testing.expect_value(t, geom.stroke_width, f32(1))
	geom, ok = compute_donut_ring_geometry(Rect2{0, 0, 100, 80}, -3)
	testing.expect_value(t, geom.stroke_width, f32(1))
	geom, ok = compute_donut_ring_geometry(Rect2{0, 0, 100, 80}, 8)
	testing.expect_value(t, geom.stroke_width, f32(8))
	testing.expect_value(t, geom.radius, f32(36))
	testing.expect_value(t, geom.center, Point2{50, 40})
}

@(test)
test_donut_arc_cubics_counts_and_radial_accuracy :: proc(t: ^testing.T) {
	center := Point2{50, 50}
	radius := f32(40)

	testing.expect_value(t, donut_arc_cubics(center, radius, 0, progress_to_sweep_rad(0)).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, progress_to_sweep_rad(0.25)).count, 1)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, progress_to_sweep_rad(0.5)).count, 2)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, progress_to_sweep_rad(0.75)).count, 3)
	full := donut_arc_cubics(center, radius, 0, progress_to_sweep_rad(1))
	testing.expect_value(t, full.count, 4)
	testing.expect(t, is_full_circle(1))
	testing.expect(t, !is_full_circle(0.5))
	testing.expect(t, is_full_circle(0.9999))
	testing.expect(t, !is_full_circle(0.9998))
	testing.expect(t, !is_full_circle(NAN_F32))
	testing.expect(t, is_full_circle(7))

	testing.expect_value(t, donut_arc_cubics(center, radius, 0, progress_to_sweep_rad(1.5)).count, 4)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, progress_to_sweep_rad(-0.2)).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, progress_to_sweep_rad(NAN_F32)).count, 0)

	for i in 0 ..< full.count {
		seg := full.segments[i]
		mid := Point2 {
			x = (seg.p0.x + 3.0 * seg.c1.x + 3.0 * seg.c2.x + seg.p1.x) * 0.125,
			y = (seg.p0.y + 3.0 * seg.c1.y + 3.0 * seg.c2.y + seg.p1.y) * 0.125,
		}
		dx := mid.x - center.x
		dy := mid.y - center.y
		dist := math.sqrt(dx * dx + dy * dy)
		testing.expect(t, near(dist, radius, 0.001 * radius))
	}

	// First control points: start at noon moving clockwise (+x).
	testing.expect_value(t, full.segments[0].p0, Point2{50, 10})
	testing.expect_value(t, full.segments[0].c1.y, f32(10))
	testing.expect(t, full.segments[0].c1.x > 50)
	testing.expect(t, near(full.segments[0].p1.x, 90, 1e-3))
	testing.expect(t, near(full.segments[0].p1.y, 50, 1e-3))

	// Threshold neighbors around count boundaries.
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, 1e-6).count, 1)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, 1.5).count, 1)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, 1.6).count, 2)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, 100).count, 4)

	// Invalid parameters.
	testing.expect_value(t, donut_arc_cubics(center, 0, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, -1, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, NAN_F32, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, INF_F32, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(Point2{NAN_F32, 0}, radius, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(Point2{0, INF_F32}, radius, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, radius, NAN_F32, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, radius, INF_F32, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, INF_F32).count, 0)
	testing.expect_value(t, donut_arc_cubics(center, radius, 0, 0).count, 0)

	// Huge finite start angle still yields finite geometry.
	huge := donut_arc_cubics(center, radius, 1e30, 1)
	testing.expect_value(t, huge.count, 1)
	testing.expect(t, is_finite(huge.segments[0].p0.x) && is_finite(huge.segments[0].c2.y))
}

@(test)
test_threshold_classification_and_health_inversion :: proc(t: ^testing.T) {
	stops := default_threshold_stops()
	testing.expect_value(t, stops, ThresholdStops{15, 35, 65})
	testing.expect_value(t, classify_threshold(0, stops), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(15, stops), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(15.01, stops), ThresholdLevel.Warning)
	testing.expect_value(t, classify_threshold(35, stops), ThresholdLevel.Warning)
	testing.expect_value(t, classify_threshold(35.01, stops), ThresholdLevel.Caution)
	testing.expect_value(t, classify_threshold(65, stops), ThresholdLevel.Caution)
	testing.expect_value(t, classify_threshold(65.01, stops), ThresholdLevel.Healthy)
	testing.expect_value(t, classify_threshold(100, stops), ThresholdLevel.Healthy)

	testing.expect_value(t, classify_threshold(-10, stops), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(NAN_F32, stops), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(INF_F32, stops), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(150, stops), ThresholdLevel.Healthy)

	misordered := ThresholdStops{50, 20, 10}
	testing.expect_value(t, classify_threshold(49, misordered), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(50, misordered), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(51, misordered), ThresholdLevel.Healthy)

	// Mixed non-finite stops use their own defaults, then running maxima.
	mixed := ThresholdStops{NAN_F32, 40, INF_F32}
	testing.expect_value(t, classify_threshold(15, mixed), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(16, mixed), ThresholdLevel.Warning)
	testing.expect_value(t, classify_threshold(41, mixed), ThresholdLevel.Caution)
	testing.expect_value(t, classify_threshold(65.5, mixed), ThresholdLevel.Healthy)
	wide := ThresholdStops{-5, 200, NAN_F32}
	testing.expect_value(t, classify_threshold(0, wide), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(50, wide), ThresholdLevel.Warning)
	testing.expect_value(t, classify_threshold(100, wide), ThresholdLevel.Warning)

	// Monotone ordinal over a sweep of percentages.
	prev := ThresholdLevel.Critical
	for i in 0 ..= 10000 {
		level := classify_threshold(f32(i) / 100, stops)
		testing.expect(t, u8(level) >= u8(prev))
		prev = level
	}

	testing.expect_value(t, effective_health_percent(80, false), f32(80))
	testing.expect_value(t, effective_health_percent(80, true), f32(20))
	testing.expect_value(t, effective_health_percent(NAN_F32, true), f32(100))
	testing.expect_value(t, effective_health_percent(NAN_F32, false), f32(0))
	testing.expect_value(t, effective_health_percent(150, true), f32(0))
	testing.expect_value(t, effective_health_percent(-5, true), f32(100))
	testing.expect_value(t, effective_health_percent(150, false), f32(100))
}

@(test)
test_place_floating_tooltip_right_flip_and_clamp :: proc(t: ^testing.T) {
	bounds := Rect2{0, 0, 300, 200}
	size := Size2{80, 60}

	p_right := place_floating_tooltip(Rect2{40, 50, 20, 40}, size, bounds, 8, 6)
	testing.expect_value(t, p_right, Point2{66, 50})
	p_left := place_floating_tooltip(Rect2{240, 50, 20, 40}, size, bounds, 8, 6)
	testing.expect_value(t, p_left, Point2{154, 50})
	p_low := place_floating_tooltip(Rect2{40, 180, 20, 10}, size, bounds, 8, 6)
	testing.expect_value(t, p_low.y, f32(132))

	// Exact fit stays right; one pixel more flips.
	fit := place_floating_tooltip(Rect2{186, 50, 20, 40}, size, bounds, 8, 6)
	testing.expect_value(t, fit.x, f32(212))
	flip := place_floating_tooltip(Rect2{187, 50, 20, 40}, size, bounds, 8, 6)
	testing.expect_value(t, flip.x, f32(101))

	// Top clamp, negative origins.
	top_clamp := place_floating_tooltip(Rect2{40, 0, 20, 10}, size, bounds, 8, 6)
	testing.expect_value(t, top_clamp.y, f32(8))
	neg := place_floating_tooltip(Rect2{-80, -40, 20, 10}, size, Rect2{-100, -50, 300, 200}, 8, 6)
	testing.expect_value(t, neg, Point2{-54, -40})

	// Oversize pins to the lower limits.
	big := place_floating_tooltip(Rect2{40, 50, 20, 40}, Size2{400, 300}, bounds, 8, 6)
	testing.expect_value(t, big, Point2{8, 8})

	// Invalid fields: coordinates become zero, lengths sanitize to zero.
	inv := place_floating_tooltip(Rect2{NAN_F32, NAN_F32, NAN_F32, NAN_F32}, size, bounds, 8, 6)
	testing.expect_value(t, inv, Point2{8, 8})
	inv2 := place_floating_tooltip(Rect2{40, 50, 20, 40}, Size2{NAN_F32, -1}, bounds, NAN_F32, INF_F32)
	testing.expect_value(t, inv2, Point2{60, 50})
	inv3 := place_floating_tooltip(Rect2{40, 50, 20, 40}, size, Rect2{NAN_F32, INF_F32, NAN_F32, -3}, 8, 6)
	testing.expect_value(t, inv3, Point2{8, 8})
}

@(test)
test_tooltip_layout_fits_in_plot_and_fits_in_viewport :: proc(t: ^testing.T) {
	rw: [16]RowWidths
	rl: [16]u64
	viewport := Size2{480, 360}

	m := base_metrics(rw[:2], rl[:2])
	plot := Rect2{20, 20, 300, 200}
	anchor := Rect2{60, 40, 24, 100}
	t1 := compute_tooltip_layout(&m, anchor, plot, viewport, 8)
	testing.expect_value(t, t1.overflow_mode, TooltipOverflowMode.FitsInPlot)
	testing.expect_value(t, t1.scroll_mode, TooltipScrollMode.None)
	testing.expect(t, !t1.scroll_rows)
	testing.expect(t, !t1.rows_viewport_height.present)
	testing.expect_value(t, t1.content_size, Size2{110, 81})
	testing.expect_value(t, t1.box_size, t1.content_size)

	big := base_metrics(rw[:9], rl[:9])
	big.header_width = 160
	compact_plot := Rect2{10, 10, 120, 158}
	compact_anchor := Rect2{80, 30, 20, 100}
	t2 := compute_tooltip_layout(&big, compact_anchor, compact_plot, viewport, 8)
	testing.expect_value(t, t2.overflow_mode, TooltipOverflowMode.FitsInViewport)
	testing.expect_value(t, t2.scroll_mode, TooltipScrollMode.None)
	testing.expect(t, t2.origin.x >= 8 && t2.origin.x + t2.box_size.width <= 472)
	testing.expect(t, t2.origin.y >= 8 && t2.origin.y + t2.box_size.height <= 352)
	testing.expect_value(t, t2.content_size, Size2{180, 207})

	// Equality on both plot dimensions still fits the plot; one pixel less escapes.
	m = base_metrics(rw[:2], rl[:2])
	eq := compute_tooltip_layout(&m, anchor, Rect2{0, 0, 126, 97}, viewport, 8)
	testing.expect_value(t, eq.overflow_mode, TooltipOverflowMode.FitsInPlot)
	less := compute_tooltip_layout(&m, anchor, Rect2{0, 0, 126, 96}, viewport, 8)
	testing.expect_value(t, less.overflow_mode, TooltipOverflowMode.FitsInViewport)

	// Plot-first priority even when the plot lies outside the viewport.
	far := compute_tooltip_layout(&m, Rect2{1000, 1000, 10, 10}, Rect2{900, 900, 400, 400}, viewport, 8)
	testing.expect_value(t, far.overflow_mode, TooltipOverflowMode.FitsInPlot)
}

@(test)
test_tooltip_layout_width_induced_wrapping_rows_only_regression :: proc(t: ^testing.T) {
	rw: [16]RowWidths
	rl: [16]u64
	m := base_metrics(rw[:5], rl[:5])
	rw[2] = RowWidths{40, 96}
	rl[0], rl[1], rl[2], rl[3], rl[4] = 1, 1, 3, 1, 1

	viewport := Size2{120, 158}
	plot := rect_from_size(viewport)
	anchor := Rect2{20, 20, 16, 80}
	layout := compute_tooltip_layout(&m, anchor, plot, viewport, 8)
	testing.expect_value(t, layout.content_size.height, f32(163))
	testing.expect_value(t, layout.overflow_mode, TooltipOverflowMode.ConstrainedToViewport)
	testing.expect_value(t, layout.scroll_mode, TooltipScrollMode.RowsOnly)
	testing.expect(t, layout.scroll_rows)
	testing.expect_value(t, layout.box_size, Size2{104, 142})
	testing.expect_value(t, layout.rows_viewport_height, OptionalF32{93, true})

	// Width-only constraint: height fits so no scrolling and no rows height.
	m2 := base_metrics(rw[:2], rl[:2])
	m2.header_width = 120
	tall := Size2{120, 600}
	wo := compute_tooltip_layout(&m2, anchor, rect_from_size(tall), tall, 8)
	testing.expect_value(t, wo.overflow_mode, TooltipOverflowMode.ConstrainedToViewport)
	testing.expect_value(t, wo.scroll_mode, TooltipScrollMode.None)
	testing.expect(t, !wo.scroll_rows)
	testing.expect(t, !wo.rows_viewport_height.present)
	testing.expect_value(t, wo.box_size, Size2{104, 81})
	testing.expect_value(t, wo.content_size.width, f32(140))

	wt := tooltip_target_width(&m2, tall, 8)
	testing.expect_value(t, wt.natural_width, f32(140))
	testing.expect_value(t, wt.final_box_width, f32(104))
	testing.expect_value(t, wt.final_inner_width, f32(84))
	testing.expect(t, wt.is_width_constrained)
	wt = tooltip_target_width(&m2, Size2{500, 600}, 8)
	testing.expect(t, !wt.is_width_constrained)
	testing.expect_value(t, wt.final_box_width, f32(140))
	// Minimum inner width is one.
	wt = tooltip_target_width(&m2, Size2{0, 0}, 8)
	testing.expect_value(t, wt.final_box_width, f32(0))
	testing.expect_value(t, wt.final_inner_width, f32(1))
}

@(test)
test_tooltip_layout_pinned_overflow_whole_panel_regression :: proc(t: ^testing.T) {
	rw: [16]RowWidths
	rl: [16]u64
	m := base_metrics(rw[:2], rl[:2])
	m.header_width = 120
	m.total_lines = 8

	viewport := Size2{120, 158}
	plot := rect_from_size(viewport)
	anchor := Rect2{20, 20, 16, 80}
	layout := compute_tooltip_layout(&m, anchor, plot, viewport, 8)
	testing.expect_value(t, layout.overflow_mode, TooltipOverflowMode.ConstrainedToViewport)
	testing.expect_value(t, layout.scroll_mode, TooltipScrollMode.WholePanel)
	testing.expect(t, layout.scroll_rows)
	testing.expect_value(t, layout.box_size, Size2{104, 142})
	testing.expect_value(t, layout.rows_viewport_height, OptionalF32{126, true})

	// Exact pinned cutoff: pinned (33) + one line (14) == inner height (47).
	m = base_metrics(rw[:2], rl[:2])
	exact := compute_tooltip_layout(&m, anchor, Rect2{0, 0, 200, 79}, Size2{200, 79}, 8)
	testing.expect_value(t, exact.scroll_mode, TooltipScrollMode.RowsOnly)
	testing.expect_value(t, exact.rows_viewport_height, OptionalF32{14, true})
	short := compute_tooltip_layout(&m, anchor, Rect2{0, 0, 200, 78}, Size2{200, 78}, 8)
	testing.expect_value(t, short.scroll_mode, TooltipScrollMode.WholePanel)
	testing.expect_value(t, short.rows_viewport_height, OptionalF32{46, true})
	zero := compute_tooltip_layout(&m, anchor, Rect2{0, 0, 200, 16}, Size2{200, 16}, 8)
	testing.expect_value(t, zero.scroll_mode, TooltipScrollMode.WholePanel)
	testing.expect(t, zero.scroll_rows)
	testing.expect_value(t, zero.rows_viewport_height, OptionalF32{0, true})
}

@(test)
test_tooltip_layout_tall_12_series_rows_only_and_helpers :: proc(t: ^testing.T) {
	rw: [16]RowWidths
	rl: [16]u64
	m := base_metrics(rw[:12], rl[:12])
	viewport := Size2{120, 158}
	layout := compute_tooltip_layout(&m, Rect2{10, 10, 16, 100}, rect_from_size(viewport), viewport, 8)
	testing.expect_value(t, layout.overflow_mode, TooltipOverflowMode.ConstrainedToViewport)
	testing.expect_value(t, layout.scroll_mode, TooltipScrollMode.RowsOnly)
	testing.expect(t, layout.scroll_rows)
	testing.expect(t, layout.rows_viewport_height.present)
	testing.expect_value(t, layout.rows_viewport_height.value, f32(93))

	testing.expect(t, row_needs_vertical_stack(12, 24, 8, 60, 84))
	testing.expect(t, !row_needs_vertical_stack(12, 24, 8, 40, 84))
	testing.expect(t, !row_needs_vertical_stack(NAN_F32, -1, INF_F32, 0, 0))
	testing.expect(t, row_needs_vertical_stack(1, 0, 0, 0, NAN_F32))
	testing.expect_value(t, estimate_wrapped_lines(150, 80), u64(2))
	testing.expect_value(t, estimate_wrapped_lines(NAN_F32, 80), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(50, 0), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(80, 80), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(80.01, 80), u64(2))
	testing.expect_value(t, estimate_wrapped_lines(-1, 80), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(INF_F32, 80), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(1, INF_F32), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(1e30, 1e10), max(u64)) // ceil(1e20) saturates
	testing.expect_value(t, estimate_wrapped_lines(math.F32_MAX, 1e-30), u64(1)) // quotient overflows to +inf

	// Empty rows, mismatched counts and floors of one.
	big := Size2{1000, 1000}
	plot := rect_from_size(big)
	anchor := Rect2{10, 10, 10, 10}
	empty := base_metrics(nil, nil)
	e := compute_tooltip_layout(&empty, anchor, plot, big, 8)
	testing.expect_value(t, e.content_size.height, f32(16 + 18 + 0 + 15))

	rows3 := base_metrics(rw[:3], rl[:1])
	rows3.row_lines[0] = 5
	r3 := compute_tooltip_layout(&rows3, anchor, plot, big, 8)
	testing.expect_value(t, r3.content_size.height, f32(155))
	zeros := base_metrics(rw[:3], rl[:3])
	rl[0], rl[1], rl[2] = 0, 0, 0
	z := compute_tooltip_layout(&zeros, anchor, plot, big, 8)
	testing.expect_value(t, z.content_size.height, f32(99))
	// Extra counts are ignored.
	extra := base_metrics(rw[:3], rl[:8])
	rl[5] = 99
	x := compute_tooltip_layout(&extra, anchor, plot, big, 8)
	testing.expect_value(t, x.content_size.height, f32(99))
	// Zero header lines count as one.
	extra.header_lines = 0
	x = compute_tooltip_layout(&extra, anchor, plot, big, 8)
	testing.expect_value(t, x.content_size.height, f32(99))
	// Wrapping the 64-bit line sum wraps in release; only check in-range sums here.
	extra.row_lines[0] = 2
	x = compute_tooltip_layout(&extra, anchor, plot, big, 8)
	testing.expect_value(t, x.content_size.height, f32(113))
}

@(test)
test_resolve_tooltip_pointer_and_bridge_corridor_all_directions :: proc(t: ^testing.T) {
	plot := Rect2{0, 0, 120, 158}
	anchor := Rect2{90, 30, 20, 80}
	tooltip_right := Rect2{126, 20, 140, 120}

	bridge := tooltip_bridge_corridor(anchor, tooltip_right)
	testing.expect_value(t, left(bridge), f32(110))
	testing.expect_value(t, right(bridge), f32(126))
	testing.expect_value(t, top(bridge), f32(20))
	testing.expect_value(t, bottom(bridge), f32(140))
	testing.expect_value(t, resolve_tooltip_pointer(Point2{118, 60}, plot, anchor, tooltip_right), TooltipPointerAction.KeepTooltip)
	// Bridge beats plot at its top-left corner (inclusive, inside the plot too).
	testing.expect_value(t, resolve_tooltip_pointer(Point2{110, 20}, plot, anchor, tooltip_right), TooltipPointerAction.KeepTooltip)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{200, 80}, plot, anchor, tooltip_right), TooltipPointerAction.KeepTooltip)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{266, 140}, plot, anchor, tooltip_right), TooltipPointerAction.KeepTooltip)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{266.01, 140}, plot, anchor, tooltip_right), TooltipPointerAction.Dismiss)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{40, 80}, plot, anchor, tooltip_right), TooltipPointerAction.TrackPlot)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{300, 200}, plot, anchor, tooltip_right), TooltipPointerAction.Dismiss)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{NAN_F32, 50}, plot, anchor, tooltip_right), TooltipPointerAction.Dismiss)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{50, INF_F32}, plot, anchor, tooltip_right), TooltipPointerAction.Dismiss)
	// The anchor alone has no priority: with a disjoint plot it dismisses.
	testing.expect_value(t, resolve_tooltip_pointer(Point2{100, 60}, Rect2{500, 500, 10, 10}, anchor, tooltip_right), TooltipPointerAction.Dismiss)

	// Left, below, above.
	tooltip_left := Rect2{10, 30, 60, 80}
	testing.expect(t, contains(tooltip_bridge_corridor(anchor, tooltip_left), Point2{80, 60}))
	lc := tooltip_bridge_corridor(anchor, tooltip_left)
	testing.expect_value(t, lc, Rect2{70, 30, 20, 80})
	tooltip_below := Rect2{80, 120, 40, 50}
	testing.expect(t, contains(tooltip_bridge_corridor(anchor, tooltip_below), Point2{100, 115}))
	testing.expect_value(t, tooltip_bridge_corridor(anchor, tooltip_below), Rect2{80, 110, 40, 10})
	tooltip_above := Rect2{80, 0, 40, 20}
	testing.expect(t, contains(tooltip_bridge_corridor(anchor, tooltip_above), Point2{100, 25}))
	testing.expect_value(t, tooltip_bridge_corridor(anchor, tooltip_above), Rect2{80, 20, 40, 10})

	// Overlap, touching, diagonal (horizontal wins) and invalid bounds.
	overlapping := Rect2{95, 40, 40, 40}
	testing.expect_value(t, tooltip_bridge_corridor(anchor, overlapping), Rect2{})
	touching := Rect2{110, 30, 20, 20}
	testing.expect_value(t, tooltip_bridge_corridor(anchor, touching), Rect2{})
	touching_v := Rect2{90, 110, 20, 20}
	testing.expect_value(t, tooltip_bridge_corridor(anchor, touching_v), Rect2{})
	diagonal := Rect2{130, 120, 20, 20}
	testing.expect_value(t, tooltip_bridge_corridor(anchor, diagonal), Rect2{110, 30, 20, 110})
	testing.expect_value(t, tooltip_bridge_corridor(anchor, Rect2{200, 0, 0, 10}), Rect2{})
	testing.expect_value(t, tooltip_bridge_corridor(Rect2{NAN_F32, 0, 10, 10}, tooltip_right), Rect2{})
	testing.expect_value(t, tooltip_bridge_corridor(anchor, Rect2{0, 0, -1, 10}), Rect2{})
}

// ---------------------------------------------------------------------------
// Storage lifetime, allocation counts, failure cleanup

dense_corpus :: proc(rows: [][]f64, flat: []f64, per_row: int) {
	for i in 0 ..< len(rows) {
		rows[i] = flat[i * per_row:(i + 1) * per_row]
		for j in 0 ..< per_row {
			flat[i * per_row + j] = f64((i * 7 + j * 13) % 50) + 0.5
		}
	}
}

@(test)
test_storage_reuse_has_no_allocation_growth :: proc(t: ^testing.T) {
	guard: mem.Tracking_Allocator
	s: Storage
	init_storage(&s, begin_guard(&guard))
	defer end_guard(t, &guard)
	defer destroy_storage(&s)

	flat := make([]f64, 300 * 6)
	rows := make([][]f64, 300)
	defer delete(flat)
	defer delete(rows)
	dense_corpus(rows, flat, 6)

	plot := Rect2{0, 0, 600, 200}
	params := default_stacked_bar_layout_params()
	layout, st := compute_stacked_bar_layout(rows, nil, plot, params, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(layout.columns), 300)
	testing.expect_value(t, len(layout.columns[299].segments), 6)

	centers := make([]f32, 300)
	widths := make([]f32, 300)
	defer delete(centers)
	defer delete(widths)
	for i in 0 ..< 300 {
		centers[i] = f32(i) * 2 + 1
		widths[i] = 3
	}
	labels, lst := compute_x_axis_labels(centers, widths, 0, 600, 1, &s)
	testing.expect_value(t, lst, Status.Ok)
	// The left clamp skips centers 3 and 5. The right clamp rejects 599.
	testing.expect_value(t, len(labels), 149)
	testing.expect_value(t, labels[1].bucket_index, 3)
	testing.expect_value(t, labels[148].bucket_index, 297)

	warm := guard.total_allocation_count
	for _ in 0 ..< 50 {
		layout, st = compute_stacked_bar_layout(rows, nil, plot, params, &s)
		labels, lst = compute_x_axis_labels(centers, widths, 0, 600, 1, &s)
	}
	testing.expect_value(t, guard.total_allocation_count, warm)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, lst, Status.Ok)

	// Labels survive a layout call (separate array).
	first_label := labels[0]
	layout, st = compute_stacked_bar_layout(rows, nil, plot, params, &s)
	testing.expect_value(t, labels[0], first_label)
}

@(test)
test_allocation_failure_cleans_up_and_owner_stays_reusable :: proc(t: ^testing.T) {
	flat := make([]f64, 40 * 4)
	rows := make([][]f64, 40)
	defer delete(flat)
	defer delete(rows)
	dense_corpus(rows, flat, 4)
	plot := Rect2{0, 0, 400, 100}
	params := default_stacked_bar_layout_params()

	for allowed in 0 ..< 6 {
		guard: mem.Tracking_Allocator
		fa := Fail_Alloc {
			backing = begin_guard(&guard),
			allowed = allowed,
		}
		s: Storage
		init_storage(&s, runtime.Allocator{procedure = fail_alloc_proc, data = &fa})

		layout, st := compute_stacked_bar_layout(rows, nil, plot, params, &s)
		if st != .Ok {
			testing.expect_value(t, st, Status.Allocation_Failed)
			testing.expect_value(t, len(layout.columns), 0)
			testing.expect_value(t, len(layout.gridlines), 0)
			testing.expect_value(t, len(layout.scale.ticks), 0)
		} else {
			testing.expect_value(t, len(layout.columns), 40)
		}

		// The owner recovers once allocation succeeds.
		fa.allowed = 1 << 20
		layout, st = compute_stacked_bar_layout(rows, nil, plot, params, &s)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, len(layout.columns), 40)

		centers := [3]f32{10, 50, 90}
		widths := [3]f32{10, 10, 10}
		fa.allowed = fa.seen
		out, lst := compute_x_axis_labels(centers[:], widths[:], 0, 100, 0, &s)
		testing.expect_value(t, lst, Status.Allocation_Failed)
		testing.expect_value(t, len(out), 0)
		fa.allowed = 1 << 20
		out, lst = compute_x_axis_labels(centers[:], widths[:], 0, 100, 0, &s)
		testing.expect_value(t, lst, Status.Ok)
		testing.expect_value(t, len(out), 3)

		destroy_storage(&s)
		end_guard(t, &guard)
	}
}

@(test)
test_independent_owners_do_not_alias :: proc(t: ^testing.T) {
	a_guard, b_guard: mem.Tracking_Allocator
	a, b: Storage
	init_storage(&a, begin_guard(&a_guard))
	init_storage(&b, begin_guard(&b_guard))
	defer end_guard(t, &a_guard)
	defer end_guard(t, &b_guard)
	defer destroy_storage(&a)
	defer destroy_storage(&b)

	plot := Rect2{0, 0, 100, 100}
	row_a := []f64{1, 2}
	row_b := []f64{40, 50}
	la, sa := compute_stacked_bar_layout([][]f64{row_a}, nil, plot, default_stacked_bar_layout_params(), &a)
	lb, sb := compute_stacked_bar_layout([][]f64{row_b}, nil, plot, default_stacked_bar_layout_params(), &b)
	testing.expect_value(t, sa, Status.Ok)
	testing.expect_value(t, sb, Status.Ok)
	testing.expect_value(t, la.columns[0].total, 3.0)
	testing.expect_value(t, lb.columns[0].total, 90.0)
	testing.expect(t, raw_data(la.columns) != raw_data(lb.columns))
}

// ---------------------------------------------------------------------------
// Speed measurements (informational; results consumed and sizes logged)

@(test)
test_speed_layout_labels_hits_and_tooltips :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)

	nb :: 2000
	ns :: 8
	flat := make([]f64, nb * ns)
	rows := make([][]f64, nb)
	defer delete(flat)
	defer delete(rows)
	dense_corpus(rows, flat, ns)
	plot := Rect2{0, 0, 4000, 300}
	params := default_stacked_bar_layout_params()
	sink: f64

	start := time.tick_now()
	layout: StackedBarLayout
	st: Status
	for _ in 0 ..< 100 {
		layout, st = compute_stacked_bar_layout(rows, nil, plot, params, &s)
		sink += layout.columns[nb - 1].total
	}
	layout_ms := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(layout.columns), nb)

	hits := 0
	start = time.tick_now()
	for i in 0 ..< 10000 {
		_, ok := hit_test_bar_column(&layout, Point2{plot.width - 0.5 - f32(i % 2), 100})
		if ok {
			hits += 1
		}
	}
	hit_ms := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))
	testing.expect_value(t, hits, 10000)

	centers := make([]f32, nb)
	widths := make([]f32, nb)
	defer delete(centers)
	defer delete(widths)
	for i in 0 ..< nb {
		centers[i] = f32(i) * 2 + 1
		widths[i] = 1.5
	}
	start = time.tick_now()
	count := 0
	for _ in 0 ..< 100 {
		labels, _ := compute_x_axis_labels(centers, widths, 0, 4000, 0.25, &s)
		count += len(labels)
	}
	label_ms := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))

	trw := make([]RowWidths, 10000)
	trl := make([]u64, 10000)
	defer delete(trw)
	defer delete(trl)
	m := base_metrics(trw, trl)
	start = time.tick_now()
	acc: f32
	for _ in 0 ..< 100 {
		tl := compute_tooltip_layout(&m, Rect2{10, 10, 10, 10}, Rect2{0, 0, 480, 360}, Size2{480, 360}, 8)
		acc += tl.content_size.height
	}
	tip_ms := time.duration_milliseconds(time.tick_diff(start, time.tick_now()))

	fmt.printfln(
		"speed: layout 100x(%d buckets x %d series)=%.2fms (sizes: cols=%d segs=%d), 10000 last-slot hits=%.3fms, labels 100x%d=%.2fms (kept %d), tooltip 100x%d rows=%.3fms (sink %.1f %.1f)",
		nb,
		ns,
		layout_ms,
		len(s.columns),
		len(s.segments),
		hit_ms,
		nb,
		label_ms,
		count,
		len(trw),
		tip_ms,
		sink,
		acc,
	)
}
