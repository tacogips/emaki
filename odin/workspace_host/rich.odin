#+build darwin
package emaki_workspace_host

import controls "../controls"
import pb "../pdf_bridge"
import rl "../rich_layout"
import sw "../strip_window"
import gm "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import window "../../vendor/gekko/window"
import rich_editor "../rich_editor"
import rich_paint "../rich_paint"
import typography "../typography"
import pasteboard "../../vendor/gekko/pasteboard"
import ime "../../vendor/gekko/ime"
import dec "./decision"

RICH_BG :: [4]f32{0.97, 0.97, 0.98, 1}

rich_init :: proc(b: ^Pane_Box, spec: Pane_Spec) -> Error {
	font, st := typography.named_font("Helvetica")
	if st != .Ok {
		return .Component
	}
	b.rich_style = rich_editor.Style {
		font        = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key    = 1,
		wrap        = true,
		cursor      = .Bar,
		foreground  = {0.08, 0.08, 0.10, 1},
		caret       = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	if b.ws.cfg.embeds.acquire != nil {
		if pb.init_markdown(&b.panel,spec.rich_text,b.rich_style,b.allocator) != .None {return .Component}
	} else if rich_editor.init(&b.panel, spec.rich_text, nil, b.rich_style, b.allocator) != .None {
		return .Component
	}
	b.panel_ready = true
	if b.ws.cfg.rich_editing {return kit_open(b)}
	return .None
}

rich_destroy_painters :: proc(b: ^Pane_Box) {
	for i in 0 ..< 2 {
		embed_drop(b,i)
		if b.rp_ready[i] {
			_ = rich_paint.painter_destroy(&b.rich_painters[i])
			b.rp_ready[i] = false
		}
	}
}

rich_attach_painters :: proc(b: ^Pane_Box, renderer: ^gm.Renderer, tp: ^gtext.Painter) -> Error {
	if renderer == nil || tp == nil {return .Component}
	if b.renderer == renderer && b.tp == tp && b.rp_ready[0] && b.rp_ready[1] {
		return .None
	}
	// A renderer replacement must wait for all encoded panels to retire.
	for slot in b.slots {
		if slot.active {return .Component}
	}
	rich_destroy_painters(b)
	limits := rich_paint.DEFAULT_LIMITS
	if b.kind == .Document {
		limits.max_frames = 1
		limits.max_panels = 4096
	}
	b.renderer = renderer
	b.tp = tp
	for i in 0 ..< 2 {
		if rich_paint.painter_init(&b.rich_painters[i], renderer, tp, b.allocator, limits) != .None {
			return .Component
		}
		b.rp_ready[i] = true
	}
	return .None
}

// Placement has no native scale or revision. Never synthesize those
// from drawable pixels, even during a resize or an offscreen run.
rich_metrics_now :: proc(b: ^Pane_Box, pl: sw.Placement) -> (window.Metrics, bool) {
	m, ok := current_metrics(b.ws)
	if (!ok || pl.logical != [2]f64{m.width, m.height} || pl.pixels != [2]int{m.pixel_w, m.pixel_h}) {
		return {}, false
	}
	if b.ws.frame.valid && b.ws.frame.metrics != m {
		return {}, false
	}
	return m, true
}

@(private)
rich_content_inset :: proc(b: ^Pane_Box) -> f64 {
	return min(controls.EDGE, b.body.w/2)
}

// Running text and embedded content share the horizontal edge of the pane chrome.
@(private)
rich_content_bounds :: proc(b: ^Pane_Box) -> dec.Rect {
	inset := rich_content_inset(b)
	return {b.body.x + inset, b.body.y, max(b.body.w-2*inset,0), b.body.h}
}

// The editor clip is empty while less than the content or movie border shows.
rich_clip :: proc(b: ^Pane_Box, pl: sw.Placement) -> dec.Rect {
	clip := dec.rect_intersect(rich_content_bounds(b), dec.Rect{pl.clip.x, pl.clip.y, pl.clip.width, pl.clip.height})
	return video_clip(b, pl, clip)
}

rich_configure :: proc(b: ^Pane_Box, pl: sw.Placement) -> bool {
	if !b.panel_ready || dec.rect_empty(b.body) {
		pane_note(b, "viewport requires a ready panel and a nonempty body")
		return false
	}
	m, valid := rich_metrics_now(b, pl)
	if !valid {pane_note(b, "viewport metrics mismatch"); return false}
	content := rich_content_bounds(b)
	clip_r := rich_clip(b, pl)
	// The bar caret stands before the text, inside the pane's inset.
	if !dec.rect_empty(clip_r) && clip_r.x == content.x {
		room := min(f64(rl.PAINT_CARET_BAR), content.x - b.body.x, max(clip_r.x - pl.clip.x, 0))
		clip_r.x -= room
		clip_r.w += room
	}
	// Full logical/pixel extents must match Placement before use.
	vp := rich_editor.Viewport {
		bounds  = gm.Rect{content.x, content.y, content.w, content.h},
		clip    = gm.Rect{clip_r.x, clip_r.y, clip_r.w, clip_r.h},
		metrics = m,
		focused = pl.focused || holding_mark(b),
	}
	// A new strip generation alone does not invalidate the editor viewport.
	// layout still checks for content changes after an edit.
	if !b.panel.vp_valid || b.panel.vp != vp || b.panel.style != b.rich_style {
		r := rich_editor.configure(&b.panel, vp, b.rich_style)
		if r.err != .None {
			pane_note(b, "configure", r.err)
			return false
		}
	}
	if err := rich_editor.layout(&b.panel); err != .None {
		pane_note(b, "layout", err)
		return false
	}
	// One insertion for the pane lifetime. Undo removes it and redo restores it.
	if b.video != nil && !b.video_inserted && len(b.ws.cfg.video) > 0 {
		b.video_inserted = true
		baseline: ^Recovery_Pane // lifetime: this pane's workspace owns the recovery slots
		for &p in b.ws.recovery.panes[:b.ws.recovery.count] {
			if p.index == b.spec_index && workspace_generation(&p) == p.opened {
				baseline = &p
				break
			}
		}
		if !video_insert(b, vp) {
			pane_note(b, "video insertion refused")
			return false
		}
		if baseline != nil do recovery_movie_baseline(baseline)
	}
	return true
}

rich_layout_pane :: proc(b: ^Pane_Box, pl: sw.Placement) {
	_ = rich_configure(b, pl)
}

workspace_clipboard :: proc(b: ^Pane_Box) -> rich_editor.Clipboard {
	if b == nil || b.ws == nil {return {}}
	if clip,provided := b.ws.cfg.clipboard.(rich_editor.Clipboard); provided {return clip}
	// A scripted run has no private provider here: the shared board stays unavailable.
	if b.ws.silent {return {}}
	return rich_editor.Clipboard{user = b, read = rich_clip_read, write = rich_clip_write}
}

rich_clip_read :: proc(user: rawptr) -> (string, bool, bool) {
	_ = user
	bytes, has, err := pasteboard.read_text(context.temp_allocator)
	return string(bytes), has, err == .None
}

rich_clip_write :: proc(user: rawptr, value: string) -> bool {
	_ = user
	return pasteboard.write_text(value) == .None
}

rich_mods :: proc(m: sw.Mods) -> window.Modifiers {
	r: window.Modifiers
	if .Shift in m {
		r += {.Shift}
	}
	if .Control in m {
		r += {.Control}
	}
	if .Option in m {
		r += {.Option}
	}
	if .Command in m {
		r += {.Command}
	}
	return r
}

rich_pointer :: proc(b: ^Pane_Box, phase: sw.Pointer_Phase, local: [2]f64, mods: sw.Mods) -> sw.Reply {
	if !b.panel_ready {
		return {}
	}
	// Ensure current geometry/focus before dispatch (mirrors resample+redispatch).
	if !rich_configure(b, b.placement) {return {}}
	kind: rich_editor.Kind
	switch phase {
	case .Down:
		kind = .Down
	case .Move:
		kind = .Drag
	case .Up:
		kind = .Up
	}
	ev := rich_editor.Event{kind = kind, x = b.body.x + local[0], y = b.body.y + local[1], mods = rich_mods(mods)}
	r := rich_editor.dispatch(&b.panel, ev, workspace_clipboard(b))
	if r.request_focus {
		if !rich_configure(b, b.placement) {return {}}
		if b.panel.focused {
			r = rich_editor.dispatch(&b.panel, ev, workspace_clipboard(b))
		}
	}
	rich_settle_result(b, r)
	cap: sw.Capture_Request
	if phase == .Down && r.handled {
		cap = .Acquire
	}
	if phase == .Up {
		cap = .Release
	}
	return sw.Reply{handled = r.handled, damage = r.changed || r.selection_changed || r.redraw, capture = cap}
}

rich_settle_result :: proc(b: ^Pane_Box, r: rich_editor.Result) {
	if r.err == .Allocation || r.err == .Native || r.err == .Overflow {
		fail(b.ws, .Component)
		return
	}
	if b.bridge_up && (r.changed || r.selection_changed || r.input_changed) && !b.bridge.in_delivery {
		if rich_editor.bridge_sync(&b.bridge) != .None {
			fail(b.ws, .Component)
		}
	}
}

rich_key_name :: proc(ev: sw.Key_Event) -> (string, bool) {
	switch ev.code {
	case 51:
		return "backspace", true
	case 117:
		return "delete", true
	case 36, 76:
		return "enter", true
	case 53:
		return "escape", true
	case 48:
		return "tab", true
	case 123:
		return "left", true
	case 124:
		return "right", true
	case 126:
		return "up", true
	case 125:
		return "down", true
	case 115:
		return "home", true
	case 119:
		return "end", true
	case 116:
		return "pageup", true
	case 121:
		return "pagedown", true
	}
	return "", false
}

rich_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	if !b.panel_ready {
		return {}
	}
	key_buf: [1]u8
	name, ok := rich_key_name(ev)
	if !ok {
		// Keep layout-derived shortcuts separate from committed text.
		if .Command in ev.mods || .Control in ev.mods && .Option not_in ev.mods {
			r := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
			if 'a' <= r && r <= 'z' {
				key_buf[0] = u8(r)
				name = string(key_buf[:])
				ok = true
			}
		}
		if !ok {
			return {}
		}
	}
	if !rich_configure(b, b.placement) {return {}}
	r := rich_editor.dispatch(&b.panel, rich_editor.Event{kind = .Key, key = name, mods = rich_mods(ev.mods)}, workspace_clipboard(b))
	rich_settle_result(b, r)
	// The editor alone decides what submits. Settlement may have failed the
	// workspace, in which case nothing is delivered.
	if r.handled && r.submitted && r.err == .None && !b.dead && !b.ws.closed && !b.ws.failed {
		obs := b.ws.cfg.observer
		if obs.rich_submitted != nil {obs.rich_submitted(obs.user, b.spec_index, b.ws.dec_keys[b.spec_index])}
	}
	return sw.Reply{handled = r.handled, damage = r.changed || r.selection_changed || r.redraw}
}

rich_text_event :: proc(b: ^Pane_Box, text: string) -> sw.Reply {
	if !b.panel_ready {
		return {}
	}
	// Committed text belongs to the editor, which takes the keyboard back.
	rich_tools_blur(b)
	if !rich_configure(b, b.placement) {return {}}
	r := rich_editor.dispatch(&b.panel, rich_editor.Event{kind = .Insert, text = text}, workspace_clipboard(b))
	rich_settle_result(b, r)
	return sw.Reply{handled = r.handled, damage = r.changed || r.redraw}
}

rich_wheel :: proc(b: ^Pane_Box, ev: sw.Wheel_Event) -> sw.Reply {
	if !b.panel_ready {
		return {}
	}
	if !rich_configure(b, b.placement) {return {}}
	r := rich_editor.dispatch(
		&b.panel,
		rich_editor.Event{kind = .Scroll, x = b.body.x + ev.local[0], y = b.body.y + ev.local[1], dy = ev.dy * (20 if ev.lines else 1), precise = !ev.lines, mods = rich_mods(ev.mods)},
		workspace_clipboard(b),
	)
	rich_settle_result(b, r)
	return sw.Reply{handled = r.handled, damage = r.changed || r.redraw}
}

// Custom_Op slot routines live in draw.odin (shared by live and offscreen).

rich_cleanup_failure :: proc(b: ^Pane_Box) -> bool {
	if b.dead {b.cleanup_failed = true}
	fail(b.ws,.Component)
	return false
}

rich_detach_session :: proc(b: ^Pane_Box) -> bool {
	if text_pinned(b) || !settle_pane_mark(b) {return false}
	return detach_session(b, &b.bridge.session)
}

// Release the view binding of a pane session that nothing pins.
detach_session :: proc(b: ^Pane_Box, session: ^ime.Session) -> bool {
	ws := b.ws
	view: rawptr
	if ws.app != nil {view = rawptr(ws.app.native.view)}
	if view != nil && ime.bound_session(view) == session {
		err := ime.detach(view)
		if err == .Busy {return false}
		if err != .None {return rich_cleanup_failure(b)}
	}
	if session.bound || (view != nil && ime.bound_session(view) == session) {
		return rich_cleanup_failure(b)
	}
	if ws.text_client.owner == b {
		ws.follow = {}
		ws.text_client.owner = nil
		ws.ime_registered = false
	}
	b.session_attached = false
	return true
}

rich_retire :: proc(b: ^Pane_Box) -> bool {
	if text_pinned(b) {return false}
	if !settle_pane_mark(b) && b.bridge_up {
		err, result := rich_editor.bridge_cancel(&b.bridge)
		if err == .Busy || result.err == .Busy {return false}
		if err != .None || result.err != .None {return rich_cleanup_failure(b)}
	} else if b.panel.comp.active {
		result := rich_editor.dispatch(&b.panel, rich_editor.Event{kind=.Cancel})
		if result.err == .Busy {return false}
		if result.err != .None {return rich_cleanup_failure(b)}
	}
	if b.panel.comp.active || (b.bridge_up && ime.has_marked_text(&b.bridge.session)) {
		return rich_cleanup_failure(b)
	}
	if !rich_detach_session(b) {return false}
	if b.bridge_up {
		err := rich_editor.bridge_destroy(&b.bridge)
		if err == .Busy {return false}
		if err != .None {return rich_cleanup_failure(b)}
		b.bridge_up = false
	}
	return video_release(b) && kit_close(b)
}
