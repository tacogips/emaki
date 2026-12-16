#+test
package avfoundation

import "core:testing"
import mp ".."

@(test)
test_active_bounds :: proc(t: ^testing.T) {
	o, n, e := active_bounds(2, 2, 1, 2, 1, 1, 24, 60)
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, o, u64(28))
	testing.expect_value(t, n, u64(32))
	_, _, short := active_bounds(2, 2, 1, 2, 1, 1, 24, 59)
	testing.expect_value(t, short, mp.Error.Truncated)
	_, _, pitch := active_bounds(2, 2, 1, 2, 1, 1, 19, 100)
	testing.expect_value(t, pitch, mp.Error.Metadata)
	_, _, overflow := active_bounds(2, 2, max(u64), 1, 0, 0, 24, 100)
	testing.expect_value(t, overflow, mp.Error.Overflow)
}

// Enumerate active bytes independently of the helper's span calculation.
@(test)
test_active_bounds_enumerated :: proc(t: ^testing.T) {
	for w: u32 = 1; w <= 3; w += 1 {
		for h: u32 = 1; h <= 3; h += 1 {
			for left: u64 = 0; left <= 2; left += 1 {
				for right: u64 = 0; right <= 2; right += 1 {
					for top: u64 = 0; top <= 2; top += 1 {
						for pitch: u64 = 0; pitch <= 32; pitch += 1 {
							for size: u64 = 0; size <= 64; size += 1 {
								offset, span, err := active_bounds(w, h, left, right, top, 1, pitch, size)
								expected := mp.Error.None
								if pitch < 4*(left+u64(w)+right) {
									expected = .Metadata
								} else {
									for y: u64 = 0; y < u64(h); y += 1 {
										for x: u64 = 0; x < u64(w); x += 1 {
											for byte: u64 = 0; byte < 4; byte += 1 {
												if (top+y)*pitch+4*(left+x)+byte >= size { expected = .Truncated }
											}
										}
									}
								}
								testing.expect_value(t, err, expected)
								if err == .None {
									testing.expect_value(t, offset, top*pitch+4*left)
									testing.expect_value(t, offset+span-1, (top+u64(h)-1)*pitch+4*(left+u64(w))-1)
								}
							}
						}
					}
				}
			}
		}
	}
}

// Boundary cases distinguish invalid dimensions, signed indexing overflow, and
// the exact last accessible byte without allocating a native pixel buffer.
@(test)
test_active_bounds_integer_boundaries :: proc(t: ^testing.T) {
	_, _, e := active_bounds(0, 1, 0, 0, 0, 0, 4, 4)
	testing.expect_value(t, e, mp.Error.Metadata)
	_, _, e = active_bounds(1, 0, 0, 0, 0, 0, 4, 4)
	testing.expect_value(t, e, mp.Error.Metadata)
	_, _, e = active_bounds(1, 1, 0, 0, 0, 0, u64(max(int))+1, 4)
	testing.expect_value(t, e, mp.Error.Overflow)
	_, _, e = active_bounds(1, 1, 0, 0, 0, 0, 4, u64(max(int))+1)
	testing.expect_value(t, e, mp.Error.Overflow)
	_, _, e = active_bounds(1, 1, 0, u64(max(int)), 0, 0, 4, 4)
	testing.expect_value(t, e, mp.Error.Overflow)
	_, _, e = active_bounds(1, 1, 0, 0, u64(max(int)), 0, 4, 4)
	testing.expect_value(t, e, mp.Error.Overflow)
	offset, span, exact := active_bounds(1, 1, 1, 0, 1, 0, 8, 16)
	testing.expect_value(t, exact, mp.Error.None)
	testing.expect_value(t, offset, u64(12))
	testing.expect_value(t, span, u64(4))
	_, _, e = active_bounds(1, 1, 1, 0, 1, 0, 8, 15)
	testing.expect_value(t, e, mp.Error.Truncated)
}

// Large offsets and spans must be rejected before conversion to a slice index.
// Also check that rejected layouts never return usable-looking bounds.
@(test)
test_active_bounds_large_intermediates :: proc(t: ^testing.T) {
	limit := u64(max(int))
	cases := [4]struct {
		w, h: u32,
		left, right, top, bottom, pitch, size: u64,
		expected: mp.Error,
	}{
		{1, 1, 0, 0, 2, 0, limit, limit, .Truncated},
		{1, 3, 0, 0, 0, 0, limit, limit, .Truncated},
		{1, 1, 0, 0, 0, limit, 4, 4, .Overflow},
		{1, 1, 0, 0, 0, 0, 3, limit, .Metadata},
	}
	for c in cases {
		offset, span, err := active_bounds(c.w, c.h, c.left, c.right, c.top, c.bottom, c.pitch, c.size)
		testing.expect_value(t, err, c.expected)
		testing.expect_value(t, offset, u64(0))
		testing.expect_value(t, span, u64(0))
	}
}
