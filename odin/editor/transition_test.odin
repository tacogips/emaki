#+test
package editor

// Tests for the published document Transition (syntax-docs/design.md, Invariant 1).
// The expected numbers are computed independently by counting LF bytes, never by
// calling document_line_at_offset.

import "base:runtime"
import "core:mem"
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
		ok, err = engine_apply_edit(&e, document.Edit{0, 1, "Q\nR\n"}, document.selection_cursor(4), .Input_Type, true)
		testing.expect(t, ok && err == .None, "the same engine accepts the retry")
		testing.expect_value(t, e.revision, rev + 1)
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

// A direct edit builds its result once and copies the source only into the history.
Edit_Alloc_Probe :: struct {
 backing: runtime.Allocator,
 enabled: bool,
 n:       int,
 sizes:   [32]int, // every allocation of at least 64 bytes while enabled
}
edit_alloc_probe :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
 p := (^Edit_Alloc_Probe)(data)
 if p.enabled && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) && size >= 64 && p.n < len(p.sizes) {
  p.sizes[p.n] = size
  p.n += 1
 }
 return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}
count_size :: proc(p: ^Edit_Alloc_Probe, size: int) -> int {
 c := 0
 for s in p.sizes[:p.n] {if s == size {c += 1}}
 return c
}
@(test)
transition_edit_avoids_source_copy :: proc(t: ^testing.T) {
 for n in ([2]int{64, 1048576}) {
  for record in ([2]bool{false, true}) {
   // Lines of 15 bytes and a LF; the expected result and its line starts are built here.
   source, serr := strings.repeat("0123456789abcde\n", n / 16, context.temp_allocator)
   if !testing.expect(t, serr == nil && len(source) == n) {return}
   at := n / 2 + 3
   want, cerr := strings.concatenate({source[:at], "y", source[at:]}, context.temp_allocator)
   if !testing.expect(t, cerr == nil && len(want) == n + 1) {return}
   // lifetime: probe outlives the engine that allocates through it.
   probe := Edit_Alloc_Probe{backing = context.allocator}
   a := runtime.Allocator{edit_alloc_probe, &probe}
   e: Engine
   if !testing.expect_value(t, engine_init(&e, source, config_default(), a, context.allocator), Error.None) {return}
   defer engine_destroy(&e)
   revision := e.revision
   copied := document.history_snapshot_bytes
   context.allocator = a
   probe.enabled = true
   ok, err := engine_apply_edit(&e, {uint(at), uint(at), "y"}, {uint(at + 1), uint(at + 1)}, .Input_Type, record)
   probe.enabled = false
   context.allocator = probe.backing
   testing.expect(t, ok && err == .None)

   M := n + 1
   rows := n / 16 + 1
   testing.expect_value(t, count_size(&probe, n), 1 if record else 0) // the history's own snapshot
   testing.expect_value(t, count_size(&probe, M), 2 if record else 1)
   testing.expect_value(t, count_size(&probe, rows * size_of(uint)), 1 if rows * size_of(uint) >= 64 else 0)
   testing.expect_value(t, document.history_snapshot_bytes - copied, n + M if record else 0)

   testing.expect_value(t, engine_text(&e), want)
   testing.expect_value(t, engine_selection(&e), document.Selection{uint(at + 1), uint(at + 1)})
   testing.expect_value(t, e.revision, revision + 1)
   testing.expect_value(t, document.history_undo_depth(engine_history(&e)), uint(1 if record else 0))
   testing.expect_value(t, document.document_line_count(&e.doc), uint(rows))
   starts, ok_starts := line_starts_of(t, want, rows)
   if !ok_starts {continue}
   wrong := 0
   for start, row in starts {
    if document.document_line_range(&e.doc, uint(row)).from != start {wrong += 1}
   }
   testing.expect_value(t, wrong, 0)
  }
 }
}

// The LF index of text, built from its bytes into exactly rows entries.
line_starts_of :: proc(t: ^testing.T, text: string, rows: int) -> (starts: []uint, ok: bool) {
 out, err := make([]uint, rows, context.temp_allocator)
 if !testing.expect(t, err == nil && rows > 0) {return nil, false}
 count := 1
 for i in 0 ..< len(text) {
  if text[i] == '\n' {
   if count < rows {out[count] = uint(i + 1)}
   count += 1
  }
 }
 if !testing.expect_value(t, count, rows) {return nil, false}
 return out, true
}

// Refuses only the deny-th allocating call while enabled and records the size it asked for.
Deny_One :: struct {
 backing:              runtime.Allocator,
 enabled:              bool,
 calls, deny, refused: int, // refused is the size of the refused request, 0 when none was
}
deny_one_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
 d := (^Deny_One)(data)
 if d.enabled && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
  d.calls += 1
  if d.calls == d.deny {
   d.refused = size
   return nil, .Out_Of_Memory
  }
 }
 return d.backing.procedure(d.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

expect_document :: proc(t: ^testing.T, d: ^document.Document, text: string, starts: []uint, loc := #caller_location) {
 testing.expect(t, document.document_text(d) == text, "document bytes", loc = loc)
 if !testing.expect_value(t, document.document_line_count(d), uint(len(starts)), loc = loc) {return}
 wrong := 0
 for start, row in starts {
  if document.document_line_range(d, uint(row)).from != start {wrong += 1}
 }
 testing.expect_value(t, wrong, 0, loc = loc)
}

// Each of the two allocations of document_build_edit is refused; the destination is zero before
// anything destroys it, the source is intact and the same call then succeeds.
@(test)
transition_builder_refusals_leave_destination_empty :: proc(t: ^testing.T) {
 for n in ([2]int{64, 1048576}) {
  source, serr := strings.repeat("0123456789abcde\n", n / 16, context.temp_allocator)
  if !testing.expect(t, serr == nil && len(source) == n) {return}
  at := n / 2 + 3
  want, cerr := strings.concatenate({source[:at], "y", source[at:]}, context.temp_allocator)
  if !testing.expect(t, cerr == nil && len(want) == n + 1) {return}
  rows := n / 16 + 1
  source_starts, ok1 := line_starts_of(t, source, rows)
  want_starts, ok2 := line_starts_of(t, want, rows)
  if !ok1 || !ok2 {return}
  tr: mem.Tracking_Allocator
  mem.tracking_allocator_init(&tr, context.allocator)
  defer mem.tracking_allocator_destroy(&tr)
  a := mem.tracking_allocator(&tr)
  edit := document.Edit{uint(at), uint(at), "y"}
  src: document.Document
  if !testing.expect_value(t, document.document_init(&src, source, a), document.Error.None) {return}
  for size, i in ([2]int{len(want), rows * size_of(uint)}) {
   // lifetime: deny backs the allocator of dst until document_destroy(&dst) below.
   deny := Deny_One{backing = a, enabled = true, deny = i + 1}
   alloc := runtime.Allocator{deny_one_proc, &deny}
   dst: document.Document
   ok, err := document.document_build_edit(&dst, &src, edit, alloc)
   testing.expect(t, !ok)
   testing.expect_value(t, err, document.Error.Out_Of_Memory)
   testing.expect_value(t, deny.refused, size)
   testing.expect(t, !dst.ready && raw_data(dst.text) == nil && len(dst.text) == 0 && cap(dst.text) == 0, "no text storage")
   testing.expect(t, raw_data(dst.line_starts) == nil && len(dst.line_starts) == 0 && cap(dst.line_starts) == 0, "no index storage")
   expect_document(t, &src, source, source_starts)
   deny.enabled = false
   ok, err = document.document_build_edit(&dst, &src, edit, alloc)
   if testing.expect(t, ok && err == .None) {
    expect_document(t, &dst, want, want_starts)
    document.document_destroy(&dst)
   }
  }
  document.document_destroy(&src)
  testing.expect_value(t, len(tr.allocation_map), 0)
  testing.expect_value(t, len(tr.bad_free_array), 0)
 }
}

// The retained entries of e are exactly these, oldest first, and their charges are its total.
expect_history :: proc(t: ^testing.T, e: ^Engine, done, undone: []document.History_Entry_View, loc := #caller_location) {
 h := engine_history(e)
 total: uint
 if testing.expect_value(t, document.history_undo_depth(h), uint(len(done)), loc = loc) {
  for want, i in done {
   got, found := document.history_undo_at(h, uint(i))
   testing.expect(t, found && got == want, "undo entry", loc = loc)
   total += want.bytes
  }
 }
 if testing.expect_value(t, document.history_redo_depth(h), uint(len(undone)), loc = loc) {
  for want, i in undone {
   got, found := document.history_redo_at(h, uint(i))
   testing.expect(t, found && got == want, "redo entry", loc = loc)
   total += want.bytes
  }
 }
 testing.expect_value(t, document.history_total_bytes(h), total, loc = loc)
 testing.expect(t, !document.history_reduced(h), "nothing evicted", loc = loc)
 testing.expect_value(t, document.history_budget(h), document.DEFAULT_HISTORY_BYTES, loc = loc)
}

// An edit whose undo stack is exactly full is refused at every allocation up to the reserve of
// the push. The same engine stays unchanged and accepts the identical edit afterwards.
@(test)
transition_refused_edit_keeps_full_history_and_retries :: proc(t: ^testing.T) {
 LETTERS := "abcdefghi"
 for n in ([2]int{64, 1048576}) {
  source, serr := strings.repeat("0123456789abcde\n", n / 16, context.temp_allocator)
  if !testing.expect(t, serr == nil && len(source) == n) {return}
  // Every setup edit replaces the first byte, so the k-th text is its letter and the source tail.
  texts: [10]string
  texts[0] = source
  for i in 0 ..< len(LETTERS) {
   text, terr := strings.concatenate({LETTERS[i:i + 1], source[1:]}, context.temp_allocator)
   if !testing.expect(t, terr == nil && len(text) == n) {return}
   texts[i + 1] = text
  }
  // Nine edits and one undo leave the eighth text, eight undo entries and one redo entry.
  current := texts[8]
  at := n / 2 + 3
  want, cerr := strings.concatenate({current[:at], "y", current[at:]}, context.temp_allocator)
  if !testing.expect(t, cerr == nil && len(want) == n + 1) {return}
  rows := n / 16 + 1
  current_starts, ok1 := line_starts_of(t, current, rows)
  want_starts, ok2 := line_starts_of(t, want, rows)
  if !ok1 || !ok2 {return}

  charge := uint(128 + 2 * n)
  done: [9]document.History_Entry_View
  for i in 0 ..< 8 {
   before_sel := document.Selection{} if i == 0 else document.Selection{1, 1}
   done[i] = {texts[i], texts[i + 1], before_sel, {1, 1}, charge}
  }
  redo := [1]document.History_Entry_View{{texts[8], texts[9], {1, 1}, {1, 1}, charge}}
  selected := document.Selection{5, 2}
  next := document.Selection{uint(at + 1), uint(at)}
  edit := document.Edit{uint(at), uint(at), "y"}

  for record in ([2]bool{false, true}) {
   // The requests of the edit in order: result text, line index and, with history, the two
   // snapshot strings, their payload and the doubled undo stack.
   sizes := [6]int{n + 1, rows * size_of(uint), n, n + 1, size_of(document.Snapshot_Payload), 16 * size_of(document.History_Entry)}
   requests := 6 if record else 2
   for ordinal := 1; ordinal <= requests + 1; ordinal += 1 {
    tr: mem.Tracking_Allocator
    mem.tracking_allocator_init(&tr, context.allocator)
    defer mem.tracking_allocator_destroy(&tr)
    // lifetime: deny backs both engines and is read until engine_destroy(&e) below.
    deny := Deny_One{backing = mem.tracking_allocator(&tr), deny = ordinal}
    a := runtime.Allocator{deny_one_proc, &deny}
    first, e: Engine
    if !testing.expect_value(t, engine_init(&first, source, config_default(), a, context.allocator), Error.None) {return}
    for i in 0 ..< len(LETTERS) {
     ok, err := engine_apply_edit(&first, {0, 1, LETTERS[i:i + 1]}, document.selection_cursor(1), .Input_Type, true)
     if !testing.expect(t, ok && err == .None) {engine_destroy(&first); return}
    }
    ok, err := engine_undo(&first)
    if !testing.expect(t, ok && err == .None) {engine_destroy(&first); return}
    // A clone has stacks of exact capacity.
    cloned := engine_clone(&e, &first, a, context.allocator)
    engine_destroy(&first)
    if !testing.expect_value(t, cloned, Error.None) {return}
    defer {
     engine_destroy(&e)
     testing.expect_value(t, len(tr.allocation_map), 0)
     testing.expect_value(t, len(tr.bad_free_array), 0)
    }
    engine_set_selection(&e, selected)
    h := engine_history(&e)
    if !testing.expect(t, len(h.done) == 8 && cap(h.done) == 8 && h.done_head == 0 && len(h.undone) == 1, "the undo stack is full") {return}
    transition := engine_transition(&e)
    if !testing.expect(t, transition != (Transition{}), "a prior transition to preserve") {return}
    revision := e.revision
    done_data, undone_data := raw_data(h.done), raw_data(h.undone)
    undone_cap := cap(h.undone)
    first_before, _ := document.history_undo_at(h, 0)
    before_text := raw_data(first_before.before_doc)
    copied := document.history_snapshot_bytes

    deny.enabled = true
    ok, err = engine_apply_edit(&e, edit, next, .Input_Type, record)
    deny.enabled = false
    if ordinal <= requests {
     testing.expect(t, !ok)
     testing.expect_value(t, err, Error.Out_Of_Memory)
     testing.expect_value(t, deny.calls, ordinal)
     testing.expect_value(t, deny.refused, sizes[ordinal - 1])
     // The refused reserve comes after both snapshots were staged.
     if ordinal == 6 {testing.expect_value(t, document.history_snapshot_bytes - copied, 2 * n + 1)}
     expect_document(t, &e.doc, current, current_starts)
     testing.expect_value(t, engine_selection(&e), selected)
     testing.expect_value(t, e.revision, revision)
     testing.expect_value(t, engine_transition(&e), transition)
     testing.expect(t, raw_data(h.done) == done_data && len(h.done) == 8 && cap(h.done) == 8 && h.done_head == 0, "undo stack storage")
     testing.expect(t, raw_data(h.undone) == undone_data && len(h.undone) == 1 && cap(h.undone) == undone_cap && h.undone_head == 0, "redo stack storage")
     expect_history(t, &e, done[:8], redo[:])
     kept, _ := document.history_undo_at(h, 0)
     testing.expect(t, raw_data(kept.before_doc) == before_text, "snapshot storage")
     ok, err = engine_apply_edit(&e, edit, next, .Input_Type, record)
    } else {
     testing.expect_value(t, deny.calls, requests)
     testing.expect_value(t, deny.refused, 0)
    }
    if !testing.expect(t, ok && err == .None) {return}
    expect_document(t, &e.doc, want, want_starts)
    testing.expect_value(t, engine_selection(&e), next)
    testing.expect_value(t, e.revision, revision + 1)
    row := lf_before(current, at)
    testing.expect_value(t, engine_transition(&e), Transition{kind = .Edit, old_revision = revision, new_revision = revision + 1, first_line = row, last_line = row})
    if record {
     done[8] = {current, want, selected, next, uint(128 + 2 * n + 1)}
     expect_history(t, &e, done[:], nil)
    } else {
     expect_history(t, &e, done[:8], redo[:])
    }
   }
  }
 }
}
