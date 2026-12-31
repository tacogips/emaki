#+test
package emaki_code_ime

import "../../document/edit_texts"
import "core:slice"
import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "../../document"
import "../../heightmap"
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

// Builds the fixture engine and binding. On failure both are released and nothing is left
// for the caller; on success the caller owns both and releases them with stop.
start_binding :: proc(e: ^ed.Engine, b: ^Binding, a, maps: runtime.Allocator) -> (engine_err: ed.Error, bind_err: ime.Error) {
	if engine_err = ed.engine_init(e, SEED, ed.config_default(), a, maps); engine_err != .None {return}
	ed.engine_set_selection(e, {8, 5})
	if bind_err = init(b, e, nil, {}, a, maps); bind_err != .None {
		ed.engine_destroy(e)
		return
	}
	publish(b)
	return
}

start :: proc(t: ^testing.T, e: ^ed.Engine, b: ^Binding, a, maps: runtime.Allocator) -> bool {
	engine_err, bind_err := start_binding(e, b, a, maps)
	engine_ok := testing.expect_value(t, engine_err, ed.Error.None)
	bind_ok := testing.expect_value(t, bind_err, ime.Error.None)
	return engine_ok && bind_ok
}

@(test)
refused_binding_setup_releases_the_engine :: proc(t: ^testing.T) {
	// lifetime: track, f and both allocators outlive every engine and binding in this test.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	backing := mem.tracking_allocator(&track)
	f := Fault{backing = backing}
	a := mem.Allocator{fault_proc, &f}

	// Count what the engine alone allocates, so the next refusal lands on the binding's snapshot.
	probe: ed.Engine
	if !testing.expect_value(t, ed.engine_init(&probe, SEED, ed.config_default(), a, backing), ed.Error.None) {return}
	ed.engine_set_selection(&probe, {8, 5})
	engine_calls := f.calls
	ed.engine_destroy(&probe)
	testing.expect_value(t, len(track.allocation_map), 0)

	e: ed.Engine
	b: Binding
	f.calls, f.fail_at = 0, engine_calls + 1
	engine_err, bind_err := start_binding(&e, &b, a, backing)
	f.fail_at = 0
	testing.expect_value(t, engine_err, ed.Error.None)
	testing.expect_value(t, bind_err, ime.Error.Allocation)
	testing.expect(t, !b.inited)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	// Keeps a failing run from handing the retry an initialized engine.
	if e.ready {ed.engine_destroy(&e)}

	if !start(t, &e, &b, a, backing) {return}
	stop(t, &e, &b)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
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
 base, found := document.edit_history_undo_at(ed.engine_history(&e), 0)
 testing.expect(t, found && len(base.removed) > 0)
 testing.expect_value(t, mark(&b, capture(&b), "q", ime.MISSING, ime.MISSING), Refusal.None)
 projected, pfound := document.edit_history_undo_at(ed.engine_history(visible(&b, &e)), 0)
 testing.expect(t, pfound && raw_data(base.removed) == raw_data(projected.removed), "projection copied retained edit bytes")
}

Seed_Step :: enum u8 {None, Record, Unrecorded, Undo}

// Records an insertion and removes it unrecorded, then undoes half the entries.
seed_retained :: proc(e: ^ed.Engine, count: int, f: ^Fault, deny: Seed_Step) -> (failed: Seed_Step, steps: int) {
	refuse :: proc(f: ^Fault, on: bool) {if on {f.calls, f.fail_at = 0, 1}}
	for _ in 0 ..< count {
		steps += 1
		refuse(f, deny == .Record)
		sel := document.Selection{8, 5}
		ok, err := ed.engine_apply_edit(e, {0, 0, "x"}, sel, .Programmatic, true)
		if !ok || err != .None {return .Record, steps}
		steps += 1
		refuse(f, deny == .Unrecorded)
		ok, err = ed.engine_apply_edit(e, {0, 1, ""}, sel, .Programmatic, false)
		if !ok || err != .None {return .Unrecorded, steps}
	}
	for _ in 0 ..< count / 2 {
		steps += 1
		refuse(f, deny == .Undo)
		found, err := ed.engine_undo(e)
		if !found || err != .None {return .Undo, steps}
	}
	return
}

same_edit_view :: proc(a, b: document.Edit_View) -> bool {
	return a.from == b.from && a.removed == b.removed && a.inserted == b.inserted &&
	       a.before_sel == b.before_sel && a.after_sel == b.after_sel && a.bytes == b.bytes &&
	       slice.equal(a.bridge, b.bridge) && slice.equal(a.bridge_text, b.bridge_text)
}

@(test)
refused_retained_seed_stops_and_releases :: proc(t: ^testing.T) {
	COUNT :: 2
	for deny in ([3]Seed_Step{.Record, .Unrecorded, .Undo}) {
		// lifetime: track and f outlive every engine and binding of this iteration.
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		backing := mem.tracking_allocator(&track)
		f := Fault{backing = backing}
		a := mem.Allocator{fault_proc, &f}
		e: ed.Engine
		b: Binding
		if !start(t, &e, &b, a, backing) {return}
		failed, steps := seed_retained(&e, COUNT, &f, deny)
		f.fail_at = 0
		stop(t, &e, &b)
		testing.expect_value(t, failed, deny)
		// No step follows the refused one.
		want := 1 if deny == .Record else 2 if deny == .Unrecorded else 2 * COUNT + 1
		testing.expect_value(t, steps, want)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)

		if !start(t, &e, &b, a, backing) {return}
		retried, _ := seed_retained(&e, COUNT, &f, .None)
		testing.expect_value(t, retried, Seed_Step.None)
		testing.expect_value(t, depths(&e), [2]uint{1, 1})
		stop(t, &e, &b)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
}

@(test)
projection_preserves_both_retained_stacks :: proc(t: ^testing.T) {
 for count in ([3]int{0, 2, 128}) {
  f := Fault{backing=context.allocator}
  a := mem.Allocator{fault_proc, &f}
  e: ed.Engine
  b: Binding
  if !start(t, &e, &b, a, context.allocator) {return}
  defer stop(t, &e, &b)
  h := ed.engine_history(&e)
  seeded, _ := seed_retained(&e, count, &f, .None)
  if !testing.expect_value(t, seeded, Seed_Step.None) {return}
  reference: document.Edit_History
  // Released before stop: defers run in reverse order. A refused clone leaves it unready.
  defer if reference.ready {document.edit_history_destroy(&reference)}
  if !testing.expect_value(t, document.edit_history_clone(&reference, h, a), document.Error.None) {return}
  if !testing.expect_value(t, mark(&b, capture(&b), "q", ime.MISSING, ime.MISSING), Refusal.None) {return}
  projected := ed.engine_history(visible(&b, &e))
  testing.expect_value(t, document.history_undo_depth(projected), document.history_undo_depth(h))
  testing.expect_value(t, document.history_redo_depth(projected), document.history_redo_depth(h))
  for i in 0 ..< count {
   base, preview, deep: document.Edit_View
   found_base, found_preview, found_deep: bool
   if i < count / 2 {
    base, found_base = document.edit_history_redo_at(h, uint(i))
    preview, found_preview = document.edit_history_redo_at(projected, uint(i))
    deep, found_deep = document.edit_history_redo_at(&reference, uint(i))
   } else {
    idx := uint(i - count / 2)
    base, found_base = document.edit_history_undo_at(h, idx)
    preview, found_preview = document.edit_history_undo_at(projected, idx)
    deep, found_deep = document.edit_history_undo_at(&reference, idx)
   }
   testing.expect(t, found_base && found_preview && found_deep)
   testing.expect(t, same_edit_view(base, preview) && same_edit_view(base, deep))
   testing.expect(t, raw_data(base.inserted) == raw_data(preview.inserted))
   testing.expect(t, raw_data(base.inserted) != raw_data(deep.inserted))
  }
  testing.expect_value(t, ed.engine_selection(&e), document.Selection{8, 5})
  f.calls = 0
  testing.expect_value(t, cancel(&b, capture(&b)), Refusal.None)
  testing.expect_value(t, f.calls, 0)
 }
}

// Snapshot lengths that nothing else in these tests allocates, so a copy of a retained
// snapshot shows up as an allocation of one of them.
OLD_BEFORE :: 5000
OLD_AFTER :: 6000

Copy_Watch :: struct {backing: mem.Allocator, old_copies: int}

copy_watch_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	w := (^Copy_Watch)(data)
	if (mode == .Alloc || mode == .Alloc_Non_Zeroed) && (size == OLD_BEFORE || size == OLD_AFTER) {w.old_copies += 1}
	return w.backing.procedure(w.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// The test's whole-text snapshots and charges are computed from the fixture.
populated_entry :: proc(after: string, i: int) -> document.History_Entry_View {
	bridge := uint(0 if i == 0 else 24 + OLD_AFTER)
	return {SEED, after, {8, 5}, {8, 5}, document.ENTRY_OVERHEAD + OLD_AFTER + bridge}
}

populate :: proc(t: ^testing.T, e: ^ed.Engine, count: int) -> bool {
	letters, lerr := strings.repeat("a", OLD_AFTER, context.temp_allocator)
	if !testing.expect(t, lerr == nil) {return false}
	for _ in 0 ..< count {
		sel := document.Selection{8, 5}
		ok, err := ed.engine_apply_edit(e, {0, 0, letters}, sel, .Programmatic, true)
		if !testing.expect(t, ok && err == .None) {return false}
		ok, err = ed.engine_apply_edit(e, {0, OLD_AFTER, ""}, sel, .Programmatic, false)
		if !testing.expect(t, ok && err == .None) {return false}
	}
	for _ in 0 ..< count / 2 {
		found, err := ed.engine_undo(e)
		if !testing.expect(t, found && err == .None) {return false}
	}
	return true
}

MOST_ENTRIES :: 136

// Everything one engine must show, written out from the fixture inputs and the steps by hand.
Side :: struct {
	text:          string,
	sel:           document.Selection,
	revision:      u64, // revisions since the start
	scroll:        f32,
	undo, redo:    [MOST_ENTRIES]document.History_Entry_View, // oldest first
	undos, redos:  int,
	reduced:       bool,
	pending:       uint,
}

// A recorded edit appends one undo entry and clears redo.
recorded_edit :: proc(t: ^testing.T, s: ^Side, before, after: string, before_sel, after_sel: document.Selection, bytes: uint) {
	if !testing.expect(t, s.undos < MOST_ENTRIES) {return}
	s.undo[s.undos] = {before, after, before_sel, after_sel, bytes}
	s.undos += 1
	s.redos = 0
}

// The name of the first observation of e that differs from want, or "" when none does.
difference :: proc(e: ^ed.Engine, want: ^Side, start_revision: u64) -> string {
	if ed.engine_revision(e) - start_revision != want.revision {return "revision"}
	if ed.engine_text(e) != want.text {return "text"}
	if ed.engine_selection(e) != want.sel {return "selection"}
	if ed.engine_scroll_top(e) != want.scroll {return "scroll"}
	h := ed.engine_history(e)
	if document.history_undo_depth(h) != uint(want.undos) {return "undo depth"}
	if document.history_redo_depth(h) != uint(want.redos) {return "redo depth"}
	total := want.pending
	for undo in ([2]bool{true, false}) {
		entries, ok := edit_texts.stack(h, ed.engine_text(e), undo)
		defer edit_texts.destroy(entries)
		stack := want.undo[:want.undos] if undo else want.redo[:want.redos]
		field := "undo entry" if undo else "redo entry"
		if !ok || len(entries) != len(stack) {return field}
		for entry, i in entries {
			if entry != stack[i] {return field}
			total += stack[i].bytes
		}
	}
	if document.history_total_bytes(h) != total {return "total"}
	if document.history_reduced(h) != want.reduced {return "reduced"}
	return ""
}

Control_Step :: enum u8 {Insert, Mark}

// Runs one prerequisite of the selection controls. Not ok means stop: the edit was refused or no
// committed entry is live to mutate.
control_step :: proc(b: ^Binding, e: ^ed.Engine, step: Control_Step) -> (r: Refusal, ok: bool) {
	switch step {
	case .Insert: r = insert(b, capture(b), "x", ime.MISSING)
	case .Mark: r = mark(b, capture(b), "q", ime.MISSING, ime.MISSING)
	}
	if r != .None {return r, false}
	h := ed.engine_history(e)
	return r, h.done_head < len(h.done)
}

// Controls: a wrong preview revision and a wrong retained entry with the same depth and total are
// both detected.
expect_controls :: proc(t: ^testing.T, e: ^ed.Engine, b: ^Binding, committed, shown: ^Side, start_revision: u64) {
	seen := visible(b, e)
	seen.revision += 1
	testing.expect_value(t, difference(seen, shown, start_revision), "revision")
	seen.revision -= 1
	h := ed.engine_history(e)
	if !testing.expect(t, h.done_head < len(h.done), "no committed entry to mutate") {return}
	h.done[h.done_head].before_sel.head += 1
	testing.expect_value(t, difference(e, committed, start_revision), "undo entry")
	h.done[h.done_head].before_sel.head -= 1
	testing.expect_value(t, difference(e, committed, start_revision), "")
}

@(test)
selection_control_stops_on_refused_setup :: proc(t: ^testing.T) {
	for denied in ([2]Control_Step{.Insert, .Mark}) {
		// lifetime: f outlives the engine and binding allocated through it.
		f := Fault{backing = context.allocator}
		a := mem.Allocator{fault_proc, &f}
		e: ed.Engine
		b: Binding
		if !start(t, &e, &b, a, context.allocator) {return}
		defer stop(t, &e, &b)
		revision := ed.engine_revision(&e)
		if denied == .Mark {
			_, inserted := control_step(&b, &e, .Insert)
			if !testing.expect(t, inserted) {return}
		}
		projection := b.projection
		f.calls, f.fail_at = 0, 1
		r, ok := control_step(&b, &e, denied)
		f.fail_at = 0
		testing.expect_value(t, r, Refusal.Allocation)
		testing.expect(t, !ok, "a refused setup step let the control continue")
		testing.expect(t, !composing(&b) && b.projection == projection)
		testing.expect_value(t, len(ed.engine_history(&e).done), 0 if denied == .Insert else 1)

		if denied == .Insert {
			_, inserted := control_step(&b, &e, .Insert)
			if !testing.expect(t, inserted) {return}
		}
		_, marked := control_step(&b, &e, .Mark)
		if !testing.expect(t, marked) {return}
		committed := Side{text = SEED, sel = {8, 5}}
		recorded_edit(t, &committed, SEED, "A\U0001F600xZ", {8, 5}, {6, 6}, 132)
		committed.text, committed.sel, committed.revision = "A\U0001F600xZ", {6, 6}, 1
		shown := committed
		shown.text, shown.sel, shown.revision = "A\U0001F600xqZ", {7, 7}, 2
		shown.pending = 25
		expect_controls(t, &e, &b, &committed, &shown, revision)
	}
}

// Checks the committed engine and the visible one against their own expectations. `shown` is nil
// when nothing is marked, and then the visible engine is the committed one.
expect_state :: proc(t: ^testing.T, e: ^ed.Engine, b: ^Binding, committed, shown: ^Side, mark: ime.Range, start_revision, projection: u64, copied: int, loc := #caller_location) {
	seen := visible(b, e)
	testing.expect_value(t, seen != e, shown != nil, loc = loc)
	testing.expect_value(t, difference(e, committed, start_revision), "", loc = loc)
	testing.expect_value(t, difference(seen, shown if shown != nil else committed, start_revision), "", loc = loc)
	testing.expect_value(t, ime.marked_range(&b.session), mark, loc = loc)
	testing.expect_value(t, b.projection, projection, loc = loc)
	testing.expect_value(t, document.history_snapshot_bytes, copied, loc = loc)
	document.history_snapshot_bytes = 0
}

@(test)
projection_and_settlement_match_hand_written_states :: proc(t: ^testing.T) {
	E :: document.ENTRY_OVERHEAD
	letters, lerr := strings.repeat("a", OLD_AFTER, context.temp_allocator)
	if !testing.expect(t, lerr == nil) {return}
	after, aerr := strings.concatenate({letters, SEED}, context.temp_allocator)
	if !testing.expect(t, aerr == nil) {return}
	for count in ([3]int{0, 2, 128}) {
		// lifetime: watch outlives every engine and binding allocated through it.
		watch := Copy_Watch{backing = context.allocator}
		a := mem.Allocator{copy_watch_proc, &watch}
		e: ed.Engine
		b: Binding
		if !start(t, &e, &b, a, context.allocator) {return}
		defer stop(t, &e, &b)
		if !populate(t, &e, count) {return}
		ed.engine_set_viewport_height(&e, 4 * heightmap.line_height(&e.hm))
		context.allocator = a
		watch.old_copies = 0
		document.history_snapshot_bytes = 0
		rev := ed.engine_revision(&e)
		steps := b.projection
		none := ime.MISSING

		committed := Side{text = SEED, sel = {8, 5}, undos = count - count / 2, redos = count / 2}
		for i in 0 ..< committed.undos {committed.undo[i] = populated_entry(after, i)}
		// The newest entry was undone first, so it is the oldest of the redo stack.
		for i in 0 ..< committed.redos {committed.redo[i] = populated_entry(after, count - 1 - i)}
		// The preview keeps the history of its base and records nothing.
		preview_of :: proc(base: ^Side, text: string, sel: document.Selection, bytes: uint) -> (p: Side) {
			p = base^
			p.text, p.sel, p.revision = text, sel, base.revision + 1
			if p.undos + p.redos != 0 {p.pending = 24 + bytes}
			return
		}

		testing.expect_value(t, mark(&b, capture(&b), "か", ime.MISSING, ime.MISSING), Refusal.None)
		steps += 1
		shown := preview_of(&committed, "A\U0001F600かZ", {8, 8}, 6)
		expect_state(t, &e, &b, &committed, &shown, {3, 1}, rev, steps, 6 if count != 0 else 0)
		testing.expect_value(t, mark(&b, capture(&b), "かな", ime.MISSING, ime.MISSING), Refusal.None)
		steps += 1
		shown = preview_of(&committed, "A\U0001F600かなZ", {11, 11}, 9)
		expect_state(t, &e, &b, &committed, &shown, {3, 2}, rev, steps, 9 if count != 0 else 0)
		testing.expect_value(t, cancel(&b, capture(&b)), Refusal.None)
		steps += 1
		expect_state(t, &e, &b, &committed, nil, none, rev, steps, 0)

		// A direct insert records one entry and clears redo.
		inserted, insert_ok := control_step(&b, &e, .Insert)
		if !testing.expectf(t, insert_ok, "direct insert: %v", inserted) {return}
		steps += 1
		recorded_edit(t, &committed, SEED, "A\U0001F600xZ", {8, 5}, {6, 6}, 132 if count == 0 else 6156)
		committed.text, committed.sel, committed.revision = "A\U0001F600xZ", {6, 6}, 1
		expect_state(t, &e, &b, &committed, nil, none, rev, steps, 4 if count == 0 else 6004)

		marked, mark_ok := control_step(&b, &e, .Mark)
		if !testing.expectf(t, mark_ok, "preview mark: %v", marked) {return}
		steps += 1
		shown = preview_of(&committed, "A\U0001F600xqZ", {7, 7}, 1)
		expect_state(t, &e, &b, &committed, &shown, {4, 1}, rev, steps, 1)
		expect_controls(t, &e, &b, &committed, &shown, rev)

		testing.expect_value(t, insert(&b, capture(&b), "漢", ime.MISSING), Refusal.None)
		steps += 1
		recorded_edit(t, &committed, "A\U0001F600xZ", "A\U0001F600x漢Z", {6, 6}, {9, 9}, 131)
		committed.text, committed.sel, committed.revision = "A\U0001F600x漢Z", {9, 9}, 2
		expect_state(t, &e, &b, &committed, nil, none, rev, steps, 3)

		testing.expect_value(t, mark(&b, capture(&b), "に", ime.MISSING, ime.MISSING), Refusal.None)
		steps += 1
		shown = preview_of(&committed, "A\U0001F600x漢にZ", {12, 12}, 3)
		expect_state(t, &e, &b, &committed, &shown, {5, 1}, rev, steps, 3)
		testing.expect_value(t, unmark(&b, capture(&b)), Refusal.None)
		steps += 1
		recorded_edit(t, &committed, "A\U0001F600x漢Z", "A\U0001F600x漢にZ", {9, 9}, {12, 12}, 131)
		committed.text, committed.sel, committed.revision = "A\U0001F600x漢にZ", {12, 12}, 3
		expect_state(t, &e, &b, &committed, nil, none, rev, steps, 3)
		testing.expect_value(t, watch.old_copies, 0)

		// A budget that holds one entry evicts every older one.
		ed.engine_history(&e).budget = E + 1
		testing.expect_value(t, insert(&b, capture(&b), "y", ime.MISSING), Refusal.None)
		steps += 1
		committed.undos, committed.reduced = 0, true
		recorded_edit(t, &committed, "A\U0001F600x漢にZ", "A\U0001F600x漢にyZ", {12, 12}, {13, 13}, 129)
		committed.text, committed.sel, committed.revision = "A\U0001F600x漢にyZ", {13, 13}, 4
		expect_state(t, &e, &b, &committed, nil, none, rev, steps, 1)

		// Undo moves the one entry to redo. The binding publishes nothing for it.
		applied, uerr := ed.engine_undo(&e)
		testing.expect(t, applied && uerr == .None)
		committed.redo[0] = committed.undo[0]
		committed.undos, committed.redos = 0, 1
		committed.text, committed.sel, committed.revision = "A\U0001F600x漢にZ", {12, 12}, 5
		expect_state(t, &e, &b, &committed, nil, none, rev, steps, 0)

		s := capture(&b)
		testing.expect_value(t, mark(&b, s, "q", ime.MISSING, ime.MISSING), Refusal.None)
		steps += 1
		shown = preview_of(&committed, "A\U0001F600x漢にqZ", {13, 13}, 1)
		// The pending preview step uses the remaining budget on its clone.
		shown.redos, shown.pending = 0, 0
		expect_state(t, &e, &b, &committed, &shown, {6, 1}, rev, steps, 1)

		// An external edit moves the committed engine only and clears its redo. The preview
		// keeps the text and history of its base.
		_, ierr := ed.engine_insert_text(&e, "Q")
		testing.expect_value(t, ierr, ed.Error.None)
		recorded_edit(t, &committed, "A\U0001F600x漢にZ", "A\U0001F600x漢にQZ", {12, 12}, {13, 13}, 129)
		committed.text, committed.sel, committed.revision = "A\U0001F600x漢にQZ", {13, 13}, 6
		expect_state(t, &e, &b, &committed, &shown, {6, 1}, rev, steps, 1)

		// The base changed under the mark: settlement is refused and publishes nothing.
		testing.expect_value(t, insert(&b, s, "z", ime.MISSING), Refusal.Rejected)
		expect_state(t, &e, &b, &committed, &shown, {6, 1}, rev, steps, 0)
		testing.expect_value(t, cancel(&b, s), Refusal.None)
		steps += 1
		expect_state(t, &e, &b, &committed, nil, none, rev, steps, 0)

		ed.engine_history(&e).budget = document.DEFAULT_HISTORY_BYTES
		testing.expect_value(t, insert(&b, capture(&b), "z", ime.MISSING), Refusal.None)
		steps += 1
		recorded_edit(t, &committed, "A\U0001F600x漢にQZ", "A\U0001F600x漢にQzZ", {13, 13}, {14, 14}, 129)
		committed.text, committed.sel, committed.revision = "A\U0001F600x漢にQzZ", {14, 14}, 7
		expect_state(t, &e, &b, &committed, nil, none, rev, steps, 1)
	}
}

// Every refused allocation of a settlement over populated stacks keeps the same engine,
// stacks and snapshot storage, and the same engine then settles.
@(test)
refused_settlement_keeps_populated_history :: proc(t: ^testing.T) {
	refused := 0
	for n := 1; ; n += 1 {
		// lifetime: f outlives the engine and binding allocated through it.
		f := Fault{backing = context.allocator}
		a := mem.Allocator{fault_proc, &f}
		e: ed.Engine
		b: Binding
		if !start(t, &e, &b, a, context.allocator) {return}
		defer stop(t, &e, &b)
		if !populate(t, &e, 2) {return}
		h := ed.engine_history(&e)
		undo_view, ufound := document.edit_history_undo_at(h, 0)
		redo_view, rfound := document.edit_history_redo_at(h, 0)
		if !testing.expect(t, ufound && rfound) {return}
		s := capture(&b)
		f.calls, f.fail_at = 0, n
		got := insert(&b, s, "漢字", ime.MISSING)
		f.fail_at = 0
		if got == .None {
			testing.expect_value(t, ed.engine_text(&e), "A\U0001F600漢字Z")
			testing.expect_value(t, depths(&e), [2]uint{2, 0})
			break
		}
		if !testing.expect_value(t, got, Refusal.Allocation) {return}
		refused += 1
		testing.expect(t, !b.candidate.ready && !b.preview.ready && !composing(&b))
		testing.expect_value(t, ed.engine_text(&e), SEED)
		testing.expect_value(t, depths(&e), [2]uint{1, 1})
		after_undo, _ := document.edit_history_undo_at(h, 0)
		after_redo, _ := document.edit_history_redo_at(h, 0)
		testing.expect(t, same_edit_view(after_undo, undo_view) && same_edit_view(after_redo, redo_view) && raw_data(after_undo.inserted) == raw_data(undo_view.inserted) && raw_data(after_redo.inserted) == raw_data(redo_view.inserted))
		testing.expect_value(t, insert(&b, s, "漢字", ime.MISSING), Refusal.None)
		testing.expect_value(t, ed.engine_text(&e), "A\U0001F600漢字Z")
		testing.expect_value(t, depths(&e), [2]uint{2, 0})
	}
	testing.expect(t, refused > 3, "no staged allocation was refused")
}

// A preview and its settlement keep the scroll while the caret is in view and reveal it
// when it is not.
@(test)
projection_keeps_scroll_until_the_caret_leaves_the_viewport :: proc(t: ^testing.T) {
	for caret_row in ([2]int{-1, 0}) {
		e: ed.Engine
		b: Binding
		lines, lerr := strings.repeat("line\n", 40, context.temp_allocator)
		if !testing.expect(t, lerr == nil && len(lines) == 200) {return}
		if !testing.expect_value(t, ed.engine_init(&e, lines, ed.config_default(), context.allocator, context.allocator), ed.Error.None) {return}
		height := heightmap.line_height(&e.hm)
		ed.engine_set_viewport_height(&e, 4 * height)
		ed.engine_scroll_to(&e, 10 * height)
		if !testing.expect_value(t, ed.engine_scroll_top(&e), 10 * height) {ed.engine_destroy(&e); return}
		// Row 12 lies inside the viewport of rows 10 to 13; row 0 does not.
		row := 12 if caret_row < 0 else caret_row
		ed.engine_set_selection(&e, {uint(5 * row), uint(5 * row)})
		if !testing.expect_value(t, init(&b, &e, nil, {}, context.allocator, context.allocator), ime.Error.None) {ed.engine_destroy(&e); return}
		publish(&b)
		defer stop(t, &e, &b)
		want := 10 * height if caret_row < 0 else 0
		testing.expect_value(t, mark(&b, capture(&b), "q", ime.MISSING, ime.MISSING), Refusal.None)
		testing.expect_value(t, ed.engine_scroll_top(visible(&b, &e)), want)
		testing.expect_value(t, ed.engine_scroll_top(&e), 10 * height)
		testing.expect_value(t, unmark(&b, capture(&b)), Refusal.None)
		testing.expect_value(t, ed.engine_scroll_top(&e), want)
	}
}

@(test)
settles_in_a_file_above_half_the_budget :: proc(t: ^testing.T) {
	source, serr := strings.repeat("a", 1024 * 1024)
	if !testing.expect(t, serr == nil) {return}
	defer delete(source)
	for budget in ([3]uint{1024 * 1024, 130, 129}) {
		e: ed.Engine
		b: Binding
		if !start(t, &e, &b, context.allocator, context.allocator) {return}
		defer stop(t, &e, &b)
		if !testing.expect_value(t, ed.engine_set_doc(&e, source), ed.Error.None) {return}
		ed.engine_set_selection(&e, {0, 1})
		h := ed.engine_history(&e)
		h.budget = budget
		publish(&b)
		scope := capture(&b)
		if !testing.expect_value(t, mark(&b, scope, "x", ime.MISSING, ime.MISSING), Refusal.None) {return}
		revision := ed.engine_revision(&e)
		got := unmark(&b, scope)
		if budget == 129 {
			testing.expect_value(t, got, Refusal.Rejected)
			testing.expect(t, ed.engine_text(&e) == source && ed.engine_revision(&e) == revision && composing(&b))
			testing.expect_value(t, document.history_undo_depth(h), uint(0))
		} else {
			testing.expect_value(t, got, Refusal.None)
			live := ed.engine_text(&e)
			testing.expect(t, len(live) == len(source) && live[:1] == "x" && live[1:] == source[1:])
			testing.expect_value(t, document.history_undo_depth(h), uint(1))
			testing.expect_value(t, document.history_total_bytes(h), uint(130))
		}
	}
}

@(test)
equal_reconversion :: proc(t: ^testing.T) {
	for action in ([?]string{"insert", "unmark", "host"}) {
		e: ed.Engine
		b: Binding
		if !start(t, &e, &b, context.allocator, {}) {return}
		defer stop(t, &e, &b)
		scope := capture(&b)
		testing.expect_value(t, mark(&b, scope, "e\u0301", {0, 2}, ime.MISSING), Refusal.None)
		testing.expect(t, composing(&b))
		switch action {
		case "insert": testing.expect_value(t, insert(&b, scope, "e\u0301", ime.MISSING), Refusal.None)
		case "unmark": testing.expect_value(t, unmark(&b, scope), Refusal.None)
		case "host": testing.expect_value(t, settle(&b), Refusal.None)
		}
		testing.expectf(t, ed.engine_selection(&e) == document.selection_cursor(8), "%s: caret after reconversion", action)
		testing.expect_value(t, ed.engine_text(&e), SEED)
		testing.expect_value(t, document.history_undo_depth(&e.history), uint(0))
		testing.expect_value(t, document.history_redo_depth(&e.history), uint(0))
		testing.expect(t, !composing(&b))
		view := ime.session_read(&b.session)
		testing.expect(t, view.sel_lo == 8 && view.sel_hi == 8)
	}
}
