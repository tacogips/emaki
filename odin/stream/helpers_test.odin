#+test
package emaki_stream

// Test helpers: a fault-injecting counting allocator and an independent
// scan-based reference model that restates the Rust semantics literally
// (linear scans over every entry, no dense indexing, no shared code).

import "base:runtime"
import "core:testing"
import "core:unicode/utf8"
import document "../document"

// ---------------------------------------------------------------------------
// Fault allocator. Passes through to the test runner's tracking allocator (so
// leaks, double frees and invalid frees are reported there) and fails the
// allocation numbered fail_at (0-based among allocations since reset).

Fault :: struct {
	backing:   runtime.Allocator,
	fail_at:   int, // -1 never fails
	calls:     int, // allocation attempts since reset
	allocs:    int, // successful allocations since reset
	live:      int, // successful allocations minus frees, never reset
	bytes_req: int, // total bytes requested by successful allocations since reset
}

fault_make :: proc(f: ^Fault) -> runtime.Allocator {
	f^ = Fault{backing = context.allocator, fail_at = -1}
	return runtime.Allocator{procedure = fault_proc, data = f}
}

fault_reset :: proc(f: ^Fault, fail_at: int) {
	f.fail_at = fail_at
	f.calls = 0
	f.allocs = 0
	f.bytes_req = 0
}

fault_proc :: proc(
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
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		n := f.calls
		f.calls += 1
		if n == f.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			f.allocs += 1
			f.live += 1
			f.bytes_req += size
		}
		return out, err
	case .Free:
		if old_memory != nil {
			f.live -= 1
		}
		return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		// The package never resizes in place; flag it.
		return nil, .Mode_Not_Implemented
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Scalar helpers

SC_A :: "a"
SC_HAN :: "漢"
SC_EMOJI :: "😀"
SC_OBJ :: "￼"

// Independent boundary set: decode scalar by scalar.
boundaries_of :: proc(s: string, allocator := context.temp_allocator) -> [dynamic]uint {
	out := make([dynamic]uint, allocator)
	append(&out, 0)
	pos := 0
	for pos < len(s) {
		_, w := utf8.decode_rune_in_string(s[pos:])
		pos += w
		append(&out, uint(pos))
	}
	return out
}

contains_uint :: proc(xs: []uint, v: uint) -> bool {
	for x in xs {
		if x == v {
			return true
		}
	}
	return false
}

// Text byte length of the first i scalars of s (Lean scalar index -> bytes).
scalar_to_byte :: proc(s: string, i: int) -> uint {
	b := boundaries_of(s)
	return b[i]
}

// ---------------------------------------------------------------------------
// Reference model

M_Entry :: struct {
	id:        u64,
	role:      Role,
	streaming: bool,
	content:   [dynamic]u8,
}

Model :: struct {
	entries:  [dynamic]M_Entry,
	next_id:  u64,
	composer: [dynamic]u8,
	sel:      document.Selection,
	nav:      int, // -1 absent
	mode:     Mode,
}

model_init :: proc() -> Model {
	return Model{nav = -1, mode = .Insert}
}

model_destroy :: proc(m: ^Model) {
	for &e in m.entries {
		delete(e.content)
	}
	delete(m.entries)
	delete(m.composer)
	m^ = {}
}

model_edit :: proc(m: ^Model, e: document.Edit, next: document.Selection) {
	n := uint(len(m.composer))
	if e.from > e.to || e.to > n {
		return
	}
	b := boundaries_of(string(m.composer[:]))
	if !contains_uint(b[:], e.from) || !contains_uint(b[:], e.to) {
		return
	}
	out := make([dynamic]u8)
	append(&out, ..m.composer[:e.from])
	append(&out, ..transmute([]u8)e.insert)
	append(&out, ..m.composer[e.to:])
	delete(m.composer)
	m.composer = out
	l := uint(len(out))
	m.sel = {min(next.anchor, l), min(next.head, l)}
}

model_submit :: proc(m: ^Model) -> (u64, bool) {
	if len(m.composer) == 0 {
		return 0, false
	}
	id := m.next_id
	m.next_id += 1
	append(&m.entries, M_Entry{id, .User, false, m.composer})
	m.composer = {}
	m.sel = {}
	return id, true
}

model_start :: proc(m: ^Model) -> u64 {
	id := m.next_id
	m.next_id += 1
	append(&m.entries, M_Entry{id, .Assistant, true, {}})
	return id
}

model_append :: proc(m: ^Model, id: u64, chunk: string) {
	for &e in m.entries {
		if e.id == id && e.streaming {
			append(&e.content, ..transmute([]u8)chunk)
		}
	}
}

model_finish :: proc(m: ^Model, id: u64) {
	for &e in m.entries {
		if e.id == id {
			e.streaming = false
		}
	}
}

model_nav :: proc(m: ^Model, idx: uint) {
	if len(m.entries) > 0 {
		m.nav = int(min(idx, uint(len(m.entries) - 1)))
		m.mode = .Normal
	}
}

model_total :: proc(m: ^Model) -> int {
	t := len(m.composer)
	for e in m.entries {
		t += len(e.content)
	}
	return t
}

stream_total :: proc(s: ^Stream) -> int {
	t := s.composer.n
	for i in 0 ..< s.count {
		t += s.table[i].buf.n
	}
	return t
}

model_well_formed :: proc(m: ^Model) -> bool {
	n := uint(len(m.composer))
	if m.sel.anchor > n || m.sel.head > n {
		return false
	}
	for e, i in m.entries {
		if e.id >= m.next_id {
			return false
		}
		for j in 0 ..< i {
			if m.entries[j].id == e.id {
				return false
			}
		}
	}
	return true
}

// Compares the whole observable state; returns false and logs the first diff.
model_matches :: proc(t: ^testing.T, s: ^Stream, m: ^Model, label := "", loc := #caller_location) -> bool {
	ok := true
	if stream_count(s) != uint(len(m.entries)) {
		testing.expectf(t, false, "%s count %d != %d", label, stream_count(s), len(m.entries), loc = loc)
		return false
	}
	ok &= testing.expectf(t, stream_next_id(s) == m.next_id, "%s next_id %d != %d", label, stream_next_id(s), m.next_id, loc = loc)
	ok &= testing.expectf(t, stream_composer(s) == string(m.composer[:]), "%s composer %q != %q", label, stream_composer(s), string(m.composer[:]), loc = loc)
	ok &= testing.expectf(t, stream_selection(s) == m.sel, "%s sel %v != %v", label, stream_selection(s), m.sel, loc = loc)
	idx, has := stream_nav_index(s)
	ok &= testing.expectf(t, has == (m.nav >= 0) && (!has || int(idx) == m.nav), "%s nav (%d,%v) != %d", label, idx, has, m.nav, loc = loc)
	ok &= testing.expectf(t, stream_mode(s) == m.mode, "%s mode %v != %v", label, stream_mode(s), m.mode, loc = loc)
	ok &= testing.expectf(t, stream_is_well_formed(s) == model_well_formed(m), "%s wf mismatch", label, loc = loc)
	for e, i in m.entries {
		v, vok := stream_entry_at(s, uint(i))
		ok &= testing.expectf(t, vok, "%s entry %d missing", label, i, loc = loc)
		ok &= testing.expectf(
			t,
			v.id == e.id && v.role == e.role && v.streaming == e.streaming && v.content == string(e.content[:]),
			"%s entry %d: (%d,%v,%q,%v) != (%d,%v,%q,%v)",
			label, i, v.id, v.role, v.content, v.streaming, e.id, e.role, string(e.content[:]), e.streaming,
			loc = loc,
		)
	}
	_, past := stream_entry_at(s, uint(len(m.entries)))
	ok &= testing.expectf(t, !past, "%s entry past end exists", label, loc = loc)
	ok &= testing.expectf(t, stream_total(s) == model_total(m), "%s total bytes", label, loc = loc)
	return ok
}

// Appends a raw entry without going through transitions (for fixtures).
push_raw :: proc(s: ^Stream, id: u64, role: Role, streaming: bool, text: string) {
	rerr := reserve_entry(s)
	e, ok := entry_new(id, role, streaming, s.allocator)
	berr := buffer_set_exact(&e.buf, transmute([]u8)text, s.allocator)
	assert(rerr == .None && ok && berr == .None)
	s.table[s.count] = e
	s.count += 1
}

next_xorshift :: proc(seed: ^u64) -> u64 {
	seed^ ~= seed^ << 13
	seed^ ~= seed^ >> 7
	seed^ ~= seed^ << 17
	return seed^
}
