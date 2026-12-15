// Package strip_layout_consumer is a headless stand-in for the carousel view
// of the Rust reference (view.rs). It owns a public strip reducer, per-ID
// weights, the display spring, the overview position and the transition clock,
// and drives odin/strip_layout exactly as a real host would: dispatch applies
// reducer commands, frame draws, wheel and commit helpers route input. It has
// no window, event loop or clock; the caller passes elapsed time.
package strip_layout_consumer

import "base:runtime"
import layout ".."
import strip "../../strip"

View :: struct {
	s:              strip.Strip,
	l:              layout.Layout,
	camera:         layout.Camera,
	overview_pos:   layout.Position,
	weights:        [dynamic]layout.Id_Weight,
	viewport:       u64,
	height:         f64,
	overscan:       u64,
	layout_changed: bool,
	elapsed_ms:     f64, // clock of the live transition set
	measured:       bool,
	col_w:          []f64, // scratch for one stack (length K)
	col_out:        []f64,
	allocator:      runtime.Allocator,
	live:           bool,
}

// view_init builds the reducer, the layout storage and the scratch. Nothing
// stays allocated on failure.
view_init :: proc(
	v: ^View,
	config: strip.Config,
	capacity: layout.Capacity,
	viewport: u64,
	height: f64,
	overscan: u64,
	allocator := context.allocator,
) -> layout.Status {
	v^ = {}
	v.allocator = allocator
	if strip.init(&v.s, config, allocator) != .Ok {
		return .Invalid_Input
	}
	if st := layout.layout_init(&v.l, capacity, allocator); st != .Ok {
		strip.release(&v.s)
		return st
	}
	err1, err2: runtime.Allocator_Error
	if capacity.stack > 0 {
		v.col_w, err1 = make([]f64, capacity.stack, allocator)
		v.col_out, err2 = make([]f64, capacity.stack, allocator)
	}
	err3: runtime.Allocator_Error
	v.weights, err3 = make([dynamic]layout.Id_Weight, 0, capacity.panes, allocator)
	if err1 != nil || err2 != nil || err3 != nil {
		view_destroy(v)
		return .Out_Of_Memory
	}
	v.viewport = viewport
	v.height = height
	v.overscan = overscan
	v.live = true
	return .Ok
}

view_destroy :: proc(v: ^View) {
	if v == nil {
		return
	}
	strip.release(&v.s)
	layout.layout_destroy(&v.l)
	if len(v.col_w) > 0 {
		delete(v.col_w, v.allocator)
	}
	if len(v.col_out) > 0 {
		delete(v.col_out, v.allocator)
	}
	delete(v.weights)
	v^ = {}
}

// view_weight is the stored weight of a pane, 1 when missing.
view_weight :: proc(v: ^View, id: u64) -> f64 {
	for e in v.weights {
		if e.id == id {
			return e.weight
		}
	}
	return 1
}

@(private)
set_weight :: proc(v: ^View, id: u64, w: f64) {
	for &e in v.weights {
		if e.id == id {
			e.weight = w
			return
		}
	}
	append(&v.weights, layout.Id_Weight{id = id, weight = w})
}

@(private)
forget_weight :: proc(v: ^View, id: u64) {
	for e, i in v.weights {
		if e.id == id {
			ordered_remove(&v.weights, i)
			return
		}
	}
}

// ensure_weights gives every live pane an explicit weight (default 1) so
// later drags never append. Called after each applied command.
@(private)
ensure_weights :: proc(v: ^View) {
	snap, ok := strip.snapshot(&v.s)
	if !ok {
		return
	}
	for c in 0 ..< snap.columns {
		info, _ := strip.column_at(&v.s, c)
		for j in 0 ..< info.panes {
			id, _ := strip.pane_at(&v.s, c, j)
			found := false
			for e in v.weights {
				if e.id == id {
					found = true
					break
				}
			}
			if !found {
				append(&v.weights, layout.Id_Weight{id = id, weight = 1})
			}
		}
	}
}

// column_weights fills v.col_w with the stored weights of column c in stack
// order and returns the pane count.
@(private)
column_weights :: proc(v: ^View, c: u64) -> (n: int, status: layout.Status) {
	info, cok := strip.column_at(&v.s, c)
	if !cok {
		return 0, .Invalid_Input // no such column
	}
	if info.panes > u64(len(v.col_w)) {
		return 0, .Insufficient_Capacity
	}
	for j in 0 ..< info.panes {
		id, _ := strip.pane_at(&v.s, c, j)
		v.col_w[j] = view_weight(v, id)
	}
	return int(info.panes), .Ok
}

// view_dispatch applies one reducer command. A consume stages the join weight
// for the moved pane and commits it only when the move succeeded.
view_dispatch :: proc(v: ^View, cmd: strip.Command) -> strip.Result {
	snap0, ok := strip.snapshot(&v.s)
	if !ok {
		return strip.Result{status = .Invalid_State}
	}
	staged_id: u64
	staged_w: f64
	staged := false
	if cmd.kind == .Consume_Right_Into_Focused {
		right, rok := strip.pane_at(&v.s, snap0.focus_column + 1, 0)
		if rok {
			if n, cst := column_weights(v, snap0.focus_column); cst == .Ok {
				if w, st := layout.join_weight(v.col_w[:n]); st == .Ok {
					staged_id, staged_w, staged = right, w, true
				}
			}
		}
	}
	res := strip.apply(&v.s, cmd, v.viewport)
	if res.status != .Ok {
		return res
	}
	for e in strip.result_events(&res) {
		#partial switch e.kind {
		case .Layout_Changed:
			v.layout_changed = true
		case .Pane_Removed:
			forget_weight(v, e.pane)
			_, _ = layout.layout_forget(&v.l, e.pane)
		}
	}
	if staged && res.count > 0 {
		set_weight(v, staged_id, staged_w)
	}
	ensure_weights(v)
	snap1, _ := strip.snapshot(&v.s)
	if snap0.mode.kind == .Normal && snap1.mode.kind == .Overview {
		if p, st := layout.overview_initial(&v.s, v.viewport, snap1.mode.zoom_pct); st == .Ok {
			v.overview_pos = p
		}
	}
	_ = layout.camera_retarget(&v.camera, layout.pos_from_u64(snap1.camera_x))
	return res
}

// view_measure records a new viewport and height. The first measurement jumps
// the spring to the reducer camera; later changes refocus at the new width and
// retarget.
view_measure :: proc(v: ^View, viewport: u64, height: f64) {
	changed := !v.measured || v.viewport != viewport
	first := !v.measured
	v.viewport = viewport
	v.height = height
	v.measured = true
	if !changed {
		return
	}
	snap, ok := strip.snapshot(&v.s)
	if !ok || snap.columns == 0 {
		return
	}
	view_dispatch(v, strip.cmd_focus_column(snap.focus_column))
	if first {
		snap2, _ := strip.snapshot(&v.s)
		_ = layout.camera_set_position(&v.camera, layout.pos_from_u64(snap2.camera_x))
	}
}

// view_frame steps the spring by dt seconds, advances the transition clock and
// draws. The spring and clock are committed only when the frame succeeds, so a
// failed frame can be retried without losing time.
view_frame :: proc(v: ^View, dt: f64) -> layout.Frame_Result {
	cam := v.camera
	if st := layout.camera_step(&cam, dt); st != .Ok {
		return layout.Frame_Result{status = st}
	}
	dt_ms := max(dt, 0) * 1000
	fi := layout.Frame_Input {
		viewport       = v.viewport,
		height         = v.height,
		camera         = cam,
		overview       = v.overview_pos,
		overscan       = v.overscan,
		weights        = v.weights[:],
		layout_changed = v.layout_changed,
		elapsed_ms     = v.elapsed_ms + dt_ms,
	}
	res := layout.frame(&v.l, &v.s, fi)
	if res.status != .Ok {
		return res
	}
	v.camera = cam
	v.layout_changed = false
	if len(res.transitions) == 0 {
		v.elapsed_ms = 0
	} else {
		v.elapsed_ms = res.elapsed_ms
	}
	return res
}

// view_wheel routes a wheel event. Returns false when the axis is absent or
// the event is rejected.
view_wheel :: proc(v: ^View, dx, dy: f64, shift, lines, inverted: bool) -> bool {
	snap, ok := strip.snapshot(&v.s)
	if !ok {
		return false
	}
	wr, st := layout.wheel_axis(snap.mode.kind, dx, dy, shift, lines, inverted)
	if st != .Ok || !wr.has {
		return false
	}
	switch snap.mode.kind {
	case .Normal:
		pos, pok := layout.camera_position(v.camera)
		if !pok {
			return false
		}
		total := strip.strip_width(&v.s, v.viewport)
		np, nst := layout.wheel_scroll_normal(pos, wr.delta, total, v.viewport)
		if nst != .Ok {
			return false
		}
		return layout.camera_set_position(&v.camera, np) == .Ok
	case .Overview:
		np, nst := layout.overview_scroll(&v.s, v.viewport, snap.mode.zoom_pct, v.overview_pos, wr.delta)
		if nst != .Ok {
			return false
		}
		v.overview_pos = np
		return true
	}
	return false
}

// view_commit_scroll commits a scroll at the visual position (or a projected
// rest position when given): a snap goes to the nearest column, a free commit
// sets the rounded camera.
view_commit_scroll :: proc(v: ^View, snap_to_column: bool, projected: Maybe(layout.Position)) -> bool {
	pos, pok := layout.camera_position(v.camera)
	if p, has := projected.?; has {
		pos = p
		pok = true
	}
	if !pok {
		return false
	}
	if snap_to_column {
		idx, st := layout.snap_target(&v.s, v.viewport, pos)
		if st != .Ok {
			return false
		}
		return view_dispatch(v, strip.cmd_focus_column(idx)).status == .Ok
	}
	return view_dispatch(v, strip.cmd_set_camera_x(layout.free_commit_camera(pos))).status == .Ok
}

// view_exit_overview leaves overview by clicking column i: both commands are
// applied separately at the normal viewport, then the spring starts at the
// captured overview position and retargets to the final camera.
view_exit_overview :: proc(v: ^View, i: u64) -> bool {
	plan, st := layout.overview_exit(&v.s, v.viewport, v.overview_pos, i)
	if st != .Ok {
		return false
	}
	if view_dispatch(v, plan.toggle).status != .Ok {
		return false
	}
	if view_dispatch(v, plan.focus_cmd).status != .Ok {
		return false
	}
	snap, _ := strip.snapshot(&v.s)
	if layout.camera_set_position(&v.camera, plan.start) != .Ok {
		return false
	}
	return layout.camera_retarget(&v.camera, layout.pos_from_u64(snap.camera_x)) == .Ok
}

// view_drag_divider moves divider k of column c by dy and stores the two new
// weights. Allocation-free.
view_drag_divider :: proc(v: ^View, c: u64, k: int, dy: f64) -> layout.Status {
	n, cst := column_weights(v, c)
	if cst != .Ok {
		return cst
	}
	st := layout.drag_divider(v.col_w[:n], k, dy, max(0, v.height - layout.HEADER_H), v.col_out[:n], layout.layout_stack_work(&v.l))
	if st != .Ok {
		return st
	}
	for j in 0 ..< n {
		id, _ := strip.pane_at(&v.s, c, u64(j))
		set_weight(v, id, v.col_out[j])
	}
	return .Ok
}
