#+test
package document

import "core:slice"
import "core:strings"
import "core:testing"

@(private)
check_splice :: proc(t: ^testing.T, doc: ^Document, edit: Edit, loc := #caller_location) -> bool {
	old := document_text(doc)
	want, werr := strings.concatenate({old[:int(edit.from)], edit.insert, old[int(edit.to):]})
	if !testing.expect(t, werr == nil, loc = loc) do return false
	defer delete(want)
	fresh: Document
	if !testing.expect_value(t, document_init(&fresh, want), Error.None, loc = loc) do return false
	defer document_destroy(&fresh)
	ok, err := document_apply_edit(doc, edit)
	return testing.expect(t, ok && err == .None && document_text(doc) == want &&
	                      slice.equal(doc.line_starts[:], fresh.line_starts[:]), "splice equals a fresh build", loc = loc)
}

@(test)
splice_matches_fresh_build :: proc(t: ^testing.T) {
	doc: Document
	if !testing.expect_value(t, document_init(&doc, "α\r\n😀e\u0301\n"), Error.None) do return
	defer document_destroy(&doc)
	pieces := [?]string{"", "a", "\n", "\r\n", "é", "漢", "😀", "e\u0301", "a\n\nb\n"}
	draw :: proc(seed: ^u64, limit: int) -> int {
		seed^ ~= seed^ << 13
		seed^ ~= seed^ >> 7
		seed^ ~= seed^ << 17
		return int(seed^ % u64(limit))
	}
	boundary :: proc(text: string, i: int) -> int {
		j := i
		for j > 0 && j < len(text) && text[j] & 0xc0 == 0x80 do j -= 1
		return j
	}
	seed: u64 = 8128
	for i in 0 ..< 10_000 {
		text := document_text(&doc)
		x, y := draw(&seed, len(text) + 1), draw(&seed, len(text) + 1)
		a, b := boundary(text, min(x, y)), boundary(text, max(x, y))
		insert := pieces[draw(&seed, len(pieces))]
		if i % 10 == 0 do insert = text[a:b]
		if i % 29 == 0 && len(text) < 1024 do a, b, insert = 0, 0, text
		if !check_splice(t, &doc, {uint(a), uint(b), insert}) do return
	}
}

@(test)
splice_index_edges :: proc(t: ^testing.T) {
	doc: Document
	if !testing.expect_value(t, document_init(&doc, "a\nb\nc\n"), Error.None) do return
	defer document_destroy(&doc)
	testing.expect(t, check_splice(t, &doc, {1, 4, "\n\n"}))
	testing.expect(t, check_splice(t, &doc, {0, 0, "\r\n"}))
	testing.expect(t, check_splice(t, &doc, {7, 7, "x\n"}))
	testing.expect(t, check_splice(t, &doc, {8, 9, ""}))
	testing.expect(t, check_splice(t, &doc, {0, 8, ""}))
	testing.expect(t, check_splice(t, &doc, {0, 0, ""}))
}

@(test)
room_refusal_keeps_borrows :: proc(t: ^testing.T) {
	for n in 1 ..= 3 {
		// lifetime: fault outlives the document and any staged arrays.
		fault: Fail_Alloc
		allocator := fail_alloc_make(&fault, context.allocator)
		doc: Document
		if !testing.expect_value(t, document_init(&doc, "a\nb\n", allocator), Error.None) do return
		defer document_destroy(&doc)
		old := document_text(&doc)
		ptr, index := raw_data(doc.text), raw_data(doc.line_starts)
		text_cap, index_cap := cap(doc.text), cap(doc.line_starts)
		arm(&fault, n)
		ok, err := document_apply_edit(&doc, {0, 0, old})
		arm(&fault, 0)
		testing.expect(t, !ok && err == .Out_Of_Memory)
		testing.expect(t, raw_data(doc.text) == ptr && raw_data(doc.line_starts) == index)
		testing.expect(t, cap(doc.text) == text_cap && cap(doc.line_starts) == index_cap)
		testing.expect(t, document_text(&doc) == "a\nb\n" && slice.equal(doc.line_starts[:], []uint{0, 2, 4}))
		if raw_data(doc.text) == ptr do testing.expect_value(t, old, "a\nb\n")
		ok, err = document_apply_edit(&doc, {0, 0, document_text(&doc)})
		testing.expect(t, ok && err == .None)
		testing.expect_value(t, document_text(&doc), "a\nb\na\nb\n")
	}
}
