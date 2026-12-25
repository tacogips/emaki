#+build darwin
#+test
package emaki_window_commands

import "core:strings"
import "core:testing"

// Feeds `input` in chunks of `size` and returns the lines, the final fragment last.
@(private = "file")
split :: proc(t: ^testing.T, input: string, size: int, compact_each := true) -> (out: [dynamic]string, examined: int) {
	out.allocator = context.temp_allocator
	l: Lines
	defer lines_destroy(&l)
	for at := 0; at < len(input); at += size {
		if !testing.expect(t, lines_push(&l, transmute([]u8)input[at:min(at + size, len(input))])) {return}
		for {
			line, ok := lines_next(&l)
			if !ok {break}
			append(&out, strings.clone(string(line), context.temp_allocator))
		}
		if compact_each {_ = lines_compact(&l)}
	}
	if rest := lines_rest(&l); len(rest) > 0 {
		append(&out, strings.clone(string(rest), context.temp_allocator))
	}
	return out, l.examined
}

@(test)
lines_search_each_byte_once_whatever_the_chunks :: proc(t: ^testing.T) {
	long := strings.repeat("x", 200_000, context.temp_allocator)
	input := strings.concatenate({"\n\n{a}\n{b}\n", long, "\n\ny\n", "tail"}, context.temp_allocator)
	want := []string{"\n", "\n", "{a}\n", "{b}\n", strings.concatenate({long, "\n"}, context.temp_allocator), "\n", "y\n", "tail"}
	for size in ([2]int{1, 1 << 16}) {
		for compact in ([2]bool{false, true}) {
			got, examined := split(t, input, size, compact)
			testing.expectf(t, len(got) == len(want), "chunk %d: %d lines", size, len(got))
			for line, i in got[:min(len(got), len(want))] {
				testing.expectf(t, line == want[i], "chunk %d: line %d differs", size, i)
			}
			testing.expectf(t, examined <= len(input), "chunk %d: %d bytes searched of %d", size, examined, len(input))
		}
	}
}

@(test)
lines_keep_the_pending_length_for_the_size_limit :: proc(t: ^testing.T) {
	l: Lines
	defer lines_destroy(&l)
	chunk := "ab\ncdef"
	testing.expect(t, lines_push(&l, transmute([]u8)chunk))
	line, ok := lines_next(&l)
	testing.expect(t, ok && string(line) == "ab\n")
	_, more := lines_next(&l)
	testing.expect(t, !more)
	testing.expect_value(t, lines_compact(&l), 4)
	testing.expect_value(t, string(lines_rest(&l)), "cdef")
}
