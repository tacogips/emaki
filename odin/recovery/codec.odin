package recovery

import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:strings"

@(private)
LINE_PREFIX :: "RECOVERY 1 "
@(private)
LINE_SIZE :: len(LINE_PREFIX) + 64 + 1
@(private)
FILE_MAX :: LINE_SIZE + HEADER_MAX + 1 + BODY_MAX

@(private)
Header :: struct {
	kind, document: string,
	untitled: bool,
	base, lease, nonce: string,
	generation: u64,
	saved_at: i64,
	committed, marked: int,
	mark_from, mark_to: int,
}

@(private)
hex_into :: proc(dst, src: []u8) {
	digits := "0123456789abcdef"
	for value, index in src {
		dst[2 * index] = digits[value >> 4]
		dst[2 * index + 1] = digits[value & 15]
	}
}

@(private)
read_hex :: proc(dst: []u8, src: string) -> bool {
	if len(src) != 2 * len(dst) do return false
	digits :: "0123456789abcdef"
	for &value, index in dst {
		hi := strings.index_byte(digits, src[2 * index])
		lo := strings.index_byte(digits, src[2 * index + 1])
		if hi < 0 || lo < 0 do return false
		value = u8(hi * 16 + lo)
	}
	return true
}

@(private)
valid_kind :: proc(kind: string) -> bool {
	if len(kind) < 1 || len(kind) > 16 do return false
	for i in 0..<len(kind) {
		c := kind[i]
		if (c < 'a' || c > 'z') && c != '-' do return false
	}
	return true
}

@(private)
header_text :: proc(buffer: []u8, h: Header) -> string {
	return fmt.bprintf(buffer,
		"%s\"kind\":\"%s\",\"document\":\"%s\",\"untitled\":%v,\"base\":\"%s\",\"lease\":\"%s\",\"nonce\":\"%s\",\"generation\":%d,\"saved_at\":%d,\"committed\":%d,\"marked\":%d,\"mark_from\":%d,\"mark_to\":%d%s",
		"{", h.kind, h.document, h.untitled, h.base, h.lease, h.nonce, h.generation,
		h.saved_at, h.committed, h.marked, h.mark_from, h.mark_to, "}")
}

@(private)
encode :: proc(key: Key, content: Content, lease, nonce: [8]u8, saved_at: i64, allocator: mem.Allocator) -> ([]u8, Digest, Error) {
	if !valid_kind(key.kind) || content.mark_from < 0 || content.mark_from > content.mark_to ||
	   (key.untitled && content.base != {}) {
		return nil, {}, .Invalid
	}
	if len(content.committed) > BODY_MAX || len(content.marked) > BODY_MAX - len(content.committed) {
		return nil, {}, .Large
	}
	document, base := key.document, content.base
	lease_bytes, nonce_bytes := lease, nonce
	doc_hex, base_hex: [64]u8
	lease_hex, nonce_hex: [16]u8
	hex_into(doc_hex[:], document[:])
	hex_into(base_hex[:], base[:])
	hex_into(lease_hex[:], lease_bytes[:])
	hex_into(nonce_hex[:], nonce_bytes[:])
	h := Header{
		key.kind, string(doc_hex[:]), key.untitled, string(base_hex[:]), string(lease_hex[:]),
		string(nonce_hex[:]), content.generation, saved_at, len(content.committed),
		len(content.marked), content.mark_from, content.mark_to,
	}
	buffer: [HEADER_MAX]u8
	header := header_text(buffer[:], h)
	bytes, err := make([]u8, LINE_SIZE + len(header) + 1 + h.committed + h.marked, allocator)
	if err != nil do return nil, {}, .Memory

	copy(bytes, LINE_PREFIX)
	bytes[LINE_SIZE - 1] = '\n'
	body := LINE_SIZE + len(header) + 1
	copy(bytes[LINE_SIZE:], header)
	bytes[body - 1] = '\n'
	copy(bytes[body:], content.committed)
	copy(bytes[body + h.committed:], content.marked)
	stamp := digest(string(bytes[LINE_SIZE:]))
	hex_into(bytes[len(LINE_PREFIX):LINE_SIZE - 1], stamp[:])
	return bytes, stamp, .None
}

@(private)
read_stamp :: proc(line: []u8) -> (Digest, bool) {
	stamp: Digest
	if len(line) != LINE_SIZE || string(line[:len(LINE_PREFIX)]) != LINE_PREFIX ||
	   line[LINE_SIZE - 1] != '\n' {
		return {}, false
	}
	ok := read_hex(stamp[:], string(line[len(LINE_PREFIX):LINE_SIZE - 1]))
	return stamp, ok
}

// On success ownership of bytes moves to the returned record.
@(private)
decode :: proc(bytes: []u8, ref: Ref, allocator: mem.Allocator) -> (Record, [8]u8, Error) {
	if len(bytes) <= LINE_SIZE || len(bytes) > FILE_MAX do return {}, {}, .Corrupt
	stamp, valid := read_stamp(bytes[:LINE_SIZE])
	rest := bytes[LINE_SIZE:]
	if !valid || digest(string(rest)) != stamp do return {}, {}, .Corrupt
	end := strings.index_byte(string(rest[:min(len(rest), HEADER_MAX + 1)]), '\n')
	if end < 0 do return {}, {}, .Corrupt

	scratch: [HEADER_MAX * 4]u8
	arena: mem.Arena
	mem.arena_init(&arena, scratch[:])
	h: Header
	err := json.unmarshal(rest[:end], &h, allocator = mem.arena_allocator(&arena),
		flags = {.Disallow_Unknown_Fields, .Disallow_Integer_Wrap})
	if err != nil || !valid_kind(h.kind) do return {}, {}, .Corrupt
	// The writer emits a canonical header. Requiring it also rejects missing fields and nulls.
	buffer: [HEADER_MAX]u8
	if header_text(buffer[:], h) != string(rest[:end]) do return {}, {}, .Corrupt
	body := rest[end + 1:]
	if len(body) > BODY_MAX || h.committed < 0 || h.committed > len(body) ||
	   h.marked != len(body) - h.committed || h.mark_from < 0 || h.mark_from > h.mark_to {
		return {}, {}, .Corrupt
	}
	document, base: Digest
	lease, nonce: [8]u8
	if !read_hex(document[:], h.document) || !read_hex(base[:], h.base) ||
	   !read_hex(lease[:], h.lease) || !read_hex(nonce[:], h.nonce) ||
	   (h.untitled && base != {}) {
		return {}, {}, .Corrupt
	}

	// The canonical header always begins with the kind.
	kind_from :: len("{\"kind\":\"")
	record := Record{
		ref = ref, kind = string(rest[kind_from:kind_from + len(h.kind)]),
		document = document, base = base, untitled = h.untitled, generation = h.generation,
		saved_at = h.saved_at, committed = string(body[:h.committed]),
		marked = string(body[h.committed:]), mark_from = h.mark_from, mark_to = h.mark_to,
		allocator = allocator, bytes = bytes,
	}
	record.ref.stamp = stamp
	return record, lease, .None
}
