#+test
package page

import "core:testing"

@(test)
straight_rgba_all_byte_pairs :: proc(t: ^testing.T) {
	// Independent rounding oracle from straight_nearest. Each channel
	// traverses all byte values in a different order.
	row: [256 * 4]u8
	for alpha in 0 ..< 256 {
		for p in 0 ..< 256 {
			i := 4 * p
			row[i], row[i + 1], row[i + 2], row[i + 3] = u8(p), u8(255 - p), u8(p ~ 85), u8(alpha)
		}
		input := row
		testing.expect(t, unpremultiply_rgba8(row[:]))
		for byte, i in input {
			want := int(byte)
			if i % 4 != 3 {
				want = 0
				if alpha != 0 {
					n := int(byte) * 255
					want = min(255, n / alpha + int(2 * (n % alpha) >= alpha))
				}
			}
			if int(row[i]) != want {
				testing.expectf(t, false, "channel %d at alpha %d input %d got %d want %d", i % 4, alpha, byte, row[i], want)
				return
			}
		}
	}
}

@(test)
straight_rgba_rejects_partial_pixels_atomically :: proc(t: ^testing.T) {
	data := [?]u8{17, 4, 2, 63, 9, 8, 7}
	before := data
	testing.expect(t, unpremultiply_rgba8(data[:0]))
	for n in 5 ..= 7 {
		testing.expect(t, !unpremultiply_rgba8(data[:n]))
		testing.expect(t, data == before)
	}
}
