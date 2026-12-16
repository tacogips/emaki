#+test
package media_playback

import "core:testing"
import "../rich"

@(test)
test_grid_saturates :: proc(t: ^testing.T) {
	v, e := grid_ms(10, 10)
	testing.expect_value(t, v, u64(1000))
	testing.expect_value(t, e, Error.None)
	v, e = grid_ms(1, 3)
	testing.expect_value(t, v, u64(333))
	v, e = grid_ms(max(u64), 1)
	testing.expect_value(t, v, max(u64))
	testing.expect_value(t, e, Error.None)
	v, e = grid_ms(max(u64), max(u32))
	testing.expect_value(t, v, u64(u128(max(u64)) * 1000 / u128(max(u32))))
	v, e = grid_ms(0, 30)
	testing.expect_value(t, v, u64(0))
	_, e = grid_ms(5, 0)
	testing.expect_value(t, e, Error.Metadata)
	testing.expect_value(t, resolution_ms(10), u64(100))
	testing.expect_value(t, resolution_ms(3), u64(334))
	testing.expect_value(t, resolution_ms(0), u64(0))
}

@(test)
test_next_slot_max :: proc(t: ^testing.T) {
	n, e := next_slot(0)
	testing.expect_value(t, n, u64(1))
	testing.expect_value(t, e, Error.None)
	n, e = next_slot(max(u64) - 1)
	testing.expect_value(t, n, max(u64))
	testing.expect_value(t, e, Error.None)
	_, e = next_slot(max(u64))
	testing.expect_value(t, e, Error.Overflow)
}

@(test)
test_layout_limits :: proc(t: ^testing.T) {
	_, _, e := layout(0, 1)
	testing.expect_value(t, e, Error.Metadata)
	_, _, e = layout(1, 0)
	testing.expect_value(t, e, Error.Metadata)
	row, total: int
	row, total, e = layout(4, 2)
	testing.expect_value(t, row, 16)
	testing.expect_value(t, total, 32)
	testing.expect_value(t, e, Error.None)
	row, total, e = layout(4096, 4096)
	testing.expect_value(t, total, FRAME_LIMIT)
	testing.expect_value(t, e, Error.None)
	_, _, e = layout(4096, 4097)
	testing.expect_value(t, e, Error.Overflow)
	_, _, e = layout(max(u32), max(u32))
	testing.expect_value(t, e, Error.Overflow)
}

@(test)
test_native_layout :: proc(t: ^testing.T) {
	// w=2 h=3 stride=16: need = 2*16 + 8 = 40
	testing.expect_value(t, native_layout(2, 3, 16, 40), Error.None)
	testing.expect_value(t, native_layout(2, 3, 16, 39), Error.Truncated)
	testing.expect_value(t, native_layout(2, 3, 7, 1000), Error.Metadata)
	testing.expect_value(t, native_layout(2, 3, 8, 8 * 3), Error.None)
	testing.expect_value(t, native_layout(0, 3, 8, 100), Error.Metadata)
	testing.expect_value(t, native_layout(1, 0, 8, 100), Error.Metadata)
	// products that overflow u64 must still be rejected, not wrapped
	testing.expect_value(t, native_layout(1, 1 << 40, max(u64), max(u64)), Error.Truncated)
	testing.expect_value(t, native_layout(u64(max(u32)), 2, max(u64), max(u64)), Error.Truncated)
	testing.expect_value(t, native_layout(1, 1, 4, 4), Error.None)
}

@(test)
test_present_decision_boundaries :: proc(t: ^testing.T) {
	testing.expect_value(t, present_decision(99, 100, 0, 100, false), Decision.Wait)
	testing.expect_value(t, present_decision(100, 100, 0, 100, false), Decision.Show)
	testing.expect_value(t, present_decision(200, 100, 0, 100, false), Decision.Show)
	testing.expect_value(t, present_decision(201, 100, 0, 100, false), Decision.Lookahead)
	testing.expect_value(t, present_decision(667, 333, 0, 334, false), Decision.Show)
	testing.expect_value(t, present_decision(668, 333, 0, 334, false), Decision.Lookahead)
	testing.expect_value(t, present_decision(100000, 333, 0, 334, true), Decision.Show)
	testing.expect_value(t, present_decision(0, 100, 100, 100, false), Decision.Show)
	// pts below origin saturates due to zero
	testing.expect_value(t, present_decision(5, 10, 50, 100, false), Decision.Show)
	testing.expect_value(t, present_decision(max(u64), 0, 0, 100, false), Decision.Lookahead)
	testing.expect_value(t, present_decision(max(u64), 0, 0, 100, true), Decision.Show)
}

@(test)
test_drop_if_newer :: proc(t: ^testing.T) {
	testing.expect(t, drop_if_newer(.Frame, true))
	testing.expect(t, !drop_if_newer(.Frame, false))
	testing.expect(t, !drop_if_newer(.EOF, true))
	testing.expect(t, !drop_if_newer(.Failure, true))
	testing.expect(t, !drop_if_newer(.Cancelled, true))
	testing.expect(t, !drop_if_newer(.Invalid, true))
}

@(test)
test_rust_last_slot_estimates :: proc(t: ^testing.T) {
	p: rich.Media_Playback
	rich.playback_init(&p)
	defer rich.playback_destroy(&p)
	cases := [?][3]u64{{1000, 10, 9}, {1001, 10, 10}, {0, 10, 0}, {1, 30, 0}, {2200, 10, 21}}
	for c in cases {
		rich.loaded(&p, c[0], u32(c[1]))
		testing.expect_value(t, p.last_slot, c[2])
		testing.expect_value(t, estimate_last_slot(c[0], u32(c[1])), c[2])
	}
	rich.loaded(&p, max(u64), max(u32))
	testing.expect_value(t, p.last_slot, max(u64))
	testing.expect_value(t, estimate_last_slot(max(u64), max(u32)), max(u64))
}

@(test)
test_seek_slots :: proc(t: ^testing.T) {
	p: rich.Media_Playback
	rich.playback_init(&p)
	defer rich.playback_destroy(&p)
	rich.loaded(&p, 1000, 10)
	cases := [?][2]u64{{500, 5}, {550, 5}, {5000, 9}, {0, 0}, {999, 9}}
	for c in cases {
		testing.expect_value(t, rich.seek(&p, c[0]), c[1])
		testing.expect_value(t, seek_slot(c[0], 10, 9), c[1])
	}
	testing.expect_value(t, position_ms_of(5, 10), u64(500))
	testing.expect_value(t, position_ms_of(max(u64), 1), max(u64))
	testing.expect_value(t, position_ms_of(7, 0), u64(0))
	p.position_slot = 5
	testing.expect_value(t, rich.position_ms(&p), position_ms_of(5, 10))
}
