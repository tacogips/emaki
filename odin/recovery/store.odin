package recovery

import "base:runtime"
import "core:crypto/sha2"

Digest :: [32]u8
Error :: enum u8 {Invalid, None, Root, Unsafe, Absent, Busy, Changed, Full, Large, Corrupt, Io, Memory}

BODY_MAX :: 256 * 1024 * 1024
HEADER_MAX :: 4096
RECORDS_MAX :: 64
TOTAL_MAX :: 1024 * 1024 * 1024
SCAN_MAX :: 512

Key :: struct {
	kind: string,
	document: Digest,
	untitled: bool,
}

// Mark offsets refer to the committed text. The strings are borrowed for the call.
Content :: struct {
	committed, marked: string,
	mark_from, mark_to: int,
	generation: u64,
	base: Digest,
}

Ref :: struct {
	name: [40]u8,
	len: int,
	stamp: Digest,
}

Record :: struct {
	ref: Ref,
	kind: string,
	document, base: Digest,
	untitled: bool,
	generation: u64,
	saved_at: i64,
	committed, marked: string,
	mark_from, mark_to: int,
	allocator: runtime.Allocator,
	// Owns the encoded record. All three strings may borrow this allocation.
	bytes: []u8,
}

Found :: struct {
	records: []Record,
	total, damaged: int,
	allocator: runtime.Allocator,
}

digest :: proc(bytes: string) -> Digest {
	state: sha2.Context_256
	hash: Digest
	sha2.init_256(&state)
	sha2.update(&state, transmute([]u8)bytes)
	sha2.final(&state, hash[:])
	return hash
}

record_destroy :: proc(r: ^Record) {
	delete(r.bytes, r.allocator)
	r^ = {}
}

found_destroy :: proc(f: ^Found) {
	for &r in f.records do record_destroy(&r)
	delete(f.records, f.allocator)
	f^ = {}
}

effective_text :: proc(r: ^Record, allocator := context.allocator) -> (string, Error) {
	from, to := r.mark_from, r.mark_to
	if from < 0 || to < from || to > len(r.committed) do return "", .Invalid
	if len(r.marked) > max(int) - (len(r.committed) - (to - from)) do return "", .Large
	bytes, err := make([]u8, len(r.committed) - (to - from) + len(r.marked), allocator)
	if err != nil do return "", .Memory
	copy(bytes, r.committed[:from])
	copy(bytes[from:], r.marked)
	copy(bytes[from + len(r.marked):], r.committed[to:])
	return string(bytes), .None
}

keep :: proc(s: ^Store, key: Key, content: Content, ref: ^Ref) -> Error {
	publication, err := publish_begin(s, key, content, ref^)
	if err != .None do return err
	return publish_end(s, &publication, ref)
}

error_text :: proc(err: Error) -> string {
	switch err {
	case .None: return ""
	case .Invalid: return "The snapshot was invalid."
	case .Root: return "The recovery location was unavailable."
	case .Unsafe: return "The recovery location was unsafe."
	case .Absent: return "The recovery copy was missing."
	case .Busy: return "The recovery store was busy."
	case .Changed: return "The recovery copy had changed."
	case .Full: return "The recovery store was full."
	case .Large: return "The snapshot was too large."
	case .Corrupt: return "The recovery copy was damaged."
	case .Io: return "The recovery store could not complete a file operation."
	case .Memory: return "There was insufficient memory for a recovery copy."
	}
	return "The recovery copy could not be kept."
}
