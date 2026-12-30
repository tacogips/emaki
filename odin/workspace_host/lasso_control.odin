#+build darwin
package emaki_workspace_host

// The Lasso button in Code, Rich and Document pane chrome. A release inside the
// same button arms or disarms the pane overlay. On Code and Rich the button
// attaches the pane's own sink on first use and keeps any attachment a consumer
// already made. On Document it only toggles the document_host route, and on
// Stream the lasso of the history.
//
// A stroke armed by the button yields to text composition: it is cancelled and
// the overlay disarmed, while the mark is left alone. Explicit attach_lasso
// callers keep their own overlay choice.

import "core:fmt"
import "core:strings"
import composer "../composer"
import cn "../composer/native"
import el "../editable_lasso"
import "../lasso"
import sw "../strip_window"
import ime "../../vendor/gekko/ime"
import dec "./decision"
import ui "../../vendor/gekko/ui"

LASSO_LABEL :: "Lasso"
LASSO_PREVIEW_BYTES :: 48
LASSO_FEEDBACK_BYTES :: 128

// The last extraction delivered to the pane sink, owned by the pane allocator.
Lasso_Result :: struct {
	present: bool,
	text:    string,
	ranges:  []lasso.Text_Range,
	media:   int,
}

pane_composing :: proc(b: ^Pane_Box) -> bool {
	#partial switch b.kind {
	case .Code:
		return code_composing(b)
	case .Rich:
		return b.panel_ready && (b.panel.comp.active || b.bridge_up && ime.has_marked_text(&b.bridge.session))
	case .Stream:
		return b.stream != nil && b.stream.open && composer.controller_marked(&b.stream.controller)
	}
	return false
}

lasso_offered :: proc(b: ^Pane_Box) -> bool {
	return (b.kind == .Code && b.code_ready) || (b.kind == .Rich && b.panel_ready) || (b.kind == .Document && b.doc_ready) ||
	       (b.kind == .Stream && b.stream != nil && b.stream.open)
}

// Activation is refused during preedit and Hop.
lasso_control_enabled :: proc(b: ^Pane_Box) -> bool {
	if !lasso_offered(b) || b.dead || b.retiring || b.destroyed || pane_composing(b) {return false}
	if b.kind == .Stream {return !cn.history_hop_active(&b.stream.adapter)}
	return b.kind != .Code || !code_hop_active(b)
}

// The unclipped button, beside the title. Its label is laid out from here.
lasso_button_frame :: proc(b: ^Pane_Box) -> dec.Rect {
	c := b.chrome
	title := b.ws.specs[b.spec_index].title
	left := c.x + CHROME_INSET + measure_text(shortcut_label(b), CHROME_SIZE) + measure_text(title, CHROME_SIZE) + CHROME_GAP
	return {left, c.y + TOOL_INSET, measure_text(LASSO_LABEL, TOOL_SIZE) + 2 * TOOL_PAD, max(c.h - 2 * TOOL_INSET, 0)}
}

// The visible part of the button, for painting and hit testing alike.
lasso_button :: proc(b: ^Pane_Box) -> dec.Rect {
	if !lasso_offered(b) {return {}}
	clip := b.placement.clip
	return dec.rect_intersect(dec.rect_intersect(lasso_button_frame(b), b.chrome), {clip.x, clip.y, clip.width, clip.height})
}

lasso_button_at :: proc(b: ^Pane_Box, point: [2]f64) -> bool {
	return ui.area_contains(lasso_button(b), point.x, point.y)
}

// A press on the button owns the pointer until release or cancellation. It never
// reaches the editor, so it moves no selection and ends no composition.
lasso_control_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> (reply: sw.Reply, routed: bool) {
	switch ev.phase {
	case .Down:
		if !lasso_button_at(b, ev.window) {return {}, false}
		if !lasso_control_enabled(b) {return {handled = true}, true}
		b.lasso.pressed = true
		return {handled = true, damage = true, capture = .Acquire}, true
	case .Move:
		if !b.lasso.pressed {return {}, false}
		return {handled = true}, true
	case .Up:
		if !b.lasso.pressed {return {}, false}
		b.lasso.pressed = false
		if lasso_button_at(b, ev.window) && lasso_control_enabled(b) {lasso_toggle(b)}
		return {handled = true, damage = true, capture = .Release}, true
	}
	return {}, false
}

lasso_toggle :: proc(b: ^Pane_Box) {
	ws := b.ws
	key := ws.dec_keys[b.spec_index]
	if b.kind == .Document {
		b.lasso.on = !b.lasso.on
		if !b.lasso.on {
			document_lasso_cancel(b)
			document_pick_release(b)
		}
		if ws.app != nil {sw.host_damage(&ws.app.host)}
		return
	}
	if b.kind == .Stream {
		context.allocator = b.allocator
		b.lasso.on = !b.lasso.on
		cn.history_lasso_set(&b.stream.adapter, b.lasso.on)
		if ws.app != nil {sw.host_damage(&ws.app.host)}
		return
	}
	if !b.lasso.up {
		if _, err := attach_lasso(ws, key, el.Sink{b, lasso_pane_deliver}); err != .None {
			fail(ws, err)
			return
		}
	}
	h := Lasso_Handle{key, b.lasso.att.lifetime}
	on := !b.lasso.on
	if err := set_lasso_overlay(ws, h, on); err != .None {
		fail(ws, err)
		return
	}
	b.lasso.control = on
	if !on {lasso_result_destroy(b)}
	if ws.app != nil {sw.host_damage(&ws.app.host)}
}

// Cancel a button-armed stroke once composition owns the pane.
lasso_yield :: proc(b: ^Pane_Box) {
	if !b.lasso.up || !b.lasso.control || !pane_composing(b) {return}
	_ = set_lasso_overlay(b.ws, {b.ws.dec_keys[b.spec_index], b.lasso.att.lifetime}, false)
}

// The pane sink. It copies the borrowed event and never reenters the lasso
// controller or touches a clipboard.
lasso_pane_deliver :: proc(user: rawptr, ev: ^lasso.Event) {
	b := (^Pane_Box)(user)
	if ev.kind != .Emitted {return}
	lasso_result_destroy(b)
	text, text_err := strings.clone(ev.selection.text, b.allocator)
	ranges, range_err := make([]lasso.Text_Range, len(ev.selection.ranges), b.allocator)
	if text_err != nil || range_err != nil {
		delete(text, b.allocator)
		delete(ranges, b.allocator)
		fail(b.ws, .Allocation)
		return
	}
	copy(ranges, ev.selection.ranges)
	b.lasso.result = {present = true, text = text, ranges = ranges, media = len(ev.selection.media)}
	if b.ws.app != nil {sw.host_damage(&b.ws.app.host)}
}

lasso_result_destroy :: proc(b: ^Pane_Box) {
	delete(b.lasso.result.text, b.allocator)
	delete(b.lasso.result.ranges, b.allocator)
	b.lasso.result = {}
}

// The first line of the retained text, cut at a scalar boundary, and the media
// count. The result aliases buffer.
lasso_feedback :: proc(b: ^Pane_Box, buffer: []u8) -> string {
	if b.kind == .Document {
		if !b.doc_lasso_done || !b.doc_ready {return ""}
		pick := &b.doc_surface.picked
		return lasso_feedback_line(buffer, pick.text, len(pick.media))
	}
	if b.kind == .Stream {
		if b.stream == nil || !b.stream.open {return ""}
		pick, done := cn.history_pick(&b.stream.adapter)
		if !done {return ""}
		return lasso_feedback_line(buffer, pick.text, len(pick.media))
	}
	r := b.lasso.result
	if !r.present {return ""}
	return lasso_feedback_line(buffer, r.text, r.media)
}

lasso_feedback_line :: proc(buffer: []u8, text: string, media: int) -> string {
	head := text
	if line := strings.index_byte(head, '\n'); line >= 0 {head = head[:line]}
	n := min(len(head), LASSO_PREVIEW_BYTES)
	for n > 0 && n < len(head) && head[n] & 0xC0 == 0x80 {n -= 1}
	head = head[:n]
	if media > 0 {return fmt.bprintf(buffer, "Lasso: %d media %s", media, head)}
	if len(head) == 0 {return fmt.bprintf(buffer, "Lasso: nothing selected")}
	return fmt.bprintf(buffer, "Lasso: %s", head)
}

paint_lasso_button :: proc(b: ^Pane_Box, c: ^sw.Canvas, r: dec.Rect) -> bool {
	if dec.rect_empty(r) {return true}
	bg := TOOL_BG
	if b.lasso.on && (b.lasso.up || b.kind == .Document || b.kind == .Stream) {bg = TOOL_SELECTED}
	if b.lasso.pressed {bg = TOOL_PRESSED}
	if !sw.canvas_fill(c, to_sw_rect(r), bg) {return false}
	ink := CHROME_TEXT if lasso_control_enabled(b) else HINT_TEXT
	frame := lasso_button_frame(b)
	saved := c.clip
	defer c.clip = saved
	c.clip = to_sw_rect(r)
	_, ok := sw.canvas_text(c, LASSO_LABEL, frame.x + TOOL_PAD, frame.y, frame.h, TOOL_SIZE, ink)
	return ok
}
