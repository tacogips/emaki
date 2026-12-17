package main

import "core:fmt"
import "core:mem"
import "core:os"
import w ".."
import ui "../../gekko/ui"
import q "../../../vendor/raven/quint-odin"

// Fixed bounds are part of the model. Reject oversized traces rather than
// truncating them or retaining a slice into a previous ITF step.

Rect :: struct {
	l: int,
	t: int,
	r: int,
	b: int,
}

read_rect :: proc(v: q.Value) -> (x: Rect, err: q.Decode_Error) {
	r := q.expect_record(v) or_return
	q.require_exact_fields(r, {"l", "t", "r", "b"}) or_return
	x.l = q.expect_int(q.field_value(r, "l"), int) or_return
	x.t = q.expect_int(q.field_value(r, "t"), int) or_return
	x.r = q.expect_int(q.field_value(r, "r"), int) or_return
	x.b = q.expect_int(q.field_value(r, "b"), int) or_return
	return
}

Item :: struct {
	id: int,
	actionId: int,
	disabled: bool,
	selected: bool,
	advance: int,
	height: int,
}

read_item :: proc(v: q.Value) -> (x: Item, err: q.Decode_Error) {
	r := q.expect_record(v) or_return
	q.require_exact_fields(r, {"id", "actionId", "disabled", "selected", "advance", "height"}) or_return
	x.id = q.expect_int(q.field_value(r, "id"), int) or_return
	x.actionId = q.expect_int(q.field_value(r, "actionId"), int) or_return
	x.disabled = q.expect_bool(q.field_value(r, "disabled")) or_return
	x.selected = q.expect_bool(q.field_value(r, "selected")) or_return
	x.advance = q.expect_int(q.field_value(r, "advance"), int) or_return
	x.height = q.expect_int(q.field_value(r, "height"), int) or_return
	return
}

Action :: struct {
	name: string,
	x: int,
	y: int,
	xt: string,
	yt: string,
	scale: int,
	clip: Rect,
	items: Items,
}

read_action :: proc(v: q.Value) -> (x: Action, err: q.Decode_Error) {
	r := q.expect_record(v) or_return
	q.require_exact_fields(r, {"name", "x", "y", "xt", "yt", "scale", "clip", "items"}) or_return
	x.name = q.expect_string(q.field_value(r, "name")) or_return
	x.x = q.expect_int(q.field_value(r, "x"), int) or_return
	x.y = q.expect_int(q.field_value(r, "y"), int) or_return
	x.xt = q.expect_string(q.field_value(r, "xt")) or_return
	x.yt = q.expect_string(q.field_value(r, "yt")) or_return
	x.scale = q.expect_int(q.field_value(r, "scale"), int) or_return
	x.clip = read_rect(q.field_value(r, "clip")) or_return
	x.items = read_items(q.field_value(r, "items")) or_return
	return
}

Box :: struct {
	id: int,
	actionId: int,
	disabled: bool,
	selected: bool,
	rect: Rect,
	bounds: Rect,
	visible: bool,
}

read_box :: proc(v: q.Value) -> (x: Box, err: q.Decode_Error) {
	r := q.expect_record(v) or_return
	q.require_exact_fields(r, {"id", "actionId", "disabled", "selected", "rect", "bounds", "visible"}) or_return
	x.id = q.expect_int(q.field_value(r, "id"), int) or_return
	x.actionId = q.expect_int(q.field_value(r, "actionId"), int) or_return
	x.disabled = q.expect_bool(q.field_value(r, "disabled")) or_return
	x.selected = q.expect_bool(q.field_value(r, "selected")) or_return
	x.rect = read_rect(q.field_value(r, "rect")) or_return
	x.bounds = read_rect(q.field_value(r, "bounds")) or_return
	x.visible = q.expect_bool(q.field_value(r, "visible")) or_return
	return
}

Effect :: struct {
	kind: string,
	id: int,
	positional: bool,
	x: int,
	y: int,
}

read_effect :: proc(v: q.Value) -> (x: Effect, err: q.Decode_Error) {
	r := q.expect_record(v) or_return
	q.require_exact_fields(r, {"kind", "id", "positional", "x", "y"}) or_return
	x.kind = q.expect_string(q.field_value(r, "kind")) or_return
	x.id = q.expect_int(q.field_value(r, "id"), int) or_return
	x.positional = q.expect_bool(q.field_value(r, "positional")) or_return
	x.x = q.expect_int(q.field_value(r, "x"), int) or_return
	x.y = q.expect_int(q.field_value(r, "y"), int) or_return
	return
}

Result :: struct {
	err: string,
	changed: bool,
	effects: Effects,
	follow: Effects,
	fired: bool,
	owner: int,
	value: int,
	serial: int,
	generation: int,
}

read_result :: proc(v: q.Value) -> (x: Result, err: q.Decode_Error) {
	r := q.expect_record(v) or_return
	q.require_exact_fields(r, {"err", "changed", "effects", "follow", "fired", "owner", "value", "serial", "generation"}) or_return
	x.err = q.expect_string(q.field_value(r, "err")) or_return
	x.changed = q.expect_bool(q.field_value(r, "changed")) or_return
	x.effects = read_effects(q.field_value(r, "effects")) or_return
	x.follow = read_effects(q.field_value(r, "follow")) or_return
	x.fired = q.expect_bool(q.field_value(r, "fired")) or_return
	x.owner = q.expect_int(q.field_value(r, "owner"), int) or_return
	x.value = q.expect_int(q.field_value(r, "value"), int) or_return
	x.serial = q.expect_int(q.field_value(r, "serial"), int) or_return
	x.generation = q.expect_int(q.field_value(r, "generation"), int) or_return
	return
}

Snapshot :: struct {
	live: Boxes,
	scratch: Boxes,
	generation: int,
	staged: bool,
	active: bool,
	closed: bool,
	focus: int,
	capture: int,
	armed: int,
	armedAction: int,
	hasPointer: bool,
	px: int,
	py: int,
	hot: int,
	pressed: int,
	intent: bool,
	live_owner: int,
	staged_open: int,
	live_buffers: int,
	acquired: int,
	released: int,
	issued: int,
	emitted: int,
	lastEmission: int,
	table: int,
	pending: int,
}

read_snapshot :: proc(v: q.Value) -> (x: Snapshot, err: q.Decode_Error) {
	r := q.expect_record(v) or_return
	q.require_exact_fields(r, {"live", "scratch", "generation", "staged", "active", "closed", "focus", "capture", "armed", "armedAction", "hasPointer", "px", "py", "hot", "pressed", "intent", "live_owner", "staged_open", "live_buffers", "acquired", "released", "issued", "emitted", "lastEmission", "table", "pending"}) or_return
	x.live = read_boxes(q.field_value(r, "live")) or_return
	x.scratch = read_boxes(q.field_value(r, "scratch")) or_return
	x.generation = q.expect_int(q.field_value(r, "generation"), int) or_return
	x.staged = q.expect_bool(q.field_value(r, "staged")) or_return
	x.active = q.expect_bool(q.field_value(r, "active")) or_return
	x.closed = q.expect_bool(q.field_value(r, "closed")) or_return
	x.focus = q.expect_int(q.field_value(r, "focus"), int) or_return
	x.capture = q.expect_int(q.field_value(r, "capture"), int) or_return
	x.armed = q.expect_int(q.field_value(r, "armed"), int) or_return
	x.armedAction = q.expect_int(q.field_value(r, "armedAction"), int) or_return
	x.hasPointer = q.expect_bool(q.field_value(r, "hasPointer")) or_return
	x.px = q.expect_int(q.field_value(r, "px"), int) or_return
	x.py = q.expect_int(q.field_value(r, "py"), int) or_return
	x.hot = q.expect_int(q.field_value(r, "hot"), int) or_return
	x.pressed = q.expect_int(q.field_value(r, "pressed"), int) or_return
	x.intent = q.expect_bool(q.field_value(r, "intent")) or_return
	x.live_owner = q.expect_int(q.field_value(r, "live_owner"), int) or_return
	x.staged_open = q.expect_int(q.field_value(r, "staged_open"), int) or_return
	x.live_buffers = q.expect_int(q.field_value(r, "live_buffers"), int) or_return
	x.acquired = q.expect_int(q.field_value(r, "acquired"), int) or_return
	x.released = q.expect_int(q.field_value(r, "released"), int) or_return
	x.issued = q.expect_int(q.field_value(r, "issued"), int) or_return
	x.emitted = q.expect_int(q.field_value(r, "emitted"), int) or_return
	x.lastEmission = q.expect_int(q.field_value(r, "lastEmission"), int) or_return
	x.table = q.expect_int(q.field_value(r, "table"), int) or_return
	x.pending = q.expect_int(q.field_value(r, "pending"), int) or_return
	return
}

Items :: struct { count: int, entries: [2]Item }

read_items :: proc(v: q.Value) -> (x: Items, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) > len(x.entries) {
		return {}, q.Decode_Fault{.Type_Mismatch, "too many Items", 0}
	}
	x.count = len(list)
	for value, i in list {
		x.entries[i] = read_item(value) or_return
	}
	return
}

Boxes :: struct { count: int, entries: [2]Box }

read_boxes :: proc(v: q.Value) -> (x: Boxes, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) > len(x.entries) {
		return {}, q.Decode_Fault{.Type_Mismatch, "too many Boxes", 0}
	}
	x.count = len(list)
	for value, i in list {
		x.entries[i] = read_box(value) or_return
	}
	return
}

Effects :: struct { count: int, entries: [3]Effect }

read_effects :: proc(v: q.Value) -> (x: Effects, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) > len(x.entries) {
		return {}, q.Decode_Fault{.Type_Mismatch, "too many Effects", 0}
	}
	x.count = len(list)
	for value, i in list {
		x.entries[i] = read_effect(value) or_return
	}
	return
}

Expected :: struct { idx: int, state: Snapshot, result: Result, audit: bool }

decode_action :: proc(row: q.Record, allocator: mem.Allocator) -> (a: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, {"idx", "op", "input", "s", "out", "audit"}) or_return
	a = read_action(q.field_value(row, "input")) or_return
	op := q.expect_string(q.field_value(row, "op")) or_return
	if op != a.name {
		return {}, q.Decode_Fault{.Type_Mismatch, "op disagrees with input", 0}
	}
	return
}

decode_expected :: proc(row: q.Record, allocator: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	e.idx = q.expect_int(q.field_value(row, "idx"), int) or_return
	e.state = read_snapshot(q.field_value(row, "s")) or_return
	e.result = read_result(q.field_value(row, "out")) or_return
	e.audit = q.expect_bool(q.field_value(row, "audit")) or_return
	return
}

State :: struct {
	host: w.State,
	tracker: mem.Tracking_Allocator,
	started: bool,
	idx, acquired, released, pending, table, issued, emitted, last: int,
	result: w.Result,
	err: w.Error,
}

traces, steps, activations: int

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.name != "init" || s.started { return false }
	mem.tracking_allocator_init(&s.tracker, context.allocator)
	s.started = true
	s.err = w.init(&s.host, mem.tracking_allocator(&s.tracker))
	s.acquired = 1
	traces += 1
	return s.err == .None
}

component :: proc(n: int, tag: string) -> (f32, bool) {
	switch tag {
	case "finite": return f32(n)/64, true
	case "nan": return 0h7fc00000, n == 0
	case "posInf": return 0h7f800000, n == 0
	case "negInf": return 0hff800000, n == 0
	}
	return 0, false
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.started { return false }
	s.idx += 1
	steps += 1
	s.result = {}
	switch a.name {
	case "stage":
		items: [2]w.Item
		metrics: [2]w.Metric
		n := a.items.count
		for i in 0..<n {
			it := a.items.entries[i]
			if it.id < 0 || it.actionId < 0 { return false }
			items[i] = {ui.ID(it.id), w.Action(it.actionId), "A" if i == 0 else "B", it.selected, it.disabled}
			metrics[i] = {f64(it.advance)/64, f64(it.height)/64}
		}
		c := a.clip
		rows := [?]w.Row{{{f64(a.x)/64, f64(a.y)/64},
			{f64(c.l)/64, f64(c.t)/64, f64(c.r)/64, f64(c.b)/64}, items[:n]}}
		s.err = w.stage(&s.host, {64,64}, a.scale, rows[:], metrics[:n])
		if s.err == .None {
			s.acquired += 1
			s.pending = s.acquired
		}
		return true
	case "discard":
		s.err = w.discard(&s.host)
		if s.err == .None {
			s.released += 1
			s.pending = 0
		}
		return true
	case "publish":
		s.result, s.err = w.publish(&s.host)
		if s.err == .None {
			if s.table != 0 { s.released += 1 }
			s.table, s.pending = s.pending, 0
		}
	case "close":
		before := w.inspect(&s.host)
		s.result, s.err = w.close(&s.host)
		if before.initialized {
			s.released += 1 + int(before.staged) + int(before.generation != 0)
			s.table, s.pending = 0, 0
		}
	case:
		kind: w.Kind
		switch a.name {
		case "Down": kind = .Down
		case "Up": kind = .Up
		case "Move": kind = .Move
		case "Leave": kind = .Leave
		case "Cancel": kind = .Cancel
		case "Activate": kind = .Activate
		case "Deactivate": kind = .Deactivate
		case: return false
		}
		x, x_ok := component(a.x, a.xt)
		y, y_ok := component(a.y, a.yt)
		if !x_ok || !y_ok { return false }
		calls := s.tracker.total_allocation_count
		s.result, s.err = w.event(&s.host, {kind, {x,y}})
		if calls != s.tracker.total_allocation_count { return false }
		for fx in s.result.effects.items[:s.result.effects.count] {
			if fx.kind == .Down { s.issued += 1 }
		}
		if s.result.activated {
			s.emitted += 1
			s.last = s.issued
			activations += 1
		}
	}
	return s.result.generation == w.inspect(&s.host).generation
}

ticks :: proc(v: f32) -> int {
	n := int(v*64)
	assert(f32(n)/64 == v)
	return n
}

boxes :: proc(host: ^w.State, staged: bool) -> (xs: Boxes) {
	xs.count = w.staged_box_count(host) if staged else w.box_count(host)
	if xs.count > len(xs.entries) { return }
	for i in 0..<xs.count {
		b: w.Box
		ok: bool
		if staged { b, ok = w.staged_box(host, i) } else { b, ok = w.box(host, i) }
		assert(ok)
		r, c := b.rect, b.bounds
		xs.entries[i] = {int(b.id), int(b.action), b.disabled, b.selected,
			{ticks(r.left), ticks(r.top), ticks(r.left+r.width), ticks(r.top+r.height)},
			{ticks(c.x0), ticks(c.y0), ticks(c.x1), ticks(c.y1)}, b.visible}
	}
	return
}

effects :: proc(fx: ui.Effects) -> (xs: Effects) {
	xs.count = int(fx.count)
	for i in 0..<xs.count {
		e := fx.items[i]
		xs.entries[i] = {fmt.tprintf("%v", e.kind), int(e.id), e.positional, ticks(e.point[0]), ticks(e.point[1])}
	}
	return
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	v := w.inspect(&s.host)
	actual := Snapshot{
		boxes(&s.host, false), boxes(&s.host, true), int(v.generation), v.staged, v.active, v.closed,
		int(v.focus), int(v.capture), int(v.armed), int(v.armed_action), v.has_pointer,
		ticks(v.pointer[0]), ticks(v.pointer[1]), int(v.hot), int(v.pressed), v.pointer_intent,
		int(v.initialized), int(v.staged), int(v.initialized && v.generation > 0) + int(v.staged),
		s.acquired, s.released, s.issued, s.emitted, s.last, s.table, s.pending,
	}
	r := s.result
	result := Result{fmt.tprintf("%v", s.err), r.changed, effects(r.effects), effects(r.follow_up),
		r.activated, int(r.activation.id), int(r.activation.action), s.last if r.activated else 0, int(r.activation.generation)}
	q.check_field(diffs, "idx", e.idx, s.idx)
	q.check_field(diffs, "audit", e.audit, true)
	q.check_field(diffs, "Snapshot.live", e.state.live, actual.live)
	q.check_field(diffs, "Snapshot.scratch", e.state.scratch, actual.scratch)
	q.check_field(diffs, "Snapshot.generation", e.state.generation, actual.generation)
	q.check_field(diffs, "Snapshot.staged", e.state.staged, actual.staged)
	q.check_field(diffs, "Snapshot.active", e.state.active, actual.active)
	q.check_field(diffs, "Snapshot.closed", e.state.closed, actual.closed)
	q.check_field(diffs, "Snapshot.focus", e.state.focus, actual.focus)
	q.check_field(diffs, "Snapshot.capture", e.state.capture, actual.capture)
	q.check_field(diffs, "Snapshot.armed", e.state.armed, actual.armed)
	q.check_field(diffs, "Snapshot.armedAction", e.state.armedAction, actual.armedAction)
	q.check_field(diffs, "Snapshot.hasPointer", e.state.hasPointer, actual.hasPointer)
	q.check_field(diffs, "Snapshot.px", e.state.px, actual.px)
	q.check_field(diffs, "Snapshot.py", e.state.py, actual.py)
	q.check_field(diffs, "Snapshot.hot", e.state.hot, actual.hot)
	q.check_field(diffs, "Snapshot.pressed", e.state.pressed, actual.pressed)
	q.check_field(diffs, "Snapshot.intent", e.state.intent, actual.intent)
	q.check_field(diffs, "Snapshot.live_owner", e.state.live_owner, actual.live_owner)
	q.check_field(diffs, "Snapshot.staged_open", e.state.staged_open, actual.staged_open)
	q.check_field(diffs, "Snapshot.live_buffers", e.state.live_buffers, actual.live_buffers)
	q.check_field(diffs, "Snapshot.acquired", e.state.acquired, actual.acquired)
	q.check_field(diffs, "Snapshot.released", e.state.released, actual.released)
	q.check_field(diffs, "Snapshot.issued", e.state.issued, actual.issued)
	q.check_field(diffs, "Snapshot.emitted", e.state.emitted, actual.emitted)
	q.check_field(diffs, "Snapshot.lastEmission", e.state.lastEmission, actual.lastEmission)
	q.check_field(diffs, "Snapshot.table", e.state.table, actual.table)
	q.check_field(diffs, "Snapshot.pending", e.state.pending, actual.pending)
	q.check_field(diffs, "Result.err", e.result.err, result.err)
	q.check_field(diffs, "Result.changed", e.result.changed, result.changed)
	q.check_field(diffs, "Result.effects", e.result.effects, result.effects)
	q.check_field(diffs, "Result.follow", e.result.follow, result.follow)
	q.check_field(diffs, "Result.fired", e.result.fired, result.fired)
	q.check_field(diffs, "Result.owner", e.result.owner, result.owner)
	q.check_field(diffs, "Result.value", e.result.value, result.value)
	q.check_field(diffs, "Result.serial", e.result.serial, result.serial)
	q.check_field(diffs, "Result.generation", e.result.generation, result.generation)
	if v.closed { q.check_field(diffs, "blocks", 0, len(s.tracker.allocation_map)) }
	q.check_field(diffs, "bad frees", 0, len(s.tracker.bad_free_array))
	return len(diffs^) == 0
}

cleanup :: proc(s: ^State) {
	if !s.started { return }
	_, _ = w.close(&s.host)
	assert(len(s.tracker.allocation_map) == 0 && len(s.tracker.bad_free_array) == 0)
	mem.tracking_allocator_destroy(&s.tracker)
}

action_name :: proc(a: Action) -> string { return a.name }

main :: proc() {
	driver := q.Driver(State, Expected, Action){
		name = "widgets", decode_action = decode_action, decode_expected = decode_expected,
		apply_init = apply_init, apply_step = apply_step, action_name = action_name,
		compare = compare, cleanup = cleanup,
	}
	code := q.run_cli(driver)
	fmt.printf("widgets traces=%d steps=%d activations=%d\n", traces, steps, activations)
	os.exit(code)
}
