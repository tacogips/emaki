#+build darwin
// Package rich_tools is the Rich toolbar and its file choice. It knows no strip, window or
// painter: a host paints the rows of `rows` with the state of `state` and forwards pointer
// and key events. `press` is the only procedure that edits.
package rich_tools

import controls "../controls"
import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import rich "../rich"
import re "../rich_editor"
import widgets "../widgets"
import ui "../gekko/ui"
import window "../../vendor/gekko/window"

Action :: enum u8 {Bold, Italic, Underline, Strike, Left, Center, Right, Image, Video, Drawing}
Media :: enum u8 {Image, Video}
Choice :: enum u8 {Pending, Chosen, Cancelled, Failed}

Chooser :: struct {
	user:   rawptr,
	begin:  proc(user: rawptr, media: Media) -> (request: u64, ok: bool), // nonzero when ok
	poll:   proc(user: rawptr, request: u64, out: []u8) -> (Choice, int),
	cancel: proc(user: rawptr, request: u64),
}

Measure :: proc(user: rawptr, label: string) -> widgets.Metric

PADDING :: controls.COMPACT_GAP // around the rows and between them
PATH_BYTES :: 4096
ACTIONS :: len(Action)

@(private)
Held :: enum u8 {None, Chord, Escape, Space, Enter, Tab, Left, Right}

@(private)
Layout_Key :: struct {
	valid:            bool,
	viewport:         [2]f64,
	scale:            int,
	area, clip:       widgets.Rect,
	composing, media: bool,
}

// Zero initialize. Stable address from open to close.
Tools :: struct {
	panel:     ^re.Panel,
	chooser:   Chooser,
	state:     widgets.State,
	metrics:   [ACTIONS]widgets.Metric,
	ordered:   [ACTIONS]widgets.Metric, // metrics in row order for stage
	items:     [ACTIONS]widgets.Item,
	rows:      [ACTIONS]widgets.Row, // borrowed from items
	row_count: int,
	published: Layout_Key,
	height:    f64,
	request:   u64,
	media:     Media,
	path:      [PATH_BYTES]u8,
	path_len:  int,
	keyboard:  bool,
	focus:     Action,
	last:      Action,
	held:      Held,
	pressing:  bool,
	open:      bool,
}

label :: proc(a: Action) -> string {
	switch a {
	case .Bold:
		return "B"
	case .Italic:
		return "I"
	case .Underline:
		return "U"
	case .Strike:
		return "S"
	case .Left:
		return "Left"
	case .Center:
		return "Center"
	case .Right:
		return "Right"
	case .Image:
		return "+ Image"
	case .Video:
		return "+ Video"
	case .Drawing:
		return "+ Drawing Canvas"
	}
	return ""
}

name :: proc(a: Action) -> string {
	switch a {
	case .Bold:
		return "Bold"
	case .Italic:
		return "Italic"
	case .Underline:
		return "Underline"
	case .Strike:
		return "Strikethrough"
	case .Left:
		return "Align left"
	case .Center:
		return "Align center"
	case .Right:
		return "Align right"
	case .Image:
		return "Insert image"
	case .Video:
		return "Insert video"
	case .Drawing:
		return "Insert drawing"
	}
	return ""
}

open :: proc(
	t: ^Tools,
	p: ^re.Panel,
	chooser: Chooser,
	measure: Measure,
	user: rawptr,
	allocator: runtime.Allocator,
) -> bool {
	if t == nil || t.open || p == nil || measure == nil || chooser.begin == nil ||
	   chooser.poll == nil || chooser.cancel == nil {
		return false
	}
	t^ = {panel = p, chooser = chooser}
	for a in Action {t.metrics[int(a)] = measure(user, label(a))}
	if widgets.init(&t.state, allocator) != .None {
		t^ = {}
		return false
	}
	if _, err := widgets.event(&t.state, {.Activate, {}}); err != .None {
		_, _ = widgets.close(&t.state)
		t^ = {}
		return false
	}
	t.open = true
	return true
}

// Cancels the request. Repeatable.
close :: proc(t: ^Tools) {
	if t == nil || !t.open {return}
	if t.request != 0 {t.chooser.cancel(t.chooser.user, t.request)}
	_, _ = widgets.close(&t.state)
	t^ = {}
}

// Fills the rows for an area of the given width, starting at (left, top). Returns the used
// height including the padding below the last row.
@(private)
arrange :: proc(t: ^Tools, area, clip: widgets.Rect, disabled_all, disabled_media: bool) -> (rows: int, height: f64) {
	row_height := controls.COMPACT_ROW_H
	usable := area.right - area.left - 2 * controls.EDGE
	start, used := 0, 0.0
	top := area.top + PADDING
	flush :: proc(t: ^Tools, row: ^int, start, end: int, left, top: f64, clip: widgets.Rect) {
		if end <= start {return}
		t.rows[row^] = {origin = {left, top}, clip = clip, items = t.items[start:end]}
		row^ += 1
	}
	for a in Action {
		i := int(a)
		width := controls.natural_width(t.metrics[i].advance, {pad = controls.WIDGET_PAD})
		disabled := disabled_all || disabled_media && (a == .Image || a == .Video)
		t.items[i] = {id = ui.ID(i + 1), action = widgets.Action(a), label = label(a), disabled = disabled}
		t.ordered[i] = {width - 2 * controls.WIDGET_PAD, row_height - 2 * controls.WIDGET_PAD_Y}
		need := width if used == 0 else used + PADDING + width
		if need > usable && i > start {
			flush(t, &rows, start, i, area.left + controls.EDGE, top, clip)
			top += row_height + PADDING
			start, used = i, width
		} else {
			used = need
		}
	}
	flush(t, &rows, start, ACTIONS, area.left + controls.EDGE, top, clip)
	height = (top + row_height + PADDING) - area.top
	return
}

height :: proc(t: ^Tools, width: f64) -> f64 {
	if t == nil || !t.open || !(width > 0) {return 0}
	saved_rows, saved_items, saved_ordered := t.rows, t.items, t.ordered
	_, h := arrange(t, {0, 0, width, 0}, {}, false, false)
	t.rows, t.items, t.ordered = saved_rows, saved_items, saved_ordered
	return h
}

// Stages and publishes only when size, area, clip, enabled state or scale changed.
layout :: proc(t: ^Tools, viewport: [2]f64, scale: int, area, clip: widgets.Rect) -> bool {
	if t == nil || !t.open {return false}
	composing := re.composing(t.panel)
	busy := t.request != 0 || t.path_len > 0
	key := Layout_Key{true, viewport, scale, area, clip, composing, busy}
	if key == t.published {return true}
	rows, h := arrange(t, area, clip, composing, busy)
	if widgets.stage(&t.state, viewport, scale, t.rows[:rows], t.ordered[:]) != .None {
		t.published = {}
		return false
	}
	if _, err := widgets.publish(&t.state); err != .None {
		t.published = {}
		return false
	}
	t.row_count, t.height, t.published = rows, h, key
	return true
}

// Borrowed until the next layout.
rows :: proc(t: ^Tools) -> []widgets.Row {
	if t == nil || !t.published.valid {return nil}
	return t.rows[:t.row_count]
}

state :: proc(t: ^Tools) -> ^widgets.State {
	return &t.state
}

@(private)
inside :: proc(r: widgets.Rect, x, y: f32) -> bool {
	return f64(x) >= r.left && f64(x) < r.right && f64(y) >= r.top && f64(y) < r.bottom
}

@(private)
box_at :: proc(t: ^Tools, x, y: f32) -> bool {
	for i in 0 ..< widgets.box_count(&t.state) {
		b, _ := widgets.box(&t.state, i)
		if b.visible && x >= b.bounds.x0 && x < b.bounds.x1 && y >= b.bounds.y0 && y < b.bounds.y1 {
			return true
		}
	}
	return false
}

pointer :: proc(t: ^Tools, e: widgets.Event) -> (owned: bool, r: re.Result) {
	if t == nil || !t.open || !t.published.valid {return}
	#partial switch e.kind {
	case .Down:
		if !inside(t.published.area, e.point.x, e.point.y) || !inside(t.published.clip, e.point.x, e.point.y) {
			blur(t) // a press in the text leaves keyboard mode
			return false, {}
		}
		t.pressing = true
		if box_at(t, e.point.x, e.point.y) {t.keyboard = false}
		result, _ := widgets.event(&t.state, e)
		return true, {handled = true, redraw = result.changed}
	case .Move:
		if !t.pressing {return}
		result, _ := widgets.event(&t.state, e)
		return true, {handled = true, redraw = result.changed}
	case .Up:
		if !t.pressing {return}
		t.pressing = false
		result, _ := widgets.event(&t.state, e)
		if result.activated {
			r = press(t, Action(result.activation.action))
		}
		r.handled, r.redraw = true, true
		return true, r
	case .Cancel:
		t.pressing = false
		_, _ = widgets.event(&t.state, e)
		return false, {redraw = true}
	}
	return
}

// Leaves keyboard mode and disarms. The held key stays remembered.
blur :: proc(t: ^Tools) {
	if t == nil || !t.open {return}
	t.keyboard = false
	t.pressing = false
	_, _ = widgets.event(&t.state, {.Cancel, {}})
}

focused :: proc(t: ^Tools) -> (Action, bool) {
	if t == nil || !t.open || !t.keyboard {return .Bold, false}
	return t.focus, true
}

@(private)
classify :: proc(name: string, mods: window.Modifiers) -> Held {
	if mods == {.Command, .Option} && strings.equal_fold(name, "t") {return .Chord}
	if name == "tab" && (mods == {} || mods == {.Shift}) {return .Tab}
	if mods != {} {return .None}
	switch name {
	case "escape":
		return .Escape
	case "space", " ":
		return .Space
	case "enter":
		return .Enter
	case "left":
		return .Left
	case "right":
		return .Right
	}
	return .None
}

@(private)
move :: proc(t: ^Tools, step: int) {
	t.focus = Action((int(t.focus) + step + ACTIONS) % ACTIONS)
}

key :: proc(t: ^Tools, name: string, mods: window.Modifiers, repeat: bool) -> (owned: bool, r: re.Result) {
	if t == nil || !t.open || re.composing(t.panel) {return}
	which := classify(name, mods)
	if !repeat {t.held = .None}
	if !t.keyboard {
		if repeat && which != .None && which == t.held {return true, {handled = true}}
		if which != .Chord {return}
		if !repeat {
			t.keyboard, t.focus, t.held = true, t.last, .Chord
		}
		return true, {handled = true, redraw = true}
	}
	#partial switch which {
	case .None:
		t.keyboard = false // a letter or another shortcut goes to the text
		return false, {}
	case .Chord:
	case .Escape:
		if !repeat {t.keyboard = false}
	case .Space, .Enter:
		if !repeat {r = press(t, t.focus)}
	case .Left:
		move(t, -1)
	case .Right:
		move(t, 1)
	case .Tab:
		move(t, -1 if .Shift in mods else 1)
	}
	t.held = which
	r.handled, r.redraw = true, true
	return true, r
}

@(private)
file_name :: proc(path: string) -> string {
	trimmed := strings.trim_right(path, "/")
	return trimmed[strings.last_index_byte(trimmed, '/') + 1:]
}

// Applies one waiting choice.
service :: proc(t: ^Tools) -> (r: re.Result) {
	if t == nil || !t.open {return}
	if t.request != 0 {
		choice, n := t.chooser.poll(t.chooser.user, t.request, t.path[:])
		if choice == .Pending {return}
		t.request = 0
		r.redraw = true
		if choice != .Chosen {return}
		if n <= 0 || n > PATH_BYTES {return}
		path := string(t.path[:n])
		if !utf8.valid_string(path) || strings.index_byte(path, 0) >= 0 {return}
		t.path_len = n
	}
	if t.path_len == 0 {return}
	path := string(t.path[:t.path_len])
	media: rich.Media_Kind = rich.Image{src = path, alt = file_name(path)}
	if t.media == .Video {media = rich.Video{src = path}}
	edited := re.edit(t.panel, {kind = .Insert_Element, media = media})
	if edited.err == .Busy {return}
	t.path_len = 0
	edited.redraw = true
	return edited
}

pending :: proc(t: ^Tools) -> bool {
	return t != nil && t.open && (t.request != 0 || t.path_len > 0)
}

// The one path of mouse, key and accessibility.
press :: proc(t: ^Tools, a: Action) -> (r: re.Result) {
	if t == nil || !t.open {return}
	// The edits below refuse a composition themselves. The sheet must not open over one.
	if (a == .Image || a == .Video) && (pending(t) || re.composing(t.panel)) {return}
	switch a {
	case .Bold:
		r = re.edit(t.panel, {kind = .Toggle_Style, style = .Bold})
	case .Italic:
		r = re.edit(t.panel, {kind = .Toggle_Style, style = .Italic})
	case .Underline:
		r = re.edit(t.panel, {kind = .Toggle_Style, style = .Underline})
	case .Strike:
		r = re.edit(t.panel, {kind = .Toggle_Style, style = .Strike})
	case .Left:
		r = re.edit(t.panel, {kind = .Align, align = .Left})
	case .Center:
		r = re.edit(t.panel, {kind = .Align, align = .Center})
	case .Right:
		r = re.edit(t.panel, {kind = .Align, align = .Right})
	case .Image, .Video:
		media := Media.Image if a == .Image else Media.Video
		request, ok := t.chooser.begin(t.chooser.user, media)
		if ok && request != 0 {t.request, t.media = request, media}
		r = {handled = true, redraw = true}
	case .Drawing:
		r = re.insert_drawing(t.panel, "Drawing")
	}
	t.last = a
	// A style keeps keyboard mode; everything else gives the keyboard back to the text.
	#partial switch a {
	case .Bold, .Italic, .Underline, .Strike:
	case:
		t.keyboard = false
	}
	return r
}
