#+test
package emaki_protocol

// Test helpers. Nothing here calls production dispatch logic to derive an
// expectation: the observed projection F is serialized field by field into one
// string per group, and the expected patch is the set of groups whose strings
// differ before and after a step.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"

// ---------------------------------------------------------------------------
// Fault allocator: passes through to the runner's tracking allocator and fails
// the allocation numbered fail_at (0-based since reset).

Fault :: struct {
	backing: runtime.Allocator,
	fail_at: int, // -1 never fails
	calls:   int,
	live:    int,
}

fault_make :: proc(f: ^Fault) -> runtime.Allocator {
	f^ = Fault {
		backing = context.allocator,
		fail_at = -1,
	}
	return runtime.Allocator{procedure = fault_proc, data = f}
}

fault_reset :: proc(f: ^Fault, fail_at: int) {
	f.fail_at = fail_at
	f.calls = 0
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
			f.live += 1
		}
		return out, err
	case .Free:
		if old_memory != nil {
			f.live -= 1
		}
		return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		// Emulate resize as alloc + copy + free so each growth is a fault site.
		if old_memory == nil {
			return fault_proc(data, .Alloc, size, alignment, nil, 0, loc)
		}
		if size == 0 {
			_, ferr := fault_proc(data, .Free, 0, alignment, old_memory, old_size, loc)
			return nil, ferr
		}
		fresh, err := fault_proc(data, .Alloc, size, alignment, nil, 0, loc)
		if err != nil {
			return nil, err
		}
		copy(fresh, ([^]byte)(old_memory)[:min(old_size, size)])
		fault_proc(data, .Free, 0, alignment, old_memory, old_size, loc)
		return fresh, nil
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Serialized projection

All_Groups :: [Group]string

// serialize writes every group of F into temp-allocated strings (deep copies).
serialize :: proc(e: ^Engine) -> (out: All_Groups) {
	s := snapshot(e)
	ta := context.temp_allocator
	out[.Document] = fmt.aprintf("%q|%d|%v", s.text, s.revision, s.history, allocator = ta)
	out[.Selection] = fmt.aprintf("%d,%d|%q", s.selection.anchor, s.selection.head, s.selected, allocator = ta)
	out[.Scroll] = fmt.aprintf("%v", s.scroll, allocator = ta)
	out[.Rich] = fmt.aprintf("%v|%d", s.elements, s.rich_next_id, allocator = ta)
	out[.Canvas] = fmt.aprintf("%v|%d|%d|%d", s.shapes, s.canvas_next_id, s.canvas_undo, s.canvas_redo, allocator = ta)
	out[.Composer] = fmt.aprintf("%q|%d,%d|%v|%v", s.composer, s.composer_selection.anchor, s.composer_selection.head, s.nav, s.mode, allocator = ta)
	b := strings.builder_make(ta)
	for i in uint(0) ..< s.entry_count {
		row, _ := snapshot_entry(e, i)
		fmt.sbprintf(&b, "%d,%v,%q,%v;", row.id, row.role, row.content, row.streaming)
	}
	fmt.sbprintf(&b, "next=%d", s.entries_next_id)
	out[.Entries] = strings.to_string(b)
	if s.has_lasso {
		out[.Lasso] = fmt.aprintf("some|%v|%q|%v|%v", s.lasso.ranges, s.lasso.text, s.lasso.media, s.lasso.crop, allocator = ta)
	} else {
		out[.Lasso] = "none"
	}
	return out
}

expected_groups :: proc(before, after: All_Groups) -> (groups: Groups) {
	for g in Group {
		if before[g] != after[g] {
			groups += {g}
		}
	}
	return
}

// ---------------------------------------------------------------------------
// Command comparison (typed by value; unions with slices are not comparable)

command_equal :: proc(a, b: Command) -> bool {
	switch x in a {
	case Insert_Text:
		y, ok := b.(Insert_Text)
		return ok && x == y
	case Delete_Backward:
		_, ok := b.(Delete_Backward)
		return ok
	case Delete_Forward:
		_, ok := b.(Delete_Forward)
		return ok
	case Set_Selection:
		y, ok := b.(Set_Selection)
		return ok && x == y
	case Undo:
		_, ok := b.(Undo)
		return ok
	case Redo:
		_, ok := b.(Redo)
		return ok
	case Scroll_To:
		y, ok := b.(Scroll_To)
		return ok && x == y
	case Insert_Element:
		y, ok := b.(Insert_Element)
		return ok && x == y
	case Seek_Video:
		y, ok := b.(Seek_Video)
		return ok && x == y
	case Canvas_Add_Rect:
		y, ok := b.(Canvas_Add_Rect)
		return ok && x == y
	case Canvas_Delete:
		y, ok := b.(Canvas_Delete)
		return ok && x == y
	case Canvas_Undo:
		_, ok := b.(Canvas_Undo)
		return ok
	case Canvas_Redo:
		_, ok := b.(Canvas_Redo)
		return ok
	case Composer_Insert:
		y, ok := b.(Composer_Insert)
		return ok && x == y
	case Submit:
		_, ok := b.(Submit)
		return ok
	case Start_Stream:
		_, ok := b.(Start_Stream)
		return ok
	case Append_Stream:
		y, ok := b.(Append_Stream)
		return ok && x == y
	case Finish_Stream:
		y, ok := b.(Finish_Stream)
		return ok && x == y
	case Navigate_History:
		y, ok := b.(Navigate_History)
		return ok && x == y
	case Lasso_Select:
		y, ok := b.(Lasso_Select)
		return ok && slice.equal(x.poly, y.poly) && slice.equal(x.targets, y.targets)
	}
	return b == nil
}

// ---------------------------------------------------------------------------
// Harness

Harness :: struct {
	t:      ^testing.T,
	direct: Engine,
	coded:  Engine,
}

harness_init :: proc(h: ^Harness, t: ^testing.T, text: string, allocator: runtime.Allocator) {
	h.t = t
	testing.expect_value(t, engine_init(&h.direct, text, allocator), Error.None)
	testing.expect_value(t, engine_init(&h.coded, text, allocator), Error.None)
}

harness_destroy :: proc(h: ^Harness) {
	engine_destroy(&h.direct)
	engine_destroy(&h.coded)
}

// step runs `cmd` directly on one engine and encoded on the other, then checks
// that results, errors and the full projection agree, that the patch equals the
// set of groups that differ field by field, and that an error changes nothing.
step :: proc(h: ^Harness, cmd: Command, loc := #caller_location) -> (Result, Error) {
	t := h.t
	b_direct := serialize(&h.direct)
	b_coded := serialize(&h.coded)
	enc: Encoded
	defer encoded_destroy(&enc)
	eerr := encode(cmd, &enc, context.allocator)
	r1, e1 := dispatch(&h.direct, cmd)
	r2: Result
	e2: Error
	if eerr == .None {
		r2, e2 = dispatch_encoded(&h.coded, enc.bytes)
	} else {
		e2 = eerr
	}
	testing.expect_value(t, e2, e1, loc)
	testing.expect_value(t, r2, r1, loc)
	a_direct := serialize(&h.direct)
	a_coded := serialize(&h.coded)
	testing.expect(t, a_direct == a_coded, "direct and coded projections diverge", loc = loc)
	if e1 == .None {
		testing.expect_value(t, r1.patch.groups, expected_groups(b_direct, a_direct), loc)
		testing.expect_value(t, r1.patch.revision, snapshot(&h.direct).revision, loc)
	} else {
		testing.expect(t, b_direct == a_direct, "an error changed state", loc = loc)
		testing.expect(t, b_coded == a_coded, "an error changed coded state", loc = loc)
		testing.expect_value(t, r1, Result{}, loc)
	}
	return r1, e1
}

expect_ok :: proc(h: ^Harness, cmd: Command, loc := #caller_location) -> Result {
	r, e := step(h, cmd, loc)
	testing.expect_value(h.t, e, Error.None, loc)
	return r
}

// ---------------------------------------------------------------------------
// Memory guards

begin_guard :: proc(g: ^Fault) -> runtime.Allocator {
	return fault_make(g)
}

end_guard :: proc(t: ^testing.T, g: ^Fault, loc := #caller_location) {
	testing.expect_value(t, g.live, 0, loc)
}
