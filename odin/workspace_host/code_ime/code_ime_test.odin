#+test
package emaki_code_ime

import "base:runtime"
import "core:mem"
import "core:testing"
import "../../document"
import ed "../../editor"
import ime "../../../vendor/gekko/ime"

// Decomposed e plus U+0301 gives byte boundaries 0,1,5,6,8,9.
SEED :: "A\U0001F600e\u0301Z"

Fault :: struct {backing: mem.Allocator, calls, fail_at: int}

fault_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.fail_at {return nil, .Out_Of_Memory}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

start :: proc(t: ^testing.T, e: ^ed.Engine, b: ^Binding, a, maps: runtime.Allocator) -> bool {
	if !testing.expect_value(t, ed.engine_init(e, SEED, ed.config_default(), a, maps), ed.Error.None) {return false}
	ed.engine_set_selection(e, {8, 5})
	if !testing.expect_value(t, init(b, e, nil, {}, a, maps), ime.Error.None) {return false}
	publish(b)
	return true
}

@(test)
row_span_of_marked_bytes :: proc(t: ^testing.T) {
	Case :: struct {
		present:                            bool,
		mark_from, mark_to, row_from, row_to, lo, hi: uint,
		ok:                                 bool,
	}
	top := max(uint)
	for c in ([]Case{
		{true, 5, 11, 0, 20, 5, 11, true},
		{true, 5, 11, 7, 12, 0, 4, true},
		{true, 5, 11, 0, 8, 5, 8, true},
		{true, top-2, top, top-1, top, 0, 1, true},
		{true, 5, 11, 0, 5, 0, 0, false},
		{true, 5, 11, 11, 20, 0, 0, false},
		{true, 5, 11, 8, 8, 0, 0, false},
		{true, 7, 7, 0, 20, 0, 0, false},
		{false, 5, 11, 0, 20, 0, 0, false},
	}) {
		lo, hi, ok := mark_span(c.present, c.mark_from, c.mark_to, c.row_from, c.row_to)
		testing.expectf(t, lo == c.lo && hi == c.hi && ok == c.ok, "%v gave %d %d %v", c, lo, hi, ok)
	}
}

stop :: proc(t: ^testing.T, e: ^ed.Engine, b: ^Binding) {
	_ = rollback(b)
	released(b)
	testing.expect(t, destroy(b))
	ed.engine_destroy(e)
}

depths :: proc(e: ^ed.Engine) -> [2]uint {
	h := ed.engine_history(e)
	return {document.history_undo_depth(h), document.history_redo_depth(h)}
}

@(test)
replacement_stays_on_scalar_starts :: proc(t: ^testing.T) {
	// The two kana share their first UTF-8 byte and must not be split there.
	from, to, text := replacement("aなz", "aんz")
	testing.expect_value(t, from, uint(1))
	testing.expect_value(t, to, uint(4))
	testing.expect_value(t, text, "ん")
	from, to, text = replacement("same", "same")
	testing.expect(t, from == to && text == "")
	// The cent sign and G with cedilla differ in their first byte and end in the same one.
	from, to, text = replacement("¢", "Ģ")
	testing.expect(t, from == 0 && to == 2 && text == "Ģ", "a cut fell inside the suffix scalar")
	// Adjacent emoji share three leading bytes.
	from, to, text = replacement("A\U0001F600Z", "A\U0001F601Z")
	testing.expect(t, from == 1 && to == 5 && text == "\U0001F601")
	from, to, text = replacement("", "")
	testing.expect(t, from == 0 && to == 0 && text == "")
	from, to, text = replacement("", "¢")
	testing.expect(t, from == 0 && to == 0 && text == "¢")
	// Prefix and suffix may not overlap on repeated text.
	from, to, text = replacement("aaa", "aaaa")
	testing.expect(t, from == 3 && to == 3 && text == "a")
}

@(test)
bad_ranges_and_text_leave_state :: proc(t: ^testing.T) {
	e: ed.Engine
	b: Binding
	if !start(t, &e, &b, context.allocator, context.allocator) {return}
	defer stop(t, &e, &b)
	s := capture(&b)
	// Unit 2 splits the surrogate pair. The document has six units.
	for r in ([]ime.Range{{2, 0}, {0, 2}, {7, 0}, {6, 1}, {0, max(uint)}, {max(uint), 1}, {ime.NOT_FOUND, 1}}) {
		testing.expect_value(t, insert(&b, s, "x", r), Refusal.Invalid_Range)
		testing.expect_value(t, mark(&b, s, "x", ime.MISSING, r), Refusal.Invalid_Range)
	}
	testing.expect_value(t, mark(&b, s, "\U0001F600", {1, 0}, ime.MISSING), Refusal.Invalid_Range)
	testing.expect_value(t, mark(&b, s, "x", {ime.NOT_FOUND, 1}, ime.MISSING), Refusal.Invalid_Range)
	testing.expect_value(t, insert(&b, s, "\xff", ime.MISSING), Refusal.Invalid_Text)
	testing.expect_value(t, ed.engine_text(&e), SEED)
	testing.expect_value(t, ed.engine_selection(&e), document.Selection{8, 5})
	testing.expect_value(t, depths(&e), [2]uint{0, 0})
	testing.expect_value(t, b.projection, u64(0))
}

// Refuse every staged allocation in turn. Each refusal keeps the committed
// document, projection and history, and the next attempt still works.
@(test)
allocation_refusal_keeps_state :: proc(t: ^testing.T) {
	for commit in ([2]bool{false, true}) {
		count := 0
		for n := 0; n <= count; n += 1 {
			f := Fault{backing = context.allocator}
			a := mem.Allocator{fault_proc, &f}
			e: ed.Engine
			b: Binding
			// Height maps trap on allocation failure, so they use the backing heap.
			if !start(t, &e, &b, a, context.allocator) {return}
			s := capture(&b)
			f.calls, f.fail_at = 0, n
			got := insert(&b, s, "漢字", ime.MISSING) if commit else mark(&b, s, "かな", ime.MISSING, ime.MISSING)
			f.fail_at = 0
			if n == 0 {
				count = f.calls
				testing.expect(t, count > 0 && got == .None)
			} else {
				testing.expect_value(t, got, Refusal.Allocation)
				testing.expect(t, !composing(&b) && !b.preview.ready && !b.candidate.ready)
				testing.expect_value(t, ed.engine_text(&e), SEED)
				testing.expect_value(t, depths(&e), [2]uint{0, 0})
				testing.expect_value(t, insert(&b, s, "x", ime.MISSING), Refusal.None)
				testing.expect_value(t, ed.engine_text(&e), "A\U0001F600xZ")
			}
			stop(t, &e, &b)
		}
	}
}

// An edit that reaches the committed engine under a mark invalidates the undo
// base. Settlement is refused and the next insert targets the live selection.
@(test)
stale_base_refuses_settlement :: proc(t: ^testing.T) {
	e: ed.Engine
	b: Binding
	if !start(t, &e, &b, context.allocator, context.allocator) {return}
	defer stop(t, &e, &b)
	s := capture(&b)
	testing.expect_value(t, mark(&b, s, "かな", ime.MISSING, ime.MISSING), Refusal.None)
	_, err := ed.engine_insert_text(&e, "Q")
	testing.expect_value(t, err, ed.Error.None)
	testing.expect_value(t, insert(&b, s, "漢", ime.MISSING), Refusal.Rejected)
	testing.expect_value(t, mark(&b, s, "か", ime.MISSING, ime.MISSING), Refusal.Rejected)
	testing.expect_value(t, unmark(&b, s), Refusal.Rejected)
	testing.expect_value(t, ed.engine_text(&e), "A\U0001F600QZ")
	testing.expect_value(t, ed.engine_text(visible(&b, &e)), "A\U0001F600かなZ")
	testing.expect_value(t, depths(&e), [2]uint{1, 0})
	testing.expect_value(t, cancel(&b, s), Refusal.None)
	testing.expect(t, !composing(&b) && !b.preview.ready)
	testing.expect_value(t, insert(&b, s, "y", ime.MISSING), Refusal.None)
	testing.expect_value(t, ed.engine_text(&e), "A\U0001F600QyZ")
	testing.expect_value(t, depths(&e), [2]uint{2, 0})
}

// A settlement that history would evict at once cannot be undone, so refuse it.
@(test)
unrecordable_settlement_is_refused :: proc(t: ^testing.T) {
	e: ed.Engine
	b: Binding
	if !start(t, &e, &b, context.allocator, context.allocator) {return}
	defer stop(t, &e, &b)
	ed.engine_history(&e).budget = 0
	s := capture(&b)
	testing.expect_value(t, insert(&b, s, "x", ime.MISSING), Refusal.Rejected)
	testing.expect_value(t, mark(&b, s, "かな", ime.MISSING, ime.MISSING), Refusal.None)
	testing.expect_value(t, unmark(&b, s), Refusal.Rejected)
	testing.expect(t, composing(&b))
	testing.expect_value(t, ed.engine_text(&e), SEED)
	testing.expect_value(t, ed.engine_selection(&e), document.Selection{8, 5})
	testing.expect_value(t, depths(&e), [2]uint{0, 0})
}

@(test)
direction_survives_one_undo_base :: proc(t: ^testing.T) {
	e: ed.Engine
	b: Binding
	if !start(t, &e, &b, context.allocator, context.allocator) {return}
	defer stop(t, &e, &b)
	s := capture(&b)
	testing.expect_value(t, mark(&b, s, "かな", {1, 1}, ime.MISSING), Refusal.None)
	testing.expect_value(t, ed.engine_text(visible(&b, &e)), "A\U0001F600かなZ")
	testing.expect_value(t, ed.engine_text(&e), SEED)
	testing.expect_value(t, ime.selected_range(&b.session), ime.Range{4, 1})
	testing.expect_value(t, ime.marked_range(&b.session), ime.Range{3, 2})
	testing.expect_value(t, mark(&b, s, "かんじ", ime.MISSING, ime.MISSING), Refusal.None)
	testing.expect_value(t, insert(&b, s, "漢字", ime.MISSING), Refusal.None)
	testing.expect_value(t, ed.engine_text(&e), "A\U0001F600漢字Z")
	testing.expect_value(t, depths(&e), [2]uint{1, 0})
	applied, err := ed.engine_undo(&e)
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, ed.engine_text(&e), SEED)
	testing.expect_value(t, ed.engine_selection(&e), document.Selection{8, 5})
	applied, err = ed.engine_redo(&e)
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, ed.engine_selection(&e), document.Selection{11, 11})
}

// A preview must retain the immutable history snapshot instead of cloning it.
@(test)
projection_retains_snapshot_storage :: proc(t: ^testing.T) {
 e: ed.Engine
 b: Binding
 if !start(t, &e, &b, context.allocator, context.allocator) {return}
 defer stop(t, &e, &b)
 ok, err := ed.engine_insert_text(&e, "x")
 testing.expect(t, ok && err == .None)
 base, found := document.history_undo_at(ed.engine_history(&e), 0)
 testing.expect(t, found && len(base.before_doc) > 0)
 testing.expect_value(t, mark(&b, capture(&b), "q", ime.MISSING, ime.MISSING), Refusal.None)
 projected, pfound := document.history_undo_at(ed.engine_history(visible(&b, &e)), 0)
 testing.expect(t, pfound && raw_data(base.before_doc) == raw_data(projected.before_doc), "projection copied retained snapshot")
}

@(test)
projection_preserves_both_retained_stacks :: proc(t: ^testing.T) {
 for count in ([3]int{0, 2, 128}) {
  f := Fault{backing=context.allocator}
  a := mem.Allocator{fault_proc, &f}
  e: ed.Engine
  b: Binding
  if !start(t, &e, &b, a, context.allocator) {return}
  h := ed.engine_history(&e)
  for i in 0 ..< count {
   entry: document.History_Entry
   testing.expect_value(t, document.entry_init_with_bytes(&entry, "before", "after", {6, 1}, {5, 0}, uint(i + 1), a), document.Error.None)
   testing.expect_value(t, document.history_push(h, &entry), document.Error.None)
  }
  for _ in 0 ..< count / 2 {
   entry: document.History_Entry
   found, err := document.history_undo(h, &entry)
   testing.expect(t, found && err == .None)
   document.entry_destroy(&entry)
  }
  reference: document.History
  testing.expect_value(t, document.history_clone(&reference, h, a), document.Error.None)
  testing.expect_value(t, mark(&b, capture(&b), "q", ime.MISSING, ime.MISSING), Refusal.None)
  projected := ed.engine_history(visible(&b, &e))
  testing.expect_value(t, document.history_undo_depth(projected), document.history_undo_depth(h))
  testing.expect_value(t, document.history_redo_depth(projected), document.history_redo_depth(h))
  for i in 0 ..< count {
   base, preview, deep: document.History_Entry_View
   found_base, found_preview, found_deep: bool
   if i < count / 2 {
    base, found_base = document.history_redo_at(h, uint(i))
    preview, found_preview = document.history_redo_at(projected, uint(i))
    deep, found_deep = document.history_redo_at(&reference, uint(i))
   } else {
    idx := uint(i - count / 2)
    base, found_base = document.history_undo_at(h, idx)
    preview, found_preview = document.history_undo_at(projected, idx)
    deep, found_deep = document.history_undo_at(&reference, idx)
   }
   testing.expect(t, found_base && found_preview && found_deep)
   testing.expect(t, base == preview && base == deep)
   testing.expect(t, raw_data(base.before_doc) == raw_data(preview.before_doc))
   testing.expect(t, raw_data(base.after_doc) == raw_data(preview.after_doc))
   testing.expect(t, raw_data(base.before_doc) != raw_data(deep.before_doc))
   testing.expect(t, raw_data(base.after_doc) != raw_data(deep.after_doc))
  }
  testing.expect_value(t, ed.engine_selection(&e), document.Selection{8, 5})
  f.calls = 0
  testing.expect_value(t, cancel(&b, capture(&b)), Refusal.None)
  testing.expect_value(t, f.calls, 0)
  document.history_destroy(&reference)
  stop(t, &e, &b)
 }
}
