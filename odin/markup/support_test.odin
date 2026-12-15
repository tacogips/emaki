#+test
package markup

// Shared helpers for the independent tests. Expected values in the test files
// are written by hand from design.md; nothing here derives them by parsing.

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"

must_parse :: proc(t: ^testing.T, src: string, format := Format.Djot, limits := DEFAULT_LIMITS, loc := #caller_location) -> (d: Document, ok: bool) {
	err: Error
	d, err = parse(src, context.allocator, format, limits)
	ok = testing.expect_value(t, err, Error.None, loc = loc)
	return
}

kind_tag :: proc(k: Kind) -> string {
	switch k {
	case .Heading:
		return "H"
	case .Paragraph:
		return "P"
	case .Quote:
		return "Q"
	case .List_Item:
		return "L"
	case .Code:
		return "C"
	case .Rule:
		return "R"
	case .Image:
		return "I"
	case .Typeset:
		return "T"
	}
	return "?"
}

// "K@line:text" per block joined by "|" (text escaped only for LF).
brief :: proc(d: ^Document) -> string {
	b := strings.builder_make(context.temp_allocator)
	for blk, i in blocks(d) {
		if i > 0 {
			strings.write_string(&b, "|")
		}
		strings.write_string(&b, kind_tag(blk.kind))
		strings.write_string(&b, "@")
		strings.write_int(&b, blk.at.line)
		strings.write_string(&b, ":")
		for c in transmute([]u8)blk.text {
			if c == '\n' {
				strings.write_string(&b, "\\n")
			} else {
				strings.write_byte(&b, c)
			}
		}
	}
	return strings.to_string(b)
}

// The block's cooked text with run `i` replaced, built only from run slices.
substituted :: proc(blk: Block, i: int, repl: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	for r, k in blk.runs {
		if k == i {
			strings.write_string(&b, repl)
		} else {
			strings.write_string(&b, blk.text[r.text.lo:r.text.hi])
		}
	}
	return strings.to_string(b)
}

// Joins the run slices of a block and checks the partition invariant.
joined_runs :: proc(t: ^testing.T, blk: Block, loc := #caller_location) -> string {
	b := strings.builder_make(context.temp_allocator)
	at := 0
	for r in blk.runs {
		testing.expect(t, r.text.lo == at, "runs are contiguous", loc = loc)
		testing.expect(t, r.text.hi > r.text.lo, "runs are nonempty", loc = loc)
		at = r.text.hi
		strings.write_string(&b, blk.text[r.text.lo:r.text.hi])
	}
	testing.expect(t, at == len(blk.text), "runs cover the text", loc = loc)
	return strings.to_string(b)
}

// A provider that records calls and returns a scripted reply.
Probe :: struct {
	calls_typeset: int,
	calls_inline:  int,
	last_req:      Request,
	last_body:     string,
	reply:         Reply,
}

probe_typeset :: proc(data: rawptr, req: Request, body: string) -> Reply {
	p := (^Probe)(data)
	p.calls_typeset += 1
	p.last_req = req
	p.last_body = body
	return p.reply
}

probe_inline :: proc(data: rawptr, req: Request, body: string) -> Reply {
	p := (^Probe)(data)
	p.calls_inline += 1
	p.last_req = req
	p.last_body = body
	return p.reply
}

PNG_OK := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 'p'}

// An allocator that fails the n-th allocating call (alloc or resize) once.
Fail_Alloc :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
	failed:  bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.count == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Runs fn(allocator) once with no failure to count allocating calls, then once
// per ordinal with that call failing. Every failing run must have injected,
// every tracker must end clean, and the run after the last ordinal must not fail.
sweep :: proc(t: ^testing.T, name: string, fn: proc(a: runtime.Allocator) -> Error, loc := #caller_location) -> int {
	total := 0
	{
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		f := Fail_Alloc {
			backing = mem.tracking_allocator(&track),
			fail_at = 0,
		}
		a := runtime.Allocator{procedure = fail_alloc_proc, data = &f}
		testing.expect_value(t, fn(a), Error.None, loc = loc)
		testing.expect_value(t, len(track.allocation_map), 0, loc = loc)
		testing.expect_value(t, len(track.bad_free_array), 0, loc = loc)
		total = f.count
	}
	testing.expect(t, total > 0, "the operation allocates", loc = loc)
	for n in 1 ..= total {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		f := Fail_Alloc {
			backing = mem.tracking_allocator(&track),
			fail_at = n,
		}
		a := runtime.Allocator{procedure = fail_alloc_proc, data = &f}
		testing.expect_value(t, fn(a), Error.Out_Of_Memory, loc = loc)
		testing.expect(t, f.failed, "failure was injected", loc = loc)
		testing.expect_value(t, len(track.allocation_map), 0, loc = loc)
		testing.expect_value(t, len(track.bad_free_array), 0, loc = loc)
	}
	{
		// The ordinal after the last allocation never fails: the operation succeeds.
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		f := Fail_Alloc {
			backing = mem.tracking_allocator(&track),
			fail_at = total + 1,
		}
		a := runtime.Allocator{procedure = fail_alloc_proc, data = &f}
		testing.expect_value(t, fn(a), Error.None, loc = loc)
		testing.expect(t, !f.failed, name, loc = loc)
		testing.expect_value(t, len(track.allocation_map), 0, loc = loc)
	}
	return total
}
