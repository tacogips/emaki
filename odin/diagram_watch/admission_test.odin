#+test
package emaki_diagram_watch

// Pure arithmetic and the quota allocator. The expected values are the ones Watch.lean proves
// for the abstract predicates (zero, exact boundaries, one over, integer maxima).

import "core:mem"
import "core:testing"

@(test)
within_has_no_overflow_at_the_extremes :: proc(t: ^testing.T) {
	m := max(u64)
	testing.expect(t, within(0, 0, 0))
	testing.expect(t, within(0, 10, 10))
	testing.expect(t, !within(0, 10, 11))
	testing.expect(t, within(10, 10, 0))
	testing.expect(t, !within(11, 10, 0)) // already over the limit
	testing.expect(t, within(m, m, 0))
	testing.expect(t, !within(m, m, 1)) // used + 1 would wrap to zero
	testing.expect(t, !within(m - 1, m, 2))
	testing.expect(t, within(m - 1, m, 1))
	testing.expect(t, within(0, m, m))
}

@(test)
size_admission_checks_sign_per_file_and_aggregate :: proc(t: ^testing.T) {
	testing.expect(t, size_admit(0, 0, 8, 16))
	testing.expect(t, size_admit(8, 0, 8, 16))
	testing.expect(t, !size_admit(9, 0, 8, 16)) // one over the per-file limit
	testing.expect(t, !size_admit(-1, 0, 8, 16))
	testing.expect(t, !size_admit(min(i64), 0, 8, 16))
	testing.expect(t, !size_admit(max(i64), 0, 8, 16))
	testing.expect(t, size_admit(8, 8, 8, 16)) // exact aggregate
	testing.expect(t, !size_admit(8, 9, 8, 16)) // aggregate minus one
	testing.expect(t, !size_admit(1, 17, 8, 16)) // already beyond the aggregate
	testing.expect(t, !size_admit(1, max(u64), max(u64), max(u64)))
}

@(test)
successor_and_elapsed_time_never_wrap :: proc(t: ^testing.T) {
	v, ok := succ(0)
	testing.expect(t, ok && v == 1)
	v, ok = succ(max(u64) - 1)
	testing.expect(t, ok && v == max(u64))
	v, ok = succ(max(u64))
	testing.expect(t, !ok && v == max(u64))

	iv := POLL_INTERVAL_NS
	testing.expect(t, !elapsed_due(100, 100 + iv - 1, iv))
	testing.expect(t, elapsed_due(100, 100 + iv, iv))
	testing.expect(t, !elapsed_due(100, 99, iv)) // backward sample
	testing.expect(t, !elapsed_due(max(u64) - 10, 5, iv)) // wrapped clock is not a long wait
	testing.expect(t, elapsed_due(0, max(u64), iv))
	testing.expect(t, elapsed_due(7, 7, 0))
	testing.expect(t, !elapsed_due(8, 7, 0))
}

@(test)
charge_covers_header_padding_and_rejects_bad_alignment :: proc(t: ^testing.T) {
	c, pad, ok := charge_for(0, 8)
	testing.expect(t, ok && pad == BLOCK_HEADER && c == BLOCK_HEADER)
	c, pad, ok = charge_for(10, 32)
	testing.expect(t, ok && pad == 32 && c == 42)
	for a in 1 ..= int(MAX_ALIGN) {
		if u64(a) & (u64(a) - 1) != 0 {continue}
		c, pad, ok = charge_for(5, a)
		testing.expect(t, ok)
		// pad <= header + (align - 1): both checked sums of the design cover the worst case
		testing.expect(t, pad <= BLOCK_HEADER + u64(a - 1))
		testing.expect(t, c == pad + 5)
	}
	_, _, ok = charge_for(1, 0)
	testing.expect(t, !ok)
	_, _, ok = charge_for(1, 3)
	testing.expect(t, !ok)
	_, _, ok = charge_for(1, 8192)
	testing.expect(t, !ok)
	_, _, ok = charge_for(-1, 8)
	testing.expect(t, !ok)
	_, _, ok = charge_for(max(int), 8) // header + size would exceed the allocator length
	testing.expect(t, !ok)
	_, _, ok = charge_for(max(int) - int(BLOCK_HEADER), 8)
	testing.expect(t, ok)
}

@(test)
quota_charges_before_allocating_and_refunds_exactly :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	q: Quota
	quota_init(&q, mem.tracking_allocator(&track), 100)
	a := quota_allocator(&q)

	p, err := make([]u8, 40, a)
	testing.expect(t, err == nil)
	testing.expect_value(t, q.used, u64(56)) // 16 padding + 40
	testing.expect_value(t, q.live, 1)
	_, err2 := make([]u8, 40, a)
	testing.expect(t, err2 != nil) // 56 + 56 > 100
	testing.expect_value(t, q.used, u64(56)) // a refusal charges nothing
	testing.expect_value(t, q.denied, 1)
	testing.expect_value(t, len(track.allocation_map), 1)

	// Exact quota: 44 + 16 = 60 would make 116; 28 + 16 = 44 makes exactly 100.
	exact, err3 := make([]u8, 28, a)
	testing.expect(t, err3 == nil)
	testing.expect_value(t, q.used, u64(100))
	_, err4 := make([]u8, 1, a) // one byte over
	testing.expect(t, err4 != nil)
	delete(exact, a)
	testing.expect_value(t, q.used, u64(56))
	delete(p, a)
	testing.expect_value(t, q.used, u64(0))
	testing.expect_value(t, q.live, 0)
	testing.expect_value(t, q.underflow, 0)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
quota_resize_is_admitted_at_peak_and_preserves_the_old_block_on_failure :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	q: Quota
	quota_init(&q, mem.tracking_allocator(&track), 120)
	a := quota_allocator(&q)

	p, _ := make([]u8, 40, a)
	for i in 0 ..< len(p) {
		p[i] = u8(i)
	}
	// Growing to 60 needs 76 more while the old 56 stays live: 56 + 76 = 132 > 120.
	np, rerr := mem.resize(raw_data(p), 40, 60, 1, a)
	testing.expect(t, rerr != nil && np == nil)
	testing.expect_value(t, q.used, u64(56)) // the old charge stays
	testing.expect_value(t, p[39], u8(39)) // the old bytes are intact
	// Growing to 50 fits at peak (56 + 66 = 122)? no: 122 > 120. Shrinking to 20 fits.
	np, rerr = mem.resize(raw_data(p), 40, 20, 1, a)
	testing.expect(t, rerr == nil && np != nil)
	testing.expect_value(t, q.used, u64(36)) // old charge released once after the copy
	bytes := mem.byte_slice(np, 20)
	testing.expect_value(t, bytes[19], u8(19))
	mem.free(np, a)
	testing.expect_value(t, q.used, u64(0))
	testing.expect_value(t, q.live, 0)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
quota_fault_injection_fails_exactly_the_requested_attempt :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	q: Quota
	quota_init(&q, mem.tracking_allocator(&track), QUOTA_BYTES)
	q.fail_at = 2
	a := quota_allocator(&q)
	first, e1 := make([]u8, 8, a)
	testing.expect(t, e1 == nil)
	_, e2 := make([]u8, 8, a)
	testing.expect(t, e2 != nil)
	third, e3 := make([]u8, 8, a)
	testing.expect(t, e3 == nil)
	delete(first, a)
	delete(third, a)
	testing.expect_value(t, q.used, u64(0))
	testing.expect_value(t, len(track.allocation_map), 0)
}
