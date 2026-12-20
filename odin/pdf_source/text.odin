#+private
#+build darwin
// text.odin: PDFKit page text, region text, match boxes and the word-level text layer.
//
// Every PDFKit object is borrowed inside the calling thread's autorelease pool (with inner
// pools for per-match and per-word loops) and guarded by kit_mu. Results are copied into
// independent owned storage before the pool drains.
package pdf_source

import pdf "../../vendor/odin-pdf"

import CF "core:sys/darwin/CoreFoundation"

import "base:runtime"
import "core:slice"
import "core:sync"
import "core:unicode"
import NS "core:sys/darwin/Foundation"
import page "../page"

// With kit_mu held. A borrowed page, or nil when PDFKit is unavailable (cached) or the
// zero-based index is outside PDFKit's own count.
kit_page_locked :: proc(st: ^State, index: u32) -> ^PDFPage {
	if st.kit_state == KIT_UNTRIED {
		st.kit_state = KIT_UNAVAILABLE
		if !hooks.fail_kit_create && pdf.enable_text(&st.document) {
			st.kit_state = KIT_READY
		}
	}
	if st.kit_state != KIT_READY || index == max(u32) {return nil}
	return pdf.darwin_kit_page(&st.document,index+1)
}

// Exact-length UTF-16 copy of an NSString (embedded NUL preserved). Nil for empty.
ns_units :: proc(s: ^NS.String, allocator: runtime.Allocator) -> (units: []u16, res: page.Resource_Error) {
	n := ns_string_length(s)
	if n == 0 {
		return nil, .None
	}
	if n > uint(max(int)) / 4 {
		return nil, .Overflow
	}
	buf, err := make([]u16, int(n), allocator)
	if err != nil {
		return nil, page.resource_from_alloc(err)
	}
	ns_string_copy_units(s, raw_data(buf), NS.Range{0, NS.UInteger(n)})
	return buf, .None
}

// Decode an NSString. present is false for nil or invalid encoding.
ns_decode :: proc(s: ^NS.String, allocator: runtime.Allocator) -> (d: Decoded, units: []u16, present: bool, res: page.Resource_Error) {
	if s == nil {
		return {}, nil, false, .None
	}
	us, ures := ns_units(s, allocator)
	if ures != .None {
		return {}, nil, false, ures
	}
	dec, ok, dres := utf16_decode(us, allocator)
	if dres != .None {
		delete(us, allocator)
		return {}, nil, false, dres
	}
	if !ok {
		delete(us, allocator)
		return {}, nil, false, .None
	}
	return dec, us, true, .None
}

page_text :: proc(st: ^State, index: u32, allocator: runtime.Allocator) -> (text: string, present: bool, res: page.Resource_Error) {
	NS.scoped_autoreleasepool()
	if int(index) >= len(st.pages) {
		return "", false, .None
	}
	sync.mutex_lock(&st.kit_mu)
	defer sync.mutex_unlock(&st.kit_mu)
	pg := kit_page_locked(st, index)
	if pg == nil {
		return "", false, .None
	}
	d, units, has, dres := ns_decode(kit_page_string(pg), allocator)
	if dres != .None || !has {
		return "", false, dres
	}
	delete(units, allocator)
	delete(d.boundaries, allocator)
	return d.text, true, .None
}

region_text :: proc(st: ^State, index: u32, rect: page.Norm_Rect, allocator: runtime.Allocator) -> (text: string, present: bool, res: page.Resource_Error) {
	NS.scoped_autoreleasepool()
	if int(index) >= len(st.pages) || !page.norm_rect_has_area(rect) {
		return "", false, .None
	}
	info := st.pages[index]
	if !info.usable {
		return "", false, .None
	}
	b, ok := page_from_norm(info.t, rect, info.w, info.h, info.box)
	if !ok {
		return "", false, .None
	}
	sync.mutex_lock(&st.kit_mu)
	defer sync.mutex_unlock(&st.kit_mu)
	pg := kit_page_locked(st, index)
	if pg == nil {
		return "", false, .None
	}
	sel := kit_page_selection_rect(pg, Rect{Point{b.x0, b.y0}, Size{b.x1 - b.x0, b.y1 - b.y0}})
	if sel == nil {
		return "", false, .None
	}
	d, units, has, dres := ns_decode(kit_selection_string(sel), allocator)
	if dres != .None || !has {
		return "", false, dres
	}
	delete(units, allocator)
	defer decoded_destroy(&d, allocator)
	trimmed, _ := trim_with_offset(d.text)
	if len(trimmed) == 0 {
		return "", false, .None
	}
	out, cres := clone_exact(trimmed, allocator)
	if cres != .None {
		return "", false, cres
	}
	return out, true, .None
}

// Display box of one PDFKit fragment rectangle in page space.
fragment_norm :: proc(info: Page_Info, r: Rect) -> (page.Norm_Rect, bool) {
	if !info.usable || !finite(r.origin.x) || !finite(r.origin.y) || !finite(r.size.width) || !finite(r.size.height) {
		return {}, false
	}
	if !(r.size.width > 0) || !(r.size.height > 0) {
		return {}, false
	}
	return norm_from_page(info.t, Bounds{r.origin.x, r.origin.y, r.origin.x + r.size.width, r.origin.y + r.size.height}, info.w, info.h)
}

append_match_rects :: proc(pg: ^PDFPage, info: Page_Info, rng: Unit_Range, total_units: int, out: ^[dynamic]page.Norm_Rect) -> page.Resource_Error {
	NS.scoped_autoreleasepool()
	// Guard by subtraction before dispatch.
	if rng.start < 0 || rng.end <= rng.start || rng.end > total_units {
		return .None
	}
	sel := kit_page_selection_range(pg, NS.Range{NS.UInteger(rng.start), NS.UInteger(rng.end - rng.start)})
	if sel == nil {
		return .None
	}
	lines := kit_selection_lines(sel)
	if lines == nil {
		return .None
	}
	count := ns_array_count(lines)
	for i in 0 ..< count {
		frag := ns_array_at(lines, i)
		if frag == nil {
			continue
		}
		r, ok := fragment_norm(info, kit_selection_bounds(frag, pg))
		if !ok {
			continue
		}
		if _, err := append(out, r); err != nil {
			return page.resource_from_alloc(err)
		}
	}
	return .None
}

locate_matches :: proc(st: ^State, index: u32, query: string, allocator: runtime.Allocator) -> (rects: []page.Norm_Rect, res: page.Resource_Error) {
	NS.scoped_autoreleasepool()
	if int(index) >= len(st.pages) || len(query) == 0 {
		return nil, .None
	}
	info := st.pages[index]
	if !info.usable {
		return nil, .None
	}
	sync.mutex_lock(&st.kit_mu)
	defer sync.mutex_unlock(&st.kit_mu)
	pg := kit_page_locked(st, index)
	if pg == nil {
		return nil, .None
	}
	d, units, has, dres := ns_decode(kit_page_string(pg), allocator)
	if dres != .None || !has {
		return nil, dres
	}
	total := len(units)
	delete(units, allocator)
	defer decoded_destroy(&d, allocator)
	ranges, mres := utf16_match_ranges(d, query, allocator)
	if mres != .None {
		return nil, mres
	}
	defer delete(ranges, allocator)
	found := make([dynamic]page.Norm_Rect, 0, 0, allocator)
	defer delete(found)
	for rng in ranges {
		if rres := append_match_rects(pg, info, rng, total, &found); rres != .None {
			return nil, rres
		}
	}
	if len(found) == 0 {
		return nil, .None
	}
	out, oerr := make([]page.Norm_Rect, len(found), allocator)
	if oerr != nil {
		return nil, page.resource_from_alloc(oerr)
	}
	copy(out, found[:])
	return out, .None
}

// ---------------------------------------------------------------------------------------
// Text layer

Line :: struct {
	start, end: int, // trimmed byte range in the page text
}

// Trimmed nonempty lines in source order. Splits on LF and CR; CRLF yields an empty piece.
split_lines :: proc(text: string, allocator: runtime.Allocator) -> (lines: [dynamic]Line, res: page.Resource_Error) {
	lines = make([dynamic]Line, 0, 0, allocator)
	pos := 0
	for pos <= len(text) {
		end := pos
		for end < len(text) && text[end] != '\n' && text[end] != '\r' {
			end += 1
		}
		trimmed, off := trim_with_offset(text[pos:end])
		if len(trimmed) > 0 {
			if _, err := append(&lines, Line{pos + off, pos + off + len(trimmed)}); err != nil {
				delete(lines)
				return nil, page.resource_from_alloc(err)
			}
		}
		pos = end + 1
	}
	return lines, .None
}

// Foundation word tokens extended to composed-character boundaries, plus whole composed
// sequences for uncovered nonspace clusters. Spans are in UTF-16 units of block, sorted.
word_spans :: proc(block: []u16, allocator: runtime.Allocator) -> (spans: [dynamic]Unit_Range, res: page.Resource_Error) {
	n := len(block)
	spans = make([dynamic]Unit_Range, 0, 0, allocator)
	if n == 0 {
		return spans, .None
	}
	cfstr := CFStringCreateWithCharacters(nil, raw_data(block), n)
	if cfstr == nil {
		return spans, .None
	}
	defer CFRelease(cfstr)
	covered, cerr := make([]bool, n, allocator)
	if cerr != nil {
		delete(spans)
		return nil, page.resource_from_alloc(cerr)
	}
	defer delete(covered, allocator)

	tokenizer := CF.StringTokenizerCreate(nil, CF.StringRef(cfstr), {0, CF.Index(n)}, 0, nil)
	if tokenizer != nil {
		defer CFRelease(rawptr(tokenizer))
		prev_end := 0
		for CF.StringTokenizerAdvanceToNextToken(tokenizer) != {} {
			tok := CF.StringTokenizerGetCurrentTokenRange(tokenizer)
			if tok.location < 0 || tok.length <= 0 || tok.location + tok.length > CF.Index(n) {
				continue
			}
			head := CF.StringGetRangeOfComposedCharactersAtIndex(CF.StringRef(cfstr), tok.location)
			tail := CF.StringGetRangeOfComposedCharactersAtIndex(CF.StringRef(cfstr), tok.location + tok.length - 1)
			s := max(int(head.location), prev_end)
			e := int(tail.location + tail.length)
			if head.location < 0 || tail.length <= 0 || e > n || e <= s {
				continue
			}
			if _, err := append(&spans, Unit_Range{s, e}); err != nil {
				delete(spans)
				return nil, page.resource_from_alloc(err)
			}
			for j in s ..< e {
				covered[j] = true
			}
			prev_end = e
		}
	}

	i := 0
	for i < n {
		if covered[i] {
			i += 1
			continue
		}
		cluster := CF.StringGetRangeOfComposedCharactersAtIndex(CF.StringRef(cfstr), CF.Index(i))
		e := int(cluster.location + cluster.length)
		if cluster.length <= 0 || int(cluster.location) > i || e <= i || e > n {
			e = i + 1
		}
		for j in i ..< e {
			if covered[j] {
				e = j
				break
			}
		}
		if e <= i {
			i += 1
			continue
		}
		if unicode.is_space(rune(block[i])) {
			i = e
			continue
		}
		if _, err := append(&spans, Unit_Range{i, e}); err != nil {
			delete(spans)
			return nil, page.resource_from_alloc(err)
		}
		for j in i ..< e {
			covered[j] = true
		}
		i = e
	}
	slice.sort_by(spans[:], proc(a, b: Unit_Range) -> bool {return a.start < b.start})
	return spans, .None
}

// Real selection geometry of one span: one word per visible line fragment, clipped to the span.
span_words :: proc(pg: ^PDFPage, info: Page_Info, d: Decoded, unit_count: int, line: Line, base: int, span: Unit_Range, last: ^int, out: ^[dynamic]page.Word_Box) -> page.Resource_Error {
	NS.scoped_autoreleasepool()
	abs_start, abs_end := base + span.start, base + span.end
	if abs_start < 0 || abs_end <= abs_start || abs_end > unit_count {
		return .None
	}
	sel := kit_page_selection_range(pg, NS.Range{NS.UInteger(abs_start), NS.UInteger(abs_end - abs_start)})
	if sel == nil {
		return .None
	}
	frags := kit_selection_lines(sel)
	if frags == nil {
		return .None
	}
	count := ns_array_count(frags)
	for i in 0 ..< count {
		frag := ns_array_at(frags, i)
		if frag == nil {
			continue
		}
		rect, rok := fragment_norm(info, kit_selection_bounds(frag, pg))
		if !rok {
			continue
		}
		ranges := kit_selection_range_count(frag, pg)
		lo, hi := abs_end, abs_start
		for k in 0 ..< ranges {
			r := kit_selection_range(frag, k, pg)
			if r.length == 0 || r.length > NS.UInteger(max(int)) / 4 || r.location > NS.UInteger(abs_end) {
				continue
			}
			a := max(abs_start, int(r.location))
			b := min(abs_end, int(r.location + r.length))
			if a < b {
				lo = min(lo, a)
				hi = max(hi, b)
			}
		}
		if lo >= hi {
			continue
		}
		ia, aok := boundary_of_unit(d.boundaries, lo)
		ib, bok := boundary_of_unit(d.boundaries, hi)
		if !aok || !bok {
			continue
		}
		ws := d.boundaries[ia].byte - line.start
		we := d.boundaries[ib].byte - line.start
		if ws < 0 || we <= ws || ws < last^ {
			continue
		}
		if _, err := append(out, page.Word_Box{start = uint(ws), end = uint(we), rect = rect}); err != nil {
			return page.resource_from_alloc(err)
		}
		last^ = ws
	}
	return .None
}

line_words :: proc(pg: ^PDFPage, info: Page_Info, d: Decoded, units: []u16, line: Line, out: ^[dynamic]page.Word_Box, allocator: runtime.Allocator) -> page.Resource_Error {
	if !info.usable {
		return .None
	}
	li, lok := boundary_of_byte(d.boundaries, line.start)
	lj, jok := boundary_of_byte(d.boundaries, line.end)
	if !lok || !jok || lj <= li {
		return .None
	}
	base := d.boundaries[li].unit
	n := d.boundaries[lj].unit - base
	if base < 0 || n <= 0 || base + n > len(units) {
		return .None
	}
	spans, sres := word_spans(units[base:base + n], allocator)
	if sres != .None {
		return sres
	}
	defer delete(spans)
	last := 0
	for span in spans {
		if wres := span_words(pg, info, d, len(units), line, base, span, &last, out); wres != .None {
			return wres
		}
	}
	return .None
}

Block_Meta :: struct {
	words_lo, words_hi: int,
}

Layer_Owner :: struct {
	allocator: runtime.Allocator,
	backing:   []u8,
	blocks:    []page.Text_Block,
	words:     []page.Word_Box,
}

layer_owner_release :: proc(raw: rawptr) {
	owner := cast(^Layer_Owner)raw
	allocator := owner.allocator
	delete(owner.backing, allocator)
	delete(owner.blocks, allocator)
	delete(owner.words, allocator)
	free(owner, allocator)
}

// One block per trimmed nonempty line with consecutive IDs. An empty layer is absent.
text_layer_lease :: proc(st: ^State, index: u32, allocator: runtime.Allocator) -> (lease: page.Text_Layer_Lease, present: bool, res: page.Resource_Error) {
	NS.scoped_autoreleasepool()
	if int(index) >= len(st.pages) {
		return {}, false, .None
	}
	info := st.pages[index]
	sync.mutex_lock(&st.kit_mu)
	defer sync.mutex_unlock(&st.kit_mu)
	pg := kit_page_locked(st, index)
	if pg == nil {
		return {}, false, .None
	}
	d, units, has, dres := ns_decode(kit_page_string(pg), allocator)
	if dres != .None || !has {
		return {}, false, dres
	}
	defer delete(units, allocator)
	defer decoded_destroy(&d, allocator)

	lines, lres := split_lines(d.text, allocator)
	if lres != .None {
		return {}, false, lres
	}
	defer delete(lines)
	if len(lines) == 0 {
		return {}, false, .None
	}
	if len(lines) > int(max(u32)) {
		return {}, false, .Overflow
	}

	words := make([dynamic]page.Word_Box, 0, 0, allocator)
	defer delete(words)
	if len(lines) > max(int) / size_of(Block_Meta) {
		return {}, false, .Overflow
	}
	metas, merr := make([dynamic]Block_Meta, 0, len(lines), allocator)
	if merr != nil {
		return {}, false, page.resource_from_alloc(merr)
	}
	defer delete(metas)
	total_bytes := 0
	for line in lines {
		lo := len(words)
		if wres := line_words(pg, info, d, units, line, &words, allocator); wres != .None {
			return {}, false, wres
		}
		if _, err := append(&metas, Block_Meta{lo, len(words)}); err != nil {
			return {}, false, page.resource_from_alloc(err)
		}
		total_bytes += line.end - line.start
	}

	owner, oerr := new(Layer_Owner, allocator)
	if oerr != nil {
		return {}, false, page.resource_from_alloc(oerr)
	}
	owner.allocator = allocator
	backing, berr := make([]u8, total_bytes, allocator)
	if berr != nil {
		layer_owner_release(owner)
		return {}, false, page.resource_from_alloc(berr)
	}
	owner.backing = backing
	blocks, kerr := make([]page.Text_Block, len(lines), allocator)
	if kerr != nil {
		layer_owner_release(owner)
		return {}, false, page.resource_from_alloc(kerr)
	}
	owner.blocks = blocks
	if len(words) > 0 {
		all_words, werr := make([]page.Word_Box, len(words), allocator)
		if werr != nil {
			layer_owner_release(owner)
			return {}, false, page.resource_from_alloc(werr)
		}
		copy(all_words, words[:])
		owner.words = all_words
	}
	offset := 0
	for line, bi in lines {
		size := line.end - line.start
		copy(owner.backing[offset:offset + size], d.text[line.start:line.end])
		block := page.Text_Block {
			id   = u32(bi),
			text = string(owner.backing[offset:offset + size]),
		}
		meta := metas[bi]
		if meta.words_hi > meta.words_lo {
			block.words = owner.words[meta.words_lo:meta.words_hi]
		}
		owner.blocks[bi] = block
		offset += size
	}
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = owner.blocks}, owner = owner, release = layer_owner_release}, true, .None
}
