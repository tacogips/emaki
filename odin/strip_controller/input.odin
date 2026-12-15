package emaki_strip_controller

import "core:math"
import strip "../strip"
import layout "../strip_layout"
import gest "../strip_gesture"

@(private)
to_pan_button :: proc "contextless" (b: Button) -> Maybe(gest.Pan_Button) {
	switch b {
	case .Left:
		return gest.Pan_Button.Left
	case .Right:
		return gest.Pan_Button.Right
	case .Middle:
		return gest.Pan_Button.Middle
	case .Other:
		return nil
	}
	return nil
}

@(private)
button_bit :: #force_inline proc "contextless" (b: Button) -> u8 {
	return u8(1) << u8(b)
}

@(private)
coord_ok :: #force_inline proc "contextless" (v: f32) -> bool {
	return abs(v) <= math.F32_MAX
}

@(private)
pointer_valid :: proc "contextless" (p: Pointer) -> bool {
	return u8(p.button) <= u8(Button.Other) && coord_ok(p.pos.x) && coord_ok(p.pos.y)
}

@(private)
view_size :: proc "contextless" (c: ^Controller) -> gest.Size {
	return gest.Size{f32(c.vp), to_f32(c.height)}
}

// ---------------------------------------------------------------------------
// Pan geometry

@(private)
pan_axis :: proc(c: ^Controller) -> gest.Pan_Axis {
	if c.s.mode.kind == .Overview {
		limit, _ := layout.overview_limit(&c.s, c.vp, c.s.mode.zoom_pct)
		return gest.Pan_Axis{
			cam_now = to_f32(layout.pos_to_f64(c.ov)),
			scale = f32(100) / f32(c.s.mode.zoom_pct),
			max = f32(limit),
		}
	}
	return gest.Pan_Axis{cam_now = to_f32(layout.pos_to_f64(visual_position(c))), scale = 1, max = f32(sat_sub(total_cached(c), c.vp))}
}

@(private)
pan_position :: proc(c: ^Controller) -> layout.Position {
	return c.ov if c.s.mode.kind == .Overview else visual_position(c)
}

@(private)
basis_mode :: proc(c: ^Controller) -> gest.Basis_Mode {
	if c.s.mode.kind == .Overview {
		return gest.mode_overview(c.s.mode.zoom_pct)
	}
	return gest.mode_normal()
}

@(private)
current_snapshot :: proc(c: ^Controller, pos: gest.Pos) -> gest.Placement_Snapshot {
	target: Maybe(Pane_Id)
	if id, ok := gest.pane_at(pos, c.pane_hits[:c.npane_hits]); ok {
		target = id
	}
	return gest.Placement_Snapshot {
		mode = basis_mode(c),
		camera = pan_axis(c).cam_now,
		viewport = view_size(c),
		origin = c.origin,
		layout_epoch = c.epoch,
		target = target,
		animating = c.trans_live || !layout.camera_settled(c.cam) || gest.drag_phase(&c.drag) == .Gliding,
	}
}

// note_motion latches every cause of placement movement for a held press. Once
// latched it stays latched, even when a camera, clip or viewport later reverts.
@(private)
note_motion :: proc(c: ^Controller) {
	if !c.has_press {
		return
	}
	cur := current_snapshot(c, c.press_pos)
	c.moved = gest.placement_moved_step(
		c.moved,
		c.press,
		cur,
		c.trans_live,
		!layout.camera_settled(c.cam),
		gest.drag_phase(&c.drag) == .Gliding,
	)
	if !layout.pos_equal(pan_position(c), c.press_cam) || c.vp != c.press_vp || c.clip != c.press_clip {
		c.moved = true
	}
}

@(private)
clear_press :: proc "contextless" (c: ^Controller) {
	c.has_press = false
	c.has_stored = false
	c.moved = false
}

// ---------------------------------------------------------------------------
// Wheel

@(private)
commit_wheel :: proc(c: ^Controller, res: ^Result) -> Status {
	pos := visual_position(c)
	switch c.cfg.wheel_snap {
	case .Free:
		return commit_cmd(c, res, strip.cmd_set_camera_x(layout.free_commit_camera(pos)))
	case .Column:
		idx, st := layout.snap_target(&c.s, c.vp, pos)
		if st != .Ok {
			return from_layout(st)
		}
		return commit_cmd(c, res, strip.cmd_focus_column(idx))
	}
	return .Invalid_Input
}

// flush_wheel commits a pending burst exactly once and retires its token.
@(private)
flush_wheel :: proc(c: ^Controller, res: ^Result) -> Status {
	if !c.wheel_pending {
		return .Ok
	}
	c.wheel_pending = false
	return commit_wheel(c, res)
}

// wheel routes a scroll event. Ignored (not consumed) during a left press or a
// pending/panning pan; an absent axis passes.
wheel :: proc(c: ^Controller, ev: Wheel_Event) -> (res: Result) {
	res = wheel_impl(c, ev)
	finish(c, &res)
	return
}

@(private)
wheel_impl :: proc(c: ^Controller, ev: Wheel_Event) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if !clock_ok(c, ev.time_ms) {
		res.status = .Invalid_Input
		return
	}
	ph := gest.drag_phase(&c.drag)
	if c.left_down || ph == .Pending || ph == .Panning {
		return
	}
	snap, _ := strip.snapshot(&c.s)
	axis, ls := layout.wheel_axis(snap.mode.kind, ev.dx, ev.dy, ev.shift, ev.lines, c.cfg.wheel_inverted)
	if ls != .Ok {
		res.status = from_layout(ls)
		return
	}
	if !axis.has {
		// Only a terminal zero-axis event flushes; an unrelated vertical
		// scroll passes and leaves the pending burst and the clock alone.
		if ev.ended && c.wheel_pending && ev.dx == 0 && ev.dy == 0 {
			clock_set(c, ev.time_ms)
			res.status = flush_wheel(c, &res)
			res.consumed = res.status == .Ok
		}
		return
	}
	// Check every fallible counter before touching state.
	deadline: u64
	if snap.mode.kind == .Normal && !ev.ended {
		if c.wheel_serial == max(u64) {
			res.status = .Exhausted_Ids
			return
		}
		if ev.time_ms > max(u64) - WHEEL_SETTLE_MS {
			res.status = .Unrepresentable
			return
		}
		deadline = ev.time_ms + WHEEL_SETTLE_MS
	}
	clock_set(c, ev.time_ms)
	if ph == .Gliding {
		if g, ok := gest.abandon_glide_for_wheel(&c.drag); ok {
			limit, in_ov, _ := pan_limit(c)
			p := pos_of_f32(g, limit)
			if in_ov {
				c.ov = p
			} else {
				layout.camera_set_position(&c.cam, p)
			}
		}
	}
	res.consumed = true
	c.visible_dirty = true
	if snap.mode.kind == .Normal {
		np, st := layout.wheel_scroll_normal(visual_position(c), axis.delta, total_cached(c), c.vp)
		if st != .Ok {
			res.status = from_layout(st)
			return
		}
		layout.camera_set_position(&c.cam, np)
		bump_epoch(c)
		note_motion(c)
		if ev.ended {
			c.wheel_pending = false
			res.status = commit_wheel(c, &res)
		} else {
			c.wheel_serial += 1
			c.wheel_pending = true
			c.wheel_deadline = deadline
		}
		return
	}
	np, st := layout.overview_scroll(&c.s, c.vp, snap.mode.zoom_pct, c.ov, axis.delta)
	if st != .Ok {
		res.status = from_layout(st)
		return
	}
	c.ov = np
	bump_epoch(c)
	note_motion(c)
	return
}

// timer services a host wake for a wheel settlement. A wake with a stale,
// repeated, cancelled or foreign-instance token has no effect (status Stale).
// An early wake keeps the deadline.
timer :: proc(c: ^Controller, token: Timer_Token, now: u64) -> (res: Result) {
	res = timer_impl(c, token, now)
	finish(c, &res)
	return
}

@(private)
timer_impl :: proc(c: ^Controller, token: Timer_Token, now: u64) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if token.instance != c.instance || !c.wheel_pending || token.serial != c.wheel_serial || c.s.mode.kind != .Normal {
		res.status = .Stale
		return
	}
	if now < c.wheel_deadline {
		return
	}
	if !clock_ok(c, now) {
		res.status = .Invalid_Input
		return
	}
	clock_set(c, now)
	c.wheel_pending = false
	res.status = commit_wheel(c, &res)
	res.consumed = res.status == .Ok
	return
}

// ---------------------------------------------------------------------------
// Overview exit and pinch

@(private)
exit_overview :: proc(c: ^Controller, res: ^Result, index: u64) -> Status {
	if c.s.mode.kind != .Overview {
		return .Invalid_State
	}
	plan, ls := layout.overview_exit(&c.s, c.vp, c.ov, index)
	if ls != .Ok {
		return from_layout(ls)
	}
	if st := interrupt(c, res); st != .Ok {
		return st
	}
	if st := commit_cmd(c, res, plan.toggle); st != .Ok {
		return st
	}
	if st := commit_cmd(c, res, plan.focus_cmd); st != .Ok {
		return st
	}
	layout.camera_set_position(&c.cam, plan.start)
	retarget(c)
	return .Ok
}

// pinch accumulates a pinch factor: reset to 1 on Started, multiplied by
// 1 + delta; strictly below 0.85 in Normal enters overview at 45 percent,
// strictly above 1.15 in Overview exits on the current focus.
pinch :: proc(c: ^Controller, phase: Pinch_Phase, delta: f64, now: u64) -> (res: Result) {
	res = pinch_impl(c, phase, delta, now)
	finish(c, &res)
	return
}

@(private)
pinch_impl :: proc(c: ^Controller, phase: Pinch_Phase, delta: f64, now: u64) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if u8(phase) > u8(Pinch_Phase.Changed) || !layout.is_finite(delta) || !clock_ok(c, now) {
		res.status = .Invalid_Input
		return
	}
	if phase == .Started {
		c.pinch = 1
	}
	factor := c.pinch * (1 + delta)
	if !layout.is_finite(factor) || !(factor > 0) {
		c.pinch = 1
		res.status = .Invalid_Input
		return
	}
	clock_set(c, now)
	c.pinch = factor
	if factor < 0.85 && c.s.mode.kind == .Normal {
		res.status = dispatch(c, &res, strip.cmd_toggle_overview(45))
		c.pinch = 1
	} else if factor > 1.15 && c.s.mode.kind == .Overview {
		snap, _ := strip.snapshot(&c.s)
		res.status = exit_overview(c, &res, snap.focus_column)
		c.pinch = 1
	}
	res.consumed = res.status == .Ok
	return
}

// ---------------------------------------------------------------------------
// Pointer

@(private)
hit_header :: proc(c: ^Controller, pos: gest.Pos) -> (column: u64, ok: bool) {
	for i in 0 ..< c.nheaders {
		if gest.rect_contains(pos, c.chrome[i]) {
			return c.hdr_col[i], true
		}
	}
	return 0, false
}

@(private)
hit_divider :: proc(c: ^Controller, pos: gest.Pos) -> (m: Divider_Meta, ok: bool) {
	for i in 0 ..< c.ndividers {
		if gest.rect_contains(pos, c.chrome[c.nheaders + i]) {
			return c.div_meta[i], true
		}
	}
	return {}, false
}

pointer_down :: proc(c: ^Controller, p: Pointer) -> (res: Result) {
	res = pointer_down_impl(c, p)
	finish(c, &res)
	return
}

@(private)
pointer_down_impl :: proc(c: ^Controller, p: Pointer) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if !pointer_valid(p) || !clock_ok(c, p.time_ms) {
		res.status = .Invalid_Input
		return
	}
	btn := to_pan_button(p.button)
	fresh := p.generation == c.frame_gen && !c.hits_dirty && c.measured
	// A stale callback must not advance the clock (it carries old geometry).
	if !(p.over_strip && !fresh) {
		clock_set(c, p.time_ms)
	}
	over := p.over_strip && fresh && gest.point_visible(p.pos, c.origin, view_size(c), c.clip)
	if p.button == .Left && !p.synthetic && (!p.over_strip || fresh) {
		// A new left press ends any earlier drag's click suppression.
		c.suppress_click = false
	}

	if !p.synthetic {
		bit := button_bit(p.button)
		was_down := c.buttons & bit != 0
		other := c.buttons & ~bit != 0
		c.buttons |= bit
		gest.up_on_down(&c.up, btn)
		if was_down {
			// Duplicate physical down: retire the old same-button capture.
			ph := gest.drag_phase(&c.drag)
			if (ph == .Pending || ph == .Panning) && gest.drag_trigger_button(&c.drag) == btn {
				if st := apply_outcome(c, &res, gest.cancel(&c.drag)); st != .Ok {
					res.status = st
					return
				}
				clear_press(c)
			}
		}
		if p.over_strip && !fresh {
			res.status = .Stale
			return
		}
		if gest.drag_phase(&c.drag) == .Gliding && over {
			if st := apply_outcome(c, &res, gest.observe_down(&c.drag, btn, over)); st != .Ok {
				res.status = st
				return
			}
		}
		chrome := gest.hits_chrome(p.pos, c.chrome[:c.nheaders + c.ndividers])
		trig, matched := gest.match_trigger(c.triggers[:c.ntrig], btn, p.mods)
		ph := gest.drag_phase(&c.drag)
		active := ph == .Pending || ph == .Panning || ph == .Gliding
		if gest.claim_gate(over, chrome, gest.press_eligible(other, chrome, active), matched) {
			if st := flush_wheel(c, &res); st != .Ok {
				res.status = st
				return
			}
			if gest.begin(&c.drag, trig, p.pos).kind == .Claim {
				// Invalidate queued clicks before capturing this press.
				bump_epoch(c)
				gest.up_claim(&c.up, trig.button)
				c.stored_down = p
				c.has_stored = true
				c.press = current_snapshot(c, p.pos)
				c.press_pos = p.pos
				c.press_cam = pan_position(c)
				c.press_vp = c.vp
				c.press_clip = c.clip
				c.has_press = true
				c.moved = false
				c.pan_start_ms = p.time_ms
				if p.button == .Left {
					c.left_down = false
				}
				res.consumed = true
				return
			}
		} else {
			ph0 := gest.drag_phase(&c.drag)
			st := apply_outcome(c, &res, gest.observe_down(&c.drag, btn, over))
			if (ph0 == .Pending || ph0 == .Panning) && gest.drag_phase(&c.drag) != ph0 {
				clear_press(c) // a second button cancelled the pan
			}
			if st != .Ok {
				res.status = st
				return
			}
			if p.button == .Left && over {
				c.left_down = true
			}
		}
	} else if p.over_strip && !fresh {
		res.status = .Stale
		return
	}

	// A committed settlement can invalidate the chrome rectangles. Preserve
	// the successful stop so the host can route the original pane click.
	// Chrome input (left button only): dividers and headers. Each press holds
	// capture so the host routes an outside move and release back to us; the
	// matching Release is published when the press ends (see finish).
	if p.button == .Left && over && !c.hits_dirty {
		if m, ok := hit_divider(c, p.pos); ok {
			c.divider = Divider_Drag{active = true, above = m.above, below = m.below, last_y = f64(p.pos.y)}
			res.consumed = true
		} else if col, hok := hit_header(c, p.pos); hok {
			if first, fok := strip.pane_at(&c.s, col, 0); fok {
				c.header_down = Header_Drag{active = true, first = first, x = p.pos.x}
				if c.s.mode.kind == .Overview {
					c.header_drag = c.header_down
				}
				res.consumed = true
			}
		}
	}
	return
}

@(private)
divider_move :: proc(c: ^Controller, res: ^Result, y: f32) -> Status {
	d := c.divider
	la, ok1 := strip.find_pane(&c.s, d.above)
	lb, ok2 := strip.find_pane(&c.s, d.below)
	if !ok1 || !ok2 || la.column != lb.column || lb.index != la.index + 1 {
		c.divider = {}
		return .Ok // stale identity: end the drag
	}
	info, _ := strip.column_at(&c.s, la.column)
	n := int(info.panes)
	if n > len(c.w_in) {
		return .Insufficient_Capacity
	}
	for i in 0 ..< n {
		id, _ := strip.pane_at(&c.s, la.column, u64(i))
		k := find_entry(c, id)
		c.w_in[i] = c.weights[k].weight if k >= 0 else 1
	}
	hh := max(0.0, c.height - layout.HEADER_H)
	dy := f64(y) - d.last_y
	if st := layout.drag_divider(c.w_in[:n], int(la.index), dy, hh, c.w_out[:n], layout.layout_stack_work(&c.l)); st != .Ok {
		return from_layout(st)
	}
	// Publish the returned weights together.
	for i in 0 ..< n {
		id, _ := strip.pane_at(&c.s, la.column, u64(i))
		if k := find_entry(c, id); k >= 0 {
			c.weights[k].weight = c.w_out[i]
		}
	}
	c.divider.last_y = f64(y)
	c.hits_dirty = true
	c.visible_dirty = true
	bump_epoch(c)
	res.consumed = true
	return .Ok
}

@(private)
header_move :: proc(c: ^Controller, res: ^Result, x: f32) -> Status {
	if c.s.mode.kind != .Overview {
		return .Ok
	}
	h := c.header_drag
	loc, ok := strip.find_pane(&c.s, h.first)
	if !ok {
		c.header_drag = {}
		return .Ok
	}
	snap, _ := strip.snapshot(&c.s)
	right := x > h.x
	neighbour: u64
	if right {
		if loc.column + 1 >= snap.columns {
			return .Ok
		}
		neighbour = loc.column + 1
	} else {
		if loc.column == 0 {
			return .Ok
		}
		neighbour = loc.column - 1
	}
	w, _ := strip.column_width(&c.s, neighbour, c.vp)
	threshold := f32(w) * f32(snap.mode.zoom_pct) / 200
	if abs(x - h.x) >= threshold {
		if st := dispatch(c, res, strip.cmd_focus_column(loc.column)); st != .Ok {
			return st
		}
		if st := dispatch(c, res, strip.cmd_swap_columns(right)); st != .Ok {
			return st
		}
		c.header_drag.x = x
		c.suppress_click = true
		res.consumed = true
	}
	return .Ok
}

pointer_move :: proc(c: ^Controller, p: Pointer) -> (res: Result) {
	res = pointer_move_impl(c, p)
	finish(c, &res)
	return
}

@(private)
pointer_move_impl :: proc(c: ^Controller, p: Pointer) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if !pointer_valid(p) || !clock_ok(c, p.time_ms) {
		res.status = .Invalid_Input
		return
	}
	clock_set(c, p.time_ms)
	no_button := !p.any_button
	if !p.synthetic {
		gest.up_on_move(&c.up, no_button)
		if no_button {
			c.buttons = 0
			c.left_down = false
			c.divider = {}
			c.header_drag = {}
			c.header_down = {}
			c.suppress_click = false
		}
	}
	if c.divider.active {
		if st := divider_move(c, &res, p.pos.y); st != .Ok {
			res.status = st
			return
		}
	}
	if c.header_drag.active {
		if st := header_move(c, &res, p.pos.x); st != .Ok {
			res.status = st
			return
		}
	}
	ph := gest.drag_phase(&c.drag)
	if !p.synthetic && (ph == .Pending || ph == .Panning) {
		if no_button {
			st := apply_outcome(c, &res, gest.cancel(&c.drag))
			clear_press(c)
			res.status = st
		} else {
			t := f32(f64(p.time_ms - c.pan_start_ms) / 1000.0)
			o := gest.move_to(&c.drag, p.pos, t, pan_axis(c))
			res.status = apply_outcome(c, &res, o)
			res.consumed = true
		}
	}
	note_motion(c)
	return
}

pointer_up :: proc(c: ^Controller, p: Pointer) -> (res: Result) {
	res = pointer_up_impl(c, p)
	finish(c, &res)
	return
}

@(private)
pointer_up_impl :: proc(c: ^Controller, p: Pointer) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if !pointer_valid(p) || !clock_ok(c, p.time_ms) {
		res.status = .Invalid_Input
		return
	}
	clock_set(c, p.time_ms)
	btn := to_pan_button(p.button)
	// The suppression belongs to exactly one Left press/drag: read it once and
	// clear it on every Left release, whichever branch handles the release.
	suppress := false
	if p.button == .Left {
		suppress = c.suppress_click
		c.suppress_click = false
	}
	if !p.synthetic {
		c.buttons &= ~button_bit(p.button)
		if gest.up_on_up(&c.up, btn, false) {
			res.consumed = true
			ph := gest.drag_phase(&c.drag)
			if ph == .Pending || ph == .Panning {
				note_motion(c)
				cur := current_snapshot(c, p.pos)
				clip := c.clip
				ok := c.has_press &&
				      gest.click_replay_decision(c.press, cur, c.moved, c.press_pos, p.pos, c.pane_hits[:c.npane_hits], clip)
				outside := !gest.point_visible(p.pos, c.origin, view_size(c), nil)
				rel := c.cfg.release if c.s.mode.kind == .Normal else gest.Pan_Release.Free
				t := f32(f64(p.time_ms - c.pan_start_ms) / 1000.0)
				o := gest.release(&c.drag, btn, p.pos, t, pan_axis(c), rel, outside, ok)
				if o.kind == .Replay_Click && c.has_stored && c.epoch != max(u64) {
					if target, has := c.press.target.?; has {
						down := c.stored_down
						down.synthetic = true
						up := p
						up.synthetic = true
						res.has_replay = true
						res.replay = Replay_Pair{instance = c.instance, target = target, generation = c.epoch, down = down, up = up}
					}
				}
				res.status = apply_outcome(c, &res, o)
				if o.kind == .Start_Glide {
					// The glide clock starts at release, not at the previous
					// paint, and is separate from the layout clock `last_frame`.
					c.glide_last = p.time_ms
				}
			}
			clear_press(c)
			return
		}
	}
	if p.button == .Left {
		c.left_down = false
		c.divider = {}
		c.header_drag = {}
		hd := c.header_down
		c.header_down = {}
		if hd.active && !c.hits_dirty {
			if col, ok := hit_header(c, p.pos); ok {
				if first, fok := strip.pane_at(&c.s, col, 0); fok && first == hd.first {
					if suppress {
						// The release of a reordering drag is not a click.
					} else if c.s.mode.kind == .Overview {
						res.status = exit_overview(c, &res, col)
					} else {
						res.status = dispatch(c, &res, strip.cmd_focus_column(col))
					}
					res.consumed = true
				}
			}
		}
	}
	return
}

// ---------------------------------------------------------------------------
// Deactivation

// deactivate handles window deactivation: it flushes a pending wheel burst
// once, settles any gesture once, clears every held input state and releases
// capture.
deactivate :: proc(c: ^Controller, now: u64) -> (res: Result) {
	res = deactivate_impl(c, now)
	finish(c, &res)
	return
}

@(private)
deactivate_impl :: proc(c: ^Controller, now: u64) -> (res: Result) {
	if !valid(c) {
		res.status = .Invalid_State
		return
	}
	if !clock_ok(c, now) {
		res.status = .Invalid_Input
		return
	}
	clock_set(c, now)
	bump_epoch(c)
	st := flush_wheel(c, &res)
	if st == .Ok {
		st = apply_outcome(c, &res, gest.deactivate(&c.drag))
	}
	c.buttons = 0
	c.left_down = false
	c.pinch = 1
	c.divider = {}
	c.header_drag = {}
	c.header_down = {}
	c.suppress_click = false
	// Release capture now, but consume the claimed physical up exactly once.
	clear_press(c)
	res.status = st
	return
}
