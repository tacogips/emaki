#+test
#+build darwin
package terminal_view

import "core:testing"
import "core:fmt"

@(test)
splice_vectors :: proc(t: ^testing.T) {
	parts := [?]string{"", "a", "é", "ê", "日", "本", "😀", "😁", "\u0301"}
	words: [len(parts)*len(parts)]string
	storage: [len(words)][8]u8
	for &word, i in words {
		buf := storage[i][:]
		n := copy(buf, parts[i / len(parts)])
		n += copy(buf[n:], parts[i % len(parts)])
		word = string(buf[:n])
	}
	for a, i in words {
		for b, j in words {
			p, old, next := text_diff(a, b)
			if !testing.expect(t, 0 <= p && p <= old && old <= len(a) && p <= next && next <= len(b) &&
				a[:p] == b[:p] && a[old:] == b[next:]) {
				return
			}
			if #config(SPLICE_VECTORS, false) {
				fmt.printfln("splice %d %d %d %d %d", i, j, p, old, next)
			}
		}
	}
}
