#+test
package emaki_hop_session

import "core:strings"
import "core:testing"
import "core:unicode/utf8"

@(test)
label_runs :: proc(t: ^testing.T) {
	testing.expect_value(t, label_run(""), 0)
	testing.expect_value(t, label_run("jjja"), 3)
	testing.expect_value(t, label_run("a"), 1)
	testing.expect_value(t, label_run("ééa"), 4)
	suffix: [200]rune
	for &scalar in suffix {scalar = 'é'}
	buf, copied: [16]u8
	for n in 0 ..= len(suffix) {
		written := label_write(buf[:], suffix[:n])
		value := string(buf[:written])
		testing.expect(t, utf8.valid_string(value))
		testing.expect_value(t, strings.has_suffix(value, LABEL_MORE), n > 8)
		encoded := strings.repeat("é", n, context.temp_allocator)
		size := label_copy(copied[:], encoded)
		testing.expect_value(t, string(copied[:size]), value)
	}
}
