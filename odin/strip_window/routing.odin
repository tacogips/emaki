#+build darwin
package emaki_strip_window

// Input routing. Every physical input goes to the controller first (its result decides
// consumption, capture and replay); only an unconsumed one reaches exactly one child. A held
// button sequence stays bound to the child it started on until the matching up or a cancel.
// A synthetic click is queued by value and delivered only after the physical dispatch has
// unwound, directly to the child, without re-entering the controller.

import "core:unicode/utf8"
import strip "../strip"
import ctl "../strip_controller"
import gest "../strip_gesture"
import ui "../../vendor/gekko/ui"

// First clipped hit in controller order. Never a stale or invalidated sample.
host_hit_at :: proc(h: ^Host, p: [2]f64) -> (hit: Hit, ok: bool) {
	if !h.hits_ok {
		return {}, false
	}
	for k in 0 ..< h.nhits {
		if ui.area_contains(h.hits[k].clip, p.x, p.y) {
			return h.hits[k], true
		}
	}
	return {}, false
}

@(private = "file")
to_ctl_pointer :: proc(h: ^Host, p: Pointer_In, now: u64, over: bool) -> ctl.Pointer {
	return ctl.Pointer {
		button     = p.button,
		mods       = pan_mods(p.mods),
		pos        = gest.Pos{f32(p.pos[0]), f32(p.pos[1])},
		click_count = p.click_count,
		time_ms    = now,
		generation = h.hits_gen if h.hits_ok else 0, // generation zero never names a displayed frame
		token      = p.token,
		over_strip = over,
		any_button = p.any_button,
		source     = 0,
	}
}

// Physical pointer input. Returns whether anything consumed it. A nested terminal up is
// retained and applied when the running dispatch unwinds; other nested input is dropped
// before any routing state changes.
host_pointer :: proc(h: ^Host, p: Pointer_In, now: u64) -> bool {
	return dispatch_pointer(h,p,now,nil)
}

// Only the matching physical Up can return a capture. The receipt is local
// to this dispatch, so a nested or deferred release cannot overwrite it.
host_pointer_with_return :: proc(h: ^Host, p: Pointer_In, now: u64) -> (handled: bool, released: Child_Capture) {
	handled = dispatch_pointer(h,p,now,&released)
	return
}

@(private)
dispatch_pointer :: proc(h: ^Host, p: Pointer_In, now: u64, released: ^Child_Capture) -> bool {
	if !host_accepting(h) {
		return false
	}
	if h.busy {
		if p.phase == .Up {
			h.pend_up = p
		} else {
			h.cnt.nested_dropped += 1
		}
		return false
	}
	h.busy = true
	defer host_leave(h, now)
	h.cnt.inputs += 1
	switch p.phase {
	case .Down:
		return route_down(h, p, now)
	case .Move:
		return route_move(h, p, now)
	case .Up:
		return route_up(h, p, now, released)
	}
	return false
}

@(private = "file")
snapshot_focus :: proc(h: ^Host) -> (id: Pane_Id, has: bool) {
	snap, ok := ctl.snapshot(&h.ctl)
	if !ok || !snap.has_focus_pane {
		return 0, false
	}
	return snap.focus_pane, true
}

@(private = "file")
route_down :: proc(h: ^Host, p: Pointer_In, now: u64) -> bool {
	if h.child_cap.active && h.child_cap.button == p.button {
		deliver_child_cancel(h, .Replace) // a lost release of the same button: close the old sequence first
	}
	// Geometry staleness is the controller's call (it answers .Stale for an in-strip press
	// against an old generation): only occlusion and the clip decide `over_strip` here.
	// Child dispatch below still needs a fresh hit.
	over := !p.occluded && ui.area_contains(host_effective_clip(h), p.pos.x, p.pos.y)
	// Copy the target placement before any mutation.
	hit, has_hit := host_hit_at(h, p.pos)
	res := ctl.pointer_down(&h.ctl, to_ctl_pointer(h, p, now, over))
	status := res.status
	consumed := res.consumed
	acquired := res.capture == .Acquire
	host_apply(h, &res)
	if status == .Stale {
		h.cnt.stale += 1
	}
	if acquired && h.child_cap.active {
		deliver_child_cancel(h, .Pan) // the strip took the sequence (pan) over a held child button
	}
	if status != .Ok || consumed || !over || !has_hit {
		return consumed
	}
	if h.child_cap.active {
		return false // another button's sequence still owns the child: never retarget it
	}
	if find_rec(h, hit.id) < 0 {
		return false
	}
	if p.button == .Left {
		fid, fhas := snapshot_focus(h)
		if !fhas || fid != hit.id {
			ores := ctl.open_pane(&h.ctl, hit.id)
			host_apply(h, &ores)
			if ores.status != .Ok {
				return false
			}
		}
	}
	ri := find_rec(h, hit.id)
	if ri < 0 {
		return false
	}
	ev := Pointer_Event {
		token = p.token,
		phase = .Down,
		button      = p.button,
		local       = {p.pos[0] - hit.rect.x, p.pos[1] - hit.rect.y},
		window      = p.pos,
		mods        = p.mods,
		click_count = p.click_count,
		source      = .Physical,
		time_ms     = now,
	}
	h.child_cap = Child_Capture {
		active = true,
		id     = hit.id,
		button = p.button,
		token  = p.token,
	}
	r := child_event(h, &h.recs[ri], ev)
	if r.capture == .Release || !(r.handled || r.capture == .Acquire) {
		h.child_cap = {}
	}
	return r.handled
}

@(private = "file")
route_move :: proc(h: ^Host, p: Pointer_In, now: u64) -> bool {
	res := ctl.pointer_move(&h.ctl, to_ctl_pointer(h, p, now, false))
	consumed := res.consumed
	host_apply(h, &res)
	if !h.child_cap.active {
		return consumed
	}
	if !p.any_button {
		deliver_child_cancel(h, .Missing) // the button was lost
		return consumed
	}
	if consumed {
		return true
	}
	ri := find_rec(h, h.child_cap.id)
	if ri < 0 {
		h.child_cap = {}
		return false
	}
	b := h.recs[ri].placed.bounds
	ev := Pointer_Event {
		token = h.child_cap.token,
		phase = .Move,
		button  = h.child_cap.button,
		local   = {p.pos[0] - b.x, p.pos[1] - b.y},
		window  = p.pos,
		mods    = p.mods,
		source  = .Physical,
		time_ms = now,
	}
	r := child_event(h, &h.recs[ri], ev)
	if r.capture == .Release {
		h.child_cap = {}
	}
	return r.handled
}

@(private = "file")
route_up :: proc(h: ^Host, p: Pointer_In, now: u64, released: ^Child_Capture) -> bool {
	res := ctl.pointer_up(&h.ctl, to_ctl_pointer(h, p, now, false))
	consumed := res.consumed
	host_apply(h, &res)
	if !h.child_cap.active || h.child_cap.button != p.button {
		return consumed
	}
	held := h.child_cap
	h.child_cap = {}
	ri := find_rec(h, held.id)
	if ri < 0 {
		return consumed
	}
	b := h.recs[ri].placed.bounds
	ev := Pointer_Event {
		token = held.token,
		phase = .Up,
		button      = p.button,
		local       = {p.pos[0] - b.x, p.pos[1] - b.y},
		window      = p.pos,
		mods        = p.mods,
		click_count = p.click_count,
		source      = .Physical,
		time_ms     = now,
	}
	r := child_event(h, &h.recs[ri], ev)
	if released != nil {released^ = held}
	return r.handled || consumed
}

// Delivers a queued synthetic click once the physical dispatch has unwound: same live host,
// valid placement, controller still validates the pair, the target is mounted and both
// points still hit it inside its clip. Anything else drops the pair without partial
// delivery. No controller call and no capture bookkeeping: straight to the child.
host_replay_run :: proc(h: ^Host, now: u64) {
	if !h.replay_has {
		return
	}
	pair := h.replay
	h.replay_has = false
	if !host_accepting(h) || h.busy || !h.hits_ok || !ctl.replay_valid(&h.ctl, pair) {
		h.cnt.replays_dropped += 1
		return
	}
	ri := find_rec(h, pair.target)
	if ri < 0 || !h.recs[ri].has_tier || h.recs[ri].tier == .Offscreen {
		h.cnt.replays_dropped += 1
		return
	}
	dpos := [2]f64{f64(pair.down.pos.x), f64(pair.down.pos.y)}
	upos := [2]f64{f64(pair.up.pos.x), f64(pair.up.pos.y)}
	dh, dok := host_hit_at(h, dpos)
	uh, uok := host_hit_at(h, upos)
	if !dok || !uok || dh.id != pair.target || uh.id != pair.target {
		h.cnt.replays_dropped += 1
		return
	}
	h.busy = true
	defer host_leave(h, now)
	down_mods := mods_of_pan(pair.down.mods)
	up_mods := mods_of_pan(pair.up.mods) // a release may differ from the press
	down := Pointer_Event {
		phase       = .Down,
		button      = pair.down.button,
		local       = {dpos[0] - dh.rect.x, dpos[1] - dh.rect.y},
		window      = dpos,
		mods        = down_mods,
		click_count = pair.down.click_count,
		source      = .Synthetic,
		time_ms     = pair.down.time_ms,
	}
	up := Pointer_Event {
		phase       = .Up,
		button      = pair.up.button,
		local       = {upos[0] - uh.rect.x, upos[1] - uh.rect.y},
		window      = upos,
		mods        = up_mods,
		click_count = pair.up.click_count,
		source      = .Synthetic,
		time_ms     = pair.up.time_ms,
	}
	_ = child_event(h, &h.recs[ri], down)
	if rj := find_rec(h, pair.target); rj >= 0 {
		_ = child_event(h, &h.recs[rj], up)
	}
	h.cnt.replays += 1
	// The deferred focus change of a primary click happens after the pair.
	if pair.down.button == .Left {
		fid, fhas := snapshot_focus(h)
		if (!fhas || fid != pair.target) && find_rec(h, pair.target) >= 0 {
			ores := ctl.open_pane(&h.ctl, pair.target)
			host_apply(h, &ores)
		}
	}
}

mods_of_pan :: proc "contextless" (m: gest.Pan_Modifiers) -> Mods {
	r: Mods
	if m.alt {
		r += {.Option}
	}
	if m.shift {
		r += {.Shift}
	}
	if m.control {
		r += {.Control}
	}
	if m.platform {
		r += {.Command}
	}
	return r
}

// Scroll. Raw deltas and the lines flag go to the controller once; an unconsumed scroll with
// movement goes to the child under the pointer.
host_wheel :: proc(h: ^Host, w: Wheel_In, now: u64) -> bool {
	if !host_accepting(h) || !host_enter(h) {
		return false
	}
	defer host_leave(h, now)
	h.cnt.inputs += 1
	hit, has_hit := host_hit_at(h, w.pos)
	ev := ctl.Wheel_Event {
		dx      = w.dx,
		dy      = w.dy,
		shift   = .Shift in w.mods,
		lines   = !w.precise,
		ended   = w.ended,
		time_ms = now,
	}
	res := ctl.wheel(&h.ctl, ev)
	consumed := res.consumed
	status := res.status
	host_apply(h, &res)
	if consumed || status != .Ok || !has_hit || (w.dx == 0 && w.dy == 0) {
		return consumed
	}
	ri := find_rec(h, hit.id)
	if ri < 0 {
		return false
	}
	r := child_event(
		h,
		&h.recs[ri],
		Wheel_Event {
			local = {w.pos[0] - hit.rect.x, w.pos[1] - hit.rect.y},
			window = w.pos,
			dx = w.dx,
			dy = w.dy,
			lines = !w.precise,
			shift = .Shift in w.mods,
			ended = w.ended,
			mods = w.mods,
			time_ms = now,
		},
	)
	return r.handled
}

// Whether the first scalar of a key event's characters is committed text rather than a
// control or function-key value.
text_permitted :: proc(text: string, mods: Mods) -> bool {
	if len(text) == 0 || .Command in mods || .Control in mods {
		return false
	}
	r, size := utf8.decode_rune_in_string(text)
	if r == utf8.RUNE_ERROR && size <= 1 {
		return false
	}
	if r < 0x20 || r == 0x7f || (r >= 0xF700 && r <= 0xF8FF) {
		return false
	}
	return true
}

// Only arrows are positional when AppKit supplied layout information.
// Zero identifies callers without layout data. A negative sentinel means
// the layout was decoded but the character is not a strip binding.
strip_shortcut :: proc "contextless" (k: Key_In) -> ctl.Key {
	if .Command not_in k.mods || k.shortcut == 0 || k.code == 123 || k.code == 124 {
		return key_from_code(k.code)
	}
	switch k.shortcut {
	case 'h': return .H
	case 'j': return .J
	case 'k': return .K
	case 'l': return .L
	case 'r': return .R
	case 'f': return .F
	case 'o': return .O
	case ',': return .Comma
	case '.': return .Period
	}
	return .Other
}

// Command-J is Focus_Pane_Down on the strip, except when a mounted Code_Editor or
// Document_View pane, or one registered with claims_cmd_j, has effective focus in Normal
// mode, where it belongs to the pane (word Hop).
@(private = "file")
child_claims_cmd_j :: proc(h: ^Host, ch: ctl.Chord) -> (ri: int, ok: bool) {
	action, is_chord := ctl.chord_action(ch)
	if !is_chord || action != .Focus_Pane_Down || !h.active || !h.fchild_has {
		return -1, false
	}
	snap, snap_ok := ctl.snapshot(&h.ctl)
	if !snap_ok || snap.mode.kind != .Normal {
		return -1, false
	}
	i := find_rec(h, h.fchild)
	if i < 0 || !h.recs[i].has_tier || h.recs[i].tier == .Offscreen {
		return -1, false
	}
	#partial switch h.recs[i].kind {
	case .Code_Editor, .Document_View:
	case:
		if !h.recs[i].claims_cmd_j {return -1, false}
	}
	if h.recs[i].ops.event == nil {
		return -1, false
	}
	return i, true
}

// A key down. Chords go to the controller first (a consumed shortcut produces no text);
// unconsumed keys and permitted text reach the effective focused child once each. The one
// exception is child_claims_cmd_j: that chord goes only to the child, even if it declines,
// so a repeat during a live Hop session never moves focus.
host_key :: proc(h: ^Host, k: Key_In, now: u64) -> bool {
	if !host_accepting(h) || !host_enter(h) {
		return false
	}
	defer host_leave(h, now)
	h.cnt.inputs += 1
	ch := ctl.Chord {
		key  = strip_shortcut(k),
		mods = ctl_mods(k.mods),
	}
	if ri, claimed := child_claims_cmd_j(h, ch); claimed {
		ev := Key_Event{key = ch.key, code = k.code, mods = k.mods, is_repeat = k.is_repeat, shortcut = k.shortcut}
		return child_event(h, &h.recs[ri], ev).handled
	}
	res := ctl.key(&h.ctl, ch, h.active)
	consumed := res.consumed
	host_apply(h, &res)
	if consumed {
		return true
	}
	if !h.active || !h.fchild_has {
		return false
	}
	ri := find_rec(h, h.fchild)
	if ri < 0 || !h.recs[ri].has_tier || h.recs[ri].tier == .Offscreen {
		return false // an unmounted child's input is suppressed; its focus is retained
	}
	kr := child_event(h, &h.recs[ri], Key_Event{key = ch.key, code = k.code, mods = k.mods, is_repeat = k.is_repeat, shortcut = k.shortcut})
	if kr.handled {
		return true
	}
	if text_permitted(k.text, k.mods) {
		if rj := find_rec(h, h.fchild); rj >= 0 {
			tr := child_event(h, &h.recs[rj], Text_Event{text = k.text, native_event = k.native_event})
			return tr.handled
		}
	}
	return false
}

// Magnification: Started resets the factor, Changed accumulates.
host_pinch :: proc(h: ^Host, started: bool, delta: f64, now: u64) -> bool {
	if !host_accepting(h) || !host_enter(h) {
		return false
	}
	defer host_leave(h, now)
	h.cnt.inputs += 1
	phase := ctl.Pinch_Phase.Started if started else ctl.Pinch_Phase.Changed
	res := ctl.pinch(&h.ctl, phase, delta, now)
	consumed := res.consumed
	host_apply(h, &res)
	return consumed
}

// A menu or button action.
host_action :: proc(h: ^Host, a: ctl.Command_Action, now: u64) -> Host_Status {
	if !host_accepting(h) {
		return .Closed
	}
	if !host_enter(h) {
		return .Busy
	}
	defer host_leave(h, now)
	res := ctl.action(&h.ctl, a)
	host_apply(h, &res)
	return ctl_status(res.status)
}

// An explicit strip command. Insert, close and open commands are refused by the controller.
host_command :: proc(h: ^Host, cmd: strip.Command, now: u64) -> Host_Status {
	if !host_accepting(h) {
		return .Closed
	}
	if !host_enter(h) {
		return .Busy
	}
	defer host_leave(h, now)
	res := ctl.command(&h.ctl, cmd)
	host_apply(h, &res)
	return ctl_status(res.status)
}
