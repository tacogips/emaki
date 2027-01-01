#+build darwin
package emaki_workspace_host

// The Stream pane: the composer controller behind its embedded native adapter.
// The host owns the window, selectors, renderer and frame. The pane paints with
// the strip canvas, so it takes no ticket and owes no lease. See
// docs/migration/emaki-stream-pane.md.

import "../key_rules"
import cf "../caret_follow"
import "core:unicode/utf8"
import ime "../../vendor/gekko/ime"
import gm "../../vendor/gekko/gpu"
import composer "../composer"
import cn "../composer/native"
import ci "../code_input"
import ed "../editor"
import "../readline"
import sw "../strip_window"
import dec "./decision"
import window "../../vendor/gekko/window"

Stream_Box :: struct {
	controller: composer.Controller,
	adapter:    cn.Adapter,
	event:      composer.Submitted,
	has_event, servicing, drag: bool,
	history_drag: bool, // the capture belongs to the history
	open:       bool, // adapter opened
}

stream_init :: proc(b: ^Pane_Box) -> Error {
	context.allocator = b.allocator
	s, aerr := new(Stream_Box, b.allocator)
	if aerr != nil || s == nil {return .Allocation}
	b.stream = s
	if err := composer.controller_init(&s.controller, composer.config_default(), b.allocator, b.allocator); err != .None {
		return .Allocation if err == .Out_Of_Memory else .Component
	}
	hooks := ime.Hooks{caret = stream_caret, hit = stream_hit}
	if !cn.embedded_open(&s.adapter, &s.controller, stream_on_submitted, b, b.allocator, hooks) {return .Allocation}
	s.open = true
	return .None
}

// The adapter calls this inside its busy section. The observer runs afterwards.
@(private = "file")
stream_on_submitted :: proc(user: rawptr, event: composer.Submitted) {
	b := (^Pane_Box)(user)
	b.stream.event, b.stream.has_event = event, true
}

// Release everything the pane holds. False while a text delivery still pins the
// session or cleanup failed. Teardown tries to commit the unfinished entry.
stream_retire :: proc(b: ^Pane_Box) -> bool {
	s := b.stream
	if s == nil {return true}
	if text_pinned(b) {return false}
	s.servicing = false
	if s.open {
		if !cn.embedded_commit(&s.adapter) {_ = cn.embedded_cancel(&s.adapter)}
		if b.session_attached && !stream_detach_session(b) {return false}
		if !cn.embedded_close(&s.adapter) {return false}
		s.open = false
	}
	composer.controller_destroy(&s.controller)
	return true
}

stream_destroy_box :: proc(b: ^Pane_Box) -> bool {
	if !stream_retire(b) {return false}
	free(b.stream, b.allocator)
	b.stream = nil
	return true
}

stream_detach_session :: proc(b: ^Pane_Box) -> bool {
	if text_pinned(b) {return false}
	if !cn.embedded_commit(&b.stream.adapter) {return false}
	return detach_session(b, &b.stream.adapter.session)
}

// --- layout and paint ---------------------------------------------------------

stream_layout :: proc(b: ^Pane_Box) -> bool {
	if b.stream == nil || !b.stream.open {return false}
	context.allocator = b.allocator
	return cn.embedded_layout(&b.stream.adapter, b.body.x, b.body.y, b.body.w, b.body.h)
}

@(private = "file")
Stream_Paint :: struct {
	canvas: ^sw.Canvas,
	pane:   ^Pane_Box,
	mark:   sw.Canvas_Mark,
	clip:   dec.Rect, // the strip clip intersected with the body
}

@(private = "file")
stream_clip :: proc(p: ^Stream_Paint, clip: gm.Rect) -> (sw.Rect, bool) {
	r := dec.rect_intersect(p.clip, {clip.x, clip.y, clip.width, clip.height})
	return to_sw_rect(r), !dec.rect_empty(r)
}

@(private = "file")
stream_fill :: proc(user: rawptr, rect, clip: gm.Rect, rgba: [4]f32) -> bool {
	p := (^Stream_Paint)(user)
	visible, ok := stream_clip(p, clip)
	if !ok || !(rect.width > 0) || !(rect.height > 0) {return true}
	c := p.canvas
	saved := c.clip
	defer c.clip = saved
	c.clip = visible
	return sw.canvas_fill(c, rect, rgba)
}

@(private = "file")
stream_glyphs :: proc(user: rawptr, value: string, x, top, height, size: f64, clip: gm.Rect, rgba: [4]f32) -> bool {
	p := (^Stream_Paint)(user)
	visible, ok := stream_clip(p, clip)
	if !ok {return true}
	c := p.canvas
	saved := c.clip
	defer c.clip = saved
	c.clip = visible
	_, drawn := sw.canvas_text(c, value, x, top, height, size, rgba)
	return drawn
}

@(private = "file")
stream_mark :: proc(user: rawptr) {
	p := (^Stream_Paint)(user)
	p.mark = sw.canvas_mark(p.canvas)
}

@(private = "file")
stream_undo :: proc(user: rawptr) -> bool {
	p := (^Stream_Paint)(user)
	if !overlay_withdrawn(p.canvas, p.mark) {return false}
	hop_refused(p.pane)
	return true
}

stream_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if b.stream == nil || !b.stream.open {pane_note(b, "Stream pane not open"); return .Failed}
	context.allocator = b.allocator
	clip := dec.rect_intersect(b.body_clip, {c.clip.x, c.clip.y, c.clip.width, c.clip.height})
	if !stream_layout(b) || dec.rect_empty(clip) {return .Ok}
	a := &b.stream.adapter
	if !cn.embedded_prepare(a) {pane_note(b, "Stream embedded_prepare rejected"); return .Failed}
	scale := pl.scale[0]
	if !(scale > 0) {scale = 1}
	// lifetime: embedded_paint borrows the canvas and pane for this draw.
	p := Stream_Paint{canvas = c, pane = b, clip = clip}
	sink := cn.Paint_Sink{
		user = &p, scale = f64(scale), fill = stream_fill, text = stream_glyphs,
		mark = stream_mark, undo = stream_undo,
	}
	if !cn.embedded_paint(a, sink) || c.failed {pane_note(b, "Stream embedded_paint rejected"); return .Failed}
	return .Ok
}

// --- input ----------------------------------------------------------------------

stream_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> sw.Reply {
	s := b.stream
	if s == nil || !s.open {return {}}
	context.allocator = b.allocator
	a := &s.adapter
	if ev.phase == .Down && !settle_pane_mark(b) {return {handled=true}}
	if reply, routed := stream_history_pointer(b, ev); routed {return reply}
	switch ev.phase {
	case .Down:
		if !stream_layout(b) {return {}}
		_ = cn.embedded_place(a, ev.window.x, ev.window.y, .Shift in ev.mods)
		s.drag = true
		return {handled = true, damage = true, capture = .Acquire}
	case .Move:
		if !s.drag {return {}}
		_ = cn.embedded_place(a, ev.window.x, ev.window.y, true)
		cn.embedded_reveal(a)
		return {handled = true, damage = true}
	case .Up:
		if !s.drag {return {}}
		s.drag = false
		return {handled = true, damage = true, capture = .Release}
	}
	return {}
}

stream_wheel :: proc(b: ^Pane_Box, at: [2]f64, dy: f64) -> sw.Reply {
	if b.stream == nil || !b.stream.open || !stream_layout(b) {return {}}
	context.allocator = b.allocator
	changed, hit := cn.embedded_scroll(&b.stream.adapter, at.x, at.y, dy)
	return {handled = hit, damage = changed}
}

@(private = "file")
stream_edit_command :: proc(b: ^Pane_Box, e: ^ed.Engine, command: ci.Edit_Command) -> sw.Reply {
	clip := workspace_clipboard(b)
	changed, err := ci.apply_command_with_clipboard(e, command,
		{user = clip.user, read = clip.read, write = clip.write}, b.allocator)
	if err != .None {fail(b.ws, .Component)}
	cn.embedded_reveal(&b.stream.adapter)
	return {handled = true, damage = changed}
}

stream_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	s := b.stream
	if s == nil || !s.open {return {}}
	context.allocator = b.allocator
	a := &s.adapter
	if reply, owned := stream_history_key(b, ev); owned {return reply}
	// Native keys never get here while composing: client_key hands them to AppKit.
	if composer.controller_marked(&s.controller) {
		if ev.code == window.KEY_ESCAPE {_ = cn.embedded_cancel(a)}
		return {handled = true, damage = ev.code == window.KEY_ESCAPE}
	}
	enter := ev.code == window.KEY_RETURN || ev.code == window.KEY_KEYPAD_ENTER
	if .Command in ev.mods && enter {
		stream_submit(b)
		return {handled = true, damage = true}
	}
	e := composer.controller_code_engine(&s.controller)
	if e == nil {return {}}
	extend := .Shift in ev.mods
	key := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
	bytes, width := utf8.encode_rune(key)
	if .Command in ev.mods {
		// Only Command chords, and Command-Shift-Z. Format is refused.
		if ev.mods != {.Command} && !(ev.mods == {.Command, .Shift} && key == 'z') {return {}}
		command, ok := ci.map_keystroke(string(bytes[:width]), code_key_mods(ev.mods), false, false)
		if !ok || command.kind == .Format {return {}}
		return stream_edit_command(b, e, command)
	}
	if .Control in ev.mods && .Option not_in ev.mods && len(readline.command(key)) > 0 {
		if command, ok := ci.map_keystroke(string(bytes[:width]), {ctrl = true, shift = extend}, false, true); ok {
			reply := stream_edit_command(b, e, command)
			return reply
		}
	}
	if .Control in ev.mods || .Option in ev.mods {return {}}
	name := code_named_key(ev.code)
	if name == "" {return {}}
	command, ok := ci.map_keystroke(name, {shift = extend}, false, true)
	if !ok {return {}}
	return stream_edit_command(b, e, command)
}

stream_text :: proc(b: ^Pane_Box, value: string) -> sw.Reply {
	s := b.stream
	if s == nil || !s.open {return {}}
	context.allocator = b.allocator
	if cn.history_hop_text(&s.adapter, value) {return {handled = true, damage = true}}
	if cn.history_vim_key(&s.adapter, 0, value, false, false, false) {return {handled = true, damage = true}}
	switch cn.embedded_insert(&s.adapter, value, ime.MISSING) {
	case .Refused: return {}
	case .Failed:
		fail(b.ws, .Component)
		return {handled = true}
	case .Applied:
		cn.history_leave(&s.adapter)
		cn.embedded_reveal(&s.adapter)
	}
	return {handled = true, damage = true}
}

// --- submission and service -----------------------------------------------------

stream_submit :: proc(b: ^Pane_Box) {
	s := b.stream
	ws := b.ws
	s.has_event = false
	_, err, accepted := cn.submit(&s.adapter)
	if !accepted {return}
	if err == .Out_Of_Memory {
		// The draft is intact.
		fail(ws, .Allocation)
		return
	}
	if !s.has_event {return}
	s.has_event = false
	cn.embedded_reveal(&s.adapter)
	stream_arm(b)
	obs := ws.cfg.observer
	// The text stays in place: history entries keep their storage across a
	// stream_start or append made by the observer.
	if obs.stream_submitted != nil {
		obs.stream_submitted(obs.user, b.spec_index, ws.dec_keys[b.spec_index], s.event.id, s.event.text)
	}
}

@(private = "file")
stream_damage :: proc(ws: ^Workspace) {
	if ws.app != nil {sw.host_damage(&ws.app.host)}
}

@(private = "file")
stream_arm :: proc(b: ^Pane_Box) {
	ws := b.ws
	if ws.cfg.observer.stream_service != nil {b.stream.servicing = true}
	stream_damage(ws)
	if ws.app != nil {service_ensure(ws)}
}

@(private = "file")
stream_admit :: proc(ws: ^Workspace, key: u64) -> (^Pane_Box, Error) {
	if ws == nil || !ws.modal_ok {return nil, .Invalid}
	if ws.closed {return nil, .Stale}
	if ws.failed {return nil, .Stale}
	b := box_of_key(ws, key)
	if b == nil {return nil, .No_Pane}
	if b.kind != .Stream {return nil, .Invalid}
	if b.dead || b.retiring || b.destroyed || b.stream == nil || !b.stream.open {return nil, .Stale}
	if ws.frame.valid || b.stream.adapter.busy {return nil, .Busy}
	return b, .None
}

// Start an assistant reply. Main thread only.
stream_start :: proc(ws: ^Workspace, key: u64) -> (id: u64, err: Error) {
	b := stream_admit(ws, key) or_return
	context.allocator = b.allocator
	new_id, serr, _ := cn.start_stream(&b.stream.adapter)
	if serr != .None {return 0, .Allocation if serr == .Out_Of_Memory else .Limit}
	stream_arm(b)
	return new_id, .None
}

// An unknown or finished id is not applied. Bytes are copied.
stream_append :: proc(ws: ^Workspace, key, id: u64, chunk: string) -> (applied: bool, err: Error) {
	b := stream_admit(ws, key) or_return
	if !utf8.valid_string(chunk) {return false, .Invalid}
	context.allocator = b.allocator
	found, serr, _ := cn.append_by_id(&b.stream.adapter, id, chunk)
	if serr != .None {return false, .Allocation if serr == .Out_Of_Memory else .Limit}
	if found {stream_damage(ws)}
	return found, .None
}

stream_finish :: proc(ws: ^Workspace, key, id: u64) -> (applied: bool, err: Error) {
	b := stream_admit(ws, key) or_return
	context.allocator = b.allocator
	found, _ := cn.finish_by_id(&b.stream.adapter, id)
	if found {stream_damage(ws)}
	return found, .None
}

// One call for each pane that asked for service. The observer's result keeps or
// drops the demand.
stream_service_panes :: proc(ws: ^Workspace, now: u64) {
	obs := ws.cfg.observer
	for b in ws.boxes[:ws.nboxes] {
		if ws.closed || ws.failed {return}
		if b == nil || b.kind != .Stream || b.dead || b.stream == nil || !b.stream.servicing {continue}
		if obs.stream_service == nil {
			b.stream.servicing = false
			continue
		}
		keep := obs.stream_service(obs.user, ws.dec_keys[b.spec_index], now)
		b.stream.servicing = keep
		if ws.app != nil && !schedule_live(ws) {return}
	}
}

stream_demand :: proc(ws: ^Workspace) -> bool {
	for b in ws.boxes[:ws.nboxes] {
		if b != nil && b.kind == .Stream && !b.dead && b.stream != nil && b.stream.servicing {return true}
	}
	return false
}

// --- text client ----------------------------------------------------------------

stream_text_current :: proc(b: ^Pane_Box) -> bool {
	return b.stream != nil && b.stream.open && composer.controller_focused(&b.stream.controller) &&
	       !dec.rect_empty(b.body_clip)
}

stream_admitted :: proc(b: ^Pane_Box, view: rawptr) -> bool {
	ws := b.ws
	session := &b.stream.adapter.session
	return ws.text_client.owner == b && !ws.ime_pending_detach && text_current(ws, b) &&
	       ime.bound_session(view) == session && session.busy == 0
}

// The caller holds the pane pin and the Gekko dispatch scope.
stream_client_edit :: proc(b: ^Pane_Box, self: rawptr, m: ime.Message) {
	ws := b.ws
	a := &b.stream.adapter
	outcome := cn.Edit_Outcome.Refused
	marked := composer.controller_marked(&b.stream.controller)
	changed := false
	switch m.kind {
	case .Mark, .Insert:
		if !stream_admitted(b, self) {
			if a.session.last == .None {a.session.last = .Rejected}
			return
		}
		if m.kind == .Insert && (cn.history_hop_text(a, m.text) || cn.history_vim_key(a, 0, m.text, false, false, false)) {
			stream_damage(ws)
			return
		}
		if c := key_rules.control_text(m.text); m.kind == .Insert && marked && c != .Text {
			outcome = cn.embedded_control(a, c)
			break
		}
		outcome = cn.embedded_mark(a, m.text, m.selected, m.replacement) if m.kind == .Mark else cn.embedded_insert(a, m.text, m.replacement)
	case .Unmark:
		outcome = cn.embedded_unmark(a)
	case .Cancel:
		changed = cn.embedded_cancel(a, false)
	case .Command:
		if cn.history_vim_live(a) || !stream_admitted(b, self) {return}
		name := ime.selector_name(m.selector)
		if name == "noop:" {return}
		c := key_rules.Control.Other
		if op, ok := ime.edit_command(name); ok {
			#partial switch op.op {
			case .Newline: c = .Newline
			case .Tab: c = .Tab
			case .Select_All: if marked {return}
			}
		}
		if marked || c != .Other {
			outcome = cn.embedded_control(a, c)
			if outcome != .Applied || c != .Other {break}
		}
		forward_command(self, m.selector)
	case .Query:
		return
	}
	if outcome != .Applied && a.session.last == .None &&
	   (outcome == .Failed || m.kind == .Mark || m.kind == .Insert || (m.kind == .Unmark || m.kind == .Command) && marked) {
		a.session.last = .Allocation if outcome == .Failed else .Rejected
	}
	if outcome == .Failed {
		fail(ws, .Component)
		return
	}
	if outcome == .Applied {cn.history_leave(a)}
	if outcome == .Applied || changed {
		cn.embedded_reveal(a)
		stream_damage(ws)
	}
}

// --- queries ----------------------------------------------------------------------

// The session's user is the adapter. The rectangle covers the input half of the body
// and only its visible part; the actual range is the first character.
stream_caret :: proc(user: rawptr, v: ime.View, lo, hi: int) -> (ime.Rect, int, bool) {
	a := (^cn.Adapter)(user)
	b := (^Pane_Box)(a.user)
	want, wok := ime.bytes_to_range(v.text, lo, hi)
	if !wok {return {}, 0, false}
	input := dec.Rect{b.body.x, b.body.y + b.body.h / 2, b.body.w, b.body.h - b.body.h / 2}
	caret, _, ok := cn.draft_caret_rect(a, want.location)
	clip := dec.rect_intersect(input, b.body_clip)
	visible := dec.rect_intersect({caret.x, caret.y, caret.width, caret.height}, clip)
	if !ok || dec.rect_empty(visible) {
		if !cf.inside_mark(v, lo, hi) {return {}, 0, false}
		mark, found := cn.draft_mark_rect(a, want.location)
		if !found {return {}, 0, false}
		r, clamped := cf.clamp_visible({mark.x, mark.y, mark.width, mark.height}, {clip.x, clip.y, clip.w, clip.h})
		if !clamped {return {}, 0, false}
		screen, converted := text_screen(b.ws, {f32(r.x), f32(r.y), f32(r.w), f32(r.h)})
		return screen, hi, converted
	}
	screen, converted := text_screen(b.ws, {f32(visible.x), f32(visible.y), f32(visible.w), f32(visible.h)})
	if !converted {return {}, 0, false}
	_, width := utf8.decode_rune_in_string(v.text[lo:])
	return screen, min(hi, lo + width), true
}

stream_hit :: proc(user: rawptr, v: ime.View, p: ime.Point) -> (int, bool) {
	a := (^cn.Adapter)(user)
	b := (^Pane_Box)(a.user)
	at, ok := text_local(b.ws, p)
	if !ok || !cn.embedded_input_hit(a, f64(at.x), f64(at.y)) {return 0, false}
	hit, found := cn.draft_hit_test(a, f64(at.x), f64(at.y))
	return int(hit.byte_offset), found
}
