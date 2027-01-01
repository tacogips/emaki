#+build darwin
package rich_tools

import ax "../../vendor/gekko/accessibility"
import re "../rich_editor"
import widgets "../widgets"

TOOLBAR_NAME :: "Formatting toolbar"

nodes :: proc(t: ^Tools, out: ^[ACTIONS]ax.Canvas_Node) -> (n: int) {
	if t == nil || !t.open || !t.published.valid {return 0}
	format := re.format(t.panel)
	for i in 0 ..< widgets.box_count(&t.state) {
		b, _ := widgets.box(&t.state, i)
		if !b.visible {continue}
		a := Action(b.action)
		r := b.rect
		on: bool
		#partial switch a {
		case .Bold: on = .Bold in format.styles
		case .Italic: on = .Italic in format.styles
		case .Underline: on = .Underline in format.styles
		case .Strike: on = .Strike in format.styles
		case .Left: on = format.align == .Left
		case .Center: on = format.align == .Center
		case .Right: on = format.align == .Right
		}
		out[n] = {id = u64(b.id), role = .Button, name = name(a), order = i64(i),
			frame = {f64(r.left), f64(r.top), f64(r.width), f64(r.height)},
			actions = {.Press}, disabled = b.disabled, selected = on}
		n += 1
	}
	return
}

press_node :: proc(t: ^Tools, id: u64) -> (r: re.Result) {
	if t == nil || !t.open || !t.published.valid {return}
	for i in 0 ..< widgets.box_count(&t.state) {
		b, _ := widgets.box(&t.state, i)
		if u64(b.id) != id || !b.visible || b.disabled {continue}
		t.keyboard = false
		r = press(t, Action(b.action))
		r.handled, r.redraw = true, true
		return r
	}
	return
}
