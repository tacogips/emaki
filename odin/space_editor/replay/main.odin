package main

// Real Odin replay of odin/space_editor/editor.qnt ITF traces through the
// public space_editor API. Only op/id/arg are decoded as inputs; status and
// every st field are read back from a fresh host (two visible editable
// 200x100 billboards at (-150,0,0) and (150,0,0), unit scale, zero insets,
// capacity 2 planes / 0 links, Helvetica 16/20, orthographic 800x600 at
// origin, distance 300, FOV 90, near 10, far 100000) via public queries
// and compared, including real committed left/right strings, epoch,
// issued, right serial, scene interaction, unique panel focus/drag state
// and the actual marked owner. Malformed, empty or divergent traces are
// rejected with trace/step/field.

import "core:fmt"
import "core:mem"
import "core:os"
import se ".."
import space "../../space"
import re "../../rich_editor"
import rc "../../rich_commands"
import typography "../../typography"
import q "../../../vendor/raven/quint-odin"

VARS := []string{"st", "op", "id", "arg", "status"}
ST_FIELDS := []string{"epoch", "issued", "child", "focus", "owner", "pointer", "marked", "left", "right"}

St_Exp :: struct {
	epoch:   u64,
	issued:  u64,
	child:   u64,
	focus:   u64,
	owner:   u64,
	pointer: u64,
	marked:  u64,
	left:    string,
	right:   string,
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

State :: struct {
	h:           se.Host,
	ready:       bool,
	op:          string,
	id:          i64,
	arg:         i64,
	status:      se.Status,
	fixture:     se.Snapshot,
	has_fixture: bool,
}

decode_st :: proc(v: q.Value) -> (r: St_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	r.epoch = q.expect_int(q.field_value(rec, "epoch"), u64) or_return
	r.issued = q.expect_int(q.field_value(rec, "issued"), u64) or_return
	r.child = q.expect_int(q.field_value(rec, "child"), u64) or_return
	r.focus = q.expect_int(q.field_value(rec, "focus"), u64) or_return
	r.owner = q.expect_int(q.field_value(rec, "owner"), u64) or_return
	r.pointer = q.expect_int(q.field_value(rec, "pointer"), u64) or_return
	r.marked = q.expect_int(q.field_value(rec, "marked"), u64) or_return
	r.left = q.expect_string(q.field_value(rec, "left")) or_return
	r.right = q.expect_string(q.field_value(rec, "right")) or_return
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

make_style :: proc() -> (re.Style, bool) {
	font, fst := typography.named_font("Helvetica")
	if fst != .Ok {
		return {}, false
	}
	return re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}, true
}

fixture_plane :: proc(x: f64) -> space.Plane {
	return space.Plane{centre = {x, 0, 0}, orientation = {0, 0, 0, 1}, width = 200, height = 100, scale = 1, visible = true, billboard = true}
}

fixture_camera :: proc() -> space.Camera {
	return space.Camera{projection = .Orthographic, target = {}, distance = 300, fov_deg = 90, near = 10, far = 100000}
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || st.ready || a.id != 0 || a.arg != 0 {
		return false
	}
	style, sok := make_style()
	if !sok {
		return false
	}
	vp := space.Viewport{width = 800, height = 600}
	if se.init(&st.h, context.allocator, se.Capacities{planes = 2, links = 0, spans = 4}, fixture_camera(), vp, style) != .Ok {
		return false
	}
	body := se.Body{units = 1}
	if _, ast := se.add(&st.h, fixture_plane(-150), body, "a", false); ast != .Ok {
		se.close(&st.h)
		return false
	}
	if _, ast := se.add(&st.h, fixture_plane(150), body, "a", false); ast != .Ok {
		se.close(&st.h)
		return false
	}
	snap, sst := se.save(&st.h, context.allocator)
	if sst != .Ok {
		se.close(&st.h)
		return false
	}
	st.fixture = snap
	st.has_fixture = true
	st.ready = true
	st.op = "init"
	st.id = a.id
	st.arg = a.arg
	st.status = .Ok
	return true
}

known_op :: proc(op: string) -> bool {
	switch op {
	case "add", "remove", "focus", "blur", "down", "up", "cancel", "mark", "commit", "restore", "badRestore":
		return true
	}
	return false
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	if !known_op(a.op) || a.id < 0 || a.arg < 0 {
		return false
	}
	switch a.op {
	case "add", "blur", "cancel", "restore", "badRestore":
		if a.id != 0 || a.arg != 0 {
			return false
		}
	case "remove", "focus", "mark", "commit":
		if a.arg != 0 {
			return false
		}
	case "up":
		if a.id != 0 {
			return false
		}
	case "down":
		if a.id != 1 && a.id != 2 {
			return false
		}
		if a.arg != 1 && a.arg != 2 {
			return false
		}
	}
	st.op = a.op
	st.id = a.id
	st.arg = a.arg
	st.status = .Ok
	epoch, _ := se.current_epoch(&st.h)
	key := se.Key{epoch = epoch, serial = u64(a.id)}
	body := se.Body{units = 1}
	switch a.op {
	case "add":
		_, st.status = se.add(&st.h, fixture_plane(150), body, "a", false)
	case "remove":
		st.status = se.remove(&st.h, key)
	case "focus":
		st.status = se.focus(&st.h, key)
	case "blur":
		st.status = se.blur(&st.h)
	case "down":
		client := space.Vec2{255, 260} if a.id == 1 else space.Vec2{555, 260}
		st.status = se.down(&st.h, client, u64(a.arg))
	case "up":
		st.status = se.up(&st.h, u64(a.arg))
	case "cancel":
		st.status = se.cancel(&st.h)
	case "mark":
		st.status = se.input(&st.h, key, re.Event{kind = .Mark, text = "m", target = rc.Optional_Range{true, rc.UTF16_Range{0, 1}}})
	case "commit":
		st.status = se.input(&st.h, key, re.Event{kind = .Commit, text = "x", target = rc.Optional_Range{true, rc.UTF16_Range{0, 1}}})
	case "restore":
		st.status = se.load(&st.h, &st.fixture)
	case "badRestore":
		bad := st.fixture
		bad.version = 99
		st.status = se.load(&st.h, &bad)
	}
	return true
}

status_name :: proc(s: se.Status) -> string {
	switch s {
	case .Ok:
		return "ok"
	case .Closed:
		return "closed"
	case .Busy:
		return "busy"
	case .Invalid:
		return "invalid"
	case .Stale:
		return "stale"
	case .Hidden:
		return "hidden"
	case .Stale_Frame:
		return "staleFrame"
	case .Unfocused:
		return "unfocused"
	case .Read_Only:
		return "readOnly"
	case .Wrong_Pointer:
		return "wrongPointer"
	case .Miss:
		return "miss"
	case .Duplicate:
		return "duplicate"
	case .Full:
		return "full"
	case .Exhausted:
		return "exhausted"
	case .Out_Of_Memory:
		return "outOfMemory"
	case .Panel_Error:
		return "panelError"
	}
	return "?"
}

right_serial :: proc(st: ^State) -> u64 {
	buf: [4]se.Key
	n, nst := se.enumerate(&st.h, buf[:])
	if nst != .Ok {
		return 0
	}
	for i in 0 ..< n {
		if buf[i].serial == 1 {
			continue
		}
		plane, gst := se.get_plane(&st.h, buf[i])
		if gst == .Ok && plane.centre.x == 150 {
			return buf[i].serial
		}
	}
	return 0
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, st.op) && ok
	ok = q.check_field(diffs, "id", e.id, st.id) && ok
	ok = q.check_field(diffs, "arg", e.arg, st.arg) && ok
	ok = q.check_field(diffs, "status", e.status, status_name(st.status)) && ok
	// Every public query below must answer Ok for the live fixture;
	// a discarded error status would let a dead host compare equal.
	epoch, epoch_st := se.current_epoch(&st.h)
	ok = q.check_field(diffs, "st.query.epoch", "ok", status_name(epoch_st)) && ok
	issued_v, issued_st := se.issued(&st.h)
	ok = q.check_field(diffs, "st.query.issued", "ok", status_name(issued_st)) && ok
	child := right_serial(st)
	inter, inter_st := se.interaction(&st.h)
	ok = q.check_field(diffs, "st.query.interaction", "ok", status_name(inter_st)) && ok
	marked: u64 = 0
	marked_n: u64 = 0
	panel_focus: u64 = 0
	panel_focus_n: u64 = 0
	panel_drag: u64 = 0
	panel_drag_n: u64 = 0
	left_text := ""
	right_text := ""
	// Walk every live panel: unique focused/dragging/marked owners,
	// each query status Ok, and active text "m" exactly while that
	// panel holds the marked preview (committed text otherwise).
	buf: [4]se.Key
	live_n, enum_st := se.enumerate(&st.h, buf[:])
	ok = q.check_field(diffs, "st.query.enumerate", "ok", status_name(enum_st)) && ok
	for i in 0 ..< live_n {
		key := buf[i]
		doc, dst := se.document(&st.h, key)
		ok = q.check_field(diffs, "st.query.document", "ok", status_name(dst)) && ok
		if dst != .Ok {
			continue
		}
		if doc.focused {
			panel_focus_n += 1
			panel_focus = key.serial
		}
		if doc.dragging {
			panel_drag_n += 1
			panel_drag = key.serial
		}
		if doc.marked.present {
			marked_n += 1
			marked = key.serial
			ok = q.check_field(diffs, "st.active", "m", doc.active) && ok
		} else {
			ok = q.check_field(diffs, "st.active", doc.committed, doc.active) && ok
		}
		if key.serial == 1 {
			left_text = doc.committed
		} else if key.serial == child {
			right_text = doc.committed
		}
	}
	// Dual owners must diverge, never silently overwrite each other.
	if marked_n > 1 {
		marked = max(u64)
	}
	if panel_focus_n > 1 {
		panel_focus = max(u64)
	}
	if panel_drag_n > 1 {
		panel_drag = max(u64)
	}
	ok = q.check_field(diffs, "st.panelFocus", e.st.focus, panel_focus) && ok
	ok = q.check_field(diffs, "st.panelDrag", e.st.owner, panel_drag) && ok
	ok = q.check_field(diffs, "st.epoch", e.st.epoch, epoch) && ok
	ok = q.check_field(diffs, "st.issued", e.st.issued, issued_v) && ok
	ok = q.check_field(diffs, "st.child", e.st.child, child) && ok
	ok = q.check_field(diffs, "st.focus", e.st.focus, inter.focus.serial) && ok
	ok = q.check_field(diffs, "st.owner", e.st.owner, inter.owner.serial) && ok
	ok = q.check_field(diffs, "st.pointer", e.st.pointer, inter.pointer) && ok
	ok = q.check_field(diffs, "st.marked", e.st.marked, marked) && ok
	ok = q.check_field(diffs, "st.left", e.st.left, left_text) && ok
	ok = q.check_field(diffs, "st.right", e.st.right, right_text) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	if st.has_fixture {
		se.snapshot_destroy(&st.fixture)
		st.has_fixture = false
	}
	if st.ready {
		se.close(&st.h)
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
		name = "space_editor",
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
