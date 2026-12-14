// embed_spec.odin: grammar and resolution of `pdf-page` / `pdf-book` embeds.
//
//   <src>[#<param>(&<param>)*]    split once at the first '#'; src is nonempty and kept
//                                 verbatim (no trimming, decoding, suffix check or rewriting)
//   <param> = <key>=<value>       split at the first '='; known key, nonempty value, each key
//                                 at most once; empty parts, missing '=' and unknown keys fail
//
//   pdf-page   page=N [crop=x0,y0,x1,y1]
//   pdf-book   pages=all | pages=A-B  [view=reader|view=catalog]
//              without a fragment: pages=All, view=Reader. A view alone is invalid.
//
// N, A, B are positive decimal u32 (leading zeros and one leading '+' allowed, overflow and
// non-digits rejected), A <= B. Page numbers in embeds are one-based and inclusive; source
// and result pages are zero-based. Every grammar failure is Spec_Error.Invalid; resource
// failures use a separate status.
package page

import "base:runtime"
import "core:strings"

Spec_Error :: enum u8 {
	None,
	Invalid, // grammar failure (including integer overflow)
	Out_Of_Range, // resolution against a page count failed
}

Embed_Kind :: enum u8 {
	Pdf_Page,
	Pdf_Book,
}

Embed_View :: enum u8 {
	Reader,
	Catalog,
}

Page_Sel_Kind :: enum u8 {
	All,
	Range, // one-based inclusive first..last
}

Page_Sel :: struct {
	kind:        Page_Sel_Kind,
	first, last: u32,
}

Pdf_Embed_Page :: struct {
	src:  string, // owned
	page: u32, // one-based
	crop: Maybe(Norm_Rect),
}

Pdf_Embed_Book :: struct {
	src:   string, // owned
	pages: Page_Sel,
	view:  Embed_View,
}

Pdf_Embed_Body :: union {
	Pdf_Embed_Page,
	Pdf_Embed_Book,
}

// Owner: src is cloned with `allocator`; free with pdf_embed_spec_destroy.
Pdf_Embed_Spec :: struct {
	allocator: runtime.Allocator,
	body:      Pdf_Embed_Body,
}

embed_kind_from_name :: proc(name: string) -> (kind: Embed_Kind, ok: bool) {
	switch name {
	case "pdf-page":
		return .Pdf_Page, true
	case "pdf-book":
		return .Pdf_Book, true
	}
	return .Pdf_Page, false
}

// Positive decimal u32 with optional single leading '+' and leading zeros.
parse_pos_u32 :: proc(s: string) -> (v: u32, ok: bool) {
	i := 0
	if len(s) > 0 && s[0] == '+' {
		i = 1
	}
	if i >= len(s) {
		return 0, false
	}
	acc: u32 = 0
	for ; i < len(s); i += 1 {
		c := s[i]
		if c < '0' || c > '9' {
			return 0, false
		}
		digit := u32(c - '0')
		// Check before the multiply-add: acc*10 + digit <= max(u32).
		if acc > (max(u32) - digit) / 10 {
			return 0, false
		}
		acc = acc * 10 + digit
	}
	if acc == 0 {
		return 0, false
	}
	return acc, true
}

// Exactly four comma-separated f64 components forming a unit rectangle with strictly
// increasing edges both before and after quantization.
parse_crop :: proc(s: string) -> (r: Norm_Rect, ok: bool) {
	vals: [4]f64
	rest := s
	for i in 0 ..< 4 {
		comma := strings.index_byte(rest, ',')
		part: string
		if i < 3 {
			if comma < 0 {
				return {}, false
			}
			part = rest[:comma]
			rest = rest[comma + 1:]
		} else {
			if comma >= 0 {
				return {}, false
			}
			part = rest
		}
		v, vok := parse_decimal_f64(part)
		if !vok {
			return {}, false
		}
		vals[i] = v
	}
	if !(vals[0] < vals[2] && vals[1] < vals[3]) {
		return {}, false
	}
	nr, cerr := norm_rect_from_unit(vals[0], vals[1], vals[2], vals[3])
	if cerr != .None || !norm_rect_has_area(nr) {
		return {}, false
	}
	return nr, true
}

parse_page_sel :: proc(val: string) -> (sel: Page_Sel, ok: bool) {
	if val == "all" {
		return Page_Sel{kind = .All}, true
	}
	hy := strings.index_byte(val, '-')
	if hy < 0 {
		return {}, false
	}
	a, a_ok := parse_pos_u32(val[:hy])
	b, b_ok := parse_pos_u32(val[hy + 1:])
	if !a_ok || !b_ok || a > b {
		return {}, false
	}
	return Page_Sel{kind = .Range, first = a, last = b}, true
}

// Parse the text after the embed kind. Borrows input; clones src only after the whole
// grammar succeeded. On any failure the returned spec is empty and nothing is owned.
pdf_embed_spec_parse :: proc(kind: Embed_Kind, input: string, allocator := context.allocator) -> (spec: Pdf_Embed_Spec, err: Spec_Error, res: Resource_Error) {
	src := input
	frag: string
	has_frag := false
	if h := strings.index_byte(input, '#'); h >= 0 {
		src = input[:h]
		frag = input[h + 1:]
		has_frag = true
	}
	if len(src) == 0 || (has_frag && len(frag) == 0) {
		return {}, .Invalid, .None
	}
	// Rust takes &str; invalid UTF-8 is rejected at ingestion, never replaced. The fragment
	// grammar only accepts ASCII, so checking src is sufficient.
	if !text_is_valid(src) {
		return {}, .Invalid, .None
	}

	page_no: u32
	page_seen := false
	crop: Maybe(Norm_Rect)
	crop_seen := false
	pages := Page_Sel{kind = .All}
	pages_seen := false
	view := Embed_View.Reader
	view_seen := false

	if has_frag {
		rest := frag
		for {
			part: string
			amp := strings.index_byte(rest, '&')
			final := amp < 0
			if final {
				part = rest
			} else {
				part = rest[:amp]
			}

			eq := strings.index_byte(part, '=')
			if eq < 0 {
				return {}, .Invalid, .None
			}
			key := part[:eq]
			val := part[eq + 1:]
			if len(val) == 0 {
				return {}, .Invalid, .None
			}

			switch kind {
			case .Pdf_Page:
				switch key {
				case "page":
					if page_seen {
						return {}, .Invalid, .None
					}
					page_seen = true
					n, n_ok := parse_pos_u32(val)
					if !n_ok {
						return {}, .Invalid, .None
					}
					page_no = n
				case "crop":
					if crop_seen {
						return {}, .Invalid, .None
					}
					crop_seen = true
					rect, rect_ok := parse_crop(val)
					if !rect_ok {
						return {}, .Invalid, .None
					}
					crop = rect
				case:
					return {}, .Invalid, .None
				}
			case .Pdf_Book:
				switch key {
				case "pages":
					if pages_seen {
						return {}, .Invalid, .None
					}
					pages_seen = true
					sel, sel_ok := parse_page_sel(val)
					if !sel_ok {
						return {}, .Invalid, .None
					}
					pages = sel
				case "view":
					if view_seen {
						return {}, .Invalid, .None
					}
					view_seen = true
					switch val {
					case "reader":
						view = .Reader
					case "catalog":
						view = .Catalog
					case:
						return {}, .Invalid, .None
					}
				case:
					return {}, .Invalid, .None
				}
			}

			if final {
				break
			}
			rest = rest[amp + 1:]
		}
	}

	switch kind {
	case .Pdf_Page:
		if !page_seen {
			return {}, .Invalid, .None
		}
	case .Pdf_Book:
		if has_frag && !pages_seen {
			return {}, .Invalid, .None
		}
	}

	owned, e := strings.clone(src, allocator)
	if e != .None {
		return {}, .None, resource_from_alloc(e)
	}
	spec.allocator = allocator
	switch kind {
	case .Pdf_Page:
		spec.body = Pdf_Embed_Page{src = owned, page = page_no, crop = crop}
	case .Pdf_Book:
		spec.body = Pdf_Embed_Book{src = owned, pages = pages, view = view}
	}
	return spec, .None, .None
}

// Same as pdf_embed_spec_parse with the kind given by its textual name. An unknown kind is
// Spec_Error.Invalid.
pdf_embed_spec_parse_named :: proc(kind_name, input: string, allocator := context.allocator) -> (Pdf_Embed_Spec, Spec_Error, Resource_Error) {
	kind, ok := embed_kind_from_name(kind_name)
	if !ok {
		return {}, .Invalid, .None
	}
	return pdf_embed_spec_parse(kind, input, allocator)
}

pdf_embed_spec_destroy :: proc(spec: ^Pdf_Embed_Spec) {
	switch b in spec.body {
	case nil:
	case Pdf_Embed_Page:
		delete(b.src, spec.allocator)
	case Pdf_Embed_Book:
		delete(b.src, spec.allocator)
	}
	spec^ = {}
}

pdf_embed_spec_src :: proc(spec: Pdf_Embed_Spec) -> string {
	switch b in spec.body {
	case nil:
		return ""
	case Pdf_Embed_Page:
		return b.src
	case Pdf_Embed_Book:
		return b.src
	}
	return ""
}

resolve_one_based :: proc(first, last, count: u32) -> (lo, hi: u32, err: Spec_Error) {
	if first < 1 || first > last || last > count {
		return 0, 0, .Out_Of_Range
	}
	return first - 1, last, .None
}

// Resolve against a page count to the zero-based half-open range [lo, hi). All is
// [0, count) even at zero. Page is [N, N]. Both explicit forms are rechecked as
// 1 <= A <= B <= count, so manually built values are safe. hi = B, never B + 1.
pdf_embed_spec_resolve :: proc(spec: Pdf_Embed_Spec, page_count: u32) -> (lo, hi: u32, err: Spec_Error) {
	switch b in spec.body {
	case nil:
		return 0, 0, .Invalid
	case Pdf_Embed_Page:
		return resolve_one_based(b.page, b.page, page_count)
	case Pdf_Embed_Book:
		switch b.pages.kind {
		case .All:
			return 0, page_count, .None
		case .Range:
			return resolve_one_based(b.pages.first, b.pages.last, page_count)
		}
	}
	return 0, 0, .Invalid
}
