#+test
#+build darwin
package file_window_tests

import "core:strconv"
import "core:strings"
import "core:testing"
import fe "../../odin/file_editor"
import fw "../../odin/file_window"
import fx "../file_editor/fixture"

read_vectors :: proc(path: string) -> (data: string, ok: bool) {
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

// Oracle.lean prints one line per case. FILE_WINDOW_VECTORS names that output.
@(test)
lean_vectors_match_lifecycle_step :: proc(t: ^testing.T) {
	env := fx.c_getenv("FILE_WINDOW_VECTORS")
	if !testing.expect(t, env != nil, "FILE_WINDOW_VECTORS is not set; run the file-window gate") {return}
	text, ok := read_vectors(string(env))
	if !testing.expect(t, ok, "cannot read the vector file") {return}
	codes := [3]string{"", "a", "b"}
	count := 0
	for line in strings.split_lines(text, context.temp_allocator) {
		if len(line) == 0 {
			continue
		}
		f := strings.fields(line, context.temp_allocator)
		if !testing.expectf(t, len(f) == 12 && f[0] == "step", "bad vector %q", line) {return}
		n: [11]int
		for i in 0 ..< 11 {
			v, parsed := strconv.parse_int(f[i + 1])
			if !testing.expectf(t, parsed, "bad vector %q", line) {return}
			n[i] = v
		}
		got := fw.lifecycle_step(
			fw.Phase(n[0]),
			fw.Request(n[1]),
			fw.Facts {
				busy = n[2] == 1,
				marked = n[3] == 1,
				live = codes[n[4]],
				baseline = codes[n[5]],
				answer = fe.Choice(n[6]),
				permitted = n[7] == 1,
			},
		)
		want := fw.Step{phase = fw.Phase(n[8]), close = n[9] == 1, release = n[10] == 1}
		if !testing.expectf(t, got == want, "%q produced %v", line, got) {return}
		count += 1
	}
	testing.expect_value(t, count, 1944)
}
