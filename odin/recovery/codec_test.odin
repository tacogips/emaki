#+test
package recovery

import "core:testing"

@(test)
codec_exact_bytes_and_corruption :: proc(t: ^testing.T) {
	key := Key{"text", {}, false}
	content := Content{"a\xc3\xa9\xe6\x97\xa5\n", "\x00\xff", 1, 3, 7, {}}
	wire, stamp, err := encode(key, content, {}, {}, 123, context.allocator)
	if !testing.expect_value(t, err, Error.None) do return
	expected_header :: "{\"kind\":\"text\",\"document\":\"0000000000000000000000000000000000000000000000000000000000000000\",\"untitled\":false,\"base\":\"0000000000000000000000000000000000000000000000000000000000000000\",\"lease\":\"0000000000000000\",\"nonce\":\"0000000000000000\",\"generation\":7,\"saved_at\":123,\"committed\":7,\"marked\":2,\"mark_from\":1,\"mark_to\":3}"
	expected :: "RECOVERY 1 a927226fd6a26cd00d6cca1750584baae2a864b8477ee3ca9164e9315cc8b011\n" + expected_header + "\naé日\n\x00\xff"
	testing.expect_value(t, string(wire), expected)
	row, _, read_err := decode(wire, {}, context.allocator)
	if !testing.expect_value(t, read_err, Error.None) {
		delete(wire)
		return
	}
	defer record_destroy(&row)
	testing.expect_value(t, row.ref.stamp, stamp)
	testing.expect_value(t, row.committed, "aé日\n")
	testing.expect_value(t, row.marked, "\x00\xff")
	text, text_err := effective_text(&row)
	defer delete(text)
	testing.expect_value(t, text_err, Error.None)
	testing.expect_value(t, text, "a\x00\xff日\n")

	for &b in wire {
		b ~= 1
		_, _, bad := decode(wire, {}, context.allocator)
		testing.expect_value(t, bad, Error.Corrupt)
		b ~= 1
	}
	for i in 0..<len(wire) {
		_, _, bad := decode(wire[:i], {}, context.allocator)
		testing.expect_value(t, bad, Error.Corrupt)
	}
	extended, alloc_err := make([]u8, len(wire) + 1)
	if !testing.expect_value(t, alloc_err, nil) do return
	defer delete(extended)
	copy(extended, wire)
	_, _, extra := decode(extended, {}, context.allocator)
	testing.expect_value(t, extra, Error.Corrupt)
}
