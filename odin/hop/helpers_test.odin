#+test
package hop

// Shared fixtures: documents, a failing allocator and an independent decoder.

import "core:mem"
import "core:testing"
import "core:unicode/utf8"
import "../document"

doc_make :: proc(t: ^testing.T, src: string) -> (doc: document.Document, ok: bool) {
	err := document.document_init(&doc, src, context.allocator)
	return doc, testing.expect_value(t, err, document.Error.None)
}

default_scan :: proc(head: uint = 0) -> Scan {
	return Scan{head = head, row_from = 0, row_to = max(uint)}
}

// All target bytes of a scan, in rank order.
scan_bytes :: proc(t: ^testing.T, doc: ^document.Document, sc: Scan, kind: Kind, query: rune = 0) -> (out: [dynamic]uint) {
	targets: [dynamic]Target
	defer delete(targets)
	err := scan_targets(&targets, doc, sc, kind, query)
	testing.expect_value(t, err, Error.None)
	for tg in targets {
		append(&out, tg.byte)
	}
	return
}

// Every scan result must round-trip through the document's own row/column maps.
expect_round_trip :: proc(t: ^testing.T, doc: ^document.Document, sc: Scan, kind: Kind, query: rune = 0) {
	targets: [dynamic]Target
	defer delete(targets)
	if !testing.expect_value(t, scan_targets(&targets, doc, sc, kind, query), Error.None) {
		return
	}
	for tg in targets {
		testing.expect_value(t, document.document_line_col_to_offset(doc, tg.row, tg.col), tg.byte)
		r, c := document.document_offset_to_line_col(doc, tg.byte)
		testing.expect_value(t, r, tg.row)
		testing.expect_value(t, c, tg.col)
		testing.expect(t, document.document_clamp_char_boundary(doc, tg.byte) == tg.byte, "scalar boundary")
	}
}

bytes_equal :: proc(got: [dynamic]uint, want: []uint) -> bool {
	if len(got) != len(want) {
		return false
	}
	for i in 0 ..< len(want) {
		if got[i] != want[i] {
			return false
		}
	}
	return true
}

// ---- failing allocator ---------------------------------------------------------

// Delegates to `inner` until `countdown` allocations were served; then every
// allocation fails. A negative countdown never fails.
Failing :: struct {
	inner:     mem.Allocator,
	countdown: int,
	failures:  int,
	served:    int,
}

failing_allocator :: proc(f: ^Failing) -> mem.Allocator {
	return mem.Allocator{procedure = failing_proc, data = f}
}

@(private = "file")
failing_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.countdown == 0 {
			f.failures += 1
			return nil, .Out_Of_Memory
		}
		if f.countdown > 0 {
			f.countdown -= 1
		}
		f.served += 1
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---- independent label arithmetic ---------------------------------------------------

least_depth :: proc(n, k: uint) -> uint {
	d := uint(1)
	p := k
	for p < n {
		p *= k
		d += 1
	}
	return d
}

// Rank from a label by key-index lookup, without any production helper.
decode_label :: proc(code: []rune, keys: []rune) -> (rank: uint, ok: bool) {
	for r in code {
		idx := -1
		for k, i in keys {
			if k == r {
				idx = i
			}
		}
		if idx < 0 {
			return 0, false
		}
		rank = rank * uint(len(keys)) + uint(idx)
	}
	return rank, true
}

runes_of :: proc(s: string) -> (out: [dynamic]rune) {
	i := 0
	for i < len(s) {
		r, w := utf8.decode_rune_in_string(s[i:])
		append(&out, r)
		i += w
	}
	return
}

// Types `code` into the session one scalar at a time; returns the final result.
type_code :: proc(s: ^Session, doc: ^document.Document, code: []rune, generation: u64) -> (res: Result, err: Error) {
	for r in code {
		res, err = session_feed(s, doc, r, generation)
		if err != .None || res.kind != .Pending {
			return
		}
	}
	return
}
