#+build darwin
package rich_editor

// configure, layout, scroll clamping and caret reveal.

import rl "../rich_layout"
import rc "../rich_commands"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import rp "../rich_paint"

// Bounds and ancestor clip are top-left window points. Everything must be finite, the target
// metrics valid and the converted integer extents representable.
@(private)
rect_ok :: proc(r: gpu.Rect) -> bool {
	return(
		finite64(r.x) && finite64(r.y) && finite64(r.width) && finite64(r.height) &&
		r.width >= 0 && r.height >= 0 && r.width < COORD_LIMIT && r.height < COORD_LIMIT &&
		abs(r.x) < COORD_LIMIT && abs(r.y) < COORD_LIMIT \
	)
}

// Bound on every coordinate so f32 conversion and sums in window_origin never overflow.
@(private)
COORD_LIMIT :: 1.0e7

@(private)
intersect :: proc(a, b: gpu.Rect) -> gpu.Rect {
	left := max(a.x, b.x)
	top := max(a.y, b.y)
	right := min(a.x + a.width, b.x + b.width)
	bottom := min(a.y + a.height, b.y + b.height)
	if !(right > left) || !(bottom > top) {
		return {}
	}
	return gpu.Rect{left, top, right - left, bottom - top}
}

// configure installs a validated snapshot atomically. Invalid input changes nothing.
configure :: proc(p: ^Panel, viewport: Viewport, style: Style) -> Result {
	if p == nil || !p.ready {
		return Result{err = .Closed}
	}
	if p.busy != 0 {
		return Result{err = .Busy}
	}
	if !rect_ok(viewport.bounds) || !rect_ok(viewport.clip) || !window.metrics_valid(viewport.metrics) || !style_ok(style) {
		return Result{err = .Invalid}
	}
	if !generation_ok(p) {
		return Result{err = .Overflow}
	}
	p.busy += 1
	defer p.busy -= 1

	before := snapshot_of(p)
	was_focused := p.focused
	r := Result{handled = true}

	p.style = style
	p.vp = viewport
	inset := f64(0)
	if style.gutter.enabled {
		inset = rp.GUTTER_WIDTH
	}
	text_box := gpu.Rect{viewport.bounds.x + inset, viewport.bounds.y, viewport.bounds.width - inset, viewport.bounds.height}
	p.text_clip = intersect(text_box, viewport.clip)
	area := text_area(p)
	p.vp_valid = area.w > 0 && area.h > 0 && p.text_clip.width > 0 && p.text_clip.height > 0
	focus := viewport.focused && p.vp_valid
	p.focused = focus

	if was_focused && !focus {
		sel_before := rc.selection(owner(p))
		r.err = merge(r.err, lose_focus(p, &r))
		if rc.selection(&p.cmds) != sel_before {
			r.selection_changed = true // directed endpoints only
		}
	}
	if !snapshot_equal(before, viewport_snapshot(p)) || was_focused != focus {
		bump(p)
		r.redraw = true
		r.input_changed = true // geometry changed: the native input context must re-query
	}
	if !p.vp_valid {
		p.built = false
		if p.media_attached {p.media_observer.invalidated(p.media_observer.user, rc.elements(owner(p)), true)}
	}
	return r
}

@(private)
snapshot_of :: proc(p: ^Panel) -> Snapshot {
	return viewport_snapshot(p)
}

// Focus loss: release capture, forget the preferred column and end composition by unmarking.
@(private)
lose_focus :: proc(p: ^Panel, r: ^Result) -> Error {
	p.dragging = false
	p.has_pref = false
	r.input_changed = true
	if p.comp.active {
		return accept_composition(p, r, true)
	}
	return .None
}

@(private)
build_options :: proc(p: ^Panel) -> rl.Options {
	return rl.Options {
		inputs = live_inputs(p),
		font = p.style.font,
		cursor = p.style.cursor,
		foreground = rl.Color(p.style.foreground),
	}
}

// layout rebuilds the plan on the active owner when it is stale. A failure never authorizes
// the old slabs: built stays false and every pure query misses.
layout :: proc(p: ^Panel) -> Error {
	if p == nil || !p.ready {
		return .Closed
	}
	if p.busy != 0 {
		return .Busy
	}
	if !p.vp_valid {
		return .Invalid
	}
	if is_current(p) {
		return .None
	}
	if !generation_ok(p) {
		return .Overflow
	}
	p.busy += 1
	defer p.busy -= 1
	return build_locked(p)
}

@(private)
build_locked :: proc(p: ^Panel) -> Error {
	saved_scroll_y := p.scroll_y
	saved_scroll_y64 := p.scroll_y64
	saved_scroll_x := p.scroll_x
	saved_reveal := p.reveal
	saved_layout_gen := p.layout_gen
	saved_gen := p.generation
	saved_dirty := p.dirty

	p.built = false
	completed := false
	staged: rl.Plan
	defer rl.plan_destroy(&staged)
	defer {
		if !completed {
			p.scroll_y = saved_scroll_y
			p.scroll_y64 = saved_scroll_y64
			p.scroll_x = saved_scroll_x
			p.reveal = saved_reveal
			p.layout_gen = saved_layout_gen
			p.generation = saved_gen
			p.dirty = saved_dirty
			p.built = false
			if p.media_attached {p.media_observer.invalidated(p.media_observer.user, rc.elements(owner(p)), true)}
		}
	}
	for pass in 0 ..< 2 {
		if pass == 1 && p.work.long_cfg.fault == .Fail_Second_Pass {
			return .Native
		}
		if e := rl.build_commands(&staged, &p.work, owner(p), build_options(p)); e != .None {
			return layout_error(e)
		}
		view := rl.view(&staged)
		want_y := p.scroll_y64
		want_x := p.scroll_x
		if p.reveal {
			want_y, want_x = reveal_target_xy(p, &staged, view)
		}
		want_y = clamp_scroll_y64(p, view, want_y)
		want_x = clamp_scroll_x64(p, view, want_x)
		if want_y == p.scroll_y64 && want_x == p.scroll_x {
			old := p.plan
			p.plan = staged
			staged = {}
			rl.plan_destroy(&old)
			p.reveal = false
			p.built = true
			p.built_gen = p.layout_gen
			p.built_vp = viewport_snapshot(p)
			completed = true
			if p.media_attached {
				p.media_observer.layout(p.media_observer.user, rl.view(&p.plan), rc.elements(owner(p)), p.vp, p.built_gen)
			}
			return .None
		}
		if pass == 1 {
			break
		}
		p.scroll_y64 = want_y
		p.scroll_y = f32(want_y)
		p.scroll_x = want_x
		p.reveal = false
		p.layout_gen += 1
		p.generation += 1
		p.dirty = true
	}
	return .Layout
}

@(private)
max_scroll_y64 :: proc(p: ^Panel, view: rl.View) -> f64 {
	total := view.content_height
	if !(total > 0) {
		for h in view.heights {
			total += f64(h)
		}
	}
	return max(0.0, total - f64(text_area(p).h))
}

@(private)
max_scroll_x64 :: proc(p: ^Panel, view: rl.View) -> f64 {
	if p.style.wrap {
		return 0.0
	}
	return max(0.0, view.content_width - f64(text_area(p).w))
}

@(private)
clamp_scroll_y64 :: proc(p: ^Panel, view: rl.View, want: f64) -> f64 {
	if !finite64(want) {
		return 0.0
	}
	return clamp(want, 0.0, max_scroll_y64(p, view))
}

@(private)
clamp_scroll_x64 :: proc(p: ^Panel, view: rl.View, want: f64) -> f64 {
	if !finite64(want) || p.style.wrap {
		return 0.0
	}
	return clamp(want, 0.0, max_scroll_x64(p, view))
}

@(private)
max_scroll :: proc(p: ^Panel, view: rl.View) -> f32 {
	return f32(max_scroll_y64(p, view))
}

@(private)
clamp_scroll :: proc(p: ^Panel, view: rl.View, want: f32) -> f32 {
	if !finite32(want) {
		return 0
	}
	return f32(clamp_scroll_y64(p, view, f64(want)))
}

// The row that owns the head: the first row containing it, else the last row ending at it.
@(private)
head_row :: proc(view: rl.View, head: uint) -> (int, bool) {
	fallback := -1
	for row, i in view.rows {
		b := row.visual.bytes
		if b.from <= head && (head < b.to || (b.from == b.to && head == b.from)) {
			return i, true
		}
		if head == b.to {
			fallback = i
		}
	}
	return fallback, fallback >= 0
}

// Move minimally so the full owning row (and horizontal caret for unwrapped) fits.
@(private)
reveal_target_xy :: proc(p: ^Panel, plan: ^rl.Plan, view: rl.View) -> (want_y: f64, want_x: f64) {
	want_y = p.scroll_y64
	want_x = p.scroll_x
	sel := rc.selection(owner(p))
	area := text_area(p)
	vh := f64(area.h)
	vw := f64(area.w)

	loc := rl.locate_offset(plan, sel.head)
	if !loc.found {
		return want_y, want_x
	}
	top := loc.top_y
	bottom := top + f64(loc.height)
	switch {
	case f64(loc.height) > vh:
		want_y = top
	case top < p.scroll_y64:
		want_y = top
	case bottom > p.scroll_y64 + vh:
		want_y = bottom - vh
	}
	if !p.style.wrap && vw > 0 {
		margin := min(24.0, vw / 4.0)
		if loc.x < p.scroll_x {
			want_x = max(0.0, loc.x - margin)
		} else if loc.x > p.scroll_x + vw - margin {
			want_x = max(0.0, loc.x - vw + margin)
		}
	}
	return want_y, want_x
}

// view returns the current layout for queries and paint, or false when stale.
view :: proc(p: ^Panel) -> (rl.View, bool) {
	if p == nil || !p.ready || !is_current(p) {
		return {}, false
	}
	return rl.view(&p.plan), true
}

@(private)
line_height :: proc(p: ^Panel) -> f64 {
	return f64(p.style.font.line_height)
}

// Position a zero-based logical line at the top, clamped to the final
// viewport. The caller must have laid out the current document. Use the
// measured heights so wrapped lines, empty paragraphs and blocks all count.
// Like a wheel event, a change invalidates the layout until layout() runs.
scroll_to_line :: proc(p: ^Panel, line: uint) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 || p.comp.active {return .Busy}
	if !is_current(p) {return .Stale}
	v := rl.view(&p.plan)
	if line >= uint(len(v.heights)) {return .Invalid}
	target: f32
	for height in v.heights[:line] {target += height}
	return scroll_to_offset(p,target)
}

// Restore a saved vertical position after a document swap. Clamp against
// the current layout in case the viewport was resized in the meantime.
scroll_to_offset :: proc(p: ^Panel, offset: f32) -> Error {
	if !finite64(f64(offset)) {return .Invalid}
	return scroll_to_offset_f64(p, f64(offset))
}

// Precise f64 vertical scroll setter for very tall wrapped documents.
scroll_to_offset_f64 :: proc(p: ^Panel, offset: f64) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 || p.comp.active {return .Busy}
	if !is_current(p) {return .Stale}
	if !finite64(offset) {return .Invalid}
	target := clamp_scroll_y64(p, rl.view(&p.plan), offset)
	if target == p.scroll_y64 {return .None}
	if !generation_ok(p) {return .Overflow}
	p.busy += 1
	defer p.busy -= 1
	p.reveal = false
	p.scroll_y64 = target
	p.scroll_y = f32(target)
	bump(p)
	return .None
}

// Horizontal scroll setter for unwrapped long lines, clamped to global content width.
scroll_to_x :: proc(p: ^Panel, offset: f64) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 || p.comp.active {return .Busy}
	if !is_current(p) {return .Stale}
	if !finite64(offset) {return .Invalid}
	target := clamp_scroll_x64(p, rl.view(&p.plan), offset)
	if target == p.scroll_x {return .None}
	if !generation_ok(p) {return .Overflow}
	p.busy += 1
	defer p.busy -= 1
	p.reveal = false
	p.scroll_x = target
	bump(p)
	return .None
}
