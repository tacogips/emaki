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
import "core:unicode/utf8"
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
	if t, has, err, supplied := supplied_text(st, index, allocator); supplied {return t, has, err}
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
	if t, has, err, supplied := supplied_text(st, index, allocator, rect, true); supplied {return t, has, err}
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
	if boxes, err, supplied := supplied_matches(st, index, query, allocator); supplied {return boxes, err}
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

// One selected word fragment. Byte offsets are absolute in the decoded page text and geo is
// the PDFKit rectangle in unrotated page points, before any rotation, clip or rounding.
Word_Rec :: struct {
	start, end: int,
	rect:       page.Norm_Rect,
	geo:        Bounds,
}

// Real selection geometry of one span: one word per visible line fragment, clipped to the span.
// A span with no visible fragment appends nothing, which marks it as omitted.
span_words :: proc(pg: ^PDFPage, info: Page_Info, d: Decoded, unit_count: int, abs_start, abs_end: int, last: ^int, out: ^[dynamic]Word_Rec) -> page.Resource_Error {
	NS.scoped_autoreleasepool()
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
		raw := kit_selection_bounds(frag, pg)
		rect, rok := fragment_norm(info, raw)
		if !rok {
			continue
		}
		geo := Bounds{raw.origin.x, raw.origin.y, raw.origin.x + raw.size.width, raw.origin.y + raw.size.height}
		if !finite(geo.x1) || !finite(geo.y1) || !(geo.x1 > geo.x0) || !(geo.y1 > geo.y0) || !finite(geo.y1 - geo.y0) {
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
		ws := d.boundaries[ia].byte
		we := d.boundaries[ib].byte
		if ws < 0 || we <= ws || ws < last^ {
			continue
		}
		if _, err := append(out, Word_Rec{start = ws, end = we, rect = rect, geo = geo}); err != nil {
			return page.resource_from_alloc(err)
		}
		last^ = ws
	}
	return .None
}

// ---------------------------------------------------------------------------------------
// Runs and paragraphs. All comparisons use unrotated page points, so a quarter turn or crop
// cannot change a decision. Heights are the native PDFKit rectangle heights.

bounds_height :: proc(b: Bounds) -> f64 {
	return b.y1 - b.y0
}

bounds_mid_y :: proc(b: Bounds) -> f64 {
	return b.y0 + (b.y1 - b.y0) / 2
}

bounds_union :: proc(a, b: Bounds) -> Bounds {
	return Bounds{min(a.x0, b.x0), min(a.y0, b.y0), max(a.x1, b.x1), max(a.y1, b.y1)}
}

// Whether two rectangles share a row: midpoints within 0.3 of the larger height.
same_row :: proc(a, b: Bounds) -> bool {
	h := max(bounds_height(a), bounds_height(b))
	return abs(bounds_mid_y(a) - bounds_mid_y(b)) * 10 <= 3 * h
}

// Whether the next span of one PDFKit line starts a new run. It does when it leaves the row,
// jumps back by more than its own height, or follows a forward gutter wider than the larger
// height. An ordinary word gap alone never splits.
run_split :: proc(prev, next: Bounds) -> bool {
	if !same_row(prev, next) {
		return true
	}
	if prev.x1 - next.x0 > bounds_height(next) {
		return true
	}
	return next.x0 - prev.x1 > max(bounds_height(prev), bounds_height(next))
}

// Paragraph continuation. The downward step from the last line must lie in [0.5 H, 1.6 H] for
// the larger height H and the line must overlap the accumulated horizontal extent by at least
// half the narrower of the two. Every comparison is exact on binary inputs.
para_continues :: proc(last: Bounds, block_x0, block_x1: f64, line: Bounds) -> bool {
	step := bounds_mid_y(last) - bounds_mid_y(line)
	h := max(bounds_height(last), bounds_height(line))
	overlap := max(min(line.x1, block_x1) - max(line.x0, block_x0), 0)
	narrow := min(line.x1 - line.x0, block_x1 - block_x0)
	return step * 2 >= h && step * 5 <= 8 * h && overlap * 2 >= narrow
}

is_cjk :: proc(r: rune) -> bool {
	switch r {
	case 0x3400 ..= 0x9FFF, 0xF900 ..= 0xFAFF, 0x3040 ..= 0x30FF, 0xFF00 ..= 0xFFEF, 0x20000 ..= 0x3134F:
		return true
	}
	return false
}

// One ASCII space joins two trimmed runs unless both adjoining scalars are CJK.
needs_separator :: proc(prev, next: string) -> bool {
	a, _ := utf8.decode_last_rune_in_string(prev)
	b, _ := utf8.decode_rune_in_string(next)
	return !(is_cjk(a) && is_cjk(b))
}

// A trimmed span of the page text on one row of one native line. A run without words is
// boxless (omitted by the crop or unmapped), so it keeps its text and never joins.
Run :: struct {
	start, end: int,
	wlo, whi:   int,
	geo:        Bounds,
	next:       int,
}

Para :: struct {
	head, tail: int,
	x0, x1:     f64,
	has_geo:    bool,
}

push_run :: proc(runs: ^[dynamic]Run, r: Run) -> page.Resource_Error {
	if _, err := append(runs, r); err != nil {
		return page.resource_from_alloc(err)
	}
	return .None
}

// Split one trimmed text line into runs and append the selected words.
line_runs :: proc(pg: ^PDFPage, info: Page_Info, d: Decoded, units: []u16, line: Line, words: ^[dynamic]Word_Rec, runs: ^[dynamic]Run, allocator: runtime.Allocator) -> page.Resource_Error {
	first_run := len(runs^)
	whole := Run{line.start, line.end, len(words^), len(words^), {}, -1}
	li, lok := boundary_of_byte(d.boundaries, line.start)
	lj, jok := boundary_of_byte(d.boundaries, line.end)
	if !info.usable || !lok || !jok || lj <= li {
		return push_run(runs, whole)
	}
	base := d.boundaries[li].unit
	n := d.boundaries[lj].unit - base
	if base < 0 || n <= 0 || base + n > len(units) {
		return push_run(runs, whole)
	}
	spans, sres := word_spans(units[base:base + n], allocator)
	if sres != .None {
		return sres
	}
	defer delete(spans)
	last := line.start
	cur: Run
	cur_boxed, open := false, false
	last_geo: Bounds
	for span in spans {
		sb, sok := boundary_of_unit(d.boundaries, base + span.start)
		eb, eok := boundary_of_unit(d.boundaries, base + span.end)
		if !sok || !eok || d.boundaries[eb].byte <= d.boundaries[sb].byte {
			continue
		}
		lo := len(words^)
		if wres := span_words(pg, info, d, len(units), base + span.start, base + span.end, &last, words); wres != .None {
			return wres
		}
		boxed := len(words^) > lo
		geo: Bounds
		if boxed {
			geo = words^[lo].geo
			for k in lo + 1 ..< len(words^) {
				geo = bounds_union(geo, words^[k].geo)
			}
		}
		if open && boxed == cur_boxed && (!boxed || !run_split(last_geo, geo)) {
			cur.end = d.boundaries[eb].byte
			cur.whi = len(words^)
			if boxed {
				cur.geo = bounds_union(cur.geo, geo)
				last_geo = geo
			}
			continue
		}
		if open {
			if rres := push_run(runs, cur); rres != .None {
				return rres
			}
		}
		cur = Run{d.boundaries[sb].byte, d.boundaries[eb].byte, lo, len(words^), geo, -1}
		cur_boxed, last_geo, open = boxed, geo, true
	}
	if open {
		if rres := push_run(runs, cur); rres != .None {
			return rres
		}
	}
	if len(runs^) == first_run {
		return push_run(runs, whole)
	}
	// The line text is kept whole, including any span that could not be mapped.
	runs^[first_run].start = line.start
	runs^[len(runs^) - 1].end = line.end
	return .None
}

// Group runs into paragraphs in first occurrence order. A run joins the latest paragraph whose
// last line it continues. A boxless paragraph closes every earlier one, so nothing bridges an
// omitted run.
build_paras :: proc(runs: []Run, paras: ^[dynamic]Para) -> page.Resource_Error {
	for i in 0 ..< len(runs) {
		boxed := runs[i].whi > runs[i].wlo
		placed := false
		if boxed {
			for pi := len(paras^) - 1; pi >= 0; pi -= 1 {
				p := &paras^[pi]
				if !p.has_geo {
					break
				}
				if para_continues(runs[p.tail].geo, p.x0, p.x1, runs[i].geo) {
					runs[p.tail].next = i
					p.tail = i
					p.x0 = min(p.x0, runs[i].geo.x0)
					p.x1 = max(p.x1, runs[i].geo.x1)
					placed = true
					break
				}
			}
		}
		if !placed {
			if _, err := append(paras, Para{i, i, runs[i].geo.x0, runs[i].geo.x1, boxed}); err != nil {
				return page.resource_from_alloc(err)
			}
		}
	}
	return .None
}

word_fits :: proc(r: Run, w: Word_Rec) -> bool {
	return w.start >= r.start && w.end > w.start && w.end <= r.end
}

checked_add :: proc(a, b: int) -> (int, bool) {
	if a < 0 || b < 0 || a > max(int) - b {
		return 0, false
	}
	return a + b, true
}

// The interval [s, e) of a run whose source starts at byte b and whose copy starts at byte
// dest (after the separator) maps to [dest + (s - b), dest + (e - b)).
translate_range :: proc(dest, b, s, e: int) -> (start, end: int) {
	return dest + (s - b), dest + (e - b)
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

Layer_Parts :: struct {
	words: [dynamic]Word_Rec,
	runs:  [dynamic]Run,
	paras: [dynamic]Para,
}

layer_parts_destroy :: proc(parts: ^Layer_Parts) {
	delete(parts.words)
	delete(parts.runs)
	delete(parts.paras)
	parts^ = {}
}

// Reused by the layer and block range outlines. The successful caller owns the arrays.
layer_parts :: proc(pg: ^PDFPage, info: Page_Info, d: Decoded, units: []u16,
	cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (Layer_Parts, bool, page.Resource_Error) {
	lines, lres := split_lines(d.text, allocator)
	if lres != .None do return {}, false, lres
	defer delete(lines)
	if len(lines) == 0 do return {}, false, .None
	if len(lines) > int(max(u32)) do return {}, false, .Overflow

	parts := Layer_Parts {
		words = make([dynamic]Word_Rec, 0, 0, allocator),
		runs  = make([dynamic]Run, 0, 0, allocator),
	}
	published := false
	defer if !published do layer_parts_destroy(&parts)
	for line in lines {
		if cancelled(cancel) do return {}, true, .None
		if res := line_runs(pg, info, d, units, line, &parts.words, &parts.runs, allocator); res != .None {
			return {}, false, res
		}
	}
	if len(parts.runs) > int(max(u32)) do return {}, false, .Overflow
	parts.paras = make([dynamic]Para, 0, 0, allocator)
	if res := build_paras(parts.runs[:], &parts.paras); res != .None do return {}, false, res
	published = true
	return parts, false, .None
}

// One block per paragraph with consecutive IDs. An empty layer is absent. Boxless runs keep
// their text in blocks without words.
text_layer_lease :: proc(st: ^State, index: u32, allocator: runtime.Allocator) -> (lease: page.Text_Layer_Lease, present: bool, res: page.Resource_Error) {
	NS.scoped_autoreleasepool()
	if int(index) >= len(st.pages) {
		return {}, false, .None
	}
	if l, has, err, supplied := supplied_lease(st, index, allocator); supplied {return l, has, err}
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

	parts, _, pres := layer_parts(pg, info, d, units, nil, allocator)
	if pres != .None do return {}, false, pres
	defer layer_parts_destroy(&parts)
	if len(parts.paras) == 0 do return {}, false, .None
	words, runs, paras := parts.words[:], parts.runs[:], parts.paras[:]

	// Exact sizes before any owner allocation.
	total_bytes, kept_words := 0, 0
	for p in paras {
		prev := ""
		for k := p.head; k != -1; k = runs[k].next {
			rt := d.text[runs[k].start:runs[k].end]
			add := len(rt)
			if prev != "" && needs_separator(prev, rt) {
				add += 1
			}
			ok: bool
			if total_bytes, ok = checked_add(total_bytes, add); !ok {
				return {}, false, .Overflow
			}
			for w in words[runs[k].wlo:runs[k].whi] {
				if word_fits(runs[k], w) {
					kept_words += 1
				}
			}
			prev = rt
		}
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
	blocks, kerr := make([]page.Text_Block, len(paras), allocator)
	if kerr != nil {
		layer_owner_release(owner)
		return {}, false, page.resource_from_alloc(kerr)
	}
	owner.blocks = blocks
	if kept_words > 0 {
		all_words, werr := make([]page.Word_Box, kept_words, allocator)
		if werr != nil {
			layer_owner_release(owner)
			return {}, false, page.resource_from_alloc(werr)
		}
		owner.words = all_words
	}
	pos, wpos := 0, 0
	for p, bi in paras {
		block_start, word_start := pos, wpos
		prev := ""
		for k := p.head; k != -1; k = runs[k].next {
			rt := d.text[runs[k].start:runs[k].end]
			if prev != "" && needs_separator(prev, rt) {
				owner.backing[pos] = ' '
				pos += 1
			}
			dest := pos - block_start
			copy(owner.backing[pos:pos + len(rt)], rt)
			for w in words[runs[k].wlo:runs[k].whi] {
				if word_fits(runs[k], w) {
					ws, we := translate_range(dest, runs[k].start, w.start, w.end)
					owner.words[wpos] = page.Word_Box{start = uint(ws), end = uint(we), rect = w.rect}
					wpos += 1
				}
			}
			pos += len(rt)
			prev = rt
		}
		block := page.Text_Block {
			id   = u32(bi),
			text = string(owner.backing[block_start:pos]),
		}
		if wpos > word_start {
			block.words = owner.words[word_start:wpos]
		}
		owner.blocks[bi] = block
	}
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = owner.blocks}, owner = owner, release = layer_owner_release}, true, .None
}
