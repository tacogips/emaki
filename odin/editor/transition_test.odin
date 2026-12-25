#+test
package editor

// Tests for the published document Transition (syntax-docs/design.md, Invariant 1).
// The expected numbers are computed independently by counting LF bytes, never by
// calling document_line_at_offset.

import "base:runtime"
import "core:strings"
import "core:testing"
import "../document"

lf_before :: proc(s: string, n: int) -> uint {
	c: uint
	for i in 0 ..< min(n, len(s)) {
		if s[i] == '\n' {
			c += 1
		}
	}
	return c
}

lf_total :: proc(s: string) -> uint {
	return lf_before(s, len(s)) + 1
}

// Applies `edit` and compares the descriptor with the LF-count oracle.
expect_edit_transition :: proc(t: ^testing.T, src: string, from, to: uint, ins: string, loc := #caller_location) {
	e := make_engine(t, src)
	defer engine_destroy(&e)
	rev := e.revision
	applied, err := engine_apply_edit(&e, document.Edit{from, to, ins}, document.selection_cursor(from), .Input_Type, true)
	testing.expect_value(t, err, Error.None, loc = loc)
	testing.expect(t, applied, "edit applied", loc = loc)
	nt := engine_text(&e)
	tr := engine_transition(&e)
	testing.expect_value(t, tr.kind, Transition_Kind.Edit, loc = loc)
	testing.expect_value(t, tr.old_revision, rev, loc = loc)
	testing.expect_value(t, tr.new_revision, e.revision, loc = loc)
	testing.expect_value(t, tr.first_line, lf_before(src, int(from)), loc = loc)
	testing.expect_value(t, tr.last_line, lf_before(nt, int(from) + len(ins)), loc = loc)
	testing.expect_value(t, tr.line_delta, int(lf_total(nt)) - int(lf_total(src)), loc = loc)
	testing.expect(t, tr.first_line <= tr.last_line, "f <= g", loc = loc)
}

@(test)
transition_initial_is_zero :: proc(t: ^testing.T) {
	e := make_engine(t, "a\nb")
	defer engine_destroy(&e)
	testing.expect_value(t, engine_transition(&e), Transition{})
}

@(test)
transition_edit_shapes :: proc(t: ^testing.T) {
	expect_edit_transition(t, "a\nb\nc", 2, 2, "x\ny\nz") // multiline paste
	expect_edit_transition(t, "ab\ncd", 2, 3, "") // join: delete the LF
	expect_edit_transition(t, "abcd", 2, 2, "\n") // split
	expect_edit_transition(t, "a\nb", 3, 3, "\n\n") // EOF insertion
	expect_edit_transition(t, "a\r\nb", 1, 2, "") // CR loses its LF context
	expect_edit_transition(t, "a\rb", 2, 2, "\n") // CR gains a following LF
	expect_edit_transition(t, "界\n\t😀\nz", 4, 9, "é") // Unicode across a break
	expect_edit_transition(t, "l0\nl1\nl2\nl3\nl4\nl5", 11, 12, "") // deleting LF between rows 3 and 4
	expect_edit_transition(t, "l0\nl1\nl2\nl3\nl4\nl5", 13, 13, "\n\n") // two LFs inside a row
	expect_edit_transition(t, "a\nb", 1, 1, "") // accepted empty edit
}

@(test)
transition_documented_examples :: proc(t: ^testing.T) {
	// "deleting the LF between rows 4 and 5 gives (4,4,-1)"
	src := "0\n1\n2\n3\n4\n5\n6"
	e := make_engine(t, src)
	defer engine_destroy(&e)
	lf4 := uint(8) // the LF ending row 4 ("4" is at byte 8, LF at 9)
	applied, err := engine_apply_edit(&e, document.Edit{lf4 + 1, lf4 + 2, ""}, document.selection_cursor(lf4 + 1), .Delete_Forward, true)
	expect_ok(t, applied, err)
	tr := engine_transition(&e)
	testing.expect_value(t, tr.first_line, uint(4))
	testing.expect_value(t, tr.last_line, uint(4))
	testing.expect_value(t, tr.line_delta, -1)
}

@(test)
transition_preserved_on_rejection :: proc(t: ^testing.T) {
	e := make_engine(t, "a\nb", read_only = true)
	defer engine_destroy(&e)
	before := engine_transition(&e)
	applied, err := engine_apply_edit(&e, document.Edit{0, 0, "x"}, document.selection_cursor(1), .Input_Type, true)
	expect_rejected(t, applied, err)
	testing.expect_value(t, engine_transition(&e), before)
	// invalid UTF-8 insertion
	e2 := make_engine(t, "a\nb")
	defer engine_destroy(&e2)
	e2_before := engine_transition(&e2)
	applied2, err2 := engine_apply_edit(&e2, document.Edit{0, 0, "\xff"}, document.selection_cursor(0), .Input_Type, true)
	testing.expect(t, !applied2)
	testing.expect_value(t, err2, Error.Invalid_Utf8)
	testing.expect_value(t, engine_transition(&e2), e2_before)
	// empty undo preserves
	applied3, err3 := engine_undo(&e2)
	expect_rejected(t, applied3, err3)
	testing.expect_value(t, engine_transition(&e2), e2_before)
}

@(test)
transition_reset_for_set_doc_undo_redo :: proc(t: ^testing.T) {
	e := make_engine(t, "a\nb")
	defer engine_destroy(&e)
	rev := e.revision
	testing.expect_value(t, engine_set_doc(&e, "a\nb"), Error.None) // identical bytes
	tr := engine_transition(&e)
	testing.expect_value(t, tr, Transition{kind = .Reset, old_revision = rev, new_revision = rev + 1})

	applied, err := engine_insert_text(&e, "z\n")
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_transition(&e).kind, Transition_Kind.Edit)
	rev = e.revision
	applied, err = engine_undo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_transition(&e), Transition{kind = .Reset, old_revision = rev, new_revision = rev + 1})
	rev = e.revision
	applied, err = engine_redo(&e)
	expect_ok(t, applied, err)
	testing.expect_value(t, engine_transition(&e), Transition{kind = .Reset, old_revision = rev, new_revision = rev + 1})
}

@(test)
transition_clone_and_ime_replacement :: proc(t: ^testing.T) {
	e := make_engine(t, "ab\ncd")
	defer engine_destroy(&e)
	// composition replacement without history
	applied, err := engine_apply_edit(&e, document.Edit{1, 4, "X\nY\nZ"}, document.selection_cursor(2), .Input_Type, false)
	expect_ok(t, applied, err)
	tr := engine_transition(&e)
	testing.expect_value(t, tr.kind, Transition_Kind.Edit)
	testing.expect_value(t, tr.first_line, uint(0))
	testing.expect_value(t, tr.last_line, uint(2))
	testing.expect_value(t, tr.line_delta, 1)
	c: Engine
	testing.expect_value(t, engine_clone(&c, &e), Error.None)
	defer engine_destroy(&c)
	testing.expect_value(t, engine_transition(&c), tr)
}

// A failed history allocation (or any other allocation failure inside the edit) leaves
// the previous transition exactly as it was; a successful retry publishes the new one.
@(test)
transition_preserved_on_allocation_failure :: proc(t: ^testing.T) {
	failures := 0
	succeeded := false
	for limit in 0 ..< 60 {
		fa := Fail_Alloc {
			backing = context.allocator,
			limit   = -1,
		}
		e: Engine
		testing.expect_value(t, engine_init(&e, "a\nb\nc", config_default(), fail_allocator(&fa), context.allocator), Error.None)
		applied, aerr := engine_insert_text(&e, "x\n") // a first edit: a non-reset transition to preserve
		expect_ok(t, applied, aerr)
		before := engine_transition(&e)
		rev := e.revision
		fa.count = 0
		fa.limit = limit
		ok, err := engine_apply_edit(&e, document.Edit{0, 1, "Q\nR\n"}, document.selection_cursor(4), .Input_Type, true)
		fa.limit = -1
		if ok && err == .None {
			succeeded = true
			tr := engine_transition(&e)
			testing.expect_value(t, tr.kind, Transition_Kind.Edit)
			testing.expect_value(t, tr.old_revision, rev)
			testing.expect_value(t, tr.new_revision, rev + 1)
			testing.expect_value(t, tr.line_delta, 2)
			engine_destroy(&e)
			break
		}
		failures += 1
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect_value(t, engine_transition(&e), before)
		testing.expect_value(t, e.revision, rev)
		engine_destroy(&e)
	}
	testing.expect(t, succeeded, "the edit never succeeded within the sweep")
	testing.expect(t, failures > 0, "no allocation failure was exercised")
}

// At revision == max(u64) every edit and reload refuses with Overflow and the previous
// descriptor and document stay in force.
@(test)
transition_preserved_on_revision_overflow :: proc(t: ^testing.T) {
	e := make_engine(t, "a\nb")
	defer engine_destroy(&e)
	applied, aerr := engine_insert_text(&e, "z\n")
	expect_ok(t, applied, aerr)
	before := engine_transition(&e)
	text_before := strings.clone(engine_text(&e), context.temp_allocator)
	e.revision = max(u64)
	ok, err := engine_apply_edit(&e, document.Edit{0, 0, "q"}, document.selection_cursor(1), .Input_Type, true)
	testing.expect(t, !ok)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, engine_transition(&e), before)
	testing.expect_value(t, engine_text(&e), text_before)
	testing.expect_value(t, engine_set_doc(&e, "other"), Error.Overflow)
	testing.expect_value(t, engine_transition(&e), before)
	testing.expect_value(t, engine_text(&e), text_before)
	ok, err = engine_undo(&e)
	testing.expect(t, !ok)
	testing.expect_value(t, engine_transition(&e), before)
}

// A direct unrecorded edit must not allocate a disposable copy of the source.
Edit_Alloc_Probe :: struct {backing: runtime.Allocator, enabled: bool, source_size, source_allocations: int}
edit_alloc_probe :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
 p := (^Edit_Alloc_Probe)(data)
 if p.enabled && (mode == .Alloc || mode == .Alloc_Non_Zeroed) && size == p.source_size {p.source_allocations += 1}
 return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}
@(test)
transition_edit_avoids_source_copy :: proc(t: ^testing.T) {
 for n in ([2]int{64, 1048576}) {
  text := strings.repeat("x", n, context.temp_allocator)
  probe := Edit_Alloc_Probe{backing=context.allocator, source_size=n}
  a := runtime.Allocator{edit_alloc_probe, &probe}
  e: Engine
  testing.expect_value(t, engine_init(&e, text, config_default(), a, context.allocator), Error.None)
  probe.enabled = true
  ok, err := engine_apply_edit(&e, {0, 0, "y"}, {1, 1}, .Input_Type, false)
  probe.enabled = false
  testing.expect(t, ok && err == .None)
  testing.expect_value(t, probe.source_allocations, 0)
  engine_destroy(&e)
 }
}
