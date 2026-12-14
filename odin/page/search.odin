// search.odin: literal text search over text layers.
//
// Matching is byte-wise on valid UTF-8, case-sensitive and literal (no folding or
// normalization), left to right inside each block, advancing by the full matched byte length
// (so "aa" occurs once in "aaa"). Matches never cross blocks. A match [s,e) collects, in
// input order and keeping duplicates, every word with `word.start < e && s < word.end`; a
// match may have no rectangles. An empty query returns empty before any source call.
package page

import "base:runtime"

Text_Match :: struct {
	page:       u32,
	block_id:   u32,
	start, end: uint, // half-open byte range within the block text
	rects:      []Norm_Rect, // owned copies
}

// Owner of the ordered matches and every nested rectangle slice. Independent of any layer
// or lease it was computed from.
Match_List :: struct {
	allocator: runtime.Allocator,
	items:     [dynamic]Text_Match,
}

match_list_destroy :: proc(l: ^Match_List) {
	for i in 0 ..< len(l.items) {
		delete(l.items[i].rects, l.allocator)
	}
	delete(l.items)
	l^ = {}
}

match_list_make :: proc(allocator: runtime.Allocator) -> Match_List {
	return Match_List{allocator = allocator, items = make([dynamic]Text_Match, 0, 0, allocator)}
}

// The shared word predicate for a byte span [s, e).
word_overlaps_span :: proc(w: Word_Box, s, e: uint) -> bool {
	return w.start < e && s < w.end
}

// Number of bytes of hay[from:] before the first occurrence of needle, or -1.
find_bytes :: proc(hay, needle: string, from: int) -> int {
	n := len(needle)
	if n == 0 || from < 0 || from > len(hay) - n {
		return -1
	}
	for i := from; i <= len(hay) - n; i += 1 {
		if hay[i] != needle[0] {
			continue
		}
		matched := true
		for j in 1 ..< n {
			if hay[i + j] != needle[j] {
				matched = false
				break
			}
		}
		if matched {
			return i
		}
	}
	return -1
}

// Copy the rectangles of all words overlapping [s,e) into one new owned slice.
collect_word_rects :: proc(words: []Word_Box, s, e: uint, allocator: runtime.Allocator) -> (rects: []Norm_Rect, res: Resource_Error) {
	count := 0
	for w in words {
		if word_overlaps_span(w, s, e) {
			count += 1
		}
	}
	if count == 0 {
		return nil, .None
	}
	buf, ae := make([]Norm_Rect, count, allocator)
	if ae != .None {
		return nil, resource_from_alloc(ae)
	}
	k := 0
	for w in words {
		if word_overlaps_span(w, s, e) {
			buf[k] = w.rect
			k += 1
		}
	}
	return buf, .None
}

find_text_in_block :: proc(list: ^Match_List, page: u32, block: Text_Block, query: string) -> Resource_Error {
	pos := 0
	for {
		at := find_bytes(block.text, query, pos)
		if at < 0 {
			return .None
		}
		s := uint(at)
		e := uint(at + len(query))
		rects, rres := collect_word_rects(block.words, s, e, list.allocator)
		if rres != .None {
			return rres
		}
		_, ae := append(&list.items, Text_Match{page = page, block_id = block.id, start = s, end = e, rects = rects})
		if ae != .None {
			delete(rects, list.allocator)
			return resource_from_alloc(ae)
		}
		pos = at + len(query)
	}
}

// Search one layer. On a resource failure nothing is returned (all partial output is
// released) and res is not None. An empty query allocates nothing.
find_text_in_layer :: proc(page: u32, layer: Text_Layer, query: string, allocator := context.allocator) -> (list: Match_List, res: Resource_Error) {
	list = match_list_make(allocator)
	if len(query) == 0 {
		return list, .None
	}
	for block in layer.blocks {
		res = find_text_in_block(&list, page, block, query)
		if res != .None {
			match_list_destroy(&list)
			return {}, res
		}
	}
	return list, .None
}

// Search a whole source: the page count is read once, [0, count) is visited in order,
// absent layers are skipped and every lease is released before advancing. Never gated on
// page kind or metadata. An empty query returns before any source call.
find_text :: proc(source: Page_Source, query: string, allocator := context.allocator) -> (list: Match_List, res: Resource_Error) {
	list = match_list_make(allocator)
	if len(query) == 0 {
		return list, .None
	}
	count := page_source_page_count(source)
	for page: u32 = 0; page < count; page += 1 {
		lease, present, lres := page_source_text_layer(source, page, allocator)
		if lres != .None {
			match_list_destroy(&list)
			return {}, lres
		}
		if !present {
			continue
		}
		for block in lease.layer.blocks {
			res = find_text_in_block(&list, page, block, query)
			if res != .None {
				break
			}
		}
		text_layer_lease_release(&lease)
		if res != .None {
			match_list_destroy(&list)
			return {}, res
		}
	}
	return list, .None
}
