#+test
package emaki_draw_gate

import "core:testing"

@(test)
permanent_refusal_is_paced :: proc(t: ^testing.T) {
	g: Gate
	refuse(&g, 0)
	expected := [?]u64{100, 300, 700, 1500, 3100, 6300, 9500}
	index := 0
	for now := u64(0); now <= 10000; now += 20 {
		if now % 100 == 0 && due(&g, now) {
			if !testing.expect(t, index < len(expected), "extra retry") {return}
			testing.expect_value(t, now, expected[index])
			index += 1
			testing.expect(t, !due(&g, now))
			refuse(&g, now)
		} else {
			testing.expect(t, !due(&g, now))
		}
	}
	testing.expect_value(t, index, len(expected))
	clear(&g)
	refuse(&g, max(u64) - 1)
	testing.expect_value(t, g.at, max(u64))
	clear(&g)
	refuse(&g, 200)
	refuse(&g, 220)
	postpone(&g, 230)
	testing.expect_value(t, g.at, u64(300))
	testing.expect(t, due(&g, 300))
	postpone(&g, 350)
	testing.expect_value(t, g.strikes, u8(1))
	testing.expect(t, !due(&g, 449))
	testing.expect(t, due(&g, 450))
}
