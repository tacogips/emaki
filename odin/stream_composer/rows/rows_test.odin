#+test
package rows

import "core:strings"
import "core:testing"

@(test)
test_boundaries :: proc(t: ^testing.T) {
 text := strings.repeat("a", 256, context.allocator)
 defer delete(text)
 suffixes := [3]string{"\n", "b", "猫"}
 for suffix in suffixes {
  input := strings.concatenate({text, suffix}, context.allocator)
  defer delete(input)
  it, ok := init(input)
  testing.expect(t, ok)
  first, more := next(&it)
  testing.expect(t, more && first.start == 0 && first.end == 256 && first.lf == (suffix == "\n"))
  second, more2 := next(&it)
  testing.expect(t, more2 && second.start == (257 if suffix == "\n" else 256) && second.end == len(input) && !second.lf)
  _, more3 := next(&it)
  testing.expect(t, !more3)
 }
}

@(test)
test_empty_crlf_and_invalid :: proc(t: ^testing.T) {
 it, ok := init("\r\n")
 testing.expect(t, ok)
 row, more := next(&it)
 testing.expect(t, more && row.start == 0 && row.end == 1 && row.lf)
 row, more = next(&it)
 testing.expect(t, more && row.start == 2 && row.end == 2 && !row.lf)
 empty, valid := init("")
 row, more = next(&empty)
 testing.expect(t, valid && more && row.start == 0 && row.end == 0 && !row.lf)
 invalid := [1]u8{0xff}
 _, valid = init(string(invalid[:]))
 testing.expect(t, !valid)
}
