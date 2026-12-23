#+test
#+build darwin
package file_window_tests

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import fw "../../odin/file_window"

@(test)
utf16_positions_map_only_to_scalar_boundaries :: proc(t: ^testing.T) {
	// One byte, three bytes, four bytes (a surrogate pair), one byte.
	text := "a日🎉b"
	offsets := [6]int{0, 1, 4, -1, 8, 9}
	for want, units in offsets {
		got, ok := fw.utf16_to_byte(text, uint(units))
		if want < 0 {
			testing.expectf(t, !ok, "position %d splits a surrogate pair", units)
		} else {
			testing.expectf(t, ok && int(got) == want, "position %d gave %d %v", units, got, ok)
		}
	}
	_, past := fw.utf16_to_byte(text, 6)
	testing.expect(t, !past, "past the end is refused")
	end, empty := fw.utf16_to_byte("", 0)
	testing.expect(t, empty && end == 0)
}

// Every ordered pair of short strings. The oracle is the reconstruction itself and UTF-8
// validity of each cut, independent of how the change was found.
@(test)
change_between_rebuilds_the_new_text_on_scalar_boundaries :: proc(t: ^testing.T) {
	// é and ê share a lead byte; é and ĩ share a final byte.
	alphabet := [6]string{"a", "é", "ê", "ĩ", "日", "🎉"}
	words := make([dynamic]string, 0, 260, context.temp_allocator)
	append(&words, "")
	for a in alphabet {
		append(&words, a)
		for b in alphabet {
			append(&words, strings.concatenate({a, b}, context.temp_allocator))
			for c in alphabet {
				append(&words, strings.concatenate({a, b, c}, context.temp_allocator))
			}
		}
	}
	testing.expect_value(t, len(words), 259)
	for old in words {
		for goal in words {
			from, to, insert, changed := fw.change_between(old, goal)
			if !changed {
				if !testing.expectf(t, old == goal, "missed change %q %q", old, goal) {return}
				continue
			}
			head, tail := old[:from], old[to:]
			rebuilt := strings.concatenate({head, insert, tail}, context.temp_allocator)
			valid := utf8.valid_string(head) && utf8.valid_string(tail) && utf8.valid_string(insert)
			if !testing.expectf(t, rebuilt == goal && valid && old != goal, "bad change %q %q", old, goal) {return}
		}
	}
}
