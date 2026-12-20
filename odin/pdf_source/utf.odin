#+private
// utf.odin: UTF-16 <-> UTF-8 conversion with a checked boundary map, plus the case-insensitive
// UTF-16 match ranges. No framework calls.
package pdf_source

import "base:runtime"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import page "../page"

// Prefix counts at one scalar boundary: bytes of UTF-8 and units of UTF-16 before it.
Boundary :: struct {
	byte: int,
	unit: int,
}

// Decoded text with one boundary per scalar plus a final sentinel. Owns both slices.
Decoded :: struct {
	text:       string,
	boundaries: []Boundary,
}

decoded_destroy :: proc(d: ^Decoded, allocator: runtime.Allocator) {
	delete(d.text, allocator)
	delete(d.boundaries, allocator)
	d^ = {}
}

// Validate and count a UTF-16 sequence: scalars and UTF-8 bytes. Isolated surrogates are
// rejected (never replaced).
utf16_scan :: proc(units: []u16) -> (scalars, bytes: int, ok: bool) {
	i := 0
	for i < len(units) {
		u := units[i]
		switch {
		case u < 0xD800 || u > 0xDFFF:
			scalars += 1
			switch {
			case u < 0x80:
				bytes += 1
			case u < 0x800:
				bytes += 2
			case:
				bytes += 3
			}
			i += 1
		case u >= 0xD800 && u <= 0xDBFF:
			if i + 1 >= len(units) || units[i + 1] < 0xDC00 || units[i + 1] > 0xDFFF {
				return 0, 0, false
			}
			scalars += 1
			bytes += 4
			i += 2
		case:
			return 0, 0, false
		}
	}
	return scalars, bytes, true
}

// Decode units into exact-length UTF-8 plus the boundary map. ok is false for isolated
// surrogates (res is .None then). The final unit count is verified against len(units).
utf16_decode :: proc(units: []u16, allocator: runtime.Allocator) -> (d: Decoded, ok: bool, res: page.Resource_Error) {
	scalars, nbytes, valid := utf16_scan(units)
	if !valid {
		return {}, false, .None
	}
	if scalars >= max(int) / size_of(Boundary) {
		return {}, false, .Overflow
	}
	bmap, merr := make([]Boundary, scalars + 1, allocator)
	if merr != nil {
		return {}, false, page.resource_from_alloc(merr)
	}
	buf, berr := make([]u8, nbytes, allocator)
	if berr != nil {
		delete(bmap, allocator)
		return {}, false, page.resource_from_alloc(berr)
	}
	i, o, s := 0, 0, 0
	for i < len(units) {
		bmap[s] = Boundary{o, i}
		s += 1
		u := units[i]
		r: rune
		if u >= 0xD800 && u <= 0xDBFF {
			r = rune(0x10000 + ((int(u) - 0xD800) << 10) + (int(units[i + 1]) - 0xDC00))
			i += 2
		} else {
			r = rune(u)
			i += 1
		}
		enc, width := utf8.encode_rune(r)
		copy(buf[o:o + width], enc[:width])
		o += width
	}
	bmap[s] = Boundary{o, i}
	if s != scalars || o != nbytes || i != len(units) {
		delete(bmap, allocator)
		delete(buf, allocator)
		return {}, false, .None
	}
	text := ""
	if nbytes > 0 {
		text = string(buf)
	} else {
		delete(buf, allocator)
	}
	return Decoded{text = text, boundaries = bmap}, true, .None
}

// Index of the boundary whose unit prefix equals unit, by binary search.
boundary_of_unit :: proc(bm: []Boundary, unit: int) -> (index: int, ok: bool) {
	lo, hi := 0, len(bm)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if bm[mid].unit < unit {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(bm) && bm[lo].unit == unit {
		return lo, true
	}
	return 0, false
}

// Index of the boundary whose byte prefix equals byte, by binary search.
boundary_of_byte :: proc(bm: []Boundary, byte: int) -> (index: int, ok: bool) {
	lo, hi := 0, len(bm)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if bm[mid].byte < byte {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(bm) && bm[lo].byte == byte {
		return lo, true
	}
	return 0, false
}

// First scalar of the default lowercase mapping, without normalization or locale rules.
fold_scalar :: proc(r: rune) -> rune {
	return unicode.to_lower(r)
}

Unit_Range :: struct {
	start, end: int, // half-open UTF-16 units
}

// Non-overlapping case-insensitive occurrences of query in text as UTF-16 ranges. The scan
// advances by the needle length on success and by one scalar on failure. Empty or invalid
// UTF-8 queries give no ranges. Returns an exact-length owned slice (nil when empty).
utf16_match_ranges :: proc(d: Decoded, query: string, allocator: runtime.Allocator) -> (ranges: []Unit_Range, res: page.Resource_Error) {
	if len(query) == 0 || !utf8.valid_string(query) {
		return nil, .None
	}
	needle_len := utf8.rune_count_in_string(query)
	hay_len := len(d.boundaries) - 1
	if needle_len == 0 || needle_len > hay_len {
		return nil, .None
	}
	needle, nerr := make([]rune, needle_len, allocator)
	if nerr != nil {
		return nil, page.resource_from_alloc(nerr)
	}
	defer delete(needle, allocator)
	n := 0
	for r in query {
		needle[n] = fold_scalar(r)
		n += 1
	}
	hay, herr := make([]rune, hay_len, allocator)
	if herr != nil {
		return nil, page.resource_from_alloc(herr)
	}
	defer delete(hay, allocator)
	h := 0
	for r in d.text {
		hay[h] = fold_scalar(r)
		h += 1
	}
	found, ferr := make([dynamic]Unit_Range, 0, 0, allocator)
	if ferr != nil {
		return nil, page.resource_from_alloc(ferr)
	}
	defer delete(found)
	index := 0
	for index < hay_len {
		matched := index + needle_len <= hay_len
		if matched {
			for k in 0 ..< needle_len {
				if hay[index + k] != needle[k] {
					matched = false
					break
				}
			}
		}
		if matched {
			rng := Unit_Range{d.boundaries[index].unit, d.boundaries[index + needle_len].unit}
			if _, aerr := append(&found, rng); aerr != nil {
				return nil, page.resource_from_alloc(aerr)
			}
			index += needle_len
		} else {
			index += 1
		}
	}
	if len(found) == 0 {
		return nil, .None
	}
	out, oerr := make([]Unit_Range, len(found), allocator)
	if oerr != nil {
		return nil, page.resource_from_alloc(oerr)
	}
	copy(out, found[:])
	return out, .None
}

// Trim Unicode whitespace; returns the trimmed slice and its byte offset into s.
trim_with_offset :: proc(s: string) -> (trimmed: string, offset: int) {
	rest := strings.trim_left_space(s)
	offset = len(s) - len(rest)
	return strings.trim_right_space(rest), offset
}

// Clone an owned exact-length string. Empty strings have no allocation.
clone_exact :: proc(s: string, allocator: runtime.Allocator) -> (out: string, res: page.Resource_Error) {
	if len(s) == 0 {
		return "", .None
	}
	buf, err := make([]u8, len(s), allocator)
	if err != nil {
		return "", page.resource_from_alloc(err)
	}
	copy(buf, s)
	return string(buf), .None
}

// FNV-1a over every original byte in order.
fnv1a_64 :: proc(bytes: []u8) -> u64 {
	h := u64(0xcbf29ce484222325)
	for b in bytes {
		h = (h ~ u64(b)) * 0x100000001b3
	}
	return h
}
