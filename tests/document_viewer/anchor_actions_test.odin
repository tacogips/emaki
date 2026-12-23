#+build darwin
#+test
package viewer_test

// Hidden read-only viewer check of scrolling, resize anchoring, hop keys,
// Japanese selection and copy, and the text input callbacks. The window is
// created but never ordered, shown, made key or activated. Every event goes
// to the exact native view of the owned window, one phase per completed
// frame. Copies go to a local sink, never the system clipboard.
//
// The document has 80 fixed lines "Lnn 東京 word". A row is read by selecting
// the visible row at the top of the view and copying it. The expected line
// number, UTF-16 location and copied text come from that fixed text, not
// from the viewer.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import native "../../odin/document_host/native"
import win "../../vendor/gekko/window"

ANCHOR_LINES :: 80
// "Lnn 東京 word\n" is 12 UTF-16 units. 東 sits 4 units into a line.
ANCHOR_LINE_UNITS :: 12
ANCHOR_HOP_UNITS :: 4

Anchor_Probe :: struct {
	turns, phase: int,
	mark: u32,
	copies: int,
	last: string, // owned clone of the latest copy
	rows: [8]int,
	scroll_ok: [5]bool,
	scroll_precise: bool,
	hop_cancel, hop_jump: string,
	sel_loc, sel_len: u64,
	sel_after_ime_loc, sel_after_ime_len: u64,
	marked_after_ime: bool,
	substring, wide_substring: string,
	substring_actual: NS._NSRange,
	selected_all_ok: bool,
	body: string,
	alloc: runtime.Allocator, // the test allocator, since native callbacks run in another context
	resized: [2]bool,
	exhausted, stopped, not_inert: bool,
	calls_after_stop: int,
}

anchor_capture :: proc(user: rawptr, text: string) -> bool {
	p := (^Anchor_Probe)(user)
	p.copies += 1
	delete(p.last, p.alloc)
	p.last = strings.clone(text, p.alloc)
	return true
}

// The caller owns the returned buffer and views it as a string.
anchor_body :: proc() -> [dynamic]u8 {
	b := make([dynamic]u8, 0, 4096)
	for i in 0 ..< ANCHOR_LINES {
		append(&b, ..transmute([]u8)fmt.tprintf("L%02d 東京 word\n", i))
	}
	return b
}

// Line number of a copied row, or -1.
anchor_row_no :: proc(text: string) -> int {
	if len(text) < 3 || text[0] != 'L' || text[1] < '0' || text[1] > '9' || text[2] < '0' || text[2] > '9' {
		return -1
	}
	return int(text[1] - '0') * 10 + int(text[2] - '0')
}

anchor_top_y :: proc(view: ^NS.Object) -> f64 {
	return f64((^AK.View)(view)->bounds().size.height) - 10
}

// The rightmost point inside the view. A hit outside the viewport is refused, so a
// drag ending beyond a resized view would select nothing.
anchor_right_x :: proc(view: ^NS.Object) -> f64 {
	return f64((^AK.View)(view)->bounds().size.width) - 1
}

anchor_key :: proc(view: ^NS.Object, num: NS.Integer, code: u16, chars: string, flags: u64 = 0) {
	s := NS.String.alloc()->initWithBytes(raw_data(chars), NS.UInteger(len(chars)), NS.UTF8StringEncoding)
	defer s->release()
	ev := AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)flags, 0, num, nil, s, s, false, code)
	intrinsics.objc_send(nil, view, "keyDown:", ev)
}

ANCHOR_SHIFT :: u64(1 << 17)
ANCHOR_CMD :: u64(1 << 20)
KEY_HOME :: u16(115)
KEY_RIGHT :: u16(124)

anchor_ns :: proc(s: string) -> ^NS.String {
	o := NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
	(^NS.Object)(o)->autorelease()
	return o
}

anchor_ns_text :: proc(sub: ^NS.Object) -> string {
	if sub == nil {return ""}
	str := intrinsics.objc_send(^NS.Object, sub, "string")
	cstr := intrinsics.objc_send(cstring, str, "UTF8String")
	if cstr == nil {return ""}
	return string(cstr)
}

// Selects the visible row under the top edge and copies it.
anchor_read_row :: proc(p: ^Anchor_Probe, view: ^NS.Object, num: NS.Integer) -> int {
	y, right := anchor_top_y(view), anchor_right_x(view)
	// A failed copy reads as -1, never as the previous row.
	delete(p.last, p.alloc)
	p.last = ""
	mouse(view, num, .LeftMouseDown, 1, y, {}, 1)
	mouse(view, num, .LeftMouseDragged, right, y, {}, 1)
	mouse(view, num, .LeftMouseUp, right, y, {}, 1)
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	return anchor_row_no(p.last)
}

// Puts the caret at the start of the top row.
anchor_caret_top :: proc(view: ^NS.Object, num: NS.Integer) {
	y := anchor_top_y(view)
	mouse(view, num, .LeftMouseDown, 1, y, {}, 1)
	mouse(view, num, .LeftMouseUp, 1, y, {}, 1)
	anchor_key(view, num, KEY_HOME, "")
}

anchor_select_scalar :: proc(view: ^NS.Object, num: NS.Integer) {
	anchor_key(view, num, KEY_RIGHT, "", ANCHOR_SHIFT)
}

anchor_drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Anchor_Probe)(user)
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
	scroll :: proc(p: ^Anchor_Probe, w: ^win.Window, slot, amount: int) {
		s, ok := win.send_synthetic_scroll(w, i32(amount), 0)
		p.scroll_ok[slot] = ok
		if slot == 0 {p.scroll_precise = s.precise}
	}
	switch p.phase {
	case 0: // focus the viewer
		mouse(view, n, .LeftMouseDown, 10, anchor_top_y(view), {}, 1)
		mouse(view, n, .LeftMouseUp, 10, anchor_top_y(view), {}, 1)
	case 1: p.rows[0] = anchor_read_row(p, view, n)
	case 2: scroll(p, w, 0, -300)
	case 3: p.rows[1] = anchor_read_row(p, view, n)
	case 4: scroll(p, w, 1, -300)
	case 5: p.rows[2] = anchor_read_row(p, view, n)
	case 6: scroll(p, w, 2, 900) // far past the top edge
	case 7: p.rows[3] = anchor_read_row(p, view, n)
	case 8: scroll(p, w, 3, -300)
	case 9: p.rows[4] = anchor_read_row(p, view, n)
	case 10: p.resized[0] = win.resize_content_by(w, -80, 0)
	case 11: p.rows[5] = anchor_read_row(p, view, n)
	case 12: p.resized[1] = win.resize_content_by(w, 0, -100)
	case 13: p.rows[6] = anchor_read_row(p, view, n)
	case 14: // a hop key that matches no label cancels and the caret stays
		anchor_caret_top(view, n)
		anchor_key(view, n, 38, "j", ANCHOR_CMD)
		anchor_key(view, n, 18, "1")
		anchor_select_scalar(view, n)
		intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
		p.hop_cancel = strings.clone(p.last, p.alloc)
	case 15: // two label keys jump to the nearest target, the first word after the row number
		anchor_caret_top(view, n)
		anchor_key(view, n, 38, "j", ANCHOR_CMD)
		anchor_key(view, n, 0, "a")
		anchor_key(view, n, 0, "a")
		anchor_select_scalar(view, n)
		intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
		p.hop_jump = strings.clone(p.last, p.alloc)
		c := (^AK.TextInputClient)(rawptr(view))
		r := c->selectedRange()
		p.sel_loc, p.sel_len = u64(r.location), u64(r.length)
	case 16: // text input callbacks reject edits and keep the selection
		c := (^AK.TextInputClient)(rawptr(view))
		c->insertText(NS.id(anchor_ns("X")), {NS.UInteger(p.sel_loc), 1})
		c->setMarkedText(NS.id(anchor_ns("にほん")), {0, 0}, {NS.UInteger(p.sel_loc), 1})
		c->unmarkText()
		r := c->selectedRange()
		p.sel_after_ime_loc, p.sel_after_ime_len = u64(r.location), u64(r.length)
		p.marked_after_ime = bool(c->hasMarkedText())
		actual := NS._NSRange{NS.UInteger(max(u64)), 0}
		sub := c->attributedSubstringForProposedRange({NS.UInteger(p.sel_loc), 1}, &actual)
		p.substring = strings.clone(anchor_ns_text((^NS.Object)(sub)), p.alloc)
		p.substring_actual = actual
		wide_actual := NS._NSRange{NS.UInteger(max(u64)), 0}
		wide := c->attributedSubstringForProposedRange({NS.UInteger(p.sel_loc), 2}, &wide_actual)
		p.wide_substring = strings.clone(anchor_ns_text((^NS.Object)(wide)), p.alloc)
		intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	case 17: // the whole document is unchanged and copies exactly
		intrinsics.objc_send(nil, view, "selectAll:", rawptr(nil))
		intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
		p.selected_all_ok = p.last == p.body
	case 18:
		p.stopped = true
		win.request_close(w)
	}
	p.phase += 1
	if !p.stopped {win.request_display(w)}
}

@(test)
anchor_actions_scroll_resize_hop_japanese_copy_and_text_input :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	buf := anchor_body()
	defer delete(buf)
	body := string(buf[:])
	p := Anchor_Probe{body = body, alloc = context.allocator}
	defer {
		delete(p.last, p.alloc)
		delete(p.hop_cancel, p.alloc)
		delete(p.hop_jump, p.alloc)
		delete(p.substring, p.alloc)
		delete(p.wide_substring, p.alloc)
	}
	r := native.run_viewer({text = body, language = .Markdown}, {title = TITLE, width = 640, height = 420, unattended = true},
		{&p, anchor_capture}, driver = {&p, anchor_drive})
	testing.expect(t, r.ok && r.safe)
	testing.expect(t, !p.exhausted && !p.not_inert)
	testing.expect_value(t, p.phase, 19)
	testing.expect_value(t, p.calls_after_stop, 0)
	testing.expect_value(t, r.window.gpu.failed, u32(0))
	// Scrolling through the real scroll hook reaches later rendered rows.
	for ok, i in p.scroll_ok {
		if i < 4 {testing.expectf(t, ok, "synthetic scroll %d", i)}
	}
	testing.expect_value(t, p.rows[0], 0)
	testing.expect(t, p.rows[1] > 0 && p.rows[1] < ANCHOR_LINES)
	if p.scroll_precise {
		// Two equal pixel scrolls move about twice as far as one.
		d := p.rows[2] - 2 * p.rows[1]
		testing.expectf(t, d >= -2 && d <= 2, "rows %v", p.rows)
	} else {
		testing.expect(t, p.rows[2] >= p.rows[1])
	}
	// Scrolling far past the top clamps, and repeating the scroll is deterministic.
	testing.expect_value(t, p.rows[3], 0)
	testing.expect_value(t, p.rows[4], p.rows[1])
	// Resizing the width and then the height keeps the same top row.
	testing.expect(t, p.resized[0] && p.resized[1])
	testing.expect_value(t, p.rows[5], p.rows[1])
	testing.expect_value(t, p.rows[6], p.rows[1])
	// Hop: a non-label key cancels without moving, two label keys jump to 東.
	testing.expect_value(t, p.hop_cancel, "L")
	testing.expect_value(t, p.hop_jump, "東")
	testing.expect_value(t, p.sel_loc, u64(ANCHOR_LINE_UNITS * p.rows[6] + ANCHOR_HOP_UNITS))
	testing.expect_value(t, p.sel_len, u64(1))
	// Text input stays read-only and reads Japanese ranges by UTF-16 units.
	testing.expect_value(t, p.sel_after_ime_loc, p.sel_loc)
	testing.expect_value(t, p.sel_after_ime_len, u64(1))
	testing.expect(t, !p.marked_after_ime)
	testing.expect_value(t, p.substring, "東")
	testing.expect_value(t, u64(p.substring_actual.location), p.sel_loc)
	testing.expect_value(t, u64(p.substring_actual.length), u64(1))
	testing.expect_value(t, p.wide_substring, "東京")
	testing.expect(t, p.selected_all_ok)
}
