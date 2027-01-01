package document

// Bounded undo/redo history (Rust history.rs, Lean Emaki/History.lean).
//
// Orientation: `done` and `undone` are both stored oldest-first; the back of
// each array is the next entry to pop. Eviction takes from the front: the live
// entries of a stack start at its head, the slots before it are zeroed, and they
// are compacted away once they are at least as many as the live ones, so that
// eviction and growth move a bounded number of records per push. Lean keeps the most recent entry at the
// head of its lists, so Lean's `done` is the reverse of this package's `done`.
//
// Ownership: every retained entry owns a reference to immutable strings, whose
// payload records its allocator. history_push consumes the entry on success and leaves it with the
// caller on failure. history_undo / history_redo give the caller an
// independent owner of the popped entry (release it with entry_destroy, even
// after the History is reset or destroyed) and keep a deep clone on the
// opposite stack. Every fallible step (clone, reserve) happens before any
// mutation, so a failure leaves the History and the caller's data unchanged.
//
// Budget arithmetic follows Rust: saturating subtraction while draining and
// trimming, saturating addition on push. The Lean Nat sum is exact; the two
// agree whenever no intermediate sum overflows uint.

import "base:runtime"
import "core:unicode/utf8"

when ODIN_TEST {
	// Work counters for tests: snapshot bytes copied into entries, and entry records moved by
	// eviction and by growth of the stacks. Per test thread.
	@(thread_local) history_snapshot_bytes, history_relocated: int
}

// Default undo byte budget (32 MiB).
DEFAULT_HISTORY_BYTES :: uint(32 * 1024 * 1024)

// Fixed per-entry overhead of the normal charge.
ENTRY_OVERHEAD :: uint(128)

// One undoable transaction snapshot. Both documents are owned, valid UTF-8.
// The selections are returned verbatim by history operations (the editor
// length-clamps restored selections itself).
// lifetime: each entry holding a payload owns one reference; the payload's
// allocator must outlive the last history or returned entry using it.
Snapshot_Payload :: struct {
 before_doc, after_doc: string,
 allocator: runtime.Allocator,
 refs: uint,
}

History_Entry :: struct {
	before_doc: string,
	after_doc:  string,
	before_sel: Selection,
	after_sel:  Selection,
	bytes:      uint, // charge
	allocator:  runtime.Allocator,
	ready:      bool, // false for a zeroed (empty) entry
	payload:    ^Snapshot_Payload,
	edits:      ^Edit_Payload, // lifetime: owns one reference, as with payload
}

// Borrowed, read-only view of a retained entry. It has no allocator or ready
// field and is not a History_Entry, so it cannot be passed to entry_destroy,
// used as a clone destination or given to history_push. It aliases the
// history's storage and expires on the next mutation of that history.
History_Entry_View :: struct {
	before_doc: string,
	after_doc:  string,
	before_sel: Selection,
	after_sel:  Selection,
	bytes:      uint,
}

History :: struct {
	done:      [dynamic]History_Entry, // oldest first, back = next undo
	undone:    [dynamic]History_Entry, // oldest first, back = next redo
	done_head:   int, // index of the oldest live entry of done
	undone_head: int, // index of the oldest live entry of undone
	budget:    uint,
	total:     uint, // cached sum of charges in both stacks (saturating)
	reduced:   bool, // sticky: an entry was evicted since init/reset
	allocator: runtime.Allocator,
	ready:     bool,
	linked:    bool,
}

// ---------------------------------------------------------------------------
// History_Entry

// entry_init builds an entry with the normal charge 128 + len(before) + len(after).
// It copies both documents. On failure `e` stays zeroed and nothing leaks.
entry_init :: proc(
	e: ^History_Entry,
	before_doc, after_doc: string,
	before_sel, after_sel: Selection,
	allocator := context.allocator,
) -> Error {
	ensure(!e.ready, "entry already initialized; call entry_destroy first")
	e^ = {}
	charge, fits := entry_charge(uint(len(before_doc)), uint(len(after_doc)))
	if !fits {
		return .Overflow
	}
	return entry_init_with_bytes(
		e,
		before_doc,
		after_doc,
		before_sel,
		after_sel,
		charge,
		allocator,
	)
}

// The normal charge of an entry whose documents have these lengths; false on overflow.
entry_charge :: proc(before_len, after_len: uint) -> (charge: uint, ok: bool) {
	if before_len > max(uint) - ENTRY_OVERHEAD || after_len > max(uint) - ENTRY_OVERHEAD - before_len {
		return 0, false
	}
	return ENTRY_OVERHEAD + before_len + after_len, true
}

// entry_init_with_bytes preserves an explicit charge (including zero), for
// Rust struct literals and Lean fixtures.
entry_init_with_bytes :: proc(
	e: ^History_Entry,
	before_doc, after_doc: string,
	before_sel, after_sel: Selection,
	bytes: uint,
	allocator := context.allocator,
) -> Error {
	ensure(!e.ready, "entry already initialized; call entry_destroy first")
	e^ = {}
	if !utf8.valid_string(before_doc) || !utf8.valid_string(after_doc) {
		return .Invalid_Utf8
	}
	when ODIN_TEST {
		history_snapshot_bytes += len(before_doc) + len(after_doc)
	}
	before, err1 := clone_string(before_doc, allocator)
	if err1 != .None {
		return err1
	}
	after, err2 := clone_string(after_doc, allocator)
	if err2 != .None {
		free_string(before, allocator)
		return err2
	}
	payload, perr := new(Snapshot_Payload, allocator)
	if perr != nil {
		free_string(before, allocator)
		free_string(after, allocator)
		return .Out_Of_Memory
	}
	payload^ = {before, after, allocator, 1}
	e^ = {before, after, before_sel, after_sel, bytes, allocator, true, payload, nil}
	return .None
}

// entry_clone deep-copies src (charge included) into fresh storage.
entry_clone :: proc(dst: ^History_Entry, src: ^History_Entry, allocator := context.allocator) -> Error {
 ensure(dst != src, "cannot clone entry onto itself")
 assert(src.ready, "History_Entry used before entry_init")
 ensure(!dst.ready, "destination entry already initialized; call entry_destroy first")
 if src.edits != nil {
  return edit_entry_copy(dst, src, allocator)
 }
 return entry_init_with_bytes(dst, src.before_doc, src.after_doc, src.before_sel, src.after_sel, src.bytes, allocator)
}

// Release one reference and destroy the payload through its original allocator.
entry_destroy :: proc(e: ^History_Entry) {
 if e.edits != nil {
  edit_payload_release(e.edits)
 }
 if e.payload != nil {
  p := e.payload
  p.refs -= 1
  if p.refs == 0 {
   free_string(p.before_doc, p.allocator)
   free_string(p.after_doc, p.allocator)
   free(p, p.allocator)
  }
 }
 e^ = {}
}

// entry_equal compares by contents (strings, selections, charge).
entry_equal :: proc(a, b: ^History_Entry) -> bool {
	if a.edits != nil || b.edits != nil {
		return edit_entries_equal(a, b)
	}
	same_docs := a.before_doc == b.before_doc && a.after_doc == b.after_doc
	same_sels := a.before_sel == b.before_sel && a.after_sel == b.after_sel
	return same_docs && same_sels && a.bytes == b.bytes
}

// ---------------------------------------------------------------------------
// History lifetime

// history_init prepares an empty history. It allocates nothing.
history_init :: proc(h: ^History, budget: uint = DEFAULT_HISTORY_BYTES, allocator := context.allocator) {
	ensure(!h.ready, "history already initialized; call history_destroy first")
	h^ = {}
	h.done = make([dynamic]History_Entry, 0, 0, allocator)
	h.undone = make([dynamic]History_Entry, 0, 0, allocator)
	h.budget = budget
	h.allocator = allocator
	h.ready = true
}

// history_destroy releases every entry and the backing arrays, then zeroes h.
// Entries previously handed out by undo/redo are independent and stay valid.
history_destroy :: proc(h: ^History) {
	destroy_entries(&h.done)
	destroy_entries(&h.undone)
	delete(h.done)
	delete(h.undone)
	h^ = {}
}

// history_clone deep-copies src. On failure dst is zeroed and nothing leaks.
history_clone :: proc(dst: ^History, src: ^History, allocator := context.allocator) -> Error {
	ensure(!src.linked, "use edit_history_clone for linked history")
	return clone_history(dst, src, allocator)
}

@(private)
clone_history :: proc(dst, src: ^History, allocator: runtime.Allocator) -> Error {
	ensure(dst != src, "cannot clone history onto itself")
	check_history(src)
	ensure(!dst.ready, "destination history already initialized; call history_destroy first")
	history_init(dst, src.budget, allocator)
	if err := clone_stack(&dst.done, src.done[src.done_head:], allocator); err != .None {
		history_destroy(dst)
		return err
	}
	if err := clone_stack(&dst.undone, src.undone[src.undone_head:], allocator); err != .None {
		history_destroy(dst)
		return err
	}
	dst.total = src.total
	dst.reduced = src.reduced
	return .None
}

// Projection clone has independent stack storage and retains immutable payloads.
// All access to shared payload reference counts must be serialized by the caller.
// lifetime: the payload allocator stored by each source entry outlives all clones.
history_clone_projection :: proc(dst: ^History, src: ^History, allocator := context.allocator) -> Error {
	ensure(!src.linked, "use edit_history_clone_projection for linked history")
	return clone_projection_history(dst, src, allocator)
}

@(private)
clone_projection_history :: proc(dst, src: ^History, allocator: runtime.Allocator) -> Error {
 ensure(dst != src, "cannot clone history onto itself")
 check_history(src)
 ensure(!dst.ready, "destination history already initialized")
 history_init(dst, src.budget, allocator)
 if err := retain_stack(&dst.done, src.done[src.done_head:]); err != .None {
  history_destroy(dst)
  return err
 }
 if err := retain_stack(&dst.undone, src.undone[src.undone_head:]); err != .None {
  history_destroy(dst)
  return err
 }
 dst.total = src.total
 dst.reduced = src.reduced
 return .None
}

@(private)
retain_stack :: proc(dst: ^[dynamic]History_Entry, src: []History_Entry) -> Error {
 if reserve(dst, len(src)) != nil {return .Out_Of_Memory}
 for &entry in src {
  if entry_refs(&entry)^ == max(uint) {return .Overflow}
  entry_refs(&entry)^ += 1
  append(dst, entry)
 }
 return .None
}

// ---------------------------------------------------------------------------
// Read-only state

history_budget :: proc(h: ^History) -> uint {
	check_history(h)
	return h.budget
}

history_total_bytes :: proc(h: ^History) -> uint {
	check_history(h)
	return h.total
}

history_reduced :: proc(h: ^History) -> bool {
	check_history(h)
	return h.reduced
}

history_undo_depth :: proc(h: ^History) -> uint {
	check_history(h)
	return uint(live(h.done, h.done_head))
}

history_redo_depth :: proc(h: ^History) -> uint {
	check_history(h)
	return uint(live(h.undone, h.undone_head))
}

// Borrowed view of done[index] (0 = oldest). The returned struct shares
// storage with the history: do not destroy it, and do not use it after the
// next mutation.
history_undo_at :: proc(h: ^History, index: uint) -> (view: History_Entry_View, ok: bool) {
	check_history(h)
	if index >= uint(live(h.done, h.done_head)) {
		return {}, false
	}
	return entry_view(&h.done[h.done_head + int(index)]), true
}

// Borrowed view of undone[index] (0 = oldest).
history_redo_at :: proc(h: ^History, index: uint) -> (view: History_Entry_View, ok: bool) {
	check_history(h)
	if index >= uint(live(h.undone, h.undone_head)) {
		return {}, false
	}
	return entry_view(&h.undone[h.undone_head + int(index)]), true
}

// entry_view borrows an owned entry as a read-only view (valid while e is unchanged).
entry_view :: proc(e: ^History_Entry) -> History_Entry_View {
	ensure(e.edits == nil, "edit entry requires edit_entry_view")
	return History_Entry_View{e.before_doc, e.after_doc, e.before_sel, e.after_sel, e.bytes}
}

// entry_matches_view compares an owned entry with a borrowed view by contents.
entry_matches_view :: proc(e: ^History_Entry, v: History_Entry_View) -> bool {
	ensure(e.edits == nil, "edit entry requires edit_entry_view")
	return(
		e.before_doc == v.before_doc &&
		e.after_doc == v.after_doc &&
		e.before_sel == v.before_sel &&
		e.after_sel == v.after_sel &&
		e.bytes == v.bytes \
	)
}

// ---------------------------------------------------------------------------
// Mutation

// history_push moves `entry` onto done, clears redo and trims to the budget.
// On .None the entry is consumed (and zeroed), even if trimming evicted it at
// once. On error nothing changed and the caller still owns the entry.
history_push :: proc(h: ^History, entry: ^History_Entry) -> Error {
	ensure(!h.linked, "linked history requires the edit history API")
	check_history(h)
	assert(entry.ready, "history_push needs an initialized entry")
	when ODIN_TEST {
		before_cap := cap(h.done)
	}
	if err := reserve_one(&h.done); err != nil {
		return .Out_Of_Memory
	}
	when ODIN_TEST {
		if cap(h.done) != before_cap {history_relocated += len(h.done)}
	}
	push_entry(h, entry)
	return .None
}

// Caller has reserved one slot and checked the charge for linked history.
@(private)
push_entry :: proc(h: ^History, entry: ^History_Entry) {
	for i in h.undone_head ..< len(h.undone) {
		h.total = sat_sub(h.total, h.undone[i].bytes)
	}
	destroy_entries(&h.undone)
	clear(&h.undone)
	h.undone_head = 0
	h.total = sat_add(h.total, entry.bytes)
	append(&h.done, entry^)
	entry^ = {}
	trim(h)
}

// Whether history_push of an entry with this charge would evict that entry at once.
history_push_would_evict :: proc(h: ^History, bytes: uint) -> bool {
	check_history(h)
	// An entry within the budget on its own always survives: trimming stops before it.
	if bytes <= h.budget {
		return false
	}
	total := total_without_redo(h)
	total = sat_add(total, bytes)
	for i in h.done_head ..< len(h.done) {
		if total <= h.budget {
			return false
		}
		total = sat_sub(total, h.done[i].bytes)
	}
	return total > h.budget
}

// The effect of history_push for an entry that history_push_would_evict: both stacks empty and
// `reduced` is set. It needs no entry, allocates nothing and cannot fail.
history_push_evicted :: proc(h: ^History, bytes: uint) {
	ensure(!h.linked, "linked history requires the edit history API")
	ensure(history_push_would_evict(h, bytes), "the entry would be retained")
	total := sat_add(total_without_redo(h), bytes)
	for i in h.done_head ..< len(h.done) {
		total = sat_sub(total, h.done[i].bytes)
	}
	destroy_entries(&h.done)
	destroy_entries(&h.undone)
	clear(&h.done)
	clear(&h.undone)
	h.done_head, h.undone_head = 0, 0
	h.total = sat_sub(total, bytes)
	h.reduced = true
}

// history_trim evicts the oldest done entries first, then the oldest undone
// entries, while total > budget. Evicting any entry (even a zero-charge one)
// sets `reduced`.
history_trim :: proc(h: ^History) {
	ensure(!h.linked, "linked history requires the edit history API")
	check_history(h)
	trim(h)
}

@(private)
trim :: proc(h: ^History) {
	total := h.total
	drop_done := 0
	drop_undone := 0
	for total > h.budget {
		if drop_done < len(h.done) - h.done_head {
			total = sat_sub(total, h.done[h.done_head + drop_done].bytes)
			drop_done += 1
		} else if drop_undone < len(h.undone) - h.undone_head {
			total = sat_sub(total, h.undone[h.undone_head + drop_undone].bytes)
			drop_undone += 1
		} else {
			break
		}
		h.reduced = true
	}
	evict_front(&h.done, &h.done_head, drop_done)
	evict_front(&h.undone, &h.undone_head, drop_undone)
	h.total = total
}

// history_undo pops the newest done entry into `out` (a zeroed entry owned by
// the caller afterwards) and keeps a deep clone on the redo stack. found is
// false with no change when done is empty. A non-.None err means nothing
// changed. Total, budget and reduced are preserved.
history_undo :: proc(h: ^History, out: ^History_Entry) -> (found: bool, err: Error) {
	ensure(!h.linked, "linked history requires the edit history API")
	check_history(h)
	return move_top(h, &h.done, &h.done_head, &h.undone, out)
}

// history_redo is the mirror of history_undo.
history_redo :: proc(h: ^History, out: ^History_Entry) -> (found: bool, err: Error) {
	ensure(!h.linked, "linked history requires the edit history API")
	check_history(h)
	return move_top(h, &h.undone, &h.undone_head, &h.done, out)
}

// history_reset releases every retained entry, zeroes the total and clears
// `reduced`. The budget and backing arrays are kept.
history_reset :: proc(h: ^History) {
	ensure(!h.linked, "linked history requires the edit history API")
	check_history(h)
	clear_stacks(h)
	h.reduced = false
}

@(private)
clear_stacks :: proc(h: ^History) {
	destroy_entries(&h.done)
	destroy_entries(&h.undone)
	clear(&h.done)
	clear(&h.undone)
	h.done_head, h.undone_head = 0, 0
	h.total = 0
}

// ---------------------------------------------------------------------------
// Private helpers

@(private)
check_history :: proc(h: ^History) {
	assert(h.ready, "History used before history_init")
}

@(private)
sat_add :: proc(a, b: uint) -> uint {
	if a > max(uint) - b {
		return max(uint)
	}
	return a + b
}

@(private)
sat_sub :: proc(a, b: uint) -> uint {
	if a < b {
		return 0
	}
	return a - b
}

@(private)
free_string :: proc(s: string, allocator: runtime.Allocator) {
	if len(s) > 0 {
		delete(s, allocator)
	}
}

// Destroys every entry in place (leaves zeroed slots; the length is unchanged).
@(private)
destroy_entries :: proc(a: ^[dynamic]History_Entry) {
	for i in 0 ..< len(a^) {
		if a^[i].ready {
			entry_destroy(&a^[i])
		}
	}
}

@(private)
live :: proc(a: [dynamic]History_Entry, head: int) -> int {
	return len(a) - head
}

@(private)
total_without_redo :: proc(h: ^History) -> uint {
	total := h.total
	for i in h.undone_head ..< len(h.undone) {
		total = sat_sub(total, h.undone[i].bytes)
	}
	return total
}

// Room for one more record. Growth is geometric so that it moves a bounded number of records per
// push; an exact reserve would move all of them every time.
@(private)
reserve_one :: proc(a: ^[dynamic]History_Entry) -> runtime.Allocator_Error {
	if len(a^) < cap(a^) {
		return nil
	}
	return edit_reserve(a, len(a^) + 1)
}

// Destroys the k oldest live entries and advances the head past them. The dead slots are
// compacted away in one move once they are at least as many as the live records.
@(private)
evict_front :: proc(a: ^[dynamic]History_Entry, head: ^int, k: int) {
	if k <= 0 {
		return
	}
	for i in head^ ..< head^ + k {
		entry_destroy(&a^[i])
	}
	head^ += k
	n := len(a^) - head^
	if head^ < n {
		return
	}
	when ODIN_TEST {
		history_relocated += n
	}
	copy(a^[:n], a^[head^:])
	for i in n ..< len(a^) {
		a^[i] = {}
	}
	resize(a, n) // shrinking cannot fail
	head^ = 0
}

@(private)
clone_stack :: proc(dst: ^[dynamic]History_Entry, src: []History_Entry, allocator: runtime.Allocator) -> Error {
	if err := reserve(dst, len(src)); err != nil {
		return .Out_Of_Memory
	}
	for i in 0 ..< len(src) {
		c: History_Entry
		if err := entry_clone(&c, &src[i], allocator); err != .None {
			return err // already-cloned entries are in dst and freed by the caller
		}
		append(dst, c)
	}
	return .None
}

// Stage a clone and reserve the destination before touching either stack, then
// commit with moves only.
@(private)
move_top :: proc(
	h: ^History,
	src: ^[dynamic]History_Entry,
	src_head: ^int,
	dst: ^[dynamic]History_Entry,
	out: ^History_Entry,
) -> (
	found: bool,
	err: Error,
) {
	ensure(!out.ready, "undo/redo output must be a zeroed entry")
	n := len(src^)
	if n == src_head^ {
		return false, .None
	}
	staged: History_Entry
	if cerr := entry_clone(&staged, &src^[n - 1], h.allocator); cerr != .None {
		return false, cerr
	}
	detached: History_Entry
	shared := entry_refs(&src^[n - 1])^ > 1
	if shared {
		if cerr := entry_clone(&detached, &src^[n - 1], h.allocator); cerr != .None {
			entry_destroy(&staged)
			return false, cerr
		}
	}
	if rerr := reserve_one(dst); rerr != nil {
		entry_destroy(&staged)
		if shared do entry_destroy(&detached)
		return false, .Out_Of_Memory
	}
	if shared {
		out^ = detached
		detached = {}
		entry_destroy(&src^[n - 1])
	} else {
		out^ = src^[n - 1]
	}
	src^[n - 1] = {}
	resize(src, n - 1)
	if n - 1 == src_head^ {
		clear(src)
		src_head^ = 0
	}
	append(dst, staged)
	staged = {}
	return true, .None
}
