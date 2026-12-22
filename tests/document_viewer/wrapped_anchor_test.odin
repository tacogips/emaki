#+build darwin
#+test
package viewer_test

// Hidden read-only viewer check of anchor and caret moves on wrapped rows. The
// window is created but never ordered, shown, made key or activated. Every
// event goes to the exact native view of the owned window, one phase per
// completed frame. Copies go to a local sink, never the system clipboard.
//
// The document is 40 paragraphs of 20 tokens each with no hard break inside a
// paragraph, so the 640 point window wraps every paragraph into several rows.
// Each token holds Japanese text and a supplementary character. The wrap
// points belong to the viewer. The expected text for every selectedRange is
// cut from the fixed document by UTF-16 units with an independent decoder, so
// a byte offset leaking into a UTF-16 range, a split surrogate pair or a wrong
// anchor on a wrapped row fails here.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import dh "../../odin/document_host"
import native "../../odin/document_host/native"
import dv "../../odin/document_view"
import rich "../../odin/rich"
import win "../../vendor/gekko/window"

WRAP_PARAGRAPHS :: 40
WRAP_TOKENS :: 20
// A token is 2 + 2 + 1 + 6 + 1 = 12 UTF-16 units and a paragraph adds a line feed.
WRAP_PARAGRAPH_UNITS :: WRAP_TOKENS * 12 + 1

Wrap_Probe :: struct {
	turns, phase: int,
	mark: u32,
	last: string,
	alloc: runtime.Allocator,
	body: string,
	y1, y2: f64, // view y of the first and second wrapped rows of paragraph 0
	l1, l2: u64, // UTF-16 start of those rows
	found: [2]bool,
	texts: [10]string,
	ranges: [10][2]u64,
	after_edit: [2]u64,
	after_release_drag: [2]u64,
	top_after_scroll_back: u64,
	marked_after_edit, all_ok: bool,
	scrolled: [2]bool,
	exhausted, stopped, not_inert: bool,
	calls_after_stop: int,
}

wrap_capture :: proc(user: rawptr, text: string) -> bool {
	p := (^Wrap_Probe)(user)
	delete(p.last, p.alloc)
	p.last = strings.clone(text, p.alloc)
	return true
}

wrap_body :: proc() -> [dynamic]u8 {
	b := make([dynamic]u8, 0, 32768)
	for i in 0 ..< WRAP_PARAGRAPHS {
		for j in 0 ..< WRAP_TOKENS {
			append(&b, ..transmute([]u8)fmt.tprintf("東京😀 p%02dw%02d ", i, j))
		}
		append(&b, '\n')
	}
	return b
}

// Cuts [loc, loc+n) UTF-16 units out of s. False when a bound splits a pair or lies outside.
wrap_u16_slice :: proc(s: string, loc, n: u64) -> (string, bool) {
	unit: u64
	from, to := -1, -1
	i := 0
	for {
		if unit == loc {from = i}
		if unit == loc + n {to = i;break}
		if i >= len(s) {break}
		r, w := utf8.decode_rune_in_string(s[i:])
		unit += r >= 0x10000 ? 2 : 1
		i += w
	}
	if from < 0 || to < 0 {return "", false}
	return s[from:to], true
}

wrap_units :: proc(s: string) -> (n: u64) {
	for r in s {n += r >= 0x10000 ? 2 : 1}
	return
}

wrap_sel :: proc(view: ^NS.Object) -> (loc, n: u64) {
	r := (^AK.TextInputClient)(rawptr(view))->selectedRange()
	return u64(r.location), u64(r.length)
}

wrap_click :: proc(view: ^NS.Object, num: NS.Integer, x, y: f64, flags: u64 = 0) {
	f := transmute(AK.EventModifierFlags)flags
	mouse(view, num, .LeftMouseDown, x, y, f, 1)
	mouse(view, num, .LeftMouseUp, x, y, f, 1)
}

wrap_drag :: proc(view: ^NS.Object, num: NS.Integer, x0, y0, x1, y1: f64) {
	mouse(view, num, .LeftMouseDown, x0, y0, {}, 1)
	mouse(view, num, .LeftMouseDragged, x1, y1, {}, 1)
	mouse(view, num, .LeftMouseUp, x1, y1, {}, 1)
}

// Copies the selection and stores the text and selectedRange in a slot.
wrap_grab :: proc(p: ^Wrap_Probe, view: ^NS.Object, slot: int) {
	delete(p.last, p.alloc)
	p.last = ""
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	p.texts[slot] = strings.clone(p.last, p.alloc)
	l, n := wrap_sel(view)
	p.ranges[slot] = {l, n}
}

wrap_drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Wrap_Probe)(user)
	NS.scoped_autoreleasepool()
	if p.stopped {p.calls_after_stop += 1;return}
	p.turns += 1
	if p.turns > TURN_BUDGET {
		p.exhausted, p.stopped = true, true
		win.request_close(w)
		return
	}
	snap := win.gpu_snapshot(w)
	if snap.failed != 0 {p.stopped = true;win.request_close(w);return}
	if snap.finished == 0 || (p.phase > 0 && snap.finished <= p.mark) {return}
	st := win.unattended_window_state(w)
	if st.visible || st.key || st.main || !win.unattended_process_inert() {p.not_inert = true}
	view := (^NS.Object)(win.native_view(w))
	wn, _ := win.native_window_number(w)
	n := NS.Integer(wn)
	if view == nil {p.stopped = true;win.request_close(w);return}
	p.mark = snap.finished
	top := anchor_top_y(view)
	switch p.phase {
	case 0: wrap_click(view, n, 10, top)
	case 1: // find the first two wrap starts by sweeping down the left edge
		for k in 0 ..< 120 {
			y := top - f64(k)
			wrap_click(view, n, 1, y)
			l, _ := wrap_sel(view)
			if !p.found[0] && l > 0 {p.y1, p.l1, p.found[0] = y, l, true}
			if p.found[0] && !p.found[1] && l > p.l1 {p.y2, p.l2, p.found[1] = y, l, true;break}
		}
	case 2: // caret at the start of the first wrapped row, then Shift-Right takes one scalar
		wrap_click(view, n, 1, p.y1)
		anchor_select_scalar(view, n)
		wrap_grab(p, view, 0)
	case 3: // drag to the far right of that row
		wrap_drag(view, n, 1, p.y1, 630, p.y1)
		wrap_grab(p, view, 1)
	case 4: // drag from the first row down into the second wrapped row
		wrap_drag(view, n, 1, top, 630, p.y2)
		wrap_grab(p, view, 2)
	case 5: // Down-Up on the first wrapped row, then Shift Down-Up on the second extends from the released anchor
		wrap_click(view, n, 1, p.y1)
		wrap_click(view, n, 630, p.y2, ANCHOR_SHIFT)
		wrap_grab(p, view, 3)
		// Shift-click above the anchor reverses; the anchor stays at the first row start.
		wrap_click(view, n, 1, p.y1)
		wrap_click(view, n, 1, top, ANCHOR_SHIFT)
		wrap_grab(p, view, 8)
		// A keyboard selection moves the head, not the anchor; Shift-click extends from that anchor.
		wrap_click(view, n, 1, p.y1)
		anchor_select_scalar(view, n)
		wrap_click(view, n, 630, p.y2, ANCHOR_SHIFT)
		wrap_grab(p, view, 9)
		// No drag after release: a Drag phase without a press keeps the selection.
		mouse(view, n, .LeftMouseDragged, 1, top, {}, 1)
		l, m := wrap_sel(view)
		p.after_release_drag = {l, m}
	case 6: // hop from the caret on the wrapped row
		wrap_click(view, n, 1, p.y1)
		anchor_key(view, n, 38, "j", ANCHOR_CMD)
		anchor_key(view, n, 0, "a")
		anchor_key(view, n, 0, "a")
		anchor_select_scalar(view, n)
		wrap_grab(p, view, 4)
	case 7: // edits are rejected while the selection on the wrapped row stays
		wrap_click(view, n, 1, p.y1)
		anchor_select_scalar(view, n)
		wrap_grab(p, view, 5)
		c := (^AK.TextInputClient)(rawptr(view))
		c->insertText(NS.id(anchor_ns("X")), {NS.UInteger(p.ranges[5][0]), 1})
		c->setMarkedText(NS.id(anchor_ns("にほん")), {0, 0}, {NS.UInteger(p.ranges[5][0]), 1})
		c->unmarkText()
		p.after_edit[0], p.after_edit[1] = wrap_sel(view)
		p.marked_after_edit = bool(c->hasMarkedText())
		anchor_key(view, n, 51, "") // Delete
		anchor_key(view, n, 36, "\r") // Return
		intrinsics.objc_send(nil, view, "selectAll:", rawptr(nil))
		wrap_grab(p, view, 6)
		p.all_ok = p.texts[6] == p.body
	case 8: // scrolled, the top row is a later row
		_, ok := win.send_synthetic_scroll(w, -200, 0)
		p.scrolled[0] = ok
	case 9:
		wrap_drag(view, n, 1, top, 630, top)
		wrap_grab(p, view, 7)
	case 10:
		_, ok := win.send_synthetic_scroll(w, 900, 0)
		p.scrolled[1] = ok
	case 11:
		wrap_click(view, n, 1, top)
		l, _ := wrap_sel(view)
		p.top_after_scroll_back = l
	case 12:
		p.stopped = true
		win.request_close(w)
	}
	p.phase += 1
	if !p.stopped {win.request_display(w)}
}

wrap_expect_slice :: proc(t: ^testing.T, p: ^Wrap_Probe, slot: int, label: string) {
	loc, n := p.ranges[slot][0], p.ranges[slot][1]
	want, ok := wrap_u16_slice(p.body, loc, n)
	testing.expectf(t, ok, "%s range %v splits a pair or lies outside", label, p.ranges[slot])
	testing.expectf(t, p.texts[slot] == want, "%s copied %q, document range %v is %q", label, p.texts[slot], p.ranges[slot], want)
	testing.expectf(t, wrap_units(p.texts[slot]) == n, "%s length %d units", label, n)
}

@(test)
wrapped_rows_anchor_selection_hop_and_rejected_edits :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	buf := wrap_body()
	defer delete(buf)
	body := string(buf[:])
	p := Wrap_Probe{body = body, alloc = context.allocator}
	defer {
		delete(p.last, p.alloc)
		for s in p.texts {delete(s, p.alloc)}
	}
	r := native.run_viewer({text = body, language = .Markdown}, {title = TITLE, width = 640, height = 420, unattended = true},
		{&p, wrap_capture}, driver = {&p, wrap_drive})
	testing.expect(t, r.ok && r.safe)
	testing.expect(t, !p.exhausted && !p.not_inert)
	testing.expect_value(t, p.phase, 13)
	testing.expect_value(t, p.calls_after_stop, 0)
	testing.expect_value(t, r.window.gpu.failed, u32(0))
	if !(p.found[0] && p.found[1]) {
		testing.fail_now(t, "the first paragraph did not wrap into three rows")
	}
	// The wrap starts lie inside paragraph 0 on scalar boundaries, in order.
	testing.expect(t, 0 < p.l1 && p.l1 < p.l2 && p.l2 < WRAP_PARAGRAPH_UNITS)
	for l in ([]u64{p.l1, p.l2}) {
		_, ok := wrap_u16_slice(body, l, 0)
		testing.expectf(t, ok, "wrap start %d", l)
	}

	// Shift-Right from the wrapped row start takes exactly one scalar there.
	testing.expect_value(t, p.ranges[0][0], p.l1)
	wrap_expect_slice(t, &p, 0, "shift-right")
	testing.expect(t, p.ranges[0][1] == 1 || p.ranges[0][1] == 2)

	// A drag inside the wrapped row starts at its anchor and ends no later than the next row.
	testing.expect_value(t, p.ranges[1][0], p.l1)
	testing.expect(t, p.ranges[1][1] > 0 && p.ranges[1][0] + p.ranges[1][1] <= p.l2)
	wrap_expect_slice(t, &p, 1, "row drag")

	// A drag across two wraps covers the whole first row and reaches the second.
	testing.expect_value(t, p.ranges[2][0], u64(0))
	testing.expect(t, p.ranges[2][1] >= p.l2)
	wrap_expect_slice(t, &p, 2, "cross-row drag")

	// A Shift-click after a completed click keeps the wrapped anchor and extends past the next wrap.
	testing.expect_value(t, p.ranges[3][0], p.l1)
	testing.expect(t, p.ranges[3][0] + p.ranges[3][1] >= p.l2)
	wrap_expect_slice(t, &p, 3, "shift-click")
	// Reversed: the anchor l1 stays the range end and the start moves up to the top row.
	testing.expect_value(t, p.ranges[8][0] + p.ranges[8][1], p.l1)
	testing.expect(t, p.ranges[8][0] < p.l1)
	wrap_expect_slice(t, &p, 8, "reversed shift-click")
	// After a keyboard selection the anchor is the engine anchor at l1.
	testing.expect_value(t, p.ranges[9][0], p.l1)
	testing.expect(t, p.ranges[9][0] + p.ranges[9][1] >= p.l2)
	wrap_expect_slice(t, &p, 9, "shift-click after keyboard selection")
	// A drag after release does not move the selection.
	testing.expect_value(t, p.after_release_drag[0], p.ranges[9][0])
	testing.expect_value(t, p.after_release_drag[1], p.ranges[9][1])

	// Hop from the wrapped row lands near the caret, not at the paragraph or document start.
	hop := p.ranges[4]
	testing.expect(t, hop[1] == 1 || hop[1] == 2)
	testing.expect(t, hop[0] + 24 >= p.l1 && hop[0] <= p.l1 + 24)
	wrap_expect_slice(t, &p, 4, "hop")

	// Rejected edits keep the range, leave no marked text and keep the document exact.
	wrap_expect_slice(t, &p, 5, "before edits")
	testing.expect_value(t, p.after_edit[0], p.ranges[5][0])
	testing.expect_value(t, p.after_edit[1], p.ranges[5][1])
	testing.expect(t, !p.marked_after_edit)
	testing.expect_value(t, p.ranges[6][0], u64(0))
	testing.expect_value(t, p.ranges[6][1], wrap_units(body))
	testing.expect(t, p.all_ok)

	// Scrolled, a drag along the top row reads a later document range. Scrolling back restores the start.
	testing.expect(t, p.scrolled[0] && p.scrolled[1])
	testing.expect(t, p.ranges[7][0] > 0)
	wrap_expect_slice(t, &p, 7, "scrolled drag")
	testing.expect_value(t, p.top_after_scroll_back, u64(0))
}

// Headless real-Surface checks. No window, GPU or system clipboard: a Host with
// a local copy sink, a native.Surface that is initialised, sized and published
// but never attached, and pointer phases sent through native.surface_pointer.

Sa_Sink :: struct {
	writes: [dynamic]string,
}

sa_write :: proc(user: rawptr, text: string) -> bool {
	l := (^Sa_Sink)(user)
	append(&l.writes, strings.clone(text))
	return true
}

sa_click :: proc(s: ^native.Surface, x, y: f64, shift := false) -> dh.Result {
	r := native.surface_pointer(s, .Down, x, y, shift)
	if r.err != .None {return r}
	return native.surface_pointer(s, .Up, x, y, shift)
}

// Copies through Cmd+C into the local sink and returns the text written.
sa_copy :: proc(t: ^testing.T, h: ^dh.Host, l: ^Sa_Sink) -> string {
	before := len(l.writes)
	r := dh.dispatch(h, dh.Key_Input{rune = 'c', cmd = true})
	testing.expect(t, r.copied && r.err == .None)
	if !testing.expect_value(t, len(l.writes), before + 1) {return ""}
	return l.writes[before]
}

sa_expect_sel :: proc(t: ^testing.T, h: ^dh.Host, loc, n: u64, label: string) {
	sel, err := dh.selection16(h)
	testing.expectf(t, err == .None && sel.location == loc && sel.length == n, "%s selection %v err %v, want {%d %d}", label, sel, err, loc, n)
}

@(test)
surface_shift_click_extends_from_assigned_anchor_and_rejects_stale_layout :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	l: Sa_Sink
	defer {
		for w in l.writes {delete(w)}
		delete(l.writes)
	}
	h: dh.Host
	if !testing.expect_value(t, dh.host_init(&h, {sink = {&l, sa_write}}), dh.Error.None) {return}
	defer dh.host_destroy(&h)
	// Three independent rows. UTF-16 starts: row 0 at 0, row 1 at 9, row 2 at 17.
	row0 :: "東京😀 one\n"
	row1 :: "日本語 two\n"
	body :: row0 + row1 + "three 😀 four"
	testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = body}).err, dh.Error.None)
	s: native.Surface
	if !testing.expect_value(t, native.surface_init(&s, &h), native.Error.None) {return}
	defer native.surface_destroy(&s)
	testing.expect_value(t, native.surface_resize(&s, 400, 200, 1), native.Error.None)
	_, perr := native.surface_prepare_published(&s)
	testing.expect_value(t, perr, native.Error.None)
	starts := [3]u64{0, 9, 17}
	xs, ys: [3]f64
	for st, i in starts {
		x0, y0, _, y1, _, ok := native.surface_bounds16(&s, {location = st, length = 0})
		if !testing.expectf(t, ok, "bounds of row %d", i) {return}
		xs[i], ys[i] = x0 + 1, (y0 + y1) * 0.5
	}
	testing.expect(t, ys[0] < ys[1] && ys[1] < ys[2])

	// Down-Up on row 1 then Shift Down-Up on row 2 extends from row 1.
	testing.expect_value(t, sa_click(&s, xs[1], ys[1]).err, dh.Error.None)
	sa_expect_sel(t, &h, 9, 0, "plain click")
	r := sa_click(&s, xs[2], ys[2], true)
	testing.expect(t, r.err == .None && r.consumed)
	sa_expect_sel(t, &h, 9, 8, "shift after release")
	testing.expect_value(t, sa_copy(t, &h, &l), row1)
	// Reversed: Shift-click on row 0 keeps the anchor at row 1 as the range end.
	testing.expect_value(t, sa_click(&s, xs[1], ys[1]).err, dh.Error.None)
	testing.expect_value(t, sa_click(&s, xs[0], ys[0], true).err, dh.Error.None)
	sa_expect_sel(t, &h, 0, 9, "reversed")
	testing.expect_value(t, sa_copy(t, &h, &l), row0)
	// After a keyboard Shift-Right the anchor stays, and Shift-click extends from it.
	testing.expect_value(t, sa_click(&s, xs[0], ys[0]).err, dh.Error.None)
	testing.expect(t, dh.dispatch(&h, dh.Key_Input{special = .Right, shift = true}).consumed)
	sa_expect_sel(t, &h, 0, 1, "keyboard shift-right takes one BMP scalar")
	testing.expect_value(t, sa_click(&s, xs[2], ys[2], true).err, dh.Error.None)
	sa_expect_sel(t, &h, 0, 17, "shift after keyboard selection")
	testing.expect_value(t, sa_copy(t, &h, &l), row0 + row1)
	// A Drag after release is ignored: no dragging after Up.
	before_drag := len(l.writes)
	dr := native.surface_pointer(&s, .Drag, xs[0], ys[0])
	testing.expect(t, !dr.consumed && dr.err == .None)
	sa_expect_sel(t, &h, 0, 17, "drag after release")
	testing.expect_value(t, len(l.writes), before_drag)

	// Layout invalidation between a completed click and the Shift press.
	testing.expect_value(t, sa_click(&s, xs[1], ys[1]).err, dh.Error.None)
	testing.expect_value(t, dh.dispatch(&h, dh.Focus(false)).err, dh.Error.None)
	testing.expect_value(t, dh.invalidate_rows(&h), dh.Error.None)
	stale := native.surface_pointer(&s, .Down, xs[2], ys[2], true)
	testing.expect(t, stale.err == .Needs_Layout && stale.needs_layout)
	sa_expect_sel(t, &h, 9, 0, "stale shift keeps the selection")
	snap, _ := dh.snapshot(&h)
	testing.expect(t, !snap.focused, "a rejected press does not take focus")
	up := native.surface_pointer(&s, .Up, xs[2], ys[2], true)
	testing.expect(t, up.err == .Needs_Layout)
	sa_expect_sel(t, &h, 9, 0, "stale up keeps the selection")
	// Re-prepared, the same Shift press extends from the authoritative anchor.
	_, perr = native.surface_prepare_published(&s)
	testing.expect_value(t, perr, native.Error.None)
	testing.expect_value(t, sa_click(&s, xs[2], ys[2], true).err, dh.Error.None)
	sa_expect_sel(t, &h, 9, 8, "shift after re-prepare")
	testing.expect_value(t, sa_copy(t, &h, &l), row1)
}

@(test)
surface_shift_click_on_media_markers_uses_assigned_anchor :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	l: Sa_Sink
	defer {
		for w in l.writes {delete(w)}
		delete(l.writes)
	}
	h: dh.Host
	if !testing.expect_value(t, dh.host_init(&h, {sink = {&l, sa_write}}), dh.Error.None) {return}
	defer dh.host_destroy(&h)
	// Markers sit at UTF-16 units 1 and 3.
	body := "a￼b￼c"
	store: rich.Rich_Store
	rich.store_init(&store)
	items := []rich.Rich_Element{
		{id = 3, pos = 1, display = .Block, media = rich.Image{src = "img"}, metrics = {width = 30, height = 20}},
		{id = 4, pos = 5, display = .Block, media = rich.Video{src = "clip", duration_ms = 100}, metrics = {width = 30, height = 20}},
	}
	testing.expect_value(t, rich.store_restore(&store, body, nil, nil, items), rich.Error.None)
	testing.expect_value(t, dh.bind(&h, dv.Rich_Source{text = body, store = &store}).err, dh.Error.None)
	rich.store_destroy(&store) // the Host holds its own clone
	s: native.Surface
	if !testing.expect_value(t, native.surface_init(&s, &h), native.Error.None) {return}
	defer native.surface_destroy(&s)
	testing.expect_value(t, native.surface_resize(&s, 100, 60, 1), native.Error.None)
	native.surface_set_fit(&s, true)
	prepare :: proc(t: ^testing.T, s: ^native.Surface) {
		_, e := native.surface_prepare_published(s)
		testing.expect_value(t, e, native.Error.None)
	}
	prepare(t, &s)
	slots, ok := dh.media_slots(&h)
	if !testing.expect(t, ok && len(slots) == 2) {return}
	y0, y1 := slots[0].y + 5, slots[1].y + 5
	// Down-Up on text, then Shift Down-Up on the second marker (forward).
	testing.expect_value(t, sa_click(&s, 2, 5).err, dh.Error.None)
	sa_expect_sel(t, &h, 0, 0, "text click")
	prepare(t, &s)
	testing.expect_value(t, sa_click(&s, 15, y1, true).err, dh.Error.None)
	sa_expect_sel(t, &h, 0, 4, "text then marker forward")
	testing.expect_value(t, sa_copy(t, &h, &l), "a￼b￼")
	// A Drag after release leaves the selection unchanged.
	prepare(t, &s)
	dr := native.surface_pointer(&s, .Drag, 2, 5)
	testing.expect(t, !dr.consumed)
	sa_expect_sel(t, &h, 0, 4, "drag after marker release")
	// Reversed: second marker, then Shift onto the first marker.
	testing.expect_value(t, sa_click(&s, 15, y1).err, dh.Error.None)
	sa_expect_sel(t, &h, 3, 1, "second marker")
	prepare(t, &s)
	testing.expect_value(t, sa_click(&s, 15, y0, true).err, dh.Error.None)
	sa_expect_sel(t, &h, 1, 2, "marker reversed onto first marker")
	testing.expect_value(t, sa_copy(t, &h, &l), "￼b")
	// Marker, then Shift Down-Up on the text before it.
	prepare(t, &s)
	testing.expect_value(t, sa_click(&s, 15, y0).err, dh.Error.None)
	sa_expect_sel(t, &h, 1, 1, "first marker")
	prepare(t, &s)
	testing.expect_value(t, sa_click(&s, 2, 5, true).err, dh.Error.None)
	sa_expect_sel(t, &h, 0, 1, "marker then text")
	testing.expect_value(t, sa_copy(t, &h, &l), "a")
}
