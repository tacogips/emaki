package chart_interaction

import charts "../../charts"

@(private)
EPS64 :: f64(1.1920929e-7)

// chart_dispatch applies one pointer, wheel or command event. Targets resolve against the
// current scene: capture first, then the tooltip panel, then the legend, then the plot.
// Effects of the previous operation are discarded. The returned effects view expires on
// the next operation. The primary button pans (down, drag, up): follow the executable
// behavior of the archived handlers, not their right-click comments.
chart_dispatch :: proc(c: ^Chart, ev: Event) -> Result {
	if c == nil || !c.ready {
		return Result{status = .Bad_Argument}
	}
	begin_op(c)
	rev0 := c.state_rev
	consumed := false

	// Events that read no scene never depend on preparation, so they cannot fail on it.
	if _, is_leave := ev.(Leave); is_leave {
		set_hover(c, false, 0)
		return Result{redraw = c.state_rev != rev0, effects = c.effects[:c.n_effects]}
	}
	if _, is_cancel := ev.(Cancel); is_cancel {
		cancel_all(c)
		return Result{redraw = c.state_rev != rev0, effects = c.effects[:c.n_effects]}
	}
	if _, is_start := ev.(Start); is_start {
		chart_scroll_to_start(c)
		return Result{consumed = true, redraw = c.state_rev != rev0, effects = c.effects[:c.n_effects]}
	}
	if _, is_latest := ev.(Latest); is_latest {
		chart_scroll_to_latest(c)
		return Result{consumed = true, redraw = c.state_rev != rev0, effects = c.effects[:c.n_effects]}
	}

	if st := chart_prepare(c); st != .Ok {
		// No geometry: apply nothing that needs it, but never keep a capture or a pending
		// press alive across a termination (or a superseding press).
		_, is_move := ev.(Move)
		_, is_down := ev.(Down)
		_, is_up := ev.(Up)
		if is_move || is_down || is_up {
			consumed = c.cap.active || c.press_has
			end_capture(c)
			c.press_has = false
		}
		return Result{consumed = consumed, redraw = c.state_rev != rev0, effects = c.effects[:c.n_effects], status = st}
	}

	#partial switch e in ev {
	case Move:
		consumed = on_move(c, e.pos)
	case Down:
		consumed = on_down(c, e.pos)
	case Drag:
		consumed = on_drag(c, e.pos)
	case Up:
		consumed = on_up(c, e.pos)
	case Wheel:
		consumed = on_wheel(c, e)
	}
	return Result{consumed = consumed, redraw = c.state_rev != rev0, effects = c.effects[:c.n_effects]}
}

@(private)
end_capture :: proc(c: ^Chart) {
	if c.cap.active {
		c.cap = {}
		touch(c)
	}
}

// cancel_all ends capture, pending presses and hover (focus loss, close, lost button).
@(private)
cancel_all :: proc(c: ^Chart) {
	end_capture(c)
	c.cap = {}
	c.press_has = false
	set_hover(c, false, 0)
}

@(private)
on_move :: proc(c: ^Chart, raw: [2]f64) -> bool {
	pos, ok := to_point(raw)
	if !ok {
		return false
	}
	// A move without the button ends any capture and pending press.
	end_capture(c)
	c.press_has = false
	sc := &c.scene
	if c.hover_has && sc.tooltip.active {
		switch charts.resolve_tooltip_pointer(pos, sc.plot, sc.tooltip.anchor, sc.tooltip.bounds) {
		case .KeepTooltip:
		case .TrackPlot:
			idx, hit := hit_bucket(c, pos)
			set_hover(c, hit, idx)
		case .Dismiss:
			set_hover(c, false, 0)
		}
		return false
	}
	if charts.contains(sc.plot, pos) {
		idx, hit := hit_bucket(c, pos)
		set_hover(c, hit, idx)
	} else if c.hover_has {
		set_hover(c, false, 0)
	}
	return false
}

@(private)
start_capture :: proc(c: ^Chart, x: f64, click_has: bool, bucket: int) {
	c.cap = Capture {
		active       = true,
		last_x       = x,
		down_x       = x,
		click_has    = click_has,
		click_bucket = bucket,
		click_rev    = c.layout_rev,
	}
	touch(c)
}

@(private)
on_down :: proc(c: ^Chart, raw: [2]f64) -> bool {
	pos, ok := to_point(raw)
	if !ok {
		return false
	}
	end_capture(c)
	c.press_has = false
	sc := &c.scene
	if sc.tooltip.active && charts.contains(sc.tooltip.bounds, pos) {
		// A panel press can pan but never clicks through to the bucket underneath.
		start_capture(c, raw.x, false, 0)
		set_hover(c, false, 0)
		return true
	}
	for item in sc.legend {
		if charts.contains(item.rect, pos) {
			c.press_has = true
			c.press_index = item.series
			return true
		}
	}
	if charts.contains(sc.plot, pos) {
		idx, hit := hit_bucket(c, pos)
		start_capture(c, raw.x, hit, idx)
		set_hover(c, false, 0)
		return true
	}
	return false
}

@(private)
on_drag :: proc(c: ^Chart, raw: [2]f64) -> bool {
	if !finite64(raw.x) || !finite64(raw.y) {
		return false
	}
	if !c.cap.active {
		return false
	}
	x := raw.x
	disp := abs(x - c.cap.down_x)
	c.cap.max_disp = max(c.cap.max_disp, disp)
	if !c.cap.latched {
		if disp < CLICK_SLOP {
			return true
		}
		// The press becomes a pan: the full displacement from the press applies.
		c.cap.latched = true
	}
	drag_step(c, x)
	return true
}

// drag_step moves the viewport by last_x - x and tracks outward edge drag. An outward
// move counts only when the previous position was within EDGE_EPSILON of that edge.
@(private)
drag_step :: proc(c: ^Chart, x: f64) {
	m := sanitize_max(c.scene.max_scroll)
	prev := resolve_offset(c.pinned, c.offset, m)
	delta := c.cap.last_x - x
	c.cap.last_x = x
	next := clamp(prev + delta, 0, m)
	pin := repin(next, m)
	if next != prev || pin != c.pinned {
		touch(c)
	}
	c.offset = next
	c.pinned = pin

	threshold := f64(c.cfg.edge_pan_threshold)
	valid := finite64(threshold) && threshold > 0
	at_left := prev <= EDGE_EPSILON && delta < 0
	at_right := prev >= m - EDGE_EPSILON && delta > 0
	acc := &c.cap.edge_accum
	if at_left {
		if acc^ > 0 {
			acc^ = 0
		}
		acc^ += delta
		if valid && acc^ <= -threshold {
			push_effect(c, Edge_Pan{direction = -1})
			acc^ = 0
			touch(c)
		}
	} else if at_right {
		if acc^ < 0 {
			acc^ = 0
		}
		acc^ += delta
		if valid && acc^ >= threshold {
			push_effect(c, Edge_Pan{direction = 1})
			acc^ = 0
			touch(c)
		}
	} else {
		acc^ = 0
	}
}

@(private)
on_up :: proc(c: ^Chart, raw: [2]f64) -> bool {
	pos, ok := to_point(raw)
	if c.cap.active {
		press := c.cap
		if ok {
			press.max_disp = max(press.max_disp, abs(raw.x - press.down_x))
		}
		end_capture(c)
		if ok && press.click_has && !press.latched && press.max_disp < CLICK_SLOP && press.click_rev == c.layout_rev {
			idx, hit := hit_bucket(c, pos)
			if hit && idx == press.click_bucket {
				push_effect(c, Bucket_Clicked{index = idx})
			}
		}
		return true
	}
	if c.press_has {
		index := c.press_index
		c.press_has = false
		if ok {
			for item in c.scene.legend {
				if item.series == index && charts.contains(item.rect, pos) {
					chart_toggle_series(c, index)
					break
				}
			}
		}
		return true
	}
	return false
}

@(private)
on_wheel :: proc(c: ^Chart, w: Wheel) -> bool {
	pos, ok := to_point(w.pos)
	if !ok || !finite64(w.dx) || !finite64(w.dy) {
		return false
	}
	if c.cap.active {
		return false
	}
	sc := &c.scene
	if sc.tooltip.active && charts.contains(sc.tooltip.bounds, pos) {
		// The panel occludes the plot. Vertical wheel over an overflowing panel scrolls it
		// first and is consumed even at the limit.
		if sc.tooltip.layout.scroll_mode == .None || sc.tooltip.max_travel <= 0 {
			return false
		}
		dy := wheel_units(w.dy, w.lines)
		if abs(dy) <= EPS64 {
			return false
		}
		next := f32(clamp(f64(c.tt_travel) - dy, 0, f64(sc.tooltip.max_travel)))
		if next != c.tt_travel {
			c.tt_travel = next
			touch(c)
		}
		return true
	}
	if !charts.contains(sc.plot, pos) {
		return false
	}
	m := sanitize_max(sc.max_scroll)
	if m <= 0 {
		return false
	}
	d := wheel_units(w.dx, w.lines)
	if !(abs(d) > EPS64) {
		if w.shift {
			d = wheel_units(w.dy, w.lines)
		} else {
			d = 0
		}
	}
	if abs(d) <= EPS64 {
		return false
	}
	prev := resolve_offset(c.pinned, c.offset, m)
	next := wheel_target(prev, d, m)
	pin := repin(next, m)
	was_pinned := c.pinned
	c.offset = next
	c.pinned = pin
	if abs(next - prev) > EPS64 {
		touch(c)
		set_hover(c, false, 0)
		return true
	}
	if pin != was_pinned {
		touch(c)
	}
	return false
}
