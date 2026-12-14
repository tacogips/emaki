#+build darwin
// events.odin: the single entry point for semantic input events, camera navigation and the
// command table.
package emaki_diagram_input

import dg "../diagram"
import "core:math"
import "core:mem"

// Events that cannot change the overlay revision (camera only) stay available at exhaustion.
changes_overlay :: proc(ev: Event) -> bool {
	switch e in ev {
	case Wheel, Pinch:
		return false
	case Key_Event:
		#partial switch e.cmd {
		case .Zoom_In, .Zoom_Out, .Fit, .Space_Down, .Space_Up:
			return false
		}
		return true
	case Pointer_Down, Pointer_Move, Pointer_Up, Pointer_Exit, Double_Click, Text_Input:
		return true
	case nil:
		return false
	}
	return true
}

// Handles one semantic event. `out` is zeroed first; on return it owns whatever it carries
// (release it with outcome_destroy even for a failure status). `result_allocator` backs only
// the batch result. All other work uses the controller's allocator and is released before the
// call returns.
//
// Atomicity. A non-Ok status leaves the session, its history, the catalog and every session
// borrow unchanged, and leaves the input state as it was except for (a) synchronization with an
// externally changed session (stale gestures and drafts are discarded, the selection is
// intersected) and (b) the documented cancellation of an obsolete or stale gesture. A rejected
// edit keeps its gesture or draft for retry or explicit cancel.
handle_event :: proc(c: ^Controller, ev: Event, out: ^Outcome, result_allocator: mem.Allocator) -> Status {
	if out == nil {return .Invalid_Argument}
	out^ = Outcome{}
	if c == nil || !c.ready {return .Invalid_Argument}
	if result_allocator.procedure == nil {return .Invalid_Argument}
	if !c.bound {return .Not_Bound}
	if c.overlay_rev == max(u64) && changes_overlay(ev) {return .Revision_Exhausted}
	live, st, drag_stale, draft_stale := acquire(c)
	if st != .Ok {
		finish(c)
		return st
	}
	result := dispatch(c, live, drag_stale, draft_stale, ev, out, result_allocator)
	finish(c)
	return result
}

// A key aimed at a gesture or draft: zero is the current one, otherwise the serial must match.
target_token_ok :: proc(c: ^Controller, tok: u64) -> bool {
	if tok == 0 {return true}
	if c.drag.kind != .None {return tok == c.drag.serial}
	if c.draft.active {return tok == c.draft.serial}
	return false
}

draft_token_ok :: proc(c: ^Controller, tok: u64) -> bool {
	if tok == 0 {return true}
	return c.draft.active && tok == c.draft.serial
}

dispatch :: proc(c: ^Controller, live: Live, drag_stale, draft_stale: bool, ev: Event, out: ^Outcome, ra: mem.Allocator) -> Status {
	switch e in ev {
	case Pointer_Down:
		return press(c, live, e)
	case Pointer_Move:
		if c.drag.kind == .None {
			if e.token != 0 {return .Stale}
			return .Ok
		}
		if e.token != 0 && e.token != c.drag.serial {return .Stale}
		return apply_move(c, live, e.pos, e.shift, out)
	case Pointer_Up:
		if drag_stale {return .Stale}
		return apply_up(c, live, e, out, ra)
	case Pointer_Exit:
		if c.drag.kind == .None {
			if e.token != 0 {return .Stale}
			return .Ok
		}
		if e.token != 0 && e.token != c.drag.serial {return .Stale}
		if c.drag.button == e.button {finish_drag(c)}
		return .Ok
	case Double_Click:
		return begin_label(c, live, e)
	case Wheel:
		return nav_wheel(c, e, out)
	case Pinch:
		if !finite2(e.pos) || !dg.is_finite(e.delta) {return .Invalid_Input}
		return zoom_to(c, e.pos, dg.camera_zoom_f64(c.camera) * exp_factor(e.delta), out)
	case Text_Input:
		if !draft_token_ok(c, e.token) {return .Stale}
		return draft_text_input(c, e.text)
	case Key_Event:
		return command(c, live, draft_stale, e, out, ra)
	case nil:
		return .Invalid_Argument
	}
	return .Invalid_Argument
}

// exp for a finite exponent. Underflow to zero means "zoom out beyond any limit": a tiny
// positive factor lets the camera clamp to MIN_ZOOM instead of rejecting a valid gesture.
// Overflow stays infinite and is rejected by zoom_to.
exp_factor :: proc(x: f64) -> f64 {
	f := math.exp(x)
	if f == 0.0 {return 1e-300}
	return f
}

// While a draft is open its keys take priority: document shortcuts are suppressed.
command :: proc(c: ^Controller, live: Live, draft_stale: bool, e: Key_Event, out: ^Outcome, ra: mem.Allocator) -> Status {
	drafting := c.draft.active
	switch e.cmd {
	case .Space_Down:
		if !drafting {c.space_held = true}
		return .Ok
	case .Space_Up:
		c.space_held = false
		return .Ok
	case .Focus_Lost:
		if !target_token_ok(c, e.token) {return .Stale}
		cancel_all(c)
		c.space_held = false
		return .Ok
	case .Escape:
		if !target_token_ok(c, e.token) {return .Stale}
		cancel_all(c)
		return .Ok
	case .Enter:
		if draft_stale {return .Stale}
		if !drafting {
			if e.token != 0 {return .Stale}
			return .Ok
		}
		if e.token != 0 && e.token != c.draft.serial {return .Stale}
		return commit_label(c, live, out, ra)
	case .Backspace:
		if !draft_token_ok(c, e.token) {return .Stale}
		if drafting {
			draft_backspace(c)
			return .Ok
		}
		return delete_selected(c, live, out, ra)
	case .Delete:
		if drafting {return .Ok}
		return delete_selected(c, live, out, ra)
	case .Undo, .Redo:
		if drafting {return .Ok}
		return history_step(c, live, e.cmd == .Redo, out)
	case .Select_All:
		if drafting {return .Ok}
		return select_all(c, live)
	case .Flip_H, .Flip_V:
		if drafting {return .Ok}
		return flip_selected(c, live, e.cmd == .Flip_H, out, ra)
	case .Zoom_In:
		return zoom_to(c, c.viewport * 0.5, dg.camera_zoom_f64(c.camera) * 1.25, out)
	case .Zoom_Out:
		return zoom_to(c, c.viewport * 0.5, dg.camera_zoom_f64(c.camera) * 0.8, out)
	case .Fit:
		return nav_fit(c, live, out)
	}
	return .Invalid_Input
}

// ---------------------------------------------------------------------------------------
// Camera. Rounding follows diagram_command: hundredths for anchors and pan, ten-thousandths
// for zoom, ties away from zero, saturating conversion and camera clamping.
// ---------------------------------------------------------------------------------------

zoom_to :: proc(c: ^Controller, anchor: [2]f64, z: f64, out: ^Outcome) -> Status {
	if !finite2(anchor) || !dg.is_finite(z) || z <= 0.0 {return .Invalid_Input}
	pt := dg.Fp_Pt{dg.fp100(anchor.x), dg.fp100(anchor.y)}
	zu := dg.sat_u32(dg.round_half_away(z * f64(dg.ZOOM_SCALE)))
	set_camera_outcome(c, out, dg.camera_zoom_at(c.camera, pt, zu))
	return .Ok
}

nav_wheel :: proc(c: ^Controller, e: Wheel, out: ^Outcome) -> Status {
	if !finite2(e.pos) || !finite2(e.delta) {return .Invalid_Input}
	zoom := dg.camera_zoom_f64(c.camera)
	if e.zoom {
		return zoom_to(c, e.pos, zoom * exp_factor(-e.delta.y * 0.01), out)
	}
	nx := f64(c.camera.pan_x) / 100.0 + e.delta.x / zoom
	ny := f64(c.camera.pan_y) / 100.0 + e.delta.y / zoom
	if !dg.is_finite(nx) || !dg.is_finite(ny) {return .Invalid_Input}
	set_camera_outcome(c, out, dg.camera_from_f64(nx, ny, zoom))
	return .Ok
}

FIT_MARGIN :: 24.0

nav_fit :: proc(c: ^Controller, live: Live, out: ^Outcome) -> Status {
	if !finite2(c.viewport) || c.viewport.x <= 0.0 || c.viewport.y <= 0.0 {return .Invalid_Input}
	s: Scope
	scope_init(&s, c.allocator)
	defer scope_destroy(&s)
	if st := scope_scene(&s, live); st != .Ok {return st}
	cam := dg.camera_default()
	if b, has := dg.index_content_bounds(&s.scene.index); has {
		rect := dg.Fp_Rect {
			min_x = dg.fp100(b.min_x),
			min_y = dg.fp100(b.min_y),
			max_x = dg.fp100(b.max_x),
			max_y = dg.fp100(b.max_y),
		}
		cam = dg.camera_fit_to_bounds(rect, dg.fp100(c.viewport.x), dg.fp100(c.viewport.y), dg.fp100(FIT_MARGIN))
	}
	set_camera_outcome(c, out, cam)
	return .Ok
}
