#+test
package rows

import "core:strings"
import "core:testing"

// The 256-byte limit is measured in source bytes, without splitting a scalar.
@(test)
test_multibyte_boundary_and_separators :: proc(t: ^testing.T) {
 prefix := strings.repeat("a", 255, context.allocator)
 defer delete(prefix)
 text := strings.concatenate({prefix, "猫\n\n"}, context.allocator)
 defer delete(text)
 it, ok := init(text)
 testing.expect(t, ok)
 expected := [4]Row{{0, 255, false}, {255, 258, true}, {259, 259, true}, {260, 260, false}}
 for want in expected {
  got, more := next(&it)
  testing.expect(t, more && got == want)
 }
 _, more := next(&it)
 testing.expect(t, !more)
 _, more = next(&it)
 testing.expect(t, !more)
}

collect :: proc(user: rawptr, row: Row) {
 rows := cast(^[dynamic]Row)user
 append(rows, row)
}

@(test)
test_incremental_every_scalar_split :: proc(t: ^testing.T) {
 prefix := strings.repeat("a", 255, context.allocator)
 defer delete(prefix)
 text := strings.concatenate({prefix, "猫\r\n\n", prefix, "xy"}, context.allocator)
 defer delete(text)
 expected := [6]Row{{0, 255, false}, {255, 259, true}, {260, 260, true}, {261, 517, false}, {517, 518, false}, {}}
 // The final sentinel is not a row; explicit count makes the expected ranges clear.
 for split in 0..=len(text) {
  if split < len(text) && (text[split] & 0xc0) == 0x80 { continue }
  cursor: Incremental
  got: [dynamic]Row
  testing.expect(t, feed(&cursor, text[:split], collect, &got))
  testing.expect(t, feed(&cursor, text[split:], collect, &got))
  append(&got, tail(cursor))
  testing.expect(t, len(got) == 5)
  if len(got) == 5 {
   for i in 0..<5 { testing.expect(t, got[i] == expected[i]) }
  }
  delete(got)
 }
}

@(test)
test_incremental_rejection_is_atomic :: proc(t: ^testing.T) {
 cursor := Incremental{7, 9}
 got: [dynamic]Row
 defer delete(got)
 invalid := [1]u8{0xff}
 testing.expect(t, !feed(&cursor, string(invalid[:]), collect, &got))
 testing.expect(t, cursor == Incremental{7, 9} && len(got) == 0)
 cursor = Incremental{max(int), max(int)}
 testing.expect(t, !feed(&cursor, "x", collect, &got))
 testing.expect(t, cursor == Incremental{max(int), max(int)} && len(got) == 0)
}

@(test)
test_incremental_full_row_waits_for_separator :: proc(t: ^testing.T) {
 text := strings.repeat("x", 256, context.allocator)
 defer delete(text)
 cursor: Incremental
 got: [dynamic]Row
 defer delete(got)
 testing.expect(t, feed(&cursor, text, collect, &got))
 testing.expect(t, len(got) == 0 && tail(cursor) == Row{0, 256, false})
 testing.expect(t, feed(&cursor, "\n", collect, &got))
 testing.expect(t, len(got) == 1)
 if len(got) == 1 { testing.expect(t, got[0] == Row{0, 256, true}) }
 testing.expect(t, tail(cursor) == Row{257, 257, false})
}

@(test)
test_incremental_rejects_invalid_suffix_before_emitting :: proc(t: ^testing.T) {
 cursor := Incremental{0, 0}
 got: [dynamic]Row
 defer delete(got)
 bytes := [4]u8{'a', '\n', 'b', 0xff}
 testing.expect(t, !feed(&cursor, string(bytes[:]), collect, &got))
 testing.expect(t, cursor == Incremental{0, 0} && len(got) == 0)
 testing.expect(t, !feed(&cursor, "a\n", nil, &got))
 testing.expect(t, cursor == Incremental{0, 0} && len(got) == 0)
 testing.expect(t, feed(&cursor, "", collect, &got))
 testing.expect(t, cursor == Incremental{0, 0} && len(got) == 0)
}

@(test)
test_incremental_offset_limit_preserves_emissions :: proc(t: ^testing.T) {
 cursor := Incremental{max(int) - 2, max(int) - 2}
 got: [dynamic]Row
 defer delete(got)
 testing.expect(t, feed(&cursor, "a\n", collect, &got))
 testing.expect(t, len(got) == 1)
 if len(got) == 1 { testing.expect(t, got[0] == Row{max(int) - 2, max(int) - 1, true}) }
 testing.expect(t, cursor == Incremental{max(int), max(int)})
 testing.expect(t, !feed(&cursor, "\n", collect, &got))
 testing.expect(t, cursor == Incremental{max(int), max(int)} && len(got) == 1)
}

@(test)
test_incremental_rejects_invalid_cursor :: proc(t: ^testing.T) {
 cases := [3]Incremental{{-1, 0}, {2, 1}, {0, 257}}
 for initial in cases {
  cursor := initial
  got: [dynamic]Row
  testing.expect(t, !feed(&cursor, "x", collect, &got))
  testing.expect(t, cursor == initial && len(got) == 0)
  delete(got)
 }
}

@(test)
test_incremental_rejected_partial_scalar_can_be_retried :: proc(t: ^testing.T) {
 cursor: Incremental
 got: [dynamic]Row
 defer delete(got)
 // A chunk ending inside a UTF-8 scalar is rejected as a whole, including
 // the preceding newline. Retrying with a complete scalar emits exactly once.
 partial := [3]u8{'a', '\n', 0xe7}
 testing.expect(t, !feed(&cursor, string(partial[:]), collect, &got))
 testing.expect(t, cursor == Incremental{} && len(got) == 0)
 testing.expect(t, feed(&cursor, "a\n猫", collect, &got))
 testing.expect(t, len(got) == 1)
 if len(got) == 1 { testing.expect(t, got[0] == Row{0, 1, true}) }
 testing.expect(t, tail(cursor) == Row{2, 5, false})
}
