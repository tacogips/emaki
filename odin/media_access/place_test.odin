#+test
package media_access

// The vectors come from the proved Lean model: `lean --run proofs/Access.lean` prints
// them and DOCUMENT_BLOCKS_VECTORS names the file.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:strconv"
import "core:testing"

@(private = "file")
refusal_named :: proc(name: string) -> (Refusal, bool) {
	for r in Refusal {
		if name == fmt.tprintf("%v", r) {return r, true}
	}
	return .None, false
}

@(private = "file")
decode_source :: proc(field: string) -> string {
	if strings.has_prefix(field, "@") {
		n, ok := strconv.parse_int(field[1:])
		assert(ok)
		return strings.repeat("a", n, context.temp_allocator)
	}
	out, _ := strings.replace_all(field, "\\0", "\x00", context.temp_allocator)
	return out
}

@(test)
vectors :: proc(t: ^testing.T) {
	path := os.get_env("DOCUMENT_BLOCKS_VECTORS", context.temp_allocator)
	if !testing.expect(t, path != "", "DOCUMENT_BLOCKS_VECTORS names the Lean rows") {return}
	data, err := os.read_entire_file(path, context.allocator)
	if !testing.expect(t, err == nil, "read vectors") {return}
	defer delete(data, context.allocator)
	rows := strings.split_lines(strings.trim_right(string(data), "\n"), context.temp_allocator)
	testing.expect(t, len(rows) >= 60, "row count")
	for row in rows {
		f := strings.split(row, "\t", context.temp_allocator)
		if !testing.expectf(t, len(f) == 5, "fields: %q", row) {continue}
		roots: Roots
		roots.allocator = context.temp_allocator
		if f[0] != "" {
			for pair in strings.split(f[0], ";", context.temp_allocator) {
				both := strings.split(pair, "|", context.temp_allocator)
				// The model writes the file system root as "/"; roots store it as "".
				given := "" if both[0] == "/" else both[0]
				real := "" if both[1] == "/" else both[1]
				roots.items[roots.count] = {given, real}
				roots.count += 1
			}
		}
		src := decode_source(f[1])
		want, known := refusal_named(f[2])
		testing.expect(t, known, "refusal name")
		index, _ := strconv.parse_int(f[3])
		root, rest, why := place(&roots, src, context.temp_allocator)
		testing.expectf(t, why == want && root == index && rest == f[4],
			"row %q: got %v %d %q", row, why, root, rest)
	}
}
