// Package emaki_format is the headless Odin port of the Emaki syntax
// formatters (crates/emaki-core/src/format.rs at commit 6937479). See design.md
// for the contract, implementation.md and implementation-r2.md for the
// deliberate differences from Rust, proofs/Format.lean for the proved line and
// layout algebra and format.qnt for the bounded model replayed against this
// package.
//
// Ownership: Output owns one dynamic byte array carrying the allocator it was
// built with. Release it with output_destroy, which frees and zeroes the owner
// and tolerates a second call. A failed call returns a zero Output, so nothing
// observable is ever partially built and no previously owned result is touched.
// Input is borrowed read-only and may alias an earlier Output.
//
// Package surface: this file is the whole public API. Every scanner, sink,
// emitter, validator and constant lives in engine.odin, which carries the
// `#+private` file tag, and both test files carry it too, so an importing
// package can name nothing but the declarations below.
// oracle/visibility_check.sh proves that by compiling an importer that tries.
package emaki_format

import "base:runtime"
import highlight "../highlight"

Status :: enum u8 {
	None,
	Invalid_Json, // checked JSON only: first strict syntax error at `offset`
	Invalid_Utf8, // any mode: start of the first malformed sequence at `offset`
	Overflow, // an output size or indentation does not fit in `int`
	Out_Of_Memory, // an allocation failed; offset is zero
}

// Failure description. `message` is static and never freed. Success is
// {.None, 0, ""}. Offsets are zero-based input byte offsets.
Diagnostic :: struct {
	status:  Status,
	offset:  uint,
	message: string,
}

// Move-only owner of formatted bytes.
Output :: struct {
	data: [dynamic]u8,
}

// Borrowed view of the owned bytes. Expires at output_destroy.
output_bytes :: proc(out: ^Output) -> []u8 {
	return out.data[:]
}

output_string :: proc(out: ^Output) -> string {
	return string(out.data[:])
}

// Frees and zeroes the owner. A second call is a no-op.
output_destroy :: proc(out: ^Output) {
	delete(out.data)
	out^ = {}
}

// Formats `text` as `lang`. JSON is laid out without validation and falls back
// to trailing-whitespace trimming when the delimiters do not balance.
format_document :: proc(
	lang: highlight.Language_Id,
	text: string,
	allocator: runtime.Allocator,
) -> (
	out: Output,
	diag: Diagnostic,
) {
	return format_impl(lang, text, allocator, false)
}

// Like format_document, but JSON must first pass the strict validator.
format_document_checked :: proc(
	lang: highlight.Language_Id,
	text: string,
	allocator: runtime.Allocator,
) -> (
	out: Output,
	diag: Diagnostic,
) {
	return format_impl(lang, text, allocator, true)
}
