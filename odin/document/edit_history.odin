package document

import "base:runtime"
import "core:slice"

Edit_Step :: struct {from, removed, inserted: uint}
EDIT_STEP_BYTES :: uint(size_of(Edit_Step))
#assert(size_of(Edit_Step) == 24)

// The bridge precedes the entry's own step. Each step stores its removed bytes
// followed by its inserted bytes.
// lifetime: the allocator outlives all references from entries.
Edit_Payload :: struct {
	steps: []Edit_Step,
	text: []u8,
	allocator: runtime.Allocator,
	refs: uint,
}

Edit_History :: struct {
	using core: History,
	steps: [dynamic]Edit_Step,
	text: [dynamic]u8,
	pending_bytes: uint,
	at_before: bool,
}

// lifetime: borrows an entry payload until the next history mutation or entry destruction.
Edit_View :: struct {
	from: uint,
	removed, inserted: string,
	before_sel, after_sel: Selection,
	bytes: uint,
	bridge: []Edit_Step,
	bridge_text: []u8,
}

edit_history_init :: proc(h: ^Edit_History, budget := DEFAULT_HISTORY_BYTES, allocator := context.allocator) {
	history_init(&h.core, budget, allocator)
	h.linked = true
	init_pending(h, allocator)
}

@(private)
init_pending :: proc(h: ^Edit_History, allocator: runtime.Allocator) {
	h.steps = make([dynamic]Edit_Step, 0, 0, allocator)
	h.text = make([dynamic]u8, 0, 0, allocator)
}

edit_history_destroy :: proc(h: ^Edit_History) {
	history_destroy(&h.core)
	delete(h.steps)
	delete(h.text)
	h^ = {}
}

edit_history_reset :: proc(h: ^Edit_History) {
	check_history(&h.core)
	clear_pending(h)
	clear_stacks(&h.core)
	h.at_before = false
	h.reduced = false
}

edit_history_clone :: proc(dst, src: ^Edit_History, allocator := context.allocator) -> Error {
	return clone_edit_history(dst, src, false, allocator)
}

edit_history_clone_projection :: proc(dst, src: ^Edit_History, allocator := context.allocator) -> Error {
	return clone_edit_history(dst, src, true, allocator)
}

@(private)
clone_edit_history :: proc(dst, src: ^Edit_History, projected: bool, allocator: runtime.Allocator) -> Error {
	err := clone_history(&dst.core, &src.core, allocator) if !projected else clone_projection_history(&dst.core, &src.core, allocator)
	if err != .None do return err
	dst.linked = true
	init_pending(dst, allocator)
	if reserve(&dst.steps, len(src.steps)) != nil || reserve(&dst.text, len(src.text)) != nil {
		edit_history_destroy(dst)
		return .Out_Of_Memory
	}
	append(&dst.steps, ..src.steps[:])
	append(&dst.text, ..src.text[:])
	dst.pending_bytes = src.pending_bytes
	dst.at_before = src.at_before
	return .None
}

@(private)
entry_refs :: proc(e: ^History_Entry) -> ^uint {
	if e.edits != nil do return &e.edits.refs
	return &e.payload.refs
}

@(private)
edit_payload_release :: proc(p: ^Edit_Payload) {
	p.refs -= 1
	if p.refs == 0 {
		delete(p.steps, p.allocator)
		delete(p.text, p.allocator)
		free(p, p.allocator)
	}
}

@(private)
edit_payload_make :: proc(count, bytes: int, allocator: runtime.Allocator) -> (^Edit_Payload, Error) {
	if count > max(int) / size_of(Edit_Step) do return nil, .Overflow
	p, err := new(Edit_Payload, allocator)
	if err != nil do return nil, .Out_Of_Memory
	p.allocator = allocator
	p.refs = 1
	p.steps, err = make([]Edit_Step, count, allocator)
	if err != nil {
		edit_payload_release(p)
		return nil, .Out_Of_Memory
	}
	if bytes != 0 {
		p.text, err = make([]u8, bytes, allocator)
		if err != nil {
			edit_payload_release(p)
			return nil, .Out_Of_Memory
		}
	}
	return p, .None
}

@(private)
edit_entry_copy :: proc(dst, src: ^History_Entry, allocator: runtime.Allocator) -> Error {
	p, err := edit_payload_make(len(src.edits.steps), len(src.edits.text), allocator)
	if err != .None do return err
	copy(p.steps, src.edits.steps)
	copy(p.text, src.edits.text)
	dst^ = {
		before_sel = src.before_sel, after_sel = src.after_sel, bytes = src.bytes,
		allocator = allocator, ready = true, edits = p,
	}
	return .None
}

@(private)
edit_entries_equal :: proc(a, b: ^History_Entry) -> bool {
	return a.edits != nil && b.edits != nil &&
		a.before_sel == b.before_sel && a.after_sel == b.after_sel &&
		a.bytes == b.bytes && slice.equal(a.edits.steps, b.edits.steps) &&
		string(a.edits.text) == string(b.edits.text)
}

edit_entry_view :: proc(e: ^History_Entry) -> Edit_View {
	ensure(e.edits != nil, "snapshot entry requires entry_view")
	p := e.edits
	i := len(p.steps) - 1
	s := p.steps[i]
	mid := len(p.text) - int(s.inserted)
	start := mid - int(s.removed)
	return {s.from, string(p.text[start:mid]), string(p.text[mid:]), e.before_sel, e.after_sel,
	        e.bytes, p.steps[:i], p.text[:start]}
}

edit_history_undo_at :: proc(h: ^History, index: uint) -> (Edit_View, bool) {
	if index >= history_undo_depth(h) do return {}, false
	return edit_entry_view(&h.done[h.done_head + int(index)]), true
}

edit_history_redo_at :: proc(h: ^History, index: uint) -> (Edit_View, bool) {
	if index >= history_redo_depth(h) do return {}, false
	return edit_entry_view(&h.undone[h.undone_head + int(index)]), true
}

@(private)
borrows_storage :: proc(a: [dynamic]u8, s: string) -> bool {
	if len(s) == 0 || cap(a) == 0 do return false
	start, addr := uintptr(raw_data(a)), uintptr(raw_data(s))
	return addr >= start && addr - start < uintptr(cap(a))
}

edit_history_borrows_pending :: proc(h: ^Edit_History, s: string) -> bool {
	return borrows_storage(h.text, s)
}

edit_entry_init :: proc(e: ^History_Entry, from: uint, removed, inserted: string, before_sel, after_sel: Selection, allocator := context.allocator) -> Error {
	charge, fits := entry_charge(uint(len(removed)), uint(len(inserted)))
	if !fits do return .Overflow
	return make_edit_entry(e, from, removed, inserted, before_sel, after_sel, {}, nil, nil, charge, allocator)
}

@(private)
make_edit_entry :: proc(e: ^History_Entry, from: uint, removed, inserted: string, before_sel, after_sel: Selection, bridge: Edit_View, pending: []Edit_Step, pending_text: []u8, charge: uint, allocator: runtime.Allocator) -> Error {
	ensure(!e.ready, "entry already initialized")
	count := uint(len(bridge.bridge)) + uint(len(pending))
	bytes := uint(len(bridge.bridge_text)) + uint(len(pending_text)) + uint(len(removed)) + uint(len(inserted))
	// The caller checked the full charge, including all these bytes and steps.
	if count >= uint(max(int)) || bytes > uint(max(int)) do return .Overflow
	p, err := edit_payload_make(int(count) + 1, int(bytes), allocator)
	if err != .None do return err
	i := copy(p.steps, bridge.bridge)
	i += copy(p.steps[i:], pending)
	p.steps[i] = {from, uint(len(removed)), uint(len(inserted))}
	j := copy(p.text, bridge.bridge_text)
	j += copy(p.text[j:], pending_text)
	j += copy(p.text[j:], transmute([]u8)removed)
	copy(p.text[j:], transmute([]u8)inserted)
	when ODIN_TEST {history_snapshot_bytes += len(p.text)}
	e^ = {before_sel = before_sel, after_sel = after_sel, bytes = charge, allocator = allocator, ready = true, edits = p}
	return .None
}

Edit_Record_Kind :: enum u8 {Keep, Alone, Evicted}
Edit_Record :: struct {kind: Edit_Record_Kind, entry: History_Entry}

edit_history_stage_record :: proc(h: ^Edit_History, from: uint, removed, inserted: string, before_sel, after_sel: Selection) -> (Edit_Record, Error) {
	own, fits := entry_charge(uint(len(removed)), uint(len(inserted)))
	if !fits do return {}, .Overflow
	if own > h.budget do return {kind = .Evicted}, .None
	r: Edit_Record
	bridge: Edit_View
	pending: []Edit_Step
	pending_text: []u8
	charge := own
	if history_undo_depth(&h.core) != 0 {
		pending, pending_text = h.steps[:], h.text[:]
		extra := h.pending_bytes
		if h.at_before {
			bridge = edit_entry_view(&h.undone[len(h.undone) - 1])
			bridge_bytes := uint(len(bridge.bridge)) * EDIT_STEP_BYTES + uint(len(bridge.bridge_text))
			if extra > max(uint) - bridge_bytes do return {}, .Overflow
			extra += bridge_bytes
		}
		if extra > max(uint) - own do return {}, .Overflow
		charge += extra
		if charge > h.budget {
			r.kind = .Alone
			bridge, pending, pending_text, charge = {}, nil, nil, own
		}
	}
	if r.kind == .Keep && total_without_redo(&h.core) - h.pending_bytes > max(uint) - charge {
		return {}, .Overflow
	}
	err := make_edit_entry(&r.entry, from, removed, inserted, before_sel, after_sel, bridge, pending, pending_text, charge, h.allocator)
	if err != .None do return {}, err
	if reserve_one(&h.done) != nil {
		edit_record_destroy(&r)
		return {}, .Out_Of_Memory
	}
	return r, .None
}

edit_record_destroy :: proc(r: ^Edit_Record) {
	entry_destroy(&r.entry)
	r^ = {}
}

edit_history_commit_record :: proc(h: ^Edit_History, r: ^Edit_Record) {
	clear_pending(h)
	h.at_before = false
	if r.kind != .Keep {
		clear_stacks(&h.core)
		h.reduced = true
	}
	if r.kind != .Evicted do push_entry(&h.core, &r.entry)
	r^ = {}
}

Edit_Pending_Kind :: enum u8 {None, Keep, Drop}
Edit_Pending :: struct {kind: Edit_Pending_Kind, step: Edit_Step}

@(private)
edit_reserve :: proc(a: ^[dynamic]$T, need: int) -> runtime.Allocator_Error {
	if need <= cap(a^) do return nil
	limit :: max(int) / size_of(T)
	if need > limit do return .Out_Of_Memory
	grown := min(cap(a^), limit - cap(a^)) + cap(a^)
	return reserve(a, max(need, min(limit, 8), grown))
}

edit_history_stage_pending :: proc(h: ^Edit_History, from: uint, removed, inserted: string) -> (Edit_Pending, Error) {
	ensure(!edit_history_borrows_pending(h, removed) && !edit_history_borrows_pending(h, inserted), "pending step must not borrow from pending storage")
	if history_undo_depth(&h.core) + history_redo_depth(&h.core) == 0 || (len(removed) == 0 && len(inserted) == 0) {
		return {}, .None
	}
	bytes := uint(len(removed)) + uint(len(inserted))
	if bytes > max(uint) - EDIT_STEP_BYTES do return {}, .Overflow
	charge := bytes + EDIT_STEP_BYTES
	if h.pending_bytes > max(uint) - charge do return {}, .Overflow
	if h.pending_bytes + charge > h.budget do return {kind = .Drop}, .None
	if h.total > max(uint) - charge || bytes > uint(max(int) - len(h.text)) ||
	   len(h.steps) >= max(int) / size_of(Edit_Step) {
		return {}, .Overflow
	}
	if edit_reserve(&h.steps, len(h.steps) + 1) != nil ||
	   edit_reserve(&h.text, len(h.text) + int(bytes)) != nil {
		return {}, .Out_Of_Memory
	}
	s := Edit_Step{from, uint(len(removed)), uint(len(inserted))}
	// lifetime: raw slices below borrow the reserved arrays owned by h.
	steps := raw_data(h.steps)[:cap(h.steps)]
	steps[len(h.steps)] = s
	text := raw_data(h.text)[:cap(h.text)]
	i := len(h.text)
	i += copy(text[i:], transmute([]u8)removed)
	copy(text[i:], transmute([]u8)inserted)
	when ODIN_TEST {history_snapshot_bytes += int(bytes)}
	return {.Keep, s}, .None
}

edit_history_commit_pending :: proc(h: ^Edit_History, p: Edit_Pending) {
	switch p.kind {
	case .None:
	case .Drop:
		clear_pending(h)
		clear_stacks(&h.core)
		h.reduced = true
		h.at_before = false
	case .Keep:
		bytes := p.step.removed + p.step.inserted
		// Publish the bytes staged beyond the old lengths without zeroing them.
		non_zero_resize(&h.steps, len(h.steps) + 1)
		non_zero_resize(&h.text, len(h.text) + int(bytes))
		h.pending_bytes += EDIT_STEP_BYTES + bytes
		h.total += EDIT_STEP_BYTES + bytes
		trim(&h.core)
		if history_undo_depth(&h.core) + history_redo_depth(&h.core) == 0 {
			clear_pending(h)
			h.at_before = false
		}
	}
}

@(private)
clear_pending :: proc(h: ^Edit_History) {
	h.total -= h.pending_bytes
	h.pending_bytes = 0
	if cap(h.text) > 64 * 1024 {
		delete(h.steps)
		delete(h.text)
		init_pending(h, h.allocator)
	} else {
		clear(&h.steps)
		clear(&h.text)
	}
}

// lifetime: the parts borrow pending arrays and entry payloads from the history
// through the last splice, before committing a restore.
Edit_Route_Part :: struct {steps: []Edit_Step, text: []u8, backward: bool}
Edit_Route :: struct {parts: [3]Edit_Route_Part, count: int, sel: Selection}

edit_history_stage_restore :: proc(h: ^Edit_History, undo: bool) -> (Edit_Route, bool, Error) {
	if (history_undo_depth(&h.core) if undo else history_redo_depth(&h.core)) == 0 {
		return {}, false, .None
	}
	dst := &h.undone if undo else &h.done
	if reserve_one(dst) != nil do return {}, false, .Out_Of_Memory
	route: Edit_Route
	route.parts[0] = {h.steps[:], h.text[:], true}
	route.count = 1
	if (undo && h.at_before) || (!undo && !h.at_before) {
		bridge := edit_entry_view(&h.undone[len(h.undone) - 1])
		route.parts[route.count] = {bridge.bridge, bridge.bridge_text, undo}
		route.count += 1
	}
	stack := h.done if undo else h.undone
	entry := &stack[len(stack) - 1]
	p := entry.edits
	last := len(p.steps) - 1
	s := p.steps[last]
	start := len(p.text) - int(s.removed + s.inserted)
	route.parts[route.count] = {p.steps[last:], p.text[start:], undo}
	route.count += 1
	route.sel = entry.before_sel if undo else entry.after_sel
	return route, true, .None
}

edit_history_commit_restore :: proc(h: ^Edit_History, undo: bool) {
	src, head, dst := &h.undone, &h.undone_head, &h.done
	if undo do src, head, dst = &h.done, &h.done_head, &h.undone
	n := len(src^) - 1
	append(dst, src^[n])
	src^[n] = {}
	resize(src, n)
	if n == head^ {
		clear(src)
		head^ = 0
	}
	clear_pending(h)
	h.at_before = undo
}
