// Package rich_commands is the headless rich editing controller: a live text
// document, directed selection, raw IME composition, a rich side store, paired
// core and rich undo/redo history and an in-memory canvas pool. It ports the
// display-independent behavior of crates/emaki-gpui/src/kit/rich_editor/
// {commands,stack_rules}.rs, RichHistory in rich_editor.rs and the offset and
// IME helpers of kit/input.rs at commit 6937479. See design.md.
//
// There is no window, renderer, clipboard, key map, geometry, file or network
// dependency. Production imports only ../document, ../rich, ../rich_codec and
// ../drawing.
//
// Ownership. Rich_Commands is a zero-declarable owner. init fills a zero
// destination, destroy releases everything and zeroes it (repeatable). The
// allocator is stored, must be free-capable and must outlive the owner. All
// caller strings, media and canvas data are borrowed for one call and copied
// when retained. Queries return borrows that expire on the next successful
// mutation or on destroy. A failed or rejected command leaves every field and
// every earlier borrow unchanged: all fallible work is staged first, the last
// fallible step is the core history transfer, and the commit only moves,
// swaps and frees.
//
// Rich history keeps one store image per entry (the opposite side of the live
// store). Undo and redo swap the image with the live store, so no history-wide
// clone and no serialization is ever made for an edit.
package rich_commands

import "base:runtime"
import document "../document"
import rich "../rich"
import drawing "../drawing"

#assert(size_of(uint) == 8, "rich_commands assumes 64-bit uint (Rust usize)")

RICH_HISTORY_MAX_ENTRIES :: 1000

Error :: enum u8 {
	None,
	Invalid_Utf8,
	Invalid_Data,
	Overflow,
	Id_Exhausted,
	Out_Of_Memory,
}

Inline_Style :: enum u8 {
	Bold,
	Italic,
	Underline,
	Strike,
}

// Half-open UTF-16 code unit range. from > to is a legal reversed request.
UTF16_Range :: struct {
	from, to: uint,
}

Optional_Range :: rich.Opt(UTF16_Range)

IME_Mode :: enum u8 {
	Commit,
	Mark,
}

// History_State reports rich stack lengths, their Text entry counts, the
// actual core depths, the core's total charge and its sticky reduction flag.
History_State :: struct {
	undo, redo:                     int,
	undo_text, redo_text:           int,
	core_undo, core_redo, core_bytes: uint,
	reduced:                        bool,
}

@(private)
Entry_Kind :: enum u8 {
	Text,
	Format,
}

// One rich history entry. `image` is the store the live store becomes when the
// entry is traversed (the before image while on the undo stack, the after
// image while on the redo stack).
@(private)
Rich_Entry :: struct {
	kind:  Entry_Kind,
	image: rich.Rich_Store,
}

// Raw composition. Offsets are stored unchecked, as in Rust; never slice.
@(private)
Composition :: struct {
	present: bool,
	range:   document.Range,
}

// Rich_Commands fields are package-controlled.
Rich_Commands :: struct {
	doc:       document.Document,
	selection: document.Selection,
	mark:      Composition,
	core:      document.History,
	store:     rich.Rich_Store,
	undos:     [dynamic]Rich_Entry, // oldest first, back = next undo
	redos:     [dynamic]Rich_Entry, // oldest first, back = next redo
	pool:      [dynamic]drawing.Canvas_Doc,
	revision:  u64,
	allocator: runtime.Allocator,
	ready:     bool,
}

// ---------------------------------------------------------------------------
// Error conversion

@(private)
from_doc :: proc(e: document.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Data
}

@(private)
from_rich :: proc(e: rich.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Invalid_Edit, .Invalid_Data:
		return .Invalid_Data
	case .Overflow:
		return .Overflow
	case .Id_Exhausted:
		return .Id_Exhausted
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Data
}

@(private)
from_drawing :: proc(e: drawing.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Duplicate_Id, .Invalid_Data:
		return .Invalid_Data
	case .Id_Exhausted:
		return .Id_Exhausted
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Data
}

@(private)
check :: proc(c: ^Rich_Commands) {
	assert(c.ready, "Rich_Commands used before init")
}

// ---------------------------------------------------------------------------
// Lifetime

// init fills a zero destination. A nil store means rich.store_init (first ID
// 1); otherwise the supplied store is validated against `text` (spans bounded
// and nonempty, one registered U+FFFC anchor per element) and deep-cloned,
// keeping its next ID and runtime playback. The supplied store is only read.
// On any error `c` stays zero and nothing leaks.
init :: proc(c: ^Rich_Commands, text: string, store: ^rich.Rich_Store = nil, allocator := context.allocator) -> Error {
	return init_with_budget(c, text, store, document.DEFAULT_HISTORY_BYTES, allocator)
}

// The budget is private so tests can use small core histories.
@(private)
init_with_budget :: proc(c: ^Rich_Commands, text: string, store: ^rich.Rich_Store, budget: uint, allocator: runtime.Allocator) -> Error {
	ensure(!c.ready, "Rich_Commands already initialized; call destroy first")
	c^ = {}
	doc: document.Document
	if e := document.document_init(&doc, text, allocator); e != .None {
		return from_doc(e)
	}
	defer document.document_destroy(&doc)
	live: rich.Rich_Store
	defer rich.store_destroy(&live)
	if store == nil {
		rich.store_init(&live, allocator)
	} else {
		probe: rich.Rich_Store
		rich.store_init(&probe, allocator)
		defer rich.store_destroy(&probe)
		if e := rich.store_restore(&probe, text, rich.spans(store), rich.blocks(store), rich.elements(store)); e != .None {
			return from_rich(e)
		}
		if e := rich.store_clone(&live, store, allocator); e != .None {
			return from_rich(e)
		}
	}
	undos, uerr := make([dynamic]Rich_Entry, 0, 0, allocator)
	if uerr != nil {
		return .Out_Of_Memory
	}
	defer delete(undos)
	redos, rerr := make([dynamic]Rich_Entry, 0, 0, allocator)
	if rerr != nil {
		return .Out_Of_Memory
	}
	defer delete(redos)
	pool, perr := make([dynamic]drawing.Canvas_Doc, 0, 0, allocator)
	if perr != nil {
		return .Out_Of_Memory
	}
	defer delete(pool)

	// Commit: nothing below can fail. Moved sources are zeroed so the deferred
	// destroys are no-ops.
	c.doc, doc = doc, {}
	c.store, live = live, {}
	c.undos, undos = undos, nil
	c.redos, redos = redos, nil
	c.pool, pool = pool, nil
	document.history_init(&c.core, budget, allocator)
	c.allocator = allocator
	c.ready = true
	return .None
}

// destroy releases every owned object and zeroes `c`. Safe to repeat.
destroy :: proc(c: ^Rich_Commands) {
	if !c.ready {
		c^ = {}
		return
	}
	clear_stack(&c.undos)
	clear_stack(&c.redos)
	delete(c.undos)
	delete(c.redos)
	destroy_pool(&c.pool)
	rich.store_destroy(&c.store)
	document.history_destroy(&c.core)
	document.document_destroy(&c.doc)
	c^ = {}
}

@(private)
destroy_pool :: proc(pool: ^[dynamic]drawing.Canvas_Doc) {
	for &item in pool^ {
		drawing.canvas_destroy(&item)
	}
	delete(pool^)
	pool^ = nil
}

// Destroys every image and empties the stack, keeping the backing array.
@(private)
clear_stack :: proc(stack: ^[dynamic]Rich_Entry) {
	for &item in stack^ {
		rich.store_destroy(&item.image)
	}
	clear(stack)
}

// ---------------------------------------------------------------------------
// Queries (borrowed)

text :: proc(c: ^Rich_Commands) -> string {
	check(c)
	return document.document_text(&c.doc)
}

selection :: proc(c: ^Rich_Commands) -> document.Selection {
	check(c)
	return c.selection
}

// set_selection floors each endpoint independently to a scalar boundary after
// clamping to the text length. It never sorts and creates no history.
set_selection :: proc(c: ^Rich_Commands, sel: document.Selection) {
	check(c)
	c.selection = document.Selection {
		document.document_clamp_char_boundary(&c.doc, sel.anchor),
		document.document_clamp_char_boundary(&c.doc, sel.head),
	}
}

selected_text :: proc(c: ^Rich_Commands) -> string {
	check(c)
	value := document.document_text(&c.doc)
	from := document.selection_from(c.selection)
	to := document.selection_to(c.selection)
	return value[int(from):int(to)]
}

revision :: proc(c: ^Rich_Commands) -> u64 {
	check(c)
	return c.revision
}

history :: proc(c: ^Rich_Commands) -> History_State {
	check(c)
	return History_State {
		undo = len(c.undos),
		redo = len(c.redos),
		undo_text = text_count(c.undos[:]),
		redo_text = text_count(c.redos[:]),
		core_undo = document.history_undo_depth(&c.core),
		core_redo = document.history_redo_depth(&c.core),
		core_bytes = document.history_total_bytes(&c.core),
		reduced = document.history_reduced(&c.core),
	}
}

spans :: proc(c: ^Rich_Commands) -> []rich.Rich_Span {
	check(c)
	return rich.spans(&c.store)
}

blocks :: proc(c: ^Rich_Commands) -> []rich.Block_Entry {
	check(c)
	return rich.blocks(&c.store)
}

block :: proc(c: ^Rich_Commands, line: uint) -> rich.Block_Layout {
	check(c)
	return rich.block(&c.store, line)
}

elements :: proc(c: ^Rich_Commands) -> []rich.Rich_Element {
	check(c)
	return rich.elements(&c.store)
}

next_id :: proc(c: ^Rich_Commands) -> u64 {
	check(c)
	return rich.next_id(&c.store)
}

canvases :: proc(c: ^Rich_Commands) -> []drawing.Canvas_Doc {
	check(c)
	return c.pool[:]
}

@(private)
text_count :: proc(stack: []Rich_Entry) -> int {
	n := 0
	for item in stack {
		if item.kind == .Text {
			n += 1
		}
	}
	return n
}

// ---------------------------------------------------------------------------
// Rich history

// edit_pushes_history reports whether an apply_edit call necessarily pushed a
// core entry.
edit_pushes_history :: proc(returned, record_history: bool, change: document.Edit) -> bool {
	return returned && record_history && (change.from != change.to || len(change.insert) != 0)
}

// Destroys the first k entries and compacts the rest to the front.
@(private)
drop_front :: proc(stack: ^[dynamic]Rich_Entry, k: int) {
	if k <= 0 {
		return
	}
	for i in 0 ..< k {
		rich.store_destroy(&stack^[i].image)
	}
	n := len(stack^) - k
	copy(stack^[:n], stack^[k:])
	for i in n ..< len(stack^) {
		stack^[i] = {}
	}
	resize(stack, n)
}

// Appends to undo (room was reserved), clearing redo, then caps to the front.
@(private)
push_rich :: proc(c: ^Rich_Commands, entry: Rich_Entry) {
	clear_stack(&c.redos)
	append(&c.undos, entry)
	if len(c.undos) > RICH_HISTORY_MAX_ENTRIES {
		drop_front(&c.undos, len(c.undos) - RICH_HISTORY_MAX_ENTRIES)
	}
}

// Removes front entries (formats included) while a side holds more Text
// entries than the matching core stack has depth.
@(private)
trim_to_depth :: proc(stack: ^[dynamic]Rich_Entry, depth: int) {
	count := text_count(stack^[:])
	k := 0
	for count > depth && k < len(stack^) {
		if stack^[k].kind == .Text {
			count -= 1
		}
		k += 1
	}
	drop_front(stack, k)
}

@(private)
reconcile :: proc(c: ^Rich_Commands) {
	trim_to_depth(&c.undos, int(document.history_undo_depth(&c.core)))
	trim_to_depth(&c.redos, int(document.history_redo_depth(&c.core)))
}

// ---------------------------------------------------------------------------
// Text edits

// Reserves rich room, builds the core entry from the live and staged text and
// pushes it. This is the last fallible step of a text transaction.
@(private)
push_core :: proc(c: ^Rich_Commands, staged: ^document.Document, sel_next: document.Selection) -> Error {
	if rerr := reserve(&c.undos, len(c.undos) + 1); rerr != nil {
		return .Out_Of_Memory
	}
	entry: document.History_Entry
	if e := document.entry_init(
		&entry,
		document.document_text(&c.doc),
		document.document_text(staged),
		c.selection,
		sel_next,
		c.allocator,
	); e != .None {
		return from_doc(e)
	}
	if e := document.history_push(&c.core, &entry); e != .None {
		document.entry_destroy(&entry)
		return from_doc(e)
	}
	return .None
}

// Infallible text commit. A ready `cand` is the candidate store: the old live
// store becomes the entry image and `cand` is zeroed.
@(private)
publish_text :: proc(
	c: ^Rich_Commands,
	staged: ^document.Document,
	cand: ^rich.Rich_Store,
	sel_next: document.Selection,
	mark: Composition,
) {
	document.document_swap_contents(&c.doc, staged)
	c.selection = sel_next
	c.mark = mark
	c.revision += 1
	if cand.ready {
		entry := Rich_Entry{.Text, c.store}
		c.store = cand^
		cand^ = {}
		push_rich(c, entry)
		reconcile(c)
	}
}

// edit applies `change` with the writable default policy, recording history.
// applied is true iff the document was replaced (an accepted empty edit
// counts). Rejections (unordered, out of bounds, interior-byte cut, denied
// nothing) return (false, .None); malformed UTF-8 and resource failures return
// an error. Both leave every observable field untouched. `change.insert` may
// borrow from this controller's text or selection.
edit :: proc(c: ^Rich_Commands, change: document.Edit, next: document.Selection, event: document.User_Event) -> (applied: bool, err: Error) {
	check(c)
	_ = event // the live store is writable: every event class is allowed
	if c.revision == max(u64) {
		return false, .Overflow
	}
	staged: document.Document
	if e := document.document_clone(&staged, &c.doc, c.allocator); e != .None {
		return false, from_doc(e)
	}
	defer document.document_destroy(&staged)
	ok, aerr := document.document_apply_edit(&staged, change)
	if aerr != .None {
		return false, from_doc(aerr)
	}
	if !ok {
		return false, .None
	}
	ins := uint(len(change.insert))
	if ins > max(uint) - change.from {
		return false, .Overflow
	}
	sel_next := document.Selection {
		document.document_clamp_char_boundary(&staged, next.anchor),
		document.document_clamp_char_boundary(&staged, next.head),
	}
	mark := c.mark
	if mark.present {
		mapped, mok := document.range_map_through(mark.range, change)
		if !mok {
			return false, .Overflow
		}
		mark.range = mapped
	}
	cand: rich.Rich_Store
	defer rich.store_destroy(&cand)
	if edit_pushes_history(true, true, change) {
		if e := rich.store_clone(&cand, &c.store, c.allocator); e != .None {
			return false, from_rich(e)
		}
		if e := rich.map_through_edit(&cand, change); e != .None {
			return false, from_rich(e)
		}
		if e := push_core(c, &staged, sel_next); e != .None {
			return false, e
		}
	}
	publish_text(c, &staged, &cand, sel_next, mark)
	return true, .None
}

// insert replaces the ordered selection with `value` (Input_Type) and
// collapses after it.
insert :: proc(c: ^Rich_Commands, value: string) -> (applied: bool, err: Error) {
	check(c)
	from := document.selection_from(c.selection)
	to := document.selection_to(c.selection)
	n := uint(len(value))
	if n > max(uint) - from {
		return false, .Overflow
	}
	return edit(c, document.Edit{from, to, value}, document.selection_cursor(from + n), .Input_Type)
}

// insert_element deletes the ordered selection (mapping the store through the
// deletion), registers a block element at its start and publishes one core
// replacement of the selection by U+FFFC with the cursor after the marker.
insert_element :: proc(c: ^Rich_Commands, media: rich.Media_Kind) -> (applied: bool, err: Error) {
	check(c)
	if c.revision == max(u64) {
		return false, .Overflow
	}
	from := document.document_clamp_char_boundary(&c.doc, document.selection_from(c.selection))
	to := document.document_clamp_char_boundary(&c.doc, document.selection_to(c.selection))
	staged: document.Document
	if e := document.document_clone(&staged, &c.doc, c.allocator); e != .None {
		return false, from_doc(e)
	}
	defer document.document_destroy(&staged)
	deletion := document.Edit{from, to, ""}
	ok, aerr := document.document_apply_edit(&staged, deletion)
	if aerr != .None {
		return false, from_doc(aerr)
	}
	if !ok {
		return false, .None
	}
	cand: rich.Rich_Store
	defer rich.store_destroy(&cand)
	if e := rich.store_clone(&cand, &c.store, c.allocator); e != .None {
		return false, from_rich(e)
	}
	if e := rich.map_through_edit(&cand, deletion); e != .None {
		return false, from_rich(e)
	}
	// `media` may alias live rows: it is cloned into cand before anything is
	// retired. The staged document becomes prefix + U+FFFC + suffix.
	if _, e := rich.insert_element(&cand, &staged, from, .Block, media, rich.clamp_metrics(320, 200, 200)); e != .None {
		return false, from_rich(e)
	}
	direct := document.Edit{from, to, rich.PLACEHOLDER}
	marker_len := uint(len(rich.PLACEHOLDER))
	sel_next := document.Selection {
		document.document_clamp_char_boundary(&staged, from + marker_len),
		document.document_clamp_char_boundary(&staged, from + marker_len),
	}
	mark := c.mark
	if mark.present {
		mapped, mok := document.range_map_through(mark.range, direct)
		if !mok {
			return false, .Overflow
		}
		mark.range = mapped
	}
	if e := push_core(c, &staged, sel_next); e != .None {
		return false, e
	}
	publish_text(c, &staged, &cand, sel_next, mark)
	return true, .None
}

// ---------------------------------------------------------------------------
// Format commands

// Reserves the rich stack room and publishes the candidate as a Format entry.
@(private)
publish_format :: proc(c: ^Rich_Commands, cand: ^rich.Rich_Store) -> Error {
	if rerr := reserve(&c.undos, len(c.undos) + 1); rerr != nil {
		return .Out_Of_Memory
	}
	entry := Rich_Entry{.Format, c.store}
	c.store = cand^
	cand^ = {}
	push_rich(c, entry)
	return .None
}

// toggle_style appends a noninclusive span over the ordered selection that
// negates the attribute of the newest span covering the whole selection with
// that attribute present (default false). An empty selection is rejected and
// leaves redo alone. Selection, mark, text and revision never change.
toggle_style :: proc(c: ^Rich_Commands, style: Inline_Style) -> (applied: bool, err: Error) {
	check(c)
	from := document.selection_from(c.selection)
	to := document.selection_to(c.selection)
	if from == to {
		return false, .None
	}
	current := style_on(c, style)
	span := rich.Rich_Span {
		from = from,
		to   = to,
	}
	negated := rich.Opt(bool){true, !current}
	switch style {
	case .Bold:
		span.bold = negated
	case .Italic:
		span.italic = negated
	case .Underline:
		span.underline = negated
	case .Strike:
		span.strike = negated
	}
	cand: rich.Rich_Store
	defer rich.store_destroy(&cand)
	if e := rich.store_clone(&cand, &c.store, c.allocator); e != .None {
		return false, from_rich(e)
	}
	if _, e := rich.add_span(&cand, span, document.document_len(&c.doc)); e != .None {
		return false, from_rich(e)
	}
	if e := publish_format(c, &cand); e != .None {
		return false, e
	}
	return true, .None
}

// set_block_align changes only the alignment of the head line's block (with the
// store's normal clamping). Repeating an alignment still records one Format.
set_block_align :: proc(c: ^Rich_Commands, align: rich.Block_Align) -> (applied: bool, err: Error) {
	check(c)
	line := document.document_line_at_offset(&c.doc, c.selection.head)
	cand: rich.Rich_Store
	defer rich.store_destroy(&cand)
	if e := rich.store_clone(&cand, &c.store, c.allocator); e != .None {
		return false, from_rich(e)
	}
	layout := rich.block(&cand, line)
	layout.align = align
	if e := rich.set_block(&cand, line, layout); e != .None {
		return false, from_rich(e)
	}
	if e := publish_format(c, &cand); e != .None {
		return false, e
	}
	return true, .None
}

// ---------------------------------------------------------------------------
// Undo and redo

undo :: proc(c: ^Rich_Commands) -> (applied: bool, err: Error) {
	return transition(c, true)
}

redo :: proc(c: ^Rich_Commands) -> (applied: bool, err: Error) {
	return transition(c, false)
}

// Consumes the newest rich entry of one side. A Text entry also moves its core
// partner, restores that document and the saved selection (length-clamped
// only) and advances the revision once; a Format entry touches only the store.
// Raw composition is untouched. An empty rich side returns false. A missing
// core partner leaves both sides intact.
@(private)
transition :: proc(c: ^Rich_Commands, is_undo: bool) -> (applied: bool, err: Error) {
	check(c)
	src := &c.undos if is_undo else &c.redos
	dst := &c.redos if is_undo else &c.undos
	if len(src^) == 0 {
		return false, .None
	}
	is_text := src^[len(src^) - 1].kind == .Text
	staged: document.Document
	defer document.document_destroy(&staged)
	saved: document.Selection
	if is_text {
		depth := document.history_undo_depth(&c.core) if is_undo else document.history_redo_depth(&c.core)
		if depth == 0 {
			return false, .None
		}
		if c.revision == max(u64) {
			return false, .Overflow
		}
		view: document.History_Entry_View
		ok: bool
		if is_undo {
			view, ok = document.history_undo_at(&c.core, depth - 1)
		} else {
			view, ok = document.history_redo_at(&c.core, depth - 1)
		}
		if !ok {
			return false, .None
		}
		body := view.before_doc if is_undo else view.after_doc
		saved = view.before_sel if is_undo else view.after_sel
		if e := document.document_init(&staged, body, c.allocator); e != .None {
			return false, from_doc(e)
		}
	}
	if rerr := reserve(dst, len(dst^) + 1); rerr != nil {
		return false, .Out_Of_Memory
	}
	if is_text {
		popped: document.History_Entry
		found: bool
		herr: document.Error
		if is_undo {
			found, herr = document.history_undo(&c.core, &popped)
		} else {
			found, herr = document.history_redo(&c.core, &popped)
		}
		if herr != .None {
			return false, from_doc(herr)
		}
		if popped.ready {
			document.entry_destroy(&popped)
		}
		if !found {
			return false, .None
		}
		document.document_swap_contents(&c.doc, &staged)
		c.selection = document.selection_clamp(saved, document.document_len(&c.doc))
		c.revision += 1
	}
	entry := pop(src)
	c.store, entry.image = entry.image, c.store
	append(dst, entry)
	reconcile(c)
	return true, .None
}

style_on :: proc(c: ^Rich_Commands, style: Inline_Style) -> bool {
	check(c)
	from := document.selection_from(c.selection)
	to := document.selection_to(c.selection)
	if from == to {return false}
	#reverse for row in rich.spans(&c.store) {
		if row.from > from || row.to < to {continue}
		flag: rich.Opt(bool)
		switch style {
		case .Bold: flag = row.bold
		case .Italic: flag = row.italic
		case .Underline: flag = row.underline
		case .Strike: flag = row.strike
		}
		if flag.present {return flag.value}
	}
	return false
}

head_align :: proc(c: ^Rich_Commands) -> rich.Block_Align {
	check(c)
	return rich.block(&c.store, document.document_line_at_offset(&c.doc, c.selection.head)).align
}
