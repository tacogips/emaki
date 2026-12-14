// Package rich_codec reads and writes the emaki-doc-v1 envelope: compact UTF-8
// JSON holding a rich document (text, spans, blocks, elements) and its drawing
// canvases. It is the Odin port of crates/emaki-core/src/rich/{persist,json,
// persist_canvas}.rs at commit 6937479. The frozen contract, reviewed
// invariants and limits are in design.md and the changes in implementation.md.
//
// Headless: no file, window, renderer or application state. Production
// imports only Odin libraries, ../rich (types and store_restore) and
// ../drawing (canvas_restore and the canvas owner).
//
// Ownership. Doc_Envelope and Encoded are owners that start zeroed. decode
// and encode build a fresh private result, then replace the destination (zero
// or live) only on success; on any error the destination, its views and its
// allocator are untouched. destroy and encoded_destroy reset to zero and may
// be repeated. Views, their nested strings and slices, and json bytes are
// read-only borrows until the next successful replacement or destruction.
// The allocator is stored per owner, must be free-capable, must outlive the
// owner and is used serially (no reentrancy). Never shallow-copy a live owner.
//
// Wire rows are preserved (see design.md): decode accepts Rust files whose
// spans or anchors the stricter live rich store rejects, and restore_store is
// the explicit second transaction.
package rich_codec

import "base:runtime"
import "core:unicode/utf8"
import drawing "../drawing"
import rich "../rich"

#assert(size_of(int) == 8, "rich_codec assumes a 64-bit int")

// Inclusive resource limits per call.
MAX_INPUT :: 64 * 1024 * 1024
MAX_OUTPUT :: 64 * 1024 * 1024
MAX_DEPTH :: 128 // open containers, counting the root
MAX_VALUES :: 1_000_000 // JSON values plus object keys
MAX_NUMBER :: 1024 // bytes per number lexeme, including ignored values

FORMAT_TAG :: "emaki-doc-v1"

Error :: enum u8 {
	None,
	Syntax,
	Schema,
	Invalid_Utf8,
	Invalid_Data,
	Limit_Exceeded,
	Overflow,
	Out_Of_Memory,
}

// Errors own no memory: message is static. For a repeated canvas shape ID the
// message is DUPLICATE_PREFIX and duplicate_id carries N (including zero);
// error_message renders the full Rust text. Otherwise duplicate_id is zero.
Persist_Error :: struct {
	code:         Error,
	offset:       int,
	message:      string,
	duplicate_id: u64,
}

DUPLICATE_PREFIX :: "invalid canvas: DuplicateId"
EXHAUSTED_MESSAGE :: "invalid canvas: IdSpaceExhausted"

MSG_INVALID_UTF8 :: "invalid UTF-8"
MSG_LIMIT :: "limit exceeded"
MSG_OVERFLOW :: "size overflow"
MSG_INVALID_DATA :: "invalid data"
MSG_OOM :: "out of memory"

// Doc_View borrows from an envelope (or from live sources for encode).
Doc_View :: struct {
	doc_format: string,
	language:   rich.Opt(string),
	text:       string,
	spans:      []rich.Rich_Span,
	blocks:     []rich.Block_Entry,
	elements:   []rich.Rich_Element,
	canvases:   []drawing.Canvas_Doc,
}

// Private storage of a decoded envelope. Callers must not read or write it.
@(private)
Doc_Store :: struct {
	doc_format: string,
	language:   rich.Opt(string),
	text:       string,
	spans:      []rich.Rich_Span,
	blocks:     []rich.Block_Entry,
	elements:   []rich.Rich_Element,
	canvases:   []drawing.Canvas_Doc,
}

// Doc_Envelope is a zero-declarable owner of a decoded document.
Doc_Envelope :: struct {
	store:     Doc_Store, // private
	allocator: runtime.Allocator, // private
	ready:     bool, // private
}

// Encoded is a zero-declarable owner of the output bytes.
Encoded :: struct {
	bytes:     []u8, // private
	allocator: runtime.Allocator, // private
	ready:     bool, // private
}

// ---------------------------------------------------------------------------
// Errors

@(private)
fail_code :: proc(code: Error, offset: int) -> Persist_Error {
	msg: string
	switch code {
	case .None:
		msg = ""
	case .Syntax, .Schema:
		msg = "invalid document"
	case .Invalid_Utf8:
		msg = MSG_INVALID_UTF8
	case .Invalid_Data:
		msg = MSG_INVALID_DATA
	case .Limit_Exceeded:
		msg = MSG_LIMIT
	case .Overflow:
		msg = MSG_OVERFLOW
	case .Out_Of_Memory:
		msg = MSG_OOM
	}
	return Persist_Error{code = code, offset = offset, message = msg}
}

// error_message returns the full Rust message for err. Only the repeated
// canvas shape ID needs buf, which must stay alive while the result is used.
error_message :: proc(err: Persist_Error, buf: ^[64]u8) -> string {
	if err.code == .Schema && err.message == DUPLICATE_PREFIX {
		n := copy(buf[:], DUPLICATE_PREFIX)
		buf[n] = '('
		n += 1
		n += format_u64(buf[n:], err.duplicate_id)
		buf[n] = ')'
		n += 1
		return string(buf[:n])
	}
	return err.message
}

// ---------------------------------------------------------------------------
// Owners

@(private)
free_string :: proc(s: string, a: runtime.Allocator) {
	if len(s) > 0 {
		delete(s, a)
	}
}

@(private)
free_media :: proc(m: rich.Media_Kind, a: runtime.Allocator) {
	switch v in m {
	case nil:
	// An unfilled slot owns nothing.
	case rich.Image:
		free_string(v.src, a)
		free_string(v.alt, a)
	case rich.Video:
		free_string(v.src, a)
		if v.poster.present {
			free_string(v.poster.value, a)
		}
	case rich.Canvas:
		free_string(v.title, a)
	case rich.Custom:
		free_string(v.kind, a)
		free_string(v.payload, a)
	}
}

// Releases every acquired payload of a (possibly partially built) store.
// Unfilled slots are zero and own nothing.
@(private)
free_store :: proc(s: ^Doc_Store, a: runtime.Allocator) {
	free_string(s.doc_format, a)
	if s.language.present {
		free_string(s.language.value, a)
	}
	free_string(s.text, a)
	if len(s.spans) > 0 {
		delete(s.spans, a)
	}
	if len(s.blocks) > 0 {
		delete(s.blocks, a)
	}
	for i in 0 ..< len(s.elements) {
		free_media(s.elements[i].media, a)
	}
	if len(s.elements) > 0 {
		delete(s.elements, a)
	}
	for i in 0 ..< len(s.canvases) {
		drawing.canvas_destroy(&s.canvases[i])
	}
	if len(s.canvases) > 0 {
		delete(s.canvases, a)
	}
	s^ = {}
}

// destroy releases a decoded envelope and resets it to zero. Repeated calls
// are safe.
destroy :: proc(doc: ^Doc_Envelope) {
	if doc.ready {
		free_store(&doc.store, doc.allocator)
	}
	doc^ = {}
}

// encoded_destroy releases the output bytes and resets to zero.
encoded_destroy :: proc(data: ^Encoded) {
	if data.ready && len(data.bytes) > 0 {
		delete(data.bytes, data.allocator)
	}
	data^ = {}
}

// view borrows the decoded wire rows. A zero envelope yields an empty view.
view :: proc(doc: ^Doc_Envelope) -> Doc_View {
	if !doc.ready {
		return {}
	}
	s := &doc.store
	return Doc_View {
		doc_format = s.doc_format,
		language = s.language,
		text = s.text,
		spans = s.spans,
		blocks = s.blocks,
		elements = s.elements,
		canvases = s.canvases,
	}
}

// restore_store installs the wire rows into a caller-initialized live store
// through rich.store_restore and forwards its error unchanged. The store
// outlives the envelope; the paired text must be copied separately if needed.
// A zero (not decoded) envelope is rejected with .Invalid_Data.
restore_store :: proc(dst: ^rich.Rich_Store, doc: ^Doc_Envelope) -> rich.Error {
	if !doc.ready {
		return .Invalid_Data
	}
	s := &doc.store
	return rich.store_restore(dst, s.text, s.spans, s.blocks, s.elements)
}

// json returns the encoded bytes (a read-only borrow). Zero yields "".
json :: proc(data: ^Encoded) -> string {
	if !data.ready {
		return ""
	}
	return string(data.bytes)
}

// ---------------------------------------------------------------------------
// Shared helpers

// make_slice allocates n zeroed elements with explicit checks. n == 0 yields
// nil without touching the allocator.
@(private)
make_slice :: proc($T: typeid, n: int, a: runtime.Allocator) -> (out: []T, err: Error) {
	if n == 0 {
		return nil, .None
	}
	if n < 0 || n > max(int) / size_of(T) {
		return nil, .Overflow
	}
	buf, merr := make([]T, n, a)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	return buf, .None
}

// Offset of the first byte that starts an invalid UTF-8 sequence, or -1.
@(private)
first_invalid_utf8 :: proc(s: string) -> int {
	i := 0
	for i < len(s) {
		if s[i] < 0x80 {
			i += 1
			continue
		}
		r, w := utf8.decode_rune_in_string(s[i:])
		if r == utf8.RUNE_ERROR && w <= 1 {
			return i
		}
		i += w
	}
	return -1
}
