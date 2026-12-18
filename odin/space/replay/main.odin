package main

// Real Odin replay of odin/space/scene.qnt ITF traces through the public
// space API. Only op/id/arg are decoded as inputs; status and every State
// field are read back from a fresh Scene (capacity 2 planes, 1 link,
// default camera, 800x600 viewport) via public queries and compared.
// Malformed, empty or divergent traces are rejected with trace/step/field.

import "core:fmt"
import "core:mem"
import "core:os"
import space ".."
import q "../../../vendor/raven/quint-odin"

VARS := []string{"st", "op", "id", "arg", "status"}
ST_FIELDS := []string{"issued", "a", "b", "va", "vb", "focus", "owner", "pointer", "link"}

St_Exp :: struct {
	issued:  u64,
	a:       u64,
	b:       u64,
	va:      bool,
	vb:      bool,
	focus:   u64,
	owner:   u64,
	pointer: u64,
	link:    bool,
}

Action :: struct {
	op:  string,
	id:  i64,
	arg: i64,
}

Expected :: struct {
	op:     string,
	id:     i64,
	arg:    i64,
	status: string,
	st:     St_Exp,
}

Op :: enum u8 {
	Init,
	Add,
	Remove,
	Hide,
	Show,
	Focus,
	Blur,
	Down,
	Up,
	Cancel,
	Link,
	Unlink,
}

OP_NAMES := [Op]string {
	.Init = "init",
	.Add = "add",
	.Remove = "remove",
	.Hide = "hide",
	.Show = "show",
	.Focus = "focus",
	.Blur = "blur",
	.Down = "down",
	.Up = "up",
	.Cancel = "cancel",
	.Link = "link",
	.Unlink = "unlink",
}

op_from_name :: proc(name: string) -> (Op, bool) {
	for n, op in OP_NAMES {
		if n == name {
			return op, true
		}
	}
	return .Init, false
}

State :: struct {
	s:      space.Scene,
	ready:  bool,
	op:     Op,
	id:     i64,
	arg:    i64,
	status: space.Status,
}

decode_st :: proc(v: q.Value) -> (r: St_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	r.issued = q.expect_int(q.field_value(rec, "issued"), u64) or_return
	r.a = q.expect_int(q.field_value(rec, "a"), u64) or_return
	r.b = q.expect_int(q.field_value(rec, "b"), u64) or_return
	r.va = q.expect_bool(q.field_value(rec, "va")) or_return
	r.vb = q.expect_bool(q.field_value(rec, "vb")) or_return
	r.focus = q.expect_int(q.field_value(rec, "focus"), u64) or_return
	r.owner = q.expect_int(q.field_value(rec, "owner"), u64) or_return
	r.pointer = q.expect_int(q.field_value(rec, "pointer"), u64) or_return
	r.link = q.expect_bool(q.field_value(rec, "link")) or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	_ = a
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.id = q.expect_int(q.field_value(row, "id"), i64) or_return
	r.arg = q.expect_int(q.field_value(row, "arg"), i64) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	_ = a
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.id = q.expect_int(q.field_value(row, "id"), i64) or_return
	r.arg = q.expect_int(q.field_value(row, "arg"), i64) or_return
	r.status = q.expect_string(q.field_value(row, "status")) or_return
	r.st = decode_st(q.field_value(row, "st")) or_return
	return r, nil
}

default_plane :: proc() -> space.Plane {
	return space.Plane {
		centre = {},
		orientation = {0, 0, 0, 1},
		width = 20,
		height = 20,
		scale = 1,
		visible = true,
		billboard = true,
	}
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || st.ready || a.id != 0 || a.arg != 0 {
		return false
	}
	vp := space.Viewport{width = 800, height = 600}
	if space.init(&st.s, context.allocator, 2, 1, space.default_camera(), vp) != .Ok {
		return false
	}
	st.ready = true
	st.op = .Init
	st.id = a.id
	st.arg = a.arg
	st.status = .Ok
	return true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	op, known := op_from_name(a.op)
	if !known || op == .Init {
		return false
	}
	if a.id < 0 || a.arg < 0 {
		return false
	}
	// Validate unused fields per operation (design.md): add, blur, cancel
	// and unlink carry neither id nor arg; remove, hide, show and focus
	// carry only id; up carries only arg (the pointer). Down and link use
	// both fields. A non-zero unused field rejects the action.
	if op == .Add || op == .Blur || op == .Cancel || op == .Unlink {
		if a.id != 0 || a.arg != 0 {
			return false
		}
	} else if op == .Remove || op == .Hide || op == .Show || op == .Focus {
		if a.arg != 0 {
			return false
		}
	} else if op == .Up {
		if a.id != 0 {
			return false
		}
	}
	st.op = op
	st.id = a.id
	st.arg = a.arg
	h := space.Handle(u64(a.id))
	p := u64(a.arg)
	switch op {
	case .Init:
		return false
	case .Add:
		_, st.status = space.add(&st.s, default_plane())
	case .Remove:
		st.status = space.remove(&st.s, h)
	case .Hide:
		st.status = space.set_visible(&st.s, h, false)
	case .Show:
		st.status = space.set_visible(&st.s, h, true)
	case .Focus:
		st.status = space.focus(&st.s, h)
	case .Blur:
		st.status = space.blur(&st.s)
	case .Down:
		st.status = space.down(&st.s, h, p)
	case .Up:
		st.status = space.up(&st.s, p)
	case .Cancel:
		st.status = space.cancel(&st.s)
	case .Link:
		conn := space.Connector {
			id = 1,
			from = space.element_anchor(h),
			to = space.element_anchor(space.Handle(u64(a.arg))),
			kind = .Straight,
			stroke_width = 1,
			color = {1, 1, 1, 1},
		}
		st.status = space.set_connectors(&st.s, []space.Connector{conn})
	case .Unlink:
		st.status = space.set_connectors(&st.s, nil)
	}
	return true
}

status_name :: proc(s: space.Status) -> string {
	switch s {
	case .Ok:
		return "ok"
	case .Full:
		return "full"
	case .Stale:
		return "stale"
	case .Hidden:
		return "hidden"
	case .Busy:
		return "busy"
	case .Wrong_Pointer:
		return "wrongPointer"
	case .Invalid:
		return "invalid"
	case .Duplicate:
		return "duplicate"
	case .Exhausted:
		return "exhausted"
	case .Out_Of_Memory:
		return "outOfMemory"
	case .Miss:
		return "miss"
	}
	return "?"
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, OP_NAMES[st.op]) && ok
	ok = q.check_field(diffs, "id", e.id, st.id) && ok
	ok = q.check_field(diffs, "arg", e.arg, st.arg) && ok
	ok = q.check_field(diffs, "status", e.status, status_name(st.status)) && ok
	s := &st.s
	ok = q.check_field(diffs, "st.issued", e.st.issued, space.issued_of(s)) && ok
	ha, pa, has_a := space.slot_at(s, 0)
	hb, pb, has_b := space.slot_at(s, 1)
	actual_a: u64 = u64(ha) if has_a else 0
	actual_b: u64 = u64(hb) if has_b else 0
	ok = q.check_field(diffs, "st.a", e.st.a, actual_a) && ok
	ok = q.check_field(diffs, "st.b", e.st.b, actual_b) && ok
	ok = q.check_field(diffs, "st.va", e.st.va, has_a && pa.visible) && ok
	ok = q.check_field(diffs, "st.vb", e.st.vb, has_b && pb.visible) && ok
	inter := space.interaction_of(s)
	ok = q.check_field(diffs, "st.focus", e.st.focus, u64(inter.focus)) && ok
	ok = q.check_field(diffs, "st.owner", e.st.owner, u64(inter.owner)) && ok
	ok = q.check_field(diffs, "st.pointer", e.st.pointer, inter.pointer) && ok
	has_link := space.connector_count(s) > 0
	ok = q.check_field(diffs, "st.link", e.st.link, has_link) && ok
	if has_link {
		conn, cok := space.connector_at(s, 0)
		ok = q.check_field(diffs, "st.link_present", true, cok) && ok
		if cok {
			// Verify the actual stored endpoints through public queries.
			ok = q.check_field(diffs, "st.link_id", u64(1), conn.id) && ok
			ok = q.check_field(diffs, "st.link_from", e.st.a, u64(conn.from.handle)) && ok
			ok = q.check_field(diffs, "st.link_to", e.st.b, u64(conn.to.handle)) && ok
		}
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	if st.ready {
		space.destroy(&st.s)
	}
	st^ = {}
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", os.args[0])
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)

	driver := q.Driver(State, Expected, Action) {
		name = "space",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
	passed := 0
	code := 0
	for path in os.args[1:] {
		f: q.Failure
		if q.replay_file(driver, path, &f) {
			passed += 1
			continue
		}
		q.print_failure(f, os.args[0])
		q.destroy_failure(&f)
		code = 1
		break
	}
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		os.exit(3)
	}
	if code == 0 {
		fmt.printfln("Replayed %d traces", passed)
	}
	os.exit(code)
}
