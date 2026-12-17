package widgets

import "base:runtime"
import ui "../gekko/ui"

// State is an owning handle. Its allocator must outlive it and a live handle
// must not be copied. A closed handle is terminal.
State :: struct { impl: ^State_Data, closed: bool, generation: u64 }
@(private)
State_Data :: struct { allocator: runtime.Allocator, window: ui.Window, staged: bool, staged_boxes, live_boxes: []Box, has_pointer: bool, pointer: ui.Point, hot, armed: ui.ID, armed_action: Action }

Snapshot :: struct {
	initialized, closed, staged, active, has_pointer, pointer_intent: bool,
	generation: u64,
	pointer: ui.Point,
	focus, capture, hot, armed, pressed: ui.ID,
	armed_action: Action,
}
Result :: struct {
	generation: u64,
	changed: bool,
	effects, follow_up: ui.Effects,
	activated: bool,
	activation: Activation,
}

init :: proc(s: ^State, allocator: runtime.Allocator) -> Error {
	if s == nil { return .Not_Initialized }
	if s.closed { return .Closed }
	if s.impl != nil { return .Already_Initialized }
	if allocator.procedure == nil { return .Invalid_Allocator }
	data, err := new(State_Data, allocator)
	if err != nil { return .Allocation }
	data.allocator = allocator
	ui.window_init(&data.window, allocator)
	s.impl = data
	return .None
}

inspect :: proc(s: ^State) -> Snapshot {
	if s == nil { return {} }
	if s.closed { return {closed = true, generation = s.generation} }
	if s.impl == nil { return {} }
	w := &s.impl.window
	return {initialized = true, staged = s.impl.staged, generation = s.generation, active = w.active,
		focus = w.focus, capture = w.capture, has_pointer = s.impl.has_pointer, pointer = s.impl.pointer,
		hot = s.impl.hot, armed = s.impl.armed, armed_action = s.impl.armed_action,
		pressed = s.impl.armed if s.impl.armed != 0 && s.impl.armed == w.capture && s.impl.armed == s.impl.hot else 0,
		pointer_intent = s.impl.hot != 0}
}

// Stage owns its copied boxes and an uncommitted Gekko builder. Neither the
// caller's rows nor metrics are retained after this call.
stage :: proc(s: ^State, viewport: [2]f64, scale: int, rows: []Row, metrics: []Metric) -> Error {
	if s == nil { return .Not_Initialized }
	if s.closed { return .Closed }
	if s.impl == nil { return .Not_Initialized }
	d := s.impl
	if d.staged { return .Already_Staged }
	if s.generation == max(u64) { return .Exhausted }
	if err := validate(viewport, scale, rows); err != .None { return err }
	if err := validate_layout(viewport, rows, metrics); err != .None { return err }
	count := len(metrics)
	if count > max(int) / size_of(Box) { return .Capacity }
	boxes: []Box
	if count > 0 {
		alloc_err: runtime.Allocator_Error
		boxes, alloc_err = make([]Box, count, d.allocator)
		if alloc_err != nil { return .Allocation }
	}
	keep := false
	defer if !keep { delete(boxes, d.allocator) }
	if err := build_boxes(viewport, scale, rows, metrics, boxes); err != .None { return err }
	if err := build_scene(d, viewport, boxes); err != .None {return err}
	d.staged_boxes = boxes
	d.staged = true
	keep = true
	return .None
}

@(private)
build_scene :: proc(d: ^State_Data, viewport: [2]f64, boxes: []Box) -> Error {
	keep := false
	frame_err := ui.begin_frame(&d.window, {0, 0, f32(viewport[0]), f32(viewport[1])})
	if frame_err != .None { return scene_error(frame_err) }
	defer if !keep { ui.abort_frame(&d.window) }
	for b in boxes {
		if !b.visible { continue }
		clip := ui.Rect{b.bounds.x0, b.bounds.y0, b.bounds.x1-b.bounds.x0, b.bounds.y1-b.bounds.y0}
		frame_err = ui.push_clip(&d.window, clip)
		if frame_err != .None { return scene_error(frame_err) }
		if b.disabled {
			frame_err = ui.add_blocker(&d.window, b.rect, .Ordinary, {})
		} else {
			frame_err = ui.add_target(&d.window, b.id, b.rect, .Ordinary, true, {})
		}
		if frame_err != .None { return scene_error(frame_err) }
		frame_err = ui.pop_clip(&d.window)
		if frame_err != .None { return scene_error(frame_err) }
	}
	keep = true
	return .None
}

@(private)
scene_error :: proc(err: ui.Frame_Error) -> Error {
	if err == .Allocation_Failed { return .Allocation }
	return .Scene
}

staged_box_count :: proc(s: ^State) -> int {
	if s == nil || s.impl == nil || !s.impl.staged { return 0 }
	return len(s.impl.staged_boxes)
}

staged_box :: proc(s: ^State, index: int) -> (Box, bool) {
	if index < 0 || index >= staged_box_count(s) { return {}, false }
	return s.impl.staged_boxes[index], true
}

box_count :: proc(s: ^State) -> int {
	if s == nil || s.impl == nil { return 0 }
	return len(s.impl.live_boxes)
}

box :: proc(s: ^State, index: int) -> (Box, bool) {
	if index < 0 || index >= box_count(s) { return {}, false }
	return s.impl.live_boxes[index], true
}

// Commit transfers the staged table only after Gekko accepts the scene.
// The old table stays alive until all commit effects have been delivered.
publish :: proc(s: ^State) -> (result: Result, err: Error) {
	if s == nil { return {}, .Not_Initialized }
	result.generation = s.generation
	if s.closed { return result, .Closed }
	if s.impl == nil { return result, .Not_Initialized }
	d := s.impl
	if !d.staged { return result, .Not_Staged }
	fx, frame_err := ui.commit_frame(&d.window)
	if frame_err != .None {
		delete(d.staged_boxes, d.allocator)
		d.staged_boxes = nil
		d.staged = false
		return result, scene_error(frame_err)
	}
	ui.deliver(&d.window, fx, close_sink, &result.effects)
	delete(d.live_boxes, d.allocator)
	d.live_boxes = d.staged_boxes
	if d.armed != 0 && d.window.capture != d.armed { d.armed = 0; d.armed_action = 0 }
	if d.armed != 0 {
		b, found := find_box(d.live_boxes, d.armed)
		if !found || b.action != d.armed_action {
			follow := ui.input_cancel(&d.window)
			ui.deliver(&d.window, follow, close_sink, &result.follow_up)
			d.armed = 0; d.armed_action = 0
		}
	}
	repick(d)
	d.staged_boxes = nil
	d.staged = false
	s.generation += 1
	result.generation = s.generation
	result.changed = true
	return result, .None
}

@(private)
find_box :: proc(boxes: []Box, id: ui.ID) -> (Box, bool) {
	for b in boxes { if b.id == id { return b, true } }
	return {}, false
}

@(private)
repick :: proc(d: ^State_Data) {
	d.hot = 0
	if !d.has_pointer || !d.window.active { return }
	pick := ui.window_pick(&d.window, d.pointer)
	if pick.kind == .Target && (d.window.capture == 0 || d.window.capture == pick.id) { d.hot = pick.id }
}

// Input is delivered synchronously; an arm is consumed by every release.
event :: proc(s: ^State, e: Event) -> (result: Result, err: Error) {
	if s == nil { return {}, .Not_Initialized }
	result.generation = s.generation
	if s.closed { return result, .Closed }
	if s.impl == nil { return result, .Not_Initialized }
	d := s.impl
	if d.staged { return result, .Busy }
	before := inspect(s)
	w := &d.window
	fx: ui.Effects
	release_arm: ui.ID
	release_action: Action
	release_eligible := false
	if !w.active && e.kind != .Activate && e.kind != .Deactivate { return result, .None }
	switch e.kind {
	case .Activate:
		ui.activate(w)
	case .Deactivate:
		if w.active { fx = ui.deactivate(w) }
		d.armed = 0; d.armed_action = 0; d.has_pointer = false; d.pointer = {}
	case .Leave:
		d.has_pointer = false; d.pointer = {}
	case .Cancel:
		fx = ui.input_cancel(w)
		d.armed = 0; d.armed_action = 0; d.has_pointer = false; d.pointer = {}
	case .Down:
		if w.capture != 0 || !ui.point_finite(e.point) { return result, .None }
		d.has_pointer = true; d.pointer = e.point
		fx = ui.input_down(w, e.point)
	case .Move:
		if !ui.point_finite(e.point) { return result, .None }
		d.has_pointer = true; d.pointer = e.point
		fx = ui.input_move(w, e.point)
	case .Up:
		if w.capture == 0 { return result, .None }
		arm, action := d.armed, d.armed_action
		release_arm, release_action = arm, action
		d.armed = 0; d.armed_action = 0
		if ui.point_finite(e.point) {
			d.has_pointer = true; d.pointer = e.point
			pick := ui.window_pick(w, e.point)
			b, found := find_box(d.live_boxes, arm)
			if arm != 0 && w.capture == arm && pick.kind == .Target && pick.id == arm && found && b.visible && !b.disabled && b.action == action {
				release_eligible = true
			}
		} else { d.has_pointer = false; d.pointer = {} }
		fx = ui.input_up(w, e.point)
	}
	ui.deliver(w, fx, close_sink, &result.effects)
	// Only effects delivered by Gekko may create a gesture arm.
	if e.kind == .Down {
		for effect in result.effects.items[:result.effects.count] {
			if effect.kind == .Down {
				b, found := find_box(d.live_boxes, effect.id)
				if found { d.armed = effect.id; d.armed_action = b.action }
			}
		}
	}
	// Activation is based on the effect actually delivered by Gekko, not just
	// the capture and pick observed before the input transition.
	if release_eligible {
		for effect in result.effects.items[:result.effects.count] {
			if effect.kind == .Up && effect.positional && effect.id == release_arm {
				result.activated = true
				result.activation = {s.generation, release_arm, release_action}
				break
			}
		}
	}
	repick(d)
	after := inspect(s)
	result.changed = before.active != after.active || before.focus != after.focus || before.capture != after.capture || before.armed != after.armed || before.hot != after.hot || before.pressed != after.pressed
	return result, .None
}

discard :: proc(s: ^State) -> Error {
	if s == nil { return .Not_Initialized }
	if s.closed { return .Closed }
	if s.impl == nil { return .Not_Initialized }
	d := s.impl
	if !d.staged { return .Not_Staged }
	ui.abort_frame(&d.window)
	delete(d.staged_boxes, d.allocator)
	d.staged_boxes = nil
	d.staged = false
	return .None
}

@(private)
close_sink :: proc(user: rawptr, w: ^ui.Window, e: ui.Effect) {
	fx := (^ui.Effects)(user)
	assert(fx.count < ui.EFFECTS_MAX)
	fx.items[fx.count] = e
	fx.count += 1
}

close :: proc(s: ^State) -> (result: Result, err: Error) {
	if s == nil { return {}, .Not_Initialized }
	result.generation = s.generation
	if s.closed || s.impl == nil { return result, .None }
	data := s.impl
	if data.staged { _ = discard(s) }
	ui.window_close(&data.window, close_sink, &result.effects)
	delete(data.live_boxes, data.allocator)
	allocator := data.allocator
	free(data, allocator)
	s.impl = nil
	s.closed = true
	result.changed = true
	return result, .None
}
