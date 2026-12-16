#+test
package video_pass_decisions

import "core:testing"

@(test)
serial_reservation_exhaustion :: proc(t: ^testing.T) {
	value: u64
	serial, ok := next_serial(&value)
	testing.expect(t, ok)
	testing.expect_value(t, serial, u64(1))
	value = max(u64) - 1
	serial, ok = next_serial(&value)
	testing.expect(t, ok)
	testing.expect_value(t, serial, max(u64))
	serial, ok = next_serial(&value)
	testing.expect(t, !ok)
	testing.expect_value(t, serial, u64(0))
	testing.expect_value(t, value, max(u64))
	_, ok = next_serial(nil)
	testing.expect(t, !ok)
}
