package emaki_protocol

import "base:runtime"
import "core:slice"
import document "../document"
import drawing "../drawing"
import editor "../editor"
import lasso "../lasso"
import rich "../rich"
import rc "../rich_commands"
import stream "../stream"

// Headless surface constants (uniform line height, fixed viewport) taken from
// the editor defaults (20 and 600) so the scroll group matches editor.Engine.
SCROLL_VIEWPORT :: editor.DEFAULT_VIEWPORT_HEIGHT

@(private)
line_height :: proc() -> f32 {
	return editor.config_default().line_height
}

// Latest changed seek of one video identity. Kept outside undoable content so
// the position survives removal and restoration of that identity.
@(private)
Seek :: struct {
	id, t: u64,
}

// Engine owns the single mutable editing state. It is zero-initializable and
// single-owner: do not copy a live Engine, mutate it concurrently or re-enter
// dispatch from a callback.
Engine :: struct {
	cmds:      rc.Rich_Commands, // sole owner of text, selection, rich store and history
	scroll:    f32,
	canvas:    drawing.Canvas_Doc,
	chat:      stream.Stream,
	lasso:     lasso.Selection,
	has_lasso: bool,
	seeks:     [dynamic]Seek,
	next_rich: u64, // next public rich ID; never derived from a restored store
	allocator: runtime.Allocator,
	ready:     bool,
}

// ---------------------------------------------------------------------------
// Error mapping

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
from_rc :: proc(e: rc.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Invalid_Data:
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
	case .Id_Exhausted:
		return .Id_Exhausted
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	case .Duplicate_Id, .Invalid_Data:
		return .Invalid_Data
	}
	return .Invalid_Data
}

@(private)
from_lasso :: proc(e: lasso.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Missing_Block:
		return .Missing_Block
	case .Invalid_Utf8:
		return .Invalid_Utf8
	case .Invalid_Data:
		return .Invalid_Data
	case .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid_Data
}

// ---------------------------------------------------------------------------
// Lifetime

// engine_init fills a zero destination. `text` is validated and copied. The
// rich store starts nil (first public ID 1), the canvas has ID 0 and an empty
// title, the stream is fresh, scroll is zero and no lasso result exists. On
// error `e` stays zero and nothing leaks.
engine_init :: proc(e: ^Engine, text: string, allocator := context.allocator) -> Error {
	ensure(!e.ready, "Engine already initialized; call engine_destroy first")
	e^ = {}
	// Owners are initialized in place (no moves) and unwound to zero on failure.
	if err := rc.init(&e.cmds, text, nil, allocator); err != .None {
		e^ = {}
		return from_rc(err)
	}
	if err := drawing.canvas_init(&e.canvas, 0, "", allocator); err != .None {
		rc.destroy(&e.cmds)
		e^ = {}
		return from_drawing(err)
	}
	stream.stream_init(&e.chat, allocator)
	e.seeks.allocator = allocator
	e.allocator = allocator
	e.next_rich = 1
	e.ready = true
	return .None
}

// engine_destroy releases everything recursively and zeroes `e`. Repeatable.
engine_destroy :: proc(e: ^Engine) {
	if !e.ready {
		e^ = {}
		return
	}
	rc.destroy(&e.cmds)
	drawing.canvas_destroy(&e.canvas)
	stream.stream_destroy(&e.chat)
	if e.has_lasso {
		lasso.selection_destroy(&e.lasso)
	}
	delete(e.seeks)
	e^ = {}
}

// ---------------------------------------------------------------------------
// Observation

Opt_Uint :: struct {
	present: bool,
	value:   uint,
}

// Snapshot is a read-only, allocation-free view of the public projection F.
// Slices and strings borrow the engine and expire on the next dispatch that
// changes anything, or on destroy. Copy what must persist before dispatching.
Snapshot :: struct {
	// Document
	text:               string,
	revision:           u64,
	history:            rc.History_State,
	// Selection
	selection:          document.Selection,
	selected:           string,
	// Scroll
	scroll:             f32,
	// Rich
	elements:           []rich.Rich_Element,
	rich_next_id:       u64,
	// Canvas
	shapes:             []drawing.Shape,
	canvas_next_id:     u64,
	canvas_undo:        int,
	canvas_redo:        int,
	// Composer
	composer:           string,
	composer_selection: document.Selection,
	nav:                Opt_Uint,
	mode:               stream.Mode,
	// Entries (rows through snapshot_entry)
	entry_count:        uint,
	entries_next_id:    u64,
	// Lasso
	has_lasso:          bool,
	lasso:              lasso.Selection, // borrowed arrays; do not destroy
}

snapshot :: proc(e: ^Engine) -> Snapshot {
	ensure(e.ready, "Engine used before init")
	c := &e.cmds
	s: Snapshot
	s.text = rc.text(c)
	s.revision = rc.revision(c)
	s.history = rc.history(c)
	s.selection = rc.selection(c)
	s.selected = rc.selected_text(c)
	s.scroll = e.scroll
	s.elements = rc.elements(c)
	s.rich_next_id = e.next_rich
	s.shapes = drawing.shapes(&e.canvas)
	s.canvas_next_id = drawing.next_shape_id(&e.canvas)
	s.canvas_undo, s.canvas_redo = drawing.history_depths(&e.canvas)
	s.composer = stream.stream_composer(&e.chat)
	s.composer_selection = stream.stream_selection(&e.chat)
	if idx, ok := stream.stream_nav_index(&e.chat); ok {
		s.nav = {true, idx}
	}
	s.mode = stream.stream_mode(&e.chat)
	s.entry_count = stream.stream_count(&e.chat)
	s.entries_next_id = stream.stream_next_id(&e.chat)
	s.has_lasso = e.has_lasso
	if e.has_lasso {
		s.lasso = e.lasso
	}
	return s
}

// snapshot_entry borrows stream row i (ok is false past the end).
snapshot_entry :: proc(e: ^Engine, i: uint) -> (view: stream.Entry_View, ok: bool) {
	ensure(e.ready, "Engine used before init")
	return stream.stream_entry_at(&e.chat, i)
}

// ---------------------------------------------------------------------------
// Scroll model (uniform rows, fixed viewport)

@(private)
clamp_top :: proc(lines: uint, top: f32) -> f32 {
	max_top := max(f32(0), f32(lines) * line_height() - SCROLL_VIEWPORT)
	return min(max(top, 0), max_top)
}

// Re-clamps the effective scroll after a document change and, when `reveal`,
// scrolls the head row into view with the editor's top/bottom rule.
@(private)
settle_scroll :: proc(e: ^Engine, reveal: bool) {
	c := &e.cmds
	lines := document.document_line_count(&c.doc)
	top := clamp_top(lines, e.scroll)
	if reveal {
		line := document.document_line_at_offset(&c.doc, c.selection.head)
		row_top := f32(line) * line_height()
		row_bottom := row_top + line_height()
		if row_top < top {
			top = clamp_top(lines, row_top)
		} else if row_bottom > top + SCROLL_VIEWPORT {
			top = clamp_top(lines, row_bottom - SCROLL_VIEWPORT)
		}
	}
	e.scroll = top
}

// ---------------------------------------------------------------------------
// Dispatch

@(private)
Before :: struct {
	revision: u64,
	hist:     rc.History_State,
	sel:      document.Selection,
	scroll:   f32,
}

@(private)
before_of :: proc(e: ^Engine) -> Before {
	return Before{rc.revision(&e.cmds), rc.history(&e.cmds), rc.selection(&e.cmds), e.scroll}
}

// Document group: text only changes with a revision, and history only with a
// push, trim or traversal.
@(private)
doc_groups :: proc(e: ^Engine, b: Before) -> Groups {
	if rc.revision(&e.cmds) != b.revision || rc.history(&e.cmds) != b.hist {
		return {.Document}
	}
	return {}
}

@(private)
scroll_groups :: proc(e: ^Engine, b: Before) -> Groups {
	if e.scroll != b.scroll {
		return {.Scroll}
	}
	return {}
}

// dispatch validates `cmd` with the same checks as encode, executes it and
// returns the exact patch. Errors carry no patch or ID and leave all state and
// earlier views untouched. A legal miss is a successful empty patch.
dispatch :: proc(e: ^Engine, cmd: Command) -> (res: Result, err: Error) {
	ensure(e.ready, "Engine used before init")
	if _, verr := command_size(cmd); verr != .None {
		return {}, verr
	}
	switch v in cmd {
	case Insert_Text:
		res, err = do_insert_text(e, v.text)
	case Delete_Backward:
		res, err = do_delete(e, true)
	case Delete_Forward:
		res, err = do_delete(e, false)
	case Set_Selection:
		res, err = do_set_selection(e, v)
	case Undo:
		res, err = do_history(e, true)
	case Redo:
		res, err = do_history(e, false)
	case Scroll_To:
		res, err = do_scroll(e, v.top)
	case Insert_Element:
		res, err = do_insert_element(e, v)
	case Seek_Video:
		res, err = do_seek(e, v)
	case Canvas_Add_Rect:
		res, err = do_canvas_add(e, v)
	case Canvas_Delete:
		res, err = do_canvas_delete(e, v.id)
	case Canvas_Undo:
		res, err = do_canvas_history(e, true)
	case Canvas_Redo:
		res, err = do_canvas_history(e, false)
	case Composer_Insert:
		res, err = do_composer_insert(e, v.text)
	case Submit:
		res, err = do_submit(e)
	case Start_Stream:
		res, err = do_start(e)
	case Append_Stream:
		res, err = do_append(e, v)
	case Finish_Stream:
		res, err = do_finish(e, v.id)
	case Navigate_History:
		res, err = do_navigate(e, v.index)
	case Lasso_Select:
		res, err = do_lasso(e, v)
	case:
		return {}, .Invalid_Command
	}
	if err != .None {
		return {}, err
	}
	res.patch.revision = rc.revision(&e.cmds)
	return res, .None
}

// dispatch_encoded decodes one canonical frame and dispatches it. The decoded
// storage stays alive through the dispatch.
dispatch_encoded :: proc(e: ^Engine, frame: []u8) -> (Result, Error) {
	ensure(e.ready, "Engine used before init")
	d: Decoded
	defer decoded_destroy(&d)
	if err := decode(frame, &d, e.allocator); err != .None {
		return {}, err
	}
	return dispatch(e, d.command)
}

// run_direct folds dispatch over `cmds`, writing one result per successful
// command into `results` (len(results) >= len(cmds)). It stops at the first
// error: `completed` is its index; earlier commits stand. The caller must keep
// every later command valid across earlier mutations.
run_direct :: proc(e: ^Engine, cmds: []Command, results: []Result) -> (completed: int, err: Error) {
	if len(results) < len(cmds) {
		return 0, .Invalid_Data
	}
	for c, i in cmds {
		r, derr := dispatch(e, c)
		if derr != .None {
			return i, derr
		}
		results[i] = r
	}
	return len(cmds), .None
}

// run_encoded is run_direct over canonical frames.
run_encoded :: proc(e: ^Engine, frames: [][]u8, results: []Result) -> (completed: int, err: Error) {
	if len(results) < len(frames) {
		return 0, .Invalid_Data
	}
	for f, i in frames {
		r, derr := dispatch_encoded(e, f)
		if derr != .None {
			return i, derr
		}
		results[i] = r
	}
	return len(frames), .None
}

// ---------------------------------------------------------------------------
// Text

// Predicts whether mapping the rich rows through `ed` moves or drops any row.
@(private)
edit_moves_rows :: proc(c: ^rc.Rich_Commands, ed: document.Edit) -> (changed: bool, err: Error) {
	for el in rc.elements(c) {
		out, keep, merr := rich.map_element(el, ed)
		if merr != .None {
			return false, from_rich(merr)
		}
		if !keep || out.pos != el.pos {
			changed = true
		}
	}
	return changed, .None
}

// The single text transaction: rc.edit is the last fallible step.
@(private)
text_edit :: proc(e: ^Engine, ed: document.Edit, next: document.Selection, event: document.User_Event) -> (res: Result, err: Error) {
	c := &e.cmds
	b := before_of(e)
	rows_changed := edit_moves_rows(c, ed) or_return
	applied, rerr := rc.edit(c, ed, next, event)
	if rerr != .None {
		return {}, from_rc(rerr)
	}
	if !applied {
		return {}, .Invalid_Data
	}
	settle_scroll(e, true)
	res.patch.groups = doc_groups(e, b) + scroll_groups(e, b)
	if rc.selection(c) != b.sel {
		res.patch.groups += {.Selection}
	}
	if rows_changed {
		res.patch.groups += {.Rich}
	}
	return res, .None
}

@(private)
do_insert_text :: proc(e: ^Engine, text: string) -> (Result, Error) {
	sel := rc.selection(&e.cmds)
	from, to := document.selection_from(sel), document.selection_to(sel)
	n := uint(len(text))
	if from == to && n == 0 {
		return {}, .None
	}
	if n > max(uint) - from {
		return {}, .Overflow
	}
	return text_edit(e, document.Edit{from, to, text}, document.selection_cursor(from + n), .Input_Type)
}

@(private)
do_delete :: proc(e: ^Engine, backward: bool) -> (Result, Error) {
	c := &e.cmds
	sel := rc.selection(c)
	from, to: uint
	if !document.selection_is_empty(sel) {
		from, to = document.selection_from(sel), document.selection_to(sel)
	} else if backward {
		from, to = document.document_prev_char_boundary(&c.doc, sel.head), sel.head
	} else {
		from, to = sel.head, document.document_next_char_boundary(&c.doc, sel.head)
	}
	if from == to {
		return {}, .None
	}
	event: document.User_Event = .Delete_Backward
	if !backward {
		event = .Delete_Forward
	}
	return text_edit(e, document.Edit{from, to, ""}, document.selection_cursor(from), event)
}

@(private)
do_set_selection :: proc(e: ^Engine, v: Set_Selection) -> (res: Result, err: Error) {
	before := rc.selection(&e.cmds)
	rc.set_selection(&e.cmds, document.Selection{v.anchor, v.head})
	if rc.selection(&e.cmds) != before {
		res.patch.groups = {.Selection}
	}
	return res, .None
}

@(private)
do_scroll :: proc(e: ^Engine, top: i64) -> (res: Result, err: Error) {
	lines := document.document_line_count(&e.cmds.doc)
	next := clamp_top(lines, f32(top))
	if next != e.scroll {
		e.scroll = next
		res.patch.groups = {.Scroll}
	}
	return res, .None
}

// ---------------------------------------------------------------------------
// History, media

// Linear element lookup with the seek overlay applied to a restored image.
@(private)
seek_for :: proc(e: ^Engine, id: u64) -> (t: u64, found: bool) {
	for s in e.seeks {
		if s.id == id {
			return s.t, true
		}
	}
	return 0, false
}

@(private)
element_equal :: proc(a, b: rich.Rich_Element) -> bool {
	if a.id != b.id || a.pos != b.pos || a.display != b.display || a.metrics != b.metrics {
		return false
	}
	switch x in a.media {
	case rich.Image:
		y, ok := b.media.(rich.Image)
		return ok && x == y
	case rich.Video:
		y, ok := b.media.(rich.Video)
		return ok && x == y
	case rich.Canvas:
		y, ok := b.media.(rich.Canvas)
		return ok && x == y
	case rich.Custom:
		y, ok := b.media.(rich.Custom)
		return ok && x == y
	}
	return b.media == nil
}

// Compares the live rows with the rows that traversal will install, with the
// stored seeks overlaid, without copying anything.
@(private)
rows_differ_after_traversal :: proc(e: ^Engine, live, image: []rich.Rich_Element) -> bool {
	if len(live) != len(image) {
		return true
	}
	for i in 0 ..< len(live) {
		b := image[i]
		if v, ok := b.media.(rich.Video); ok {
			if t, found := seek_for(e, b.id); found {
				v.position_ms = min(t, v.duration_ms)
				b.media = v
			}
		}
		if !element_equal(live[i], b) {
			return true
		}
	}
	return false
}

@(private)
do_history :: proc(e: ^Engine, is_undo: bool) -> (res: Result, err: Error) {
	c := &e.cmds
	b := before_of(e)
	h := b.hist
	depth := h.core_undo if is_undo else h.core_redo
	rows := h.undo if is_undo else h.redo
	if rows == 0 || depth == 0 {
		return {}, .None // legal miss
	}
	if b.revision == max(u64) {
		return {}, .Overflow
	}
	view: document.History_Entry_View
	ok: bool
	if is_undo {
		view, ok = document.history_undo_at(&c.core, depth - 1)
	} else {
		view, ok = document.history_redo_at(&c.core, depth - 1)
	}
	if !ok {
		return {}, .None
	}
	target := view.before_doc if is_undo else view.after_doc
	saved := view.before_sel if is_undo else view.after_sel
	tsel := document.selection_clamp(saved, uint(len(target)))
	live_text := rc.text(c)
	cur_from, cur_to := document.selection_from(b.sel), document.selection_to(b.sel)
	sel_changed :=
		tsel != b.sel ||
		target[document.selection_from(tsel):document.selection_to(tsel)] != live_text[cur_from:cur_to]
	image: ^rich.Rich_Store
	if is_undo {
		image = &c.undos[len(c.undos) - 1].image
	} else {
		image = &c.redos[len(c.redos) - 1].image
	}
	rows_changed := rows_differ_after_traversal(e, rich.elements(&c.store), rich.elements(image))

	applied: bool
	rerr: rc.Error
	if is_undo {
		applied, rerr = rc.undo(c)
	} else {
		applied, rerr = rc.redo(c)
	}
	if rerr != .None {
		return {}, from_rc(rerr)
	}
	if !applied {
		return {}, .None
	}
	// Infallible from here: reapply the latest seek of each returning ID.
	for s in e.seeks {
		rich.seek_video(&c.store, s.id, s.t)
	}
	settle_scroll(e, true)
	res.patch.groups = doc_groups(e, b) + scroll_groups(e, b)
	if sel_changed {
		res.patch.groups += {.Selection}
	}
	if rows_changed {
		res.patch.groups += {.Rich}
	}
	return res, .None
}

@(private)
do_seek :: proc(e: ^Engine, v: Seek_Video) -> (res: Result, err: Error) {
	c := &e.cmds
	found := false
	cur, dur: u64
	for el in rc.elements(c) {
		if el.id == v.id {
			if video, ok := el.media.(rich.Video); ok {
				found, cur, dur = true, video.position_ms, video.duration_ms
			}
			break
		}
	}
	if !found {
		return {}, .None
	}
	next := min(v.t_ms, dur)
	if next == cur {
		return {}, .None
	}
	slot := -1
	for s, i in e.seeks {
		if s.id == v.id {
			slot = i
		}
	}
	if slot < 0 {
		if rerr := reserve(&e.seeks, len(e.seeks) + 1); rerr != nil {
			return {}, .Out_Of_Memory
		}
	}
	rich.seek_video(&c.store, v.id, v.t_ms)
	if slot >= 0 {
		e.seeks[slot].t = next
	} else {
		append(&e.seeks, Seek{v.id, next})
	}
	res.patch.groups = {.Rich}
	return res, .None
}

// do_insert_element is the one adapter around rc for inline insertion. It
// prepares a whole store for the post-insertion text, records one history
// entry through rc.edit while the original directed selection is live, then
// exchanges the prepared store for the mapped live one.
@(private)
do_insert_element :: proc(e: ^Engine, v: Insert_Element) -> (res: Result, err: Error) {
	c := &e.cmds
	if e.next_rich == max(u64) {
		return {}, .Id_Exhausted
	}
	b := before_of(e)
	if b.revision == max(u64) {
		return {}, .Overflow
	}
	if len(rich.spans(&c.store)) != 0 || len(rich.blocks(&c.store)) != 0 {
		return {}, .Invalid_Data // the protocol never creates formatting
	}
	p := document.document_clamp_char_boundary(&c.doc, v.anchor)
	ins := document.Edit{p, p, rich.PLACEHOLDER}

	post: document.Document
	if derr := document.document_clone(&post, &c.doc, e.allocator); derr != .None {
		return {}, from_doc(derr)
	}
	defer document.document_destroy(&post)
	if ok, aerr := document.document_apply_edit(&post, ins); aerr != .None {
		return {}, from_doc(aerr)
	} else if !ok {
		return {}, .Invalid_Data
	}

	live := rc.elements(c)
	items, ierr := make([]rich.Rich_Element, len(live) + 1, e.allocator)
	if ierr != nil {
		return {}, .Out_Of_Memory
	}
	defer delete(items, e.allocator)
	for el, i in live {
		out, keep, merr := rich.map_element(el, ins)
		if merr != .None {
			return {}, from_rich(merr)
		}
		if !keep {
			return {}, .Invalid_Data
		}
		items[i] = out
	}
	row := rich.Rich_Element {
		id      = e.next_rich,
		pos     = p,
		display = .Inline,
		metrics = rich.clamp_metrics(1, 1, 1),
	}
	switch m in v.media {
	case rich.Image:
		row.media = m
	case rich.Video:
		row.media = m
	case rich.Custom:
		row.media = m
	case:
		return {}, .Invalid_Command
	}
	items[len(live)] = row

	prepared: rich.Rich_Store
	rich.store_init(&prepared, e.allocator)
	defer rich.store_destroy(&prepared)
	if serr := rich.store_restore(&prepared, document.document_text(&post), nil, nil, items); serr != .None {
		return {}, from_rich(serr)
	}
	// rc.edit is the last fallible step.
	cursor := document.selection_cursor(p + uint(len(rich.PLACEHOLDER)))
	applied, rerr := rc.edit(c, ins, cursor, .Input_Type)
	if rerr != .None {
		return {}, from_rc(rerr)
	}
	if !applied {
		return {}, .Invalid_Data
	}
	c.store, prepared = prepared, c.store // the deferred destroy frees the displaced store
	e.next_rich += 1
	settle_scroll(e, false)
	res.patch.groups = doc_groups(e, b) + scroll_groups(e, b) + {.Rich}
	if rc.selection(c) != b.sel {
		res.patch.groups += {.Selection}
	}
	res.issued = Issued{true, .Rich, row.id}
	return res, .None
}

// ---------------------------------------------------------------------------
// Canvas

@(private)
do_canvas_add :: proc(e: ^Engine, v: Canvas_Add_Rect) -> (res: Result, err: Error) {
	kind := drawing.Rect {
		a = drawing.Pt{f32(v.x0), f32(v.y0)},
		b = drawing.Pt{f32(v.x1), f32(v.y1)},
	}
	id, derr := drawing.add_shape(&e.canvas, kind, {})
	if derr != .None {
		return {}, from_drawing(derr)
	}
	res.patch.groups = {.Canvas}
	res.issued = Issued{true, .Canvas, id}
	return res, .None
}

@(private)
do_canvas_delete :: proc(e: ^Engine, id: u64) -> (res: Result, err: Error) {
	changed, derr := drawing.delete_shape(&e.canvas, id)
	if derr != .None {
		return {}, from_drawing(derr)
	}
	if changed {
		res.patch.groups = {.Canvas}
	}
	return res, .None
}

@(private)
do_canvas_history :: proc(e: ^Engine, is_undo: bool) -> (res: Result, err: Error) {
	changed := drawing.undo(&e.canvas) if is_undo else drawing.redo(&e.canvas)
	if changed {
		res.patch.groups = {.Canvas}
	}
	return res, .None
}

// ---------------------------------------------------------------------------
// Composer and entries

@(private)
do_composer_insert :: proc(e: ^Engine, text: string) -> (res: Result, err: Error) {
	sel := stream.stream_selection(&e.chat)
	from, to := document.selection_from(sel), document.selection_to(sel)
	n := uint(len(text))
	if from == to && n == 0 {
		return {}, .None
	}
	if n > max(uint) - from {
		return {}, .Overflow
	}
	applied, serr := stream.stream_edit_composer(&e.chat, document.Edit{from, to, text}, document.selection_cursor(from + n))
	if serr != .None {
		return {}, from_doc(serr)
	}
	if !applied {
		return {}, .Invalid_Data
	}
	res.patch.groups = {.Composer}
	return res, .None
}

@(private)
do_submit :: proc(e: ^Engine) -> (res: Result, err: Error) {
	// An empty draft is a legal miss even with an exhausted counter. The stream
	// reports counter exhaustion as .Overflow, which is indistinguishable from
	// the entry cap, so the identity class is decided here from the counter.
	if len(stream.stream_composer(&e.chat)) > 0 && stream.stream_next_id(&e.chat) == max(u64) {
		return {}, .Id_Exhausted
	}
	id, ok, serr := stream.stream_submit_composer(&e.chat)
	if serr != .None {
		return {}, from_doc(serr)
	}
	if ok {
		res.patch.groups = {.Composer, .Entries}
		res.issued = Issued{true, .Stream, id}
	}
	return res, .None
}

@(private)
do_start :: proc(e: ^Engine) -> (res: Result, err: Error) {
	if stream.stream_next_id(&e.chat) == max(u64) {
		return {}, .Id_Exhausted
	}
	id, serr := stream.stream_start_stream(&e.chat)
	if serr != .None {
		return {}, from_doc(serr)
	}
	res.patch.groups = {.Entries}
	res.issued = Issued{true, .Stream, id}
	return res, .None
}

@(private)
do_append :: proc(e: ^Engine, v: Append_Stream) -> (res: Result, err: Error) {
	view, found := stream.stream_entry_by_id(&e.chat, v.id)
	if !found || !view.streaming || len(v.chunk) == 0 {
		return {}, .None
	}
	applied, serr := stream.stream_append_by_id(&e.chat, v.id, v.chunk)
	if serr != .None {
		return {}, from_doc(serr)
	}
	if !applied {
		return {}, .Invalid_Data
	}
	res.patch.groups = {.Entries}
	return res, .None
}

@(private)
do_finish :: proc(e: ^Engine, id: u64) -> (res: Result, err: Error) {
	view, found := stream.stream_entry_by_id(&e.chat, id)
	if !found || !view.streaming {
		return {}, .None
	}
	if !stream.stream_finish_by_id(&e.chat, id) {
		return {}, .Invalid_Data
	}
	res.patch.groups = {.Entries}
	return res, .None
}

@(private)
do_navigate :: proc(e: ^Engine, index: uint) -> (res: Result, err: Error) {
	old_idx, old_has := stream.stream_nav_index(&e.chat)
	old_mode := stream.stream_mode(&e.chat)
	stream.stream_navigate_history(&e.chat, index)
	new_idx, new_has := stream.stream_nav_index(&e.chat)
	if old_has != new_has || old_idx != new_idx || old_mode != stream.stream_mode(&e.chat) {
		res.patch.groups = {.Composer}
	}
	return res, .None
}

// ---------------------------------------------------------------------------
// Lasso

@(private)
selection_equal :: proc(a, b: ^lasso.Selection) -> bool {
	if a.has_crop != b.has_crop || a.crop != b.crop || a.text != b.text {
		return false
	}
	return slice.equal(a.ranges, b.ranges) && slice.equal(a.media, b.media)
}

@(private)
do_lasso :: proc(e: ^Engine, v: Lasso_Select) -> (res: Result, err: Error) {
	targets: []lasso.Target
	if len(v.targets) > 0 {
		t, merr := make([]lasso.Target, len(v.targets), e.allocator)
		if merr != nil {
			return {}, .Out_Of_Memory
		}
		targets = t
	}
	defer if len(targets) > 0 {
		delete(targets, e.allocator)
	}
	for t, i in v.targets {
		switch h in t.hit {
		case Text_Span:
			targets[i] = lasso.Target{box = t.box, kind = .Text, id = h.block_id, from = h.from, to = h.to}
		case Media_Element:
			targets[i] = lasso.Target{box = t.box, kind = .Media, id = h.id}
		case:
			return {}, .Invalid_Command
		}
	}
	blocks := [1]lasso.Block{{0, rc.text(&e.cmds)}}
	sel, lerr := lasso.extract(v.poly, targets, blocks[:], e.allocator)
	if lerr != .None {
		return {}, from_lasso(lerr)
	}
	changed := false
	switch {
	case sel.has_crop && e.has_lasso:
		if selection_equal(&sel, &e.lasso) {
			lasso.selection_destroy(&sel)
		} else {
			e.lasso, sel = sel, e.lasso
			lasso.selection_destroy(&sel)
			changed = true
		}
	case sel.has_crop:
		e.lasso = sel
		e.has_lasso = true
		changed = true
	case:
		lasso.selection_destroy(&sel)
		if e.has_lasso {
			lasso.selection_destroy(&e.lasso)
			e.has_lasso = false
			changed = true
		}
	}
	if changed {
		res.patch.groups = {.Lasso}
	}
	return res, .None
}
