#+test
package hop

// Differential test: scan_targets against a brute-force reference that shares no
// code with scan.odin (no heap, no vim classifiers, no document row maps). The
// reference splits rows by hand, ranks the full candidate set with an insertion
// sort and computes scalar columns by counting. Generated text uses a fixed
// alphabet with unambiguous classes and LF rows only (CR handling is covered in
// scan_test.odin).

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "../document"

@(private = "file")
Ref :: struct {
	byte, row, col: uint,
}

@(private = "file")
ref_ws :: proc(r: rune) -> bool {
	return r == ' ' || r == '\t' || r == 0x3000
}

@(private = "file")
ref_word :: proc(r: rune) -> bool {
	return r == '_' || (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9') || r == 'é' || r == '猫'
}

@(private = "file")
ref_match :: proc(q, r: rune) -> bool {
	return r == q || (q >= 'a' && q <= 'z' && r == q - 32)
}

@(private = "file")
ref_less :: proc(a, b: Ref, head, hrow, hcol: uint) -> bool {
	d :: proc(x, y: uint) -> uint {
		return x - y if x >= y else y - x
	}
	if d(a.row, hrow) != d(b.row, hrow) {
		return d(a.row, hrow) < d(b.row, hrow)
	}
	if d(a.col, hcol) != d(b.col, hcol) {
		return d(a.col, hcol) < d(b.col, hcol)
	}
	if (a.byte < head) != (b.byte < head) {
		return a.byte >= head
	}
	return a.byte < b.byte
}

@(private = "file")
ref_scan :: proc(text: string, head: uint, kind: Kind, query: rune) -> (out: [dynamic]Ref) {
	hrow, hcol := uint(0), uint(0)
	start := 0
	row := uint(0)
	for start <= len(text) {
		end := start
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		if head >= uint(start) && head <= uint(end) {
			hrow = row
			hcol = uint(utf8.rune_count_in_string(text[start:int(head)]))
		}
		start = end + 1
		row += 1
	}
	start = 0
	row = 0
	for start <= len(text) {
		end := start
		for end < len(text) && text[end] != '\n' {
			end += 1
		}
		line := text[start:end]
		i := 0
		col := uint(0)
		prev := false
		first := -1
		first_col := uint(0)
		for i < len(line) {
			r, w := utf8.decode_rune_in_string(line[i:])
			switch kind {
			case .Word:
				if ref_word(r) && !prev {
					append(&out, Ref{uint(start + i), row, col})
				}
			case .Char:
				if ref_match(query, r) {
					append(&out, Ref{uint(start + i), row, col})
				}
			case .Line:
				if first < 0 && !ref_ws(r) {
					first = i
					first_col = col
				}
			}
			prev = ref_word(r)
			i += w
			col += 1
		}
		if kind == .Line {
			if first >= 0 {
				append(&out, Ref{uint(start + first), row, first_col})
			} else {
				append(&out, Ref{uint(start), row, 0})
			}
		}
		start = end + 1
		row += 1
	}
	// drop the head, then insertion sort
	n := 0
	for k in 0 ..< len(out) {
		if out[k].byte != head {
			out[n] = out[k]
			n += 1
		}
	}
	resize(&out, n)
	for a in 1 ..< len(out) {
		x := out[a]
		b := a
		for b > 0 && ref_less(x, out[b - 1], head, hrow, hcol) {
			out[b] = out[b - 1]
			b -= 1
		}
		out[b] = x
	}
	return
}

@(test)
test_scan_matches_brute_force_reference :: proc(t: ^testing.T) {
	alphabet := [?]rune{'a', 'b', 'B', '_', '1', '-', ' ', '\t', 'é', '猫', '😀', 0x3000, '\n', '\n', 'a', ' '}
	queries := [?]rune{'a', 'b', 'B', 'é', '猫', '😀', ' ', '_', 'z'}
	state := u64(12345)
	for _ in 0 ..< 40 {
		sb: strings.Builder
		strings.builder_init(&sb)
		state = state * 6364136223846793005 + 1442695040888963407
		count := int((state >> 33) % 25)
		for _ in 0 ..< count {
			state = state * 6364136223846793005 + 1442695040888963407
			strings.write_rune(&sb, alphabet[int((state >> 33) % len(alphabet))])
		}
		text := strings.to_string(sb)
		doc, ok := doc_make(t, text)
		if !ok {
			strings.builder_destroy(&sb)
			return
		}
		// every scalar boundary (including LF bytes and EOF) as the head
		heads: [dynamic]uint
		i := 0
		for i < len(text) {
			append(&heads, uint(i))
			_, w := utf8.decode_rune_in_string(text[i:])
			i += w
		}
		append(&heads, uint(len(text)))
		for head in heads {
			for kind in Kind {
				if kind == .Char {
					for q in queries {
						expect_same_as_reference(t, &doc, text, head, kind, q)
					}
				} else {
					expect_same_as_reference(t, &doc, text, head, kind, 0)
				}
			}
		}
		delete(heads)
		document.document_destroy(&doc)
		strings.builder_destroy(&sb)
	}
}

@(private = "file")
expect_same_as_reference :: proc(t: ^testing.T, doc: ^document.Document, text: string, head: uint, kind: Kind, q: rune) {
	want := ref_scan(text, head, kind, q)
	defer delete(want)
	got: [dynamic]Target
	defer delete(got)
	if !testing.expect_value(t, scan_targets(&got, doc, default_scan(head), kind, q), Error.None) {
		return
	}
	if !testing.expectf(t, len(got) == len(want), "kind %v head %d query %r text %q: %d vs reference %d", kind, head, q, text, len(got), len(want)) {
		return
	}
	for k in 0 ..< len(want) {
		ok := got[k].byte == want[k].byte && got[k].row == want[k].row && got[k].col == want[k].col
		if !testing.expectf(t, ok, "kind %v head %d query %r text %q rank %d: got (%d,%d,%d) want (%d,%d,%d)", kind, head, q, text, k, got[k].byte, got[k].row, got[k].col, want[k].byte, want[k].row, want[k].col) {
			return
		}
	}
}
