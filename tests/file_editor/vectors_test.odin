#+test
#+build darwin
package file_editor_tests

import "core:fmt"
import "core:strconv"
import "core:strings"
import "core:testing"
import fe "../../odin/file_editor"
import fx "fixture"

BYTE_CODES := [4]string{"", "a", "ab", "b"}

read_abs :: proc(path: string) -> (data: string, ok: bool) {
	buf: [2048]u8
	if len(path) >= len(buf) {
		return "", false
	}
	copy(buf[:], path)
	fd := fx.c_open(cstring(&buf[0]), fx.O_RDONLY)
	if fd < 0 {
		return "", false
	}
	defer fx.c_close(fd)
	out := make([dynamic]u8, 0, 4096, context.temp_allocator)
	chunk: [4096]u8
	for {
		n := fx.c_read(fd, &chunk[0], len(chunk))
		if n < 0 {
			return "", false
		}
		if n == 0 {
			break
		}
		append(&out, ..chunk[:int(n)])
	}
	return string(out[:]), true
}

// Lean's Oracle.lean prints one line per vector from the audited definitions. Production
// decisions must agree with every line. FILE_EDITOR_VECTORS names the output file.
@(test)
lean_vectors_match_production_decisions :: proc(t: ^testing.T) {
	env := fx.c_getenv("FILE_EDITOR_VECTORS")
	if !testing.expect(t, env != nil, "FILE_EDITOR_VECTORS is not set; run the file-editor gate") {return}
	text, ok := read_abs(string(env))
	if !testing.expect(t, ok, "cannot read the vector file") {return}
	discard, auth, ticket, dirty := 0, 0, 0, 0
	for line in strings.split_lines(text, context.temp_allocator) {
		if len(line) == 0 {
			continue
		}
		f := strings.fields(line, context.temp_allocator)
		nums := make([]int, len(f) - 1, context.temp_allocator)
		for i in 1 ..< len(f) {
			v, parsed := strconv.parse_int(f[i])
			if !testing.expectf(t, parsed, "bad vector %q", line) {return}
			nums[i - 1] = v
		}
		matched := false
		switch f[0] {
		case "discard":
			matched = len(nums) == 4 && fe.discard_permitted(nums[0] == 1, nums[1] == 1, fe.Choice(nums[2])) == (nums[3] == 1)
			discard += 1
		case "auth":
			matched =
				len(nums) == 5 &&
				fe.write_authorized(nums[0] == 1, fe.Op(nums[1]), fe.Op(nums[2]), nums[3] == 1) == (nums[4] == 1)
			auth += 1
		case "ticket":
			matched =
				len(nums) == 7 &&
				fe.ticket_valid(nums[0] == 1, u64(nums[1]), u64(nums[2]), u64(nums[3]), u64(nums[4]), nums[5] == 1) ==
					(nums[6] == 1)
			ticket += 1
		case "dirty":
			matched = len(nums) == 3 && fe.is_dirty(BYTE_CODES[nums[0]], BYTE_CODES[nums[1]]) == (nums[2] == 1)
			dirty += 1
		}
		testing.expectf(t, matched, "vector mismatch: %s", line)
	}
	testing.expect(t, discard == 12 && auth == 64 && ticket == 96 && dirty == 16, "vector families are incomplete")
	fmt.printfln("file_editor vectors: compared discard=%d auth=%d ticket=%d dirty=%d", discard, auth, ticket, dirty)
}

// Literal expectations written from the design, not from the code or from Lean.
@(test)
pure_decisions_have_literal_expectations :: proc(t: ^testing.T) {
	testing.expect(t, fe.discard_permitted(false, false, .Decline))
	testing.expect(t, !fe.discard_permitted(true, false, .Decline))
	testing.expect(t, !fe.discard_permitted(true, false, .Failed))
	testing.expect(t, fe.discard_permitted(true, false, .Accept))
	testing.expect(t, fe.discard_permitted(true, true, .Decline))
	testing.expect(t, fe.write_authorized(true, .Save, .Save, true))
	testing.expect(t, !fe.write_authorized(true, .Open, .Save, true))
	testing.expect(t, !fe.write_authorized(true, .Save_As_Existing, .Save_As_Create, true))
	testing.expect(t, !fe.write_authorized(true, .Save, .Save, false))
	testing.expect(t, !fe.write_authorized(false, .Save, .Save, true))
	testing.expect(t, fe.ticket_valid(true, 1, 2, 1, 2, true))
	testing.expect(t, !fe.ticket_valid(true, 1, 2, 1, 3, true))
	testing.expect(t, !fe.ticket_valid(true, 1, 2, 2, 2, true))
	testing.expect(t, !fe.ticket_valid(true, 0, 2, 0, 2, true))
	testing.expect(t, !fe.ticket_valid(false, 1, 2, 1, 2, true))
	testing.expect(t, !fe.ticket_valid(true, 1, 2, 1, 2, false))
	testing.expect(t, !fe.is_dirty("", ""))
	testing.expect(t, fe.is_dirty("a", "ab"))
}
