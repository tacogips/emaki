#+build darwin
package main

// Rich additions to the equal pane window. The input method and pointer checks
// run on wrapped and marked rows. The caret checks compare captured frames,
// since only pixels show whether the caret was drawn without a responder.

import "base:intrinsics"
import "base:runtime"
import ObjC "core:sys/darwin/ObjectiveC"
import "core:math"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import composer ".."
import document "../../document"
import typography "../../typography"
import native "../native"
import ime "../../../vendor/gekko/ime"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

Caret_Step :: enum u8 {Focused, Resigned, Reacquired, Blurred, Marked, Marked_Resigned, Marked_Reacquired, Selected, Selected_Resigned, Finished}

rich_row :: proc() -> f64 {
	return f64(typography.resolved_line_height(typography.text_style(14, 400)))
}

replace_draft :: proc(c: ^composer.Controller, value: string) -> bool {
	composer.controller_cancel_preedit(c)
	draft := composer.controller_draft(c)
	applied, err := composer.controller_replace(c, document.Edit{0, uint(len(draft)), value}, document.selection_cursor(uint(len(value))))
	return applied && err == .None && composer.controller_draft(c) == value
}

// characterIndexForPoint: for a view point measured from the top left.
index_at :: proc(a: ^native.Adapter, x, top: f64) -> uint {
	view := (^NS.Object)(a.native.view)
	bounds := intrinsics.objc_send(NS.Rect, view, "bounds")
	local := NS.Point{NS.Float(f64(bounds.origin.x) + x), NS.Float(f64(bounds.origin.y) + f64(bounds.size.height) - top)}
	in_window := intrinsics.objc_send(NS.Point, view, "convertPoint:toView:", local, (^NS.Object)(nil))
	screen := intrinsics.objc_send(NS.Point, (^NS.Object)(a.native.window), "convertPointToScreen:", in_window)
	return uint(intrinsics.objc_send(NS.UInteger, view, "characterIndexForPoint:", screen))
}

mark_range :: proc(a: ^native.Adapter, value: string, replace: NS._NSRange) -> bool {
	str := ns_string(value)
	if str == nil {return false}
	defer intrinsics.objc_send(nil, str, "release")
	units := intrinsics.objc_send(NS.UInteger, str, "length")
	intrinsics.objc_send(nil, (^NS.Object)(a.native.view), "setMarkedText:selectedRange:replacementRange:", str, NS._NSRange{units, 0}, replace)
	return true
}

// The scripted press uses a local context and answers the discard with late text.
rich_context, rich_context_view: rawptr
rich_discards: int
rich_real_context: proc "c" (rawptr, NS.SEL) -> rawptr

rich_input_context :: proc "c" (self: rawptr, sel: NS.SEL) -> rawptr {
	if self == rich_context_view {return rich_context}
	return rich_real_context(self, sel)
}

rich_discard :: proc "c" (_: rawptr, _: NS.SEL) {
	context = runtime.default_context()
	rich_discards += 1
	late := ns_string("遅")
	if late == nil {return}
	defer intrinsics.objc_send(nil, late, "release")
	intrinsics.objc_send(nil, (^NS.Object)(rich_context_view), "insertText:replacementRange:", late,
		NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0})
}

layout_install :: proc(cls: NS.Class) -> bool {
	if !native.install_text_client(cls) {return false}
	sel := ObjC.sel_registerName("inputContext")
	real := ObjC.class_getMethodImplementation(cls, sel)
	if real == nil {return false}
	rich_real_context = cast(type_of(rich_real_context))rawptr(real)
	return ObjC.class_addMethod(cls, sel, auto_cast rich_input_context, "@@:")
}

rich_press_mark :: proc(a: ^native.Adapter, x, y: f64) -> bool {
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiJourneyInputContext", 0)
	if cls == nil {return false}
	if !ObjC.class_addMethod(cls, ObjC.sel_registerName("discardMarkedText"), auto_cast rich_discard, "v@:") {
		ObjC.objc_disposeClassPair(cls)
		return false
	}
	ObjC.objc_registerClassPair(cls)
	raw := intrinsics.objc_send(^NS.Object, (^NS.Object)(cls), "alloc")
	if raw == nil {return false}
	fake := intrinsics.objc_send(^NS.Object, raw, "init")
	if fake == nil {return false}
	// lifetime: this call owns fake and borrows the attached view through the press.
	rich_context, rich_context_view, rich_discards = rawptr(fake), rawptr(a.native.view), 0
	defer {
		rich_context, rich_context_view = nil, nil
		fake->release()
	}
	return win.send_synthetic_mouse(a.window, .Down, x, y) && rich_discards == 1
}

rich_checks :: proc(j: ^Layout_Journey, half: f64) -> bool {
	a, c := &j.adapter, &j.controller
	view := (^NS.Object)(a.native.view)
	top, row := half + native.PANE_PAD_Y, rich_row()
	if !native.set_focus(a, true) || !replace_draft(c, strings.repeat("😀", 60, context.temp_allocator)) {return false}

	// Find the first emoji on the second visual row of the one hard line.
	first: uint
	previous_x := 0.0
	x, y, height: f64
	for units := uint(2); units < 120 && first == 0; units += 2 {
		actual: NS._NSRange
		x, y, height, actual = ime_rect_at(a, units)
		if height <= 0 || uint(actual.location) != units || actual.length != 0 {return false}
		if y > top + row / 2 {first = units} else {
			if x <= previous_x || abs(y - top) > 0.01 {return false}
			previous_x = x
		}
	}
	if first == 0 || abs(x - native.PANE_PAD) > 0.01 || abs(y - (top + row)) > 0.01 {return false}
	_, _, refused, actual := ime_rect_at(a, first + 1)
	if refused != 0 || uint(actual.location) != ime.NOT_FOUND {return false}
	if index_at(a, x + 0.25, y + height / 2) != first {return false}
	composer.controller_set_selection(c, document.selection_cursor(0))
	if !win.send_synthetic_mouse(a.window, .Down, x + 0.25, y + height / 2) {return false}
	// Each emoji is four bytes and two UTF-16 units.
	if composer.controller_selection(c) != document.selection_cursor(first * 2) {return false}

	// Marked text answers from the preview. A press commits before placing the cursor.
	if !replace_draft(c, "😀Xz") || !mark_range(a, "😀", NS._NSRange{2, 1}) {return false}
	if !composer.controller_marked(c) || composer.controller_preview(c) != "😀😀z" || composer.controller_draft(c) != "😀Xz" {return false}
	mx, my, mh, marked_actual := ime_rect_at(a, 4)
	if mh <= 0 || mx <= native.PANE_PAD || abs(my - top) > 0.01 || uint(marked_actual.location) != 4 {return false}
	if index_at(a, mx + 0.25, my + mh / 2) != 4 {return false}
	if !rich_press_mark(a, a.editor_x + 0.25, top + row / 2) {return false}
	if composer.controller_marked(c) || composer.controller_draft(c) != "😀😀z" ||
	   composer.controller_selection(c) != document.selection_cursor(0) {return false}
	if ok, err := composer.controller_undo(c); !ok || err != .None || composer.controller_draft(c) != "😀Xz" {return false}
	if !mark_range(a, "😀", NS._NSRange{2, 1}) {return false}
	intrinsics.objc_send(nil, view, "cancelOperation:", rawptr(nil))
	if composer.controller_marked(c) || composer.controller_draft(c) != "😀Xz" {return false}
	if !mark_range(a, "😀", NS._NSRange{2, 1}) {return false}
	intrinsics.objc_send(nil, view, "unmarkText")
	if composer.controller_marked(c) || composer.controller_draft(c) != "😀😀z" {return false}

	// Blank space below the rows has no index and a press there keeps the cursor.
	composer.controller_set_selection(c, document.selection_cursor(0))
	blank := top + row * 2.5
	if index_at(a, a.editor_x + 0.25, blank) != ime.NOT_FOUND {return false}
	if !win.send_synthetic_mouse(a.window, .Down, a.editor_x + 0.25, blank) {return false}
	if !composer.controller_focused(c) || composer.controller_selection(c) != document.selection_cursor(0) {return false}
	// The same press on the row moves to its end, nine bytes in.
	if !win.send_synthetic_mouse(a.window, .Down, a.editor_x + 200, top + row / 2) {return false}
	return composer.controller_selection(c) == document.selection_cursor(9)
}

resign :: proc(a: ^native.Adapter) -> bool {
	return intrinsics.objc_send(bool, a.native.window, "makeFirstResponder:", (^NS.Object)(nil)) && first_responder(a) != rawptr(a.native.view)
}

// The caret sits alone on the empty second row of "a\n".
caret_prepare :: proc(j: ^Layout_Journey) -> bool {
	a, c := &j.adapter, &j.controller
	switch j.step {
	case .Focused:
		return native.set_focus(a, true) && replace_draft(c, "a\n")
	case .Resigned, .Marked_Resigned, .Selected_Resigned:
		return resign(a) && composer.controller_focused(c)
	case .Reacquired, .Marked_Reacquired:
		return native.set_focus(a, true)
	case .Blurred:
		return native.set_focus(a, false) && first_responder(a) == rawptr(a.native.view)
	case .Marked:
		// An ideographic space has an advance and an underline but no ink of its own.
		if !native.set_focus(a, true) {return false}
		return composer.controller_set_marked(c, "\u3000", document.Selection{anchor = 3, head = 3}, false, 0, 0) == .None
	case .Selected:
		if !native.set_focus(a, true) {return false}
		composer.controller_cancel_preedit(c)
		composer.controller_set_selection(c, document.Selection{anchor = 0, head = 2})
		return composer.controller_selection(c) == document.Selection{anchor = 0, head = 2}
	case .Finished:
	}
	return false
}

// Whether any pixel of a logical rectangle matches. Pixels are BGRA.
any_pixel :: proc(image: win.Capture_Image, scale, x0, x1, y0, y1: f64, match: proc(p: []u8) -> bool) -> bool {
	for y in int(y0 * scale) ..< int(y1 * scale) {
		for x in int(x0 * scale) ..< int(math.ceil(x1 * scale)) {
			i := (y * image.info.width + x) * 4
			if match(image.bgra[i:i + 3]) {return true}
		}
	}
	return false
}

caret_verify :: proc(j: ^Layout_Journey, image: win.Capture_Image, height: f64) -> bool {
	a, c := &j.adapter, &j.controller
	dark :: proc(p: []u8) -> bool {return p[0] < 128 && p[1] < 128 && p[2] < 128}
	underline :: proc(p: []u8) -> bool {return p[0] > 180 && p[2] < 128}
	selection :: proc(p: []u8) -> bool {return p[0] > 230 && p[2] > 150 && p[2] < 220}

	resigned := j.step == .Resigned || j.step == .Marked_Resigned || j.step == .Selected_Resigned
	if (first_responder(a) == rawptr(a.native.view)) == resigned {return false}
	if composer.controller_focused(c) == (j.step == .Blurred) {return false}
	marked := j.step == .Marked || j.step == .Marked_Resigned || j.step == .Marked_Reacquired
	if composer.controller_marked(c) != marked || a.editor_scroll_y != 0 {return false}

	space: text.Line
	if text.line_init(&space, "\u3000", "", 14) != .None {return false}
	defer text.line_destroy(&space)
	advance, err := text.caret_at(&space, len("\u3000"))
	if err != .None || advance.x <= 2 {return false}

	scale := f64(image.info.height) / height
	first, row := height / 2 + native.PANE_PAD_Y, rich_row()
	second := first + row
	caret_x := native.PANE_PAD + (advance.x if marked else 0)
	// The strip stays above the baseline, clear of the composition underline.
	ink := any_pixel(image, scale, caret_x, caret_x + 2, second + 1, second + row / 2, dark)
	visible := j.step == .Focused || j.step == .Reacquired || j.step == .Marked || j.step == .Marked_Reacquired
	if ink != visible {return false}
	if marked && !any_pixel(image, scale, native.PANE_PAD + 1, native.PANE_PAD - 1 + advance.x, second + 1, second + row, underline) {return false}
	selected := j.step == .Selected || j.step == .Selected_Resigned
	return any_pixel(image, scale, native.PANE_PAD, native.PANE_PAD + 5, first + 1, first + row - 1, selection) == selected
}
