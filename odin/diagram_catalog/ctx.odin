// ctx.odin: per-load context, diagnostics and scratch allocation helpers.
//
// Everything a load needs while it runs lives in one scratch Region charged to the caller's
// allocator and released on every exit. Diagnostics are built in the caller's allocator (never in
// scratch) so they survive scratch release; when even that fails an inline static error is used.
package emaki_diagram_catalog

import edit "../diagram_edit"
import "core:mem"

Ctx :: struct {
	scratch: edit.Region,
	alloc:   mem.Allocator,
	failed:  bool,
	err:     Load_Error,
	line:    int,
	names:   Name_Set, // reused per shape
	ports:   Name_Set, // reused per shape
}

scratch_allocator :: proc(c: ^Ctx) -> mem.Allocator {
	return edit.region_allocator(&c.scratch)
}

// Zeroed slice of n elements from a region. Rejects negative counts and count*stride overflow
// before touching the allocator. A zero count yields a nil slice and succeeds.
take_slice :: proc(r: ^edit.Region, $T: typeid, n: int) -> ([]T, bool) {
	if n < 0 {return nil, false}
	if n == 0 {return nil, true}
	if n > (max(int) / 4) / size_of(T) {return nil, false}
	p, ok := edit.region_take(r, n * size_of(T), align_of(T))
	if !ok {return nil, false}
	return ([^]T)(p)[:n], true
}

take_string :: proc(r: ^edit.Region, s: string) -> (string, bool) {
	if len(s) == 0 {return "", true}
	b, ok := take_slice(r, u8, len(s))
	if !ok {return "", false}
	copy(b, s)
	return string(b), true
}

take_bytes :: proc(r: ^edit.Region, s: []byte) -> ([]byte, bool) {
	if len(s) == 0 {return nil, true}
	b, ok := take_slice(r, u8, len(s))
	if !ok {return nil, false}
	copy(b, s)
	return b, true
}

fail_alloc :: proc(c: ^Ctx) {
	if c.failed {return}
	c.failed = true
	c.err = Load_Error {
		status  = .Allocation,
		line    = c.line,
		message = "out of memory",
	}
}

// Records the first failure only. `field` must be a static string.
fail :: proc(c: ^Ctx, status: Load_Status, field: string, column: int, parts: ..string) {
	if c.failed {return}
	total := 0
	for p in parts {
		if p_len_overflow(total, len(p)) {
			c.failed = true
			c.err = Load_Error{status = .Capacity, line = c.line, message = "diagnostic too large"}
			return
		}
		total += len(p)
	}
	c.failed = true
	c.err = Load_Error {
		status = status,
		line   = c.line,
		column = column,
		field  = field,
	}
	if total == 0 {return}
	buf, err := mem.alloc_bytes(total, 1, c.alloc)
	if err != nil {
		c.err = Load_Error {
			status  = .Allocation,
			line    = c.line,
			message = "out of memory",
		}
		return
	}
	o := 0
	for p in parts {
		copy(buf[o:], p)
		o += len(p)
	}
	c.err.text = buf
	c.err.message = string(buf)
}

@(private = "file")
p_len_overflow :: proc(total, add: int) -> bool {
	return add < 0 || total > max(int) / 2 || add > max(int) / 2
}

// Joins parts in scratch for use inside a later diagnostic.
scratch_join :: proc(c: ^Ctx, parts: ..string) -> string {
	total := 0
	for p in parts {
		total += len(p)
	}
	if total == 0 {return ""}
	b, ok := take_slice(&c.scratch, u8, total)
	if !ok {
		fail_alloc(c)
		return ""
	}
	o := 0
	for p in parts {
		copy(b[o:], p)
		o += len(p)
	}
	return string(b)
}
