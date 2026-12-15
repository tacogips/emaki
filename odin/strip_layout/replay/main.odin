package main

// Real Odin replay of odin/strip_layout/layout.qnt ITF traces.
//
// Each step is decoded strictly (exact field sets, integer ranges) into an op
// name and its inputs. Only those drive execution: the replay builds a fresh
// emaki_strip.Strip and caller-owned buffers per step, calls the public
// emaki_strip_layout kernels, and records the actual output list and status.
// The expected `out` and `status` of the row are read separately and compared
// by `compare`; nothing expected is ever copied into the actual state and no
// witness steers execution. Strips and layouts are released on every exit
// path (success, rejection and mismatch), and q.run_cli runs everything under
// a tracking allocator.
//
// Compared per row: op, every input field (decode consistency), the output
// list (length and every element) and the status code.

import "core:math"
import "core:mem"
import "core:os"
import layout ".."
import strip "../../strip"
import q "../../../vendor/raven/quint-odin"

MAX_LIST :: 64

In_Exp :: struct {
	a, b:       []i64,
	x, y, z, w: i64,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:     string,
	inp:    In_Exp,
	out:    []i64,
	status: int,
}

VARS := []string{"op", "inp", "out", "status"}
IN_FIELDS := []string{"a", "b", "x", "y", "z", "w"}

decode_i64_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []i64, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(i64, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, i64) or_return
	}
	return out, nil
}

decode_in :: proc(v: q.Value, a: mem.Allocator) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.a = decode_i64_list(q.field_value(rec, "a"), a) or_return
	r.b = decode_i64_list(q.field_value(rec, "b"), a) or_return
	r.x = q.expect_int(q.field_value(rec, "x"), i64) or_return
	r.y = q.expect_int(q.field_value(rec, "y"), i64) or_return
	r.z = q.expect_int(q.field_value(rec, "z"), i64) or_return
	r.w = q.expect_int(q.field_value(rec, "w"), i64) or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp"), a) or_return
	// `out` and `status` are expected values: shape-checked on the action side
	// only so a malformed row is rejected, never read for execution.
	_ = decode_i64_list(q.field_value(row, "out"), a) or_return
	_ = q.expect_int(q.field_value(row, "status"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp"), a) or_return
	r.out = decode_i64_list(q.field_value(row, "out"), a) or_return
	r.status = q.expect_int(q.field_value(row, "status"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	ready:  bool,
	op:     string,
	inp:    In_Exp, // the decoded inputs that were dispatched (step-local slices)
	out:    [dynamic]i64,
	status: int,
}

OPS := []string{"stack", "drag", "join", "transition", "camera", "exit", "tiers", "snap", "wheel", "fail"}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || st.ready {
		return false
	}
	st.ready = true
	st.op = "init"
	st.inp = a.inp
	clear(&st.out)
	st.status = 0
	return true
}

// f2i converts an exactly integral finite float; anything else becomes a
// sentinel that can never equal a modeled value.
f2i :: proc(f: f64) -> i64 {
	if !layout.is_finite(f) || f != math.floor(f) || abs(f) > 1.0e15 {
		return min(i64)
	}
	return i64(f)
}

to_f64s :: proc(xs: []i64) -> []f64 {
	out := make([]f64, len(xs), context.temp_allocator)
	for x, i in xs {
		out[i] = f64(x)
	}
	return out
}

make_work :: proc(n: int) -> layout.Stack_Work {
	t := context.temp_allocator
	return layout.Stack_Work {
		keys = make([]u64, n, t),
		idx = make([]int, n, t),
		tmp = make([]int, n, t),
		norm = make([]f64, n, t),
		height = make([]f64, n, t),
	}
}

build_strip :: proc(s: ^strip.Strip, widths: []i64, vp: u64) -> bool {
	cfg := strip.Config {
		min_width = 1,
		gap       = 0,
		center    = .Never,
	}
	if strip.init(s, cfg, context.allocator) != .Ok {
		return false
	}
	for w, i in widths {
		if w < 0 {
			return false
		}
		r := strip.apply(s, strip.cmd_insert_column_after(u64(i + 1), strip.fixed_width(u64(w))), vp)
		if r.status != .Ok {
			return false
		}
	}
	if len(widths) > 0 {
		if r := strip.apply(s, strip.cmd_focus_column(0), vp); r.status != .Ok {
			return false
		}
	}
	return true
}

push :: proc(st: ^State, v: i64) {
	append(&st.out, v)
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	known := false
	for n in OPS {
		if n == a.op {
			known = true
		}
	}
	if !known {
		return false
	}
	in_ := a.inp
	if len(in_.a) > MAX_LIST || len(in_.b) > MAX_LIST {
		return false
	}
	st.op = a.op
	st.inp = in_
	clear(&st.out)
	st.status = 0

	switch a.op {
	case "stack":
		n := len(in_.a)
		w := to_f64s(in_.a)
		heights := make([]f64, n, context.temp_allocator)
		s := layout.stack_heights(w, f64(in_.x), heights, make_work(n))
		st.status = int(s)
		if s == .Ok {
			for h in heights {
				push(st, f2i(h))
			}
		}
	case "drag":
		n := len(in_.a)
		if in_.x < 0 || in_.x > i64(max(int)) {
			return false
		}
		w := to_f64s(in_.a)
		res := make([]f64, n, context.temp_allocator)
		s := layout.drag_divider(w, int(in_.x), f64(in_.y), f64(in_.z), res, make_work(n))
		st.status = int(s)
		if s == .Ok {
			for v in res {
				push(st, f2i(v))
			}
		}
	case "join":
		m, s := layout.join_weight(to_f64s(in_.a))
		st.status = int(s)
		if s == .Ok {
			push(st, f2i(m))
		}
	case "transition":
		if len(in_.a) != 4 || len(in_.b) != 4 || in_.a[0] < 0 || in_.a[2] < 0 || in_.b[0] < 0 || in_.b[2] < 0 {
			return false
		}
		from := layout.Rect {
			x = layout.pos_from_u64(u64(in_.a[0])),
			y = f64(in_.a[1]),
			w = layout.pos_from_u64(u64(in_.a[2])),
			h = f64(in_.a[3]),
		}
		to := layout.Rect {
			x = layout.pos_from_u64(u64(in_.b[0])),
			y = f64(in_.b[1]),
			w = layout.pos_from_u64(u64(in_.b[2])),
			h = f64(in_.b[3]),
		}
		r, s := layout.interpolate_rect(from, to, f64(in_.x) / layout.TRANSITION_MS)
		st.status = int(s)
		if s == .Ok {
			push(st, f2i(layout.pos_to_f64(r.x)))
			push(st, f2i(r.y))
			push(st, f2i(layout.pos_to_f64(r.w)))
			push(st, f2i(r.h))
		}
	case "camera":
		if len(in_.a) != 3 || in_.a[0] < 0 || in_.a[2] < 0 || in_.y < 0 {
			return false
		}
		c := layout.Camera {
			target   = layout.pos_from_u64(u64(in_.a[2])),
			offset   = f64(in_.a[0] - in_.a[2]),
			velocity = f64(in_.a[1]),
		}
		s: layout.Status
		switch in_.x {
		case 0:
			s = layout.camera_set_position(&c, layout.pos_from_u64(u64(in_.y)))
		case 1:
			s = layout.camera_retarget(&c, layout.pos_from_u64(u64(in_.y)))
		case 2:
			s = layout.camera_step(&c, 0)
		case:
			return false
		}
		st.status = int(s)
		if s == .Ok {
			p, _ := layout.camera_position(c)
			push(st, f2i(layout.pos_to_f64(p)))
			push(st, f2i(c.velocity))
			push(st, i64(c.target.whole))
			push(st, 1 if layout.camera_settled(c) else 0)
		}
	case "exit":
		if in_.x < 0 || in_.y < 0 || in_.y > i64(max(u32)) || in_.z < 0 || in_.w < 0 {
			return false
		}
		vp := u64(in_.x)
		s: strip.Strip
		defer strip.release(&s)
		if !build_strip(&s, in_.a, vp) {
			return false
		}
		if r := strip.apply(&s, strip.cmd_toggle_overview(u32(in_.y)), vp); r.status != .Ok {
			return false
		}
		plan, ps := layout.overview_exit(&s, vp, layout.pos_from_u64(u64(in_.z)), u64(in_.w))
		st.status = int(ps)
		if ps != .Ok {
			return true
		}
		zoom := u32(in_.y)
		limit, _ := layout.overview_limit(&s, vp, zoom)
		clamped := min(u64(in_.z), limit)
		push(st, i64(strip.overview_extent(vp, zoom)))
		push(st, i64(plan.start.whole) - i64(clamped)) // observed D
		push(st, i64(plan.start.whole))
		push(st, i64(plan.toggle.kind))
		push(st, i64(plan.toggle.zoom))
		push(st, i64(plan.focus_cmd.kind))
		push(st, i64(plan.focus_cmd.index))
		if r := strip.apply(&s, plan.toggle, vp); r.status != .Ok {
			return false
		}
		if r := strip.apply(&s, plan.focus_cmd, vp); r.status != .Ok {
			return false
		}
		snap, _ := strip.snapshot(&s)
		push(st, i64(snap.mode.kind))
		push(st, i64(snap.focus_column))
		push(st, i64(snap.camera_x))
	case "tiers":
		if in_.x < 0 || in_.y < 0 || in_.z < 0 {
			return false
		}
		vp := u64(in_.x)
		s: strip.Strip
		defer strip.release(&s)
		if !build_strip(&s, in_.a, vp) {
			return false
		}
		tiers := make([]layout.Tier, len(in_.a), context.temp_allocator)
		start := u64(in_.y)
		n, ts := layout.column_tiers(&s, vp, start, max(start, start + vp), u64(in_.z), tiers) // start+vp wraps never: both < 2^63
		st.status = int(ts)
		if ts == .Ok {
			for i in 0 ..< n {
				push(st, i64(tiers[i]))
			}
		}
	case "snap":
		if in_.x < 0 || in_.y < 0 {
			return false
		}
		vp := u64(in_.x)
		s: strip.Strip
		defer strip.release(&s)
		if !build_strip(&s, in_.a, vp) {
			return false
		}
		pos := layout.Position {
			whole = i128(in_.y / 4),
			frac  = f64(in_.y % 4) / 4,
		}
		idx, ss := layout.snap_target(&s, vp, pos)
		st.status = int(ss)
		if ss == .Ok {
			push(st, i64(idx))
		}
	case "wheel":
		if len(in_.a) != 2 || len(in_.b) != 4 {
			return false
		}
		mode := strip.Mode_Kind.Overview if in_.b[3] == 1 else strip.Mode_Kind.Normal
		r, ws := layout.wheel_axis(mode, f64(in_.a[0]), f64(in_.a[1]), in_.b[0] == 1, in_.b[1] == 1, in_.b[2] == 1)
		st.status = int(ws)
		if ws == .Ok {
			push(st, 1 if r.has else 0)
			push(st, f2i(r.delta))
		}
	case "fail":
		s: strip.Strip
		defer strip.release(&s)
		if !build_strip(&s, []i64{600, 600}, 1200) {
			return false
		}
		capacity := layout.Capacity {
			columns = 2,
			panes   = 2,
			stack   = 1,
			weights = 2,
		}
		weights := []layout.Id_Weight{{1, 1}, {2, 1}}
		strip_ptr := &s
		switch in_.x {
		case 0:
			capacity.columns = 1
		case 1:
			weights = []layout.Id_Weight{{1, 1}, {1, 2}}
		case 2:
			strip_ptr = nil
		case:
			return false
		}
		l: layout.Layout
		defer layout.layout_destroy(&l)
		if layout.layout_init(&l, capacity, context.allocator) != .Ok {
			return false
		}
		res := layout.frame(&l, strip_ptr, layout.Frame_Input{viewport = 1200, height = 524, overscan = 1, weights = weights})
		st.status = int(res.status)
		push(st, i64(len(res.panes)))
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "op", e.op, st.op)
	ok = q.check_list(diffs, "inp.a", e.inp.a, st.inp.a) && ok
	ok = q.check_list(diffs, "inp.b", e.inp.b, st.inp.b) && ok
	ok = q.check_field(diffs, "inp.x", e.inp.x, st.inp.x) && ok
	ok = q.check_field(diffs, "inp.y", e.inp.y, st.inp.y) && ok
	ok = q.check_field(diffs, "inp.z", e.inp.z, st.inp.z) && ok
	ok = q.check_field(diffs, "inp.w", e.inp.w, st.inp.w) && ok
	ok = q.check_list(diffs, "out", e.out, st.out[:]) && ok
	ok = q.check_field(diffs, "status", e.status, st.status) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	delete(st.out)
	st^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "emaki_strip_layout",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
}

main :: proc() {
	os.exit(q.run_cli(driver()))
}
