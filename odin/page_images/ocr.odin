package page_images

// ocr.odin: OCR result types, the single typed validator, and the conversion of a
// recognition result into an immutable, reference-counted text snapshot.
//
// Ownership: an Ocr_View only borrows. An Ocr_Doc (from parse_ocr_sidecar) owns every
// string and slice it exposes, all allocated from its stored allocator, and is released
// with ocr_destroy. A Snapshot owns independent copies and is shared through leases.

import "base:runtime"
import "core:unicode/utf8"
import "../page"

Status :: enum u8 {
	None,
	Invalid_Deck,
	Bad_Page,
	Dimension_Mismatch,
	Invalid_Path,
	IO,
	Not_Regular,
	File_Changed,
	Unsupported_Type,
	Invalid_Image,
	Invalid_UTF8,
	Schema,
	Version,
	Geometry,
	Confidence,
}

// At most one channel is set: a domain status or a resource failure. index is the failing
// page or block index, or -1.
Error :: struct {
	status: Status,
	res:    page.Resource_Error,
	index:  int,
}

error_ok :: proc() -> Error {
	return Error{index = -1}
}

error_status :: proc(s: Status, index := -1) -> Error {
	return Error{status = s, index = index}
}

error_res :: proc(r: page.Resource_Error, index := -1) -> Error {
	return Error{res = r, index = index}
}

error_is_ok :: proc(e: Error) -> bool {
	return e.status == .None && e.res == .None
}

Ocr_Word :: struct {
	text:       string,
	rect:       page.Norm_Rect,
	confidence: Maybe(f32),
}

Ocr_Block :: struct {
	text:  string,
	words: []Ocr_Word,
}

// Borrowed view of a recognition result. language absent and present-empty differ.
Ocr_View :: struct {
	page_width:  u32,
	page_height: u32,
	language:    Maybe(string),
	blocks:      []Ocr_Block,
}

// Owned parse result.
Ocr_Doc :: struct {
	view:      Ocr_View,
	allocator: runtime.Allocator,
}

@(private)
clone_text :: proc(s: string, allocator: runtime.Allocator) -> (out: string, res: page.Resource_Error) {
	if len(s) == 0 {
		return "", .None
	}
	buf, e := make([]u8, len(s), allocator)
	if e != .None {
		return "", page.resource_from_alloc(e)
	}
	copy(buf, s)
	return string(buf), .None
}

// Frees only what is non-nil, so a partially built document can be released.
ocr_destroy :: proc(d: ^Ocr_Doc) {
	if d.allocator.procedure == nil {
		d^ = {}
		return
	}
	a := d.allocator
	if lang, ok := d.view.language.?; ok {
		delete(lang, a)
	}
	for b in d.view.blocks {
		delete(b.text, a)
		for w in b.words {
			delete(w.text, a)
		}
		delete(b.words, a)
	}
	delete(d.view.blocks, a)
	d^ = {}
}

@(private)
take_string :: proc(left: ^u64, s: string) -> (res: page.Resource_Error, utf8_ok: bool) {
	if u64(len(s)) > left^ {
		return .Overflow, true
	}
	left^ -= u64(len(s))
	return .None, utf8.valid_string(s)
}

// The one allocation-free validator behind parse, serialize, conversion and attachment.
// Checks run left to right, counts before traversal; the first failure wins.
ocr_validate :: proc(v: Ocr_View) -> Error {
	if v.page_width == 0 || v.page_height == 0 {
		return error_status(.Schema)
	}
	if len(v.blocks) > MAX_BLOCKS {
		return error_res(.Overflow)
	}
	left := u64(MAX_STRING_BYTES)
	words_left := u64(MAX_WORDS)
	if lang, ok := v.language.?; ok {
		res, valid := take_string(&left, lang)
		if res != .None {
			return error_res(res)
		}
		if !valid {
			return error_status(.Invalid_UTF8)
		}
	}
	for b, bi in v.blocks {
		res, valid := take_string(&left, b.text)
		if res != .None {
			return error_res(res, bi)
		}
		if !valid {
			return error_status(.Invalid_UTF8, bi)
		}
		if u64(len(b.words)) > words_left {
			return error_res(.Overflow, bi)
		}
		words_left -= u64(len(b.words))
		for w in b.words {
			wres, wvalid := take_string(&left, w.text)
			if wres != .None {
				return error_res(wres, bi)
			}
			if !wvalid {
				return error_status(.Invalid_UTF8, bi)
			}
			if !page.norm_rect_is_well_formed(w.rect) {
				return error_status(.Geometry, bi)
			}
			if c, has := w.confidence.?; has {
				if !page.finite_f32(c) || c < 0 || c > 1 {
					return error_status(.Confidence, bi)
				}
			}
		}
	}
	return error_ok()
}

// ---------------------------------------------------------------------------
// Snapshots

// Immutable after publication. refs counts the slot reference, outstanding leases and any
// reference in transit. The last drop frees the storage with the stored allocator.
@(private)
Snapshot :: struct {
	refs:      u64,
	allocator: runtime.Allocator,
	blocks:    []page.Text_Block,
}

@(private)
snapshot_free :: proc(s: ^Snapshot) {
	a := s.allocator
	for b in s.blocks {
		delete(b.text, a)
		delete(b.words, a)
	}
	delete(s.blocks, a)
	free(s, a)
}

// Surrender one reference. Never touches the object afterwards unless it was the last.
@(private)
snapshot_drop :: proc(s: ^Snapshot) {
	if s == nil {
		return
	}
	if refs_drop(&s.refs) {
		snapshot_free(s)
	}
}

@(private)
snapshot_release_cb :: proc(owner: rawptr) {
	snapshot_drop((^Snapshot)(owner))
}

@(private)
snapshot_lease :: proc(s: ^Snapshot) -> page.Text_Layer_Lease {
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = s.blocks}, owner = s, release = snapshot_release_cb}
}

// Place each nonempty word after the previous retained one. With out == nil only counts.
// Returns the number of retained words.
@(private)
place_words :: proc(text: string, words: []Ocr_Word, out: []page.Word_Box) -> int {
	kept := 0
	cursor := uint(0)
	for w in words {
		if len(w.text) == 0 {
			continue
		}
		hit := page.find_bytes(text, w.text, int(cursor))
		start, end, next, ok := word_step(uint(len(text)), cursor, hit, uint(len(w.text)))
		if !ok || !page.is_char_boundary(text, start) || !page.is_char_boundary(text, end) {
			continue
		}
		if out != nil {
			out[kept] = page.Word_Box{start = start, end = end, rect = w.rect}
		}
		kept += 1
		cursor = next
	}
	return kept
}

// Build a snapshot with exactly one reference (owned by the caller). The view must have
// been validated. On failure nothing is retained.
@(private)
snapshot_build :: proc(v: Ocr_View, allocator: runtime.Allocator) -> (snap: ^Snapshot, res: page.Resource_Error) {
	s, e := new(Snapshot, allocator)
	if e != .None {
		return nil, page.resource_from_alloc(e)
	}
	s.allocator = allocator
	s.refs = 1
	blocks, be := make([]page.Text_Block, len(v.blocks), allocator)
	if be != .None {
		free(s, allocator)
		return nil, page.resource_from_alloc(be)
	}
	s.blocks = blocks
	for b, i in v.blocks {
		text, tres := clone_text(b.text, allocator)
		if tres != .None {
			snapshot_free(s)
			return nil, tres
		}
		s.blocks[i].id = u32(i)
		s.blocks[i].text = text
		n := place_words(text, b.words, nil)
		if n == 0 {
			continue
		}
		words, we := make([]page.Word_Box, n, allocator)
		if we != .None {
			snapshot_free(s)
			return nil, page.resource_from_alloc(we)
		}
		s.blocks[i].words = words
		place_words(text, b.words, words)
	}
	layer := page.Text_Layer{blocks = s.blocks}
	removed := page.text_layer_validate_words(&layer)
	ensure(removed == 0, "page_images: placed words failed layer validation")
	return s, .None
}

// Standalone conversion. The returned lease holds the sole reference; release it with
// page.text_layer_lease_release.
ocr_to_text_layer :: proc(v: Ocr_View, allocator := context.allocator) -> (lease: page.Text_Layer_Lease, err: Error) {
	if e := ocr_validate(v); !error_is_ok(e) {
		return {}, e
	}
	s, res := snapshot_build(v, allocator)
	if res != .None {
		return {}, error_res(res)
	}
	return snapshot_lease(s), error_ok()
}
