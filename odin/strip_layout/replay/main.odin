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

OPS := []string{"stack", "drag", "join", "transition", "camera", "exit", "tiers", "snap", "wheel", "fail", "tset", "tkeys", "interrupt", "tierchg"}

// rect_at is the one rectangle shape the keyed ops use: only x varies.
rect_at :: proc(x: u64) -> layout.Rect {
	return layout.Rect{x = layout.pos_from_u64(x), w = layout.pos_from_u64(100), y = 24, h = 44}
}

key_work_tmp :: proc(n: int) -> layout.Key_Work {
	t := context.temp_allocator
	return layout.Key_Work {
		keys_a = make([]u64, n, t),
		idx_a = make([]int, n, t),
		keys_b = make([]u64, n, t),
		idx_b = make([]int, n, t),
		tmp = make([]int, n, t),
	}
}

row_of :: proc(rows: []layout.Pane_Row, id: u64) -> (layout.Pane_Row, bool) {
	for r in rows {
		if r.id == id {
			return r, true
		}
	}
	return {}, false
}

// build_pair_strip makes one column holding panes 1 and 2.
build_pair_strip :: proc(s: ^strip.Strip) -> bool {
	if !build_strip(s, []i64{600, 600}, 600) {
		return false
	}
	return strip.apply(s, strip.cmd_consume_right_into_focused(), 600).status == .Ok
}

frame_pair :: proc(l: ^layout.Layout, s: ^strip.Strip, height: f64, w1, w2: i64, changed: bool, elapsed: f64) -> layout.Frame_Result {
	weights := [2]layout.Id_Weight{{1, f64(w1)}, {2, f64(w2)}}
	return layout.frame(
		l,
		s,
		layout.Frame_Input{viewport = 600, height = height, overscan = 1, weights = weights[:], layout_changed = changed, elapsed_ms = elapsed},
	)
}

// run_interrupt drives five real frames of a two-pane stack: an initial one,
// a weight change that starts a transition set, a second change that
// interrupts it after `y` ms (the new transition must start where the old one
// had got to), then the interrupted set at 90 ms and at 180 ms. Heights are
// reported in 1/64 px so the eased values stay exact integers.
run_interrupt :: proc(st: ^State, in_: In_Exp) -> bool {
	if len(in_.a) != 6 || in_.x <= 0 || in_.x > 100000 || (in_.y != 0 && in_.y != 90 && in_.y != 180) {
		return false
	}
	for v in in_.a {
		if v <= 0 || v > 100000 {
			return false
		}
	}
	s: strip.Strip
	defer strip.release(&s)
	if !build_pair_strip(&s) {
		return false
	}
	l: layout.Layout
	defer layout.layout_destroy(&l)
	if layout.layout_init(&l, layout.Capacity{columns = 1, panes = 2, stack = 2, weights = 2}, context.allocator) != .Ok {
		return false
	}
	h := f64(in_.x)
	a := in_.a
	r1 := frame_pair(&l, &s, h, a[0], a[1], false, 0)
	if r1.status != .Ok {
		st.status = int(r1.status)
		return true
	}
	p1, ok1 := row_of(r1.panes, 1)
	if !ok1 {
		return false
	}
	t0 := p1.target.h
	r2 := frame_pair(&l, &s, h, a[2], a[3], true, 0)
	if r2.status != .Ok {
		st.status = int(r2.status)
		return true
	}
	p2, ok2 := row_of(r2.panes, 1)
	if !ok2 {
		return false
	}
	t1 := p2.target.h
	r3 := frame_pair(&l, &s, h, a[4], a[5], true, f64(in_.y))
	if r3.status != .Ok {
		st.status = int(r3.status)
		return true
	}
	p3, ok3 := row_of(r3.panes, 1)
	if !ok3 {
		return false
	}
	t2 := p3.target.h
	from3 := t2 // a pane without a transition starts at its target
	for tr in r3.transitions {
		if tr.id == 1 {
			from3 = tr.from.h
		}
	}
	disp3 := p3.display.h
	ntr3 := len(r3.transitions)
	rst3 := r3.restarted
	clock := r3.elapsed_ms
	r4 := frame_pair(&l, &s, h, a[4], a[5], false, clock + 90)
	if r4.status != .Ok {
		st.status = int(r4.status)
		return true
	}
	p4, ok4 := row_of(r4.panes, 1)
	if !ok4 {
		return false
	}
	disp4 := p4.display.h
	r5 := frame_pair(&l, &s, h, a[4], a[5], false, r4.elapsed_ms + 90)
	if r5.status != .Ok {
		st.status = int(r5.status)
		return true
	}
	p5, ok5 := row_of(r5.panes, 1)
	if !ok5 {
		return false
	}
	push(st, f2i(t0 * 64))
	push(st, f2i(t1 * 64))
	push(st, f2i(t2 * 64))
	push(st, f2i(from3 * 64))
	push(st, f2i(disp3 * 64))
	push(st, i64(ntr3))
	push(st, 1 if rst3 else 0)
	push(st, f2i(disp4 * 64))
	push(st, f2i(p5.display.h * 64))
	push(st, i64(len(r5.transitions)))
	return true
}

// run_tierchg draws two frames of a single-pane-column strip at two camera
// positions and reports the second frame's totals, visible count and the
// tier changes between the frames. Column i holds pane i + 1.
run_tierchg :: proc(st: ^State, in_: In_Exp) -> bool {
	n := len(in_.a)
	if n == 0 || in_.x <= 0 || in_.x > 1_000_000 || in_.y < 0 || in_.y > 1_000_000 || in_.w < 0 || in_.w > 1_000_000 || in_.z < 0 {
		return false
	}
	for v in in_.a {
		if v <= 0 || v > 1_000_000 {
			return false
		}
	}
	vp := u64(in_.x)
	s: strip.Strip
	defer strip.release(&s)
	if !build_strip(&s, in_.a, vp) {
		return false
	}
	l: layout.Layout
	defer layout.layout_destroy(&l)
	if layout.layout_init(&l, layout.Capacity{columns = n, panes = n, stack = 1}, context.allocator) != .Ok {
		return false
	}
	cam: layout.Camera
	_ = layout.camera_set_position(&cam, layout.pos_from_u64(u64(in_.y)))
	r1 := layout.frame(&l, &s, layout.Frame_Input{viewport = vp, height = 524, camera = cam, overscan = u64(in_.z)})
	if r1.status != .Ok {
		st.status = int(r1.status)
		return true
	}
	n1 := len(r1.changes)
	_ = layout.camera_set_position(&cam, layout.pos_from_u64(u64(in_.w)))
	r2 := layout.frame(&l, &s, layout.Frame_Input{viewport = vp, height = 524, camera = cam, overscan = u64(in_.z)})
	if r2.status != .Ok {
		st.status = int(r2.status)
		return true
	}
	push(st, i64(r2.total_width))
	push(st, i64(r2.start))
	push(st, i64(r2.end))
	push(st, i64(len(r2.visible)))
	push(st, i64(n1))
	push(st, i64(len(r2.changes)))
	for c in r2.changes {
		push(st, i64(c.id))
		push(st, i64(c.tier))
	}
	return true
}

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
	case "tset":
		if len(in_.a) % 2 != 0 || len(in_.b) % 2 != 0 {
			return false
		}
		np, nn := len(in_.a) / 2, len(in_.b) / 2
		prev := make([]layout.Id_Rect, np, context.temp_allocator)
		next := make([]layout.Id_Rect, nn, context.temp_allocator)
		for i in 0 ..< np {
			if in_.a[2 * i] < 0 || in_.a[2 * i + 1] < 0 {
				return false
			}
			prev[i] = layout.Id_Rect{u64(in_.a[2 * i]), rect_at(u64(in_.a[2 * i + 1]))}
		}
		for i in 0 ..< nn {
			if in_.b[2 * i] < 0 || in_.b[2 * i + 1] < 0 {
				return false
			}
			next[i] = layout.Id_Rect{u64(in_.b[2 * i]), rect_at(u64(in_.b[2 * i + 1]))}
		}
		trs := make([]layout.Transition, np, context.temp_allocator)
		cnt, ts := layout.transition_set(prev, next, trs, key_work_tmp(max(np, nn)))
		st.status = int(ts)
		if ts == .Ok {
			push(st, i64(cnt))
			for tr in trs[:cnt] {
				push(st, i64(tr.id))
				push(st, i64(tr.from.x.whole))
				push(st, i64(tr.to.x.whole))
			}
		}
	case "tkeys":
		if len(in_.a) % 2 != 0 || len(in_.b) % 2 != 0 {
			return false
		}
		np, nn := len(in_.a) / 2, len(in_.b) / 2
		prev := make([]layout.Id_Tier, np, context.temp_allocator)
		next := make([]layout.Id_Tier, nn, context.temp_allocator)
		for i in 0 ..< np {
			if in_.a[2 * i] < 0 || in_.a[2 * i + 1] < 0 || in_.a[2 * i + 1] > 2 {
				return false
			}
			prev[i] = layout.Id_Tier{u64(in_.a[2 * i]), layout.Tier(in_.a[2 * i + 1])}
		}
		for i in 0 ..< nn {
			if in_.b[2 * i] < 0 || in_.b[2 * i + 1] < 0 || in_.b[2 * i + 1] > 2 {
				return false
			}
			next[i] = layout.Id_Tier{u64(in_.b[2 * i]), layout.Tier(in_.b[2 * i + 1])}
		}
		chg := make([]layout.Id_Tier, nn, context.temp_allocator)
		cnt, cs := layout.tier_changes(prev, next, chg, key_work_tmp(max(np, nn)))
		st.status = int(cs)
		if cs == .Ok {
			push(st, i64(cnt))
			for c in chg[:cnt] {
				push(st, i64(c.id))
				push(st, i64(c.tier))
			}
		}
	case "interrupt":
		return run_interrupt(st, in_)
	case "tierchg":
		return run_tierchg(st, in_)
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
