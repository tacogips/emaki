package main

// Real Odin replay of odin/strip_controller/controller.qnt ITF traces.
//
// One real controller lives across all rows of a trace and is initialized
// fresh per trace (the `init` row). Each later row is decoded strictly (exact
// field sets, legal op names, integer ranges, button and key codes) into an op
// and its inputs. Only those inputs drive execution: the replay calls the
// public emaki_strip_controller API and records what it actually returned and
// what the controller actually holds. The expected `out` and `status` are read
// separately and compared by `compare`; nothing expected is ever copied into
// the actual state, no frame is run to answer an observation (the only frames
// are the ones the `frame` op itself requests) and no witness steers
// execution.
//
// The hidden model variable `m` is shape-checked as a present field and
// otherwise ignored: everything the model decides is also encoded in `out`.
// The scripted ops "divider" and "glide" run a private scratch controller
// per call, released on every exit path. q.run_cli runs everything under a
// tracking allocator.
//
// Compared per row: op, every input field (decode consistency), the full
// observation list (result flags, pending wheel token and deadline, counts,
// focus, camera, visual position, mode, gesture phase, ownership, pane IDs
// and net visibility changes) and the status code.

import "core:math"
import "core:mem"
import "core:os"
import ctl ".."
import strip "../../strip"
import layout "../../strip_layout"
import gest "../../strip_gesture"
import q "../../../vendor/raven/quint-odin"

MAX_LIST :: 128
KNOWN_IDS :: 64
HIT :: gest.Pos{300, 300}
HDR :: gest.Pos{300, 10} // inside the 24 px header strip of the column under HIT
FRAME_STEP_MS :: 16
FRAME_LIMIT :: 150 // 2.4 s, below the model's 3000 ms frame gap

In_Exp :: struct {
	t, x, y, z: i64,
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

VARS := []string{"op", "inp", "out", "status", "m"}
IN_FIELDS := []string{"t", "x", "y", "z"}

decode_i64_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []i64, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(i64, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, i64) or_return
	}
	return out, nil
}

decode_in :: proc(v: q.Value) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.t = q.expect_int(q.field_value(rec, "t"), i64) or_return
	r.x = q.expect_int(q.field_value(rec, "x"), i64) or_return
	r.y = q.expect_int(q.field_value(rec, "y"), i64) or_return
	r.z = q.expect_int(q.field_value(rec, "z"), i64) or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	// `out` and `status` are expected values: shape-checked on the action side
	// only so a malformed row is rejected, never read for execution.
	_ = decode_i64_list(q.field_value(row, "out"), a) or_return
	_ = q.expect_int(q.field_value(row, "status"), int) or_return
	_ = q.expect_record(q.field_value(row, "m")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	r.out = decode_i64_list(q.field_value(row, "out"), a) or_return
	r.status = q.expect_int(q.field_value(row, "status"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

Rig :: struct {
	c:     ctl.Controller,
	gen:   u64, // generation of the last successful frame
	known: [KNOWN_IDS]i8, // notified tiers by ID, -1 before the first notification
	live:  bool,
}

State :: struct {
	ready:  bool,
	op:     string,
	inp:    In_Exp,
	out:    [dynamic]i64,
	status: int,
	rig:    Rig,
}

OPS := []string{"add", "close", "key", "wheel", "timer", "frame", "down", "up", "hdown", "hup", "deactivate", "divider", "glide"}

limits_main :: proc() -> ctl.Limits {
	return ctl.Limits{columns = 3, panes = 3, stack = 2, title_bytes = 64, triggers = 2}
}

harness_config :: proc() -> ctl.Config {
	cfg := ctl.default_config()
	cfg.gap = 0
	return cfg
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || st.ready {
		return false
	}
	if a.inp != (In_Exp{}) {
		return false
	}
	for i in 0 ..< KNOWN_IDS {
		st.rig.known[i] = -1
	}
	if ctl.init(&st.rig.c, limits_main(), harness_config()) != .Ok {
		return false
	}
	st.rig.live = true
	if r := ctl.measure(&st.rig.c, gest.Pos{0, 0}, 1200, 524, nil); r.status != .Ok {
		return false
	}
	st.ready = true
	st.op = "init"
	st.inp = a.inp
	st.status = 0
	observe(st, ctl.Result{}, nil)
	return true
}

push :: proc(st: ^State, v: i64) {
	append(&st.out, v)
}

b2i :: proc(b: bool) -> i64 {
	return 1 if b else 0
}

// observe rebuilds `out` from the real controller and the result of the op.
observe :: proc(st: ^State, res: ctl.Result, changes: []i64) {
	c := &st.rig.c
	clear(&st.out)
	push(st, b2i(res.consumed))
	push(st, i64(res.capture))
	push(st, b2i(res.has_replay))
	push(st, i64(res.replay.target) if res.has_replay else -1)
	push(st, b2i(res.has_deadline))
	push(st, i64(res.token.serial) if res.has_deadline else -1)
	push(st, i64(res.deadline_ms) if res.has_deadline else -1)
	snap, _ := ctl.snapshot(c)
	push(st, i64(snap.columns))
	push(st, i64(snap.focus_column))
	push(st, i64(snap.camera_x))
	push(st, i64(layout.pos_floor_u64(ctl.camera_position(c))))
	push(st, i64(snap.mode.kind))
	push(st, i64(ctl.pan_phase(c)))
	push(st, b2i(ctl.release_owed(c)))
	ids: [8]ctl.Pane_Id
	n, _ := ctl.pane_ids(c, ids[:])
	for i in 0 ..< n {
		push(st, i64(ids[i]))
	}
	push(st, -9)
	for v in changes {
		push(st, v)
	}
}

button_of :: proc(x: i64) -> (ctl.Button, bool) {
	switch x {
	case 0:
		return .Left, true
	case 1:
		return .Right, true
	case 3:
		return .Other, true
	}
	return .Left, false
}

pointer_at :: proc(st: ^State, b: ctl.Button, t: u64, pos := HIT) -> ctl.Pointer {
	return ctl.Pointer{button = b, pos = pos, time_ms = t, generation = st.rig.gen, over_strip = true, any_button = true, click_count = 1}
}

chord_of :: proc(code: i64) -> (ctl.Chord, bool) {
	switch code {
	case 0:
		return ctl.Chord{.H, {platform = true}}, true
	case 1:
		return ctl.Chord{.L, {platform = true}}, true
	case 2:
		return ctl.Chord{.H, {platform = true, shift = true}}, true
	case 3:
		return ctl.Chord{.L, {platform = true, shift = true}}, true
	case 4:
		return ctl.Chord{.O, {platform = true}}, true
	case 5:
		return ctl.Chord{.H, {platform = true, alt = true}}, true // unbound: passes
	}
	return {}, false
}

// settle_frames runs frames from `now` every 16 ms until idle (or the bound).
// It applies each frame's visibility changes to the notified tiers.
settle_frames :: proc(st: ^State, now: u64) -> (res: ctl.Result, settled: bool) {
	rig := &st.rig
	t := now
	for _ in 0 ..< FRAME_LIMIT {
		f, r := ctl.frame(&rig.c, t)
		res = r
		if f.status != .Ok {
			return res, false
		}
		rig.gen = f.generation
		for ch in f.layout.changes {
			if ch.id < KNOWN_IDS {
				rig.known[ch.id] = i8(ch.tier)
			}
		}
		if !f.animating {
			return res, true
		}
		t += FRAME_STEP_MS
	}
	return res, false
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	known_op := false
	for n in OPS {
		if n == a.op {
			known_op = true
		}
	}
	if !known_op {
		return false
	}
	in_ := a.inp
	if in_.t < 0 {
		return false
	}
	t := u64(in_.t)
	c := &st.rig.c
	st.op = a.op
	st.inp = in_
	st.status = 0
	res: ctl.Result
	changes: [dynamic]i64
	defer delete(changes)

	switch a.op {
	case "add":
		res = ctl.add_pane(c, .Custom, "t", strip.fixed_width(600))
	case "close":
		if in_.x < 0 {
			return false
		}
		res = ctl.close_pane(c, u64(in_.x))
	case "key":
		ch, ok := chord_of(in_.x)
		if !ok {
			return false
		}
		res = ctl.key(c, ch, true)
	case "wheel":
		if in_.z != 0 && in_.z != 1 {
			return false
		}
		res = ctl.wheel(c, ctl.Wheel_Event{dx = f64(in_.x), ended = in_.z == 1, time_ms = t})
	case "timer":
		if in_.x < 0 {
			return false
		}
		res = ctl.timer(c, ctl.Timer_Token{instance = ctl.instance_id(c), serial = u64(in_.x)}, t)
	case "frame":
		before := st.rig.known
		r, settled := settle_frames(st, t)
		res = r
		for id in 0 ..< KNOWN_IDS {
			if _, live := ctl.entry_info(c, u64(id)); live && st.rig.known[id] != before[id] {
				append(&changes, i64(id))
				append(&changes, i64(st.rig.known[id]))
			}
		}
		if !settled {
			st.status = -1 // a layout that never idles can never match the model
		}
	case "down":
		b, ok := button_of(in_.x)
		if !ok {
			return false
		}
		res = ctl.pointer_down(c, pointer_at(st, b, t))
	case "up":
		b, ok := button_of(in_.x)
		if !ok {
			return false
		}
		res = ctl.pointer_up(c, pointer_at(st, b, t))
	case "hdown":
		res = ctl.pointer_down(c, pointer_at(st, .Left, t, HDR))
	case "hup":
		res = ctl.pointer_up(c, pointer_at(st, .Left, t, HDR))
	case "deactivate":
		res = ctl.deactivate(c, t)
	case "divider":
		w, ok := run_divider(in_.x)
		clear(&st.out)
		if !ok {
			st.status = -1
			return true
		}
		push(st, w[0])
		push(st, w[1])
		return true
	case "glide":
		g, ok := run_glide()
		clear(&st.out)
		if !ok {
			st.status = -1
			return true
		}
		for v in g {
			push(st, v)
		}
		return true
	}
	if st.status == 0 {
		st.status = int(res.status)
	}
	observe(st, res, changes[:])
	return true
}

// ---------------------------------------------------------------------------
// Scripted scratch controllers

// run_divider drags the divider of a two-pane stack by dy pixels and returns
// the pair weights in thousandths of the mean.
run_divider :: proc(dy: i64) -> (w: [2]i64, ok: bool) {
	c: ctl.Controller
	if ctl.init(&c, limits_main(), harness_config()) != .Ok {
		return
	}
	defer ctl.release(&c)
	if ctl.measure(&c, gest.Pos{}, 1200, 524, nil).status != .Ok {
		return
	}
	a := ctl.add_pane(&c, .Custom, "a", strip.fixed_width(600))
	b := ctl.add_pane(&c, .Custom, "b", strip.fixed_width(600))
	if a.status != .Ok || b.status != .Ok {
		return
	}
	if ctl.key(&c, ctl.Chord{.H, {platform = true}}, true).status != .Ok {
		return
	}
	if ctl.key(&c, ctl.Chord{.Comma, {platform = true}}, true).status != .Ok {
		return
	}
	now: u64
	gen: u64
	f: ctl.Frame
	settled := false
	for _ in 0 ..< FRAME_LIMIT {
		fr, r := ctl.frame(&c, now)
		if fr.status != .Ok || r.status != .Ok {
			return
		}
		f = fr
		gen = fr.generation
		if !fr.animating {
			settled = true
			break
		}
		now += FRAME_STEP_MS
	}
	if !settled || len(f.layout.dividers) != 1 {
		return
	}
	d := f.layout.dividers[0]
	pos := gest.Pos{f32(d.rect.x + d.rect.w / 2), f32(d.rect.y + d.rect.h / 2)}
	now += FRAME_STEP_MS
	p := ctl.Pointer{button = .Left, pos = pos, time_ms = now, generation = gen, over_strip = true, any_button = true}
	if !ctl.pointer_down(&c, p).consumed {
		return
	}
	now += 5
	p.time_ms = now
	p.pos.y += f32(dy)
	if ctl.pointer_move(&c, p).status != .Ok {
		return
	}
	now += 5
	p.time_ms = now
	ctl.pointer_up(&c, p)
	ia, oka := ctl.entry_info(&c, a.id)
	ib, okb := ctl.entry_info(&c, b.id)
	if !oka || !okb {
		return
	}
	return [2]i64{i64(math.round(ia.weight * 1000)), i64(math.round(ib.weight * 1000))}, true
}

// run_glide pans a four-column strip with velocity and releases it. It returns
// [camera events after release, camera moved toward the drag, idle at the end,
// transition clock kept running through the glide].
run_glide :: proc() -> (g: [4]i64, ok: bool) {
	c: ctl.Controller
	lim := ctl.Limits{columns = 4, panes = 4, stack = 2, title_bytes = 64, triggers = 2}
	if ctl.init(&c, lim, harness_config()) != .Ok {
		return
	}
	defer ctl.release(&c)
	if ctl.measure(&c, gest.Pos{}, 1200, 524, nil).status != .Ok {
		return
	}
	for _ in 0 ..< 4 {
		if ctl.add_pane(&c, .Custom, "g", strip.fixed_width(600)).status != .Ok {
			return
		}
	}
	now: u64
	gen: u64
	idle := false
	for _ in 0 ..< 1000 {
		f, r := ctl.frame(&c, now)
		if f.status != .Ok || r.status != .Ok {
			return
		}
		gen = f.generation
		if !f.animating {
			idle = true
			break
		}
		now += FRAME_STEP_MS
	}
	if !idle {
		return
	}
	before, _ := ctl.snapshot(&c)
	now += FRAME_STEP_MS
	p := ctl.Pointer{button = .Right, pos = HIT, time_ms = now, generation = gen, over_strip = true, any_button = true}
	if !ctl.pointer_down(&c, p).consumed {
		return
	}
	for _ in 0 ..< 6 {
		now += 5
		p.time_ms = now
		p.pos.x += 20
		if ctl.pointer_move(&c, p).status != .Ok {
			return
		}
	}
	now += 1
	p.time_ms = now
	if !ctl.pointer_up(&c, p).consumed {
		return
	}
	events := 0
	idle = false
	for _ in 0 ..< 1000 {
		now += FRAME_STEP_MS
		f, r := ctl.frame(&c, now)
		if f.status != .Ok || r.status != .Ok {
			return
		}
		for i in 0 ..< r.count {
			if r.events[i].kind == .Camera_Target {
				events += 1
			}
		}
		if !f.animating {
			idle = true
			break
		}
	}
	after, _ := ctl.snapshot(&c)
	return [4]i64{i64(events), b2i(after.camera_x < before.camera_x), b2i(idle), b2i(run_glide_clock())}, true
}

// run_glide_clock starts a width-cycle layout transition, flicks a pan, releases
// it and samples the transition clock on the first glide frame. The layout clock
// must have seen the whole wall time since the transition began (10 ms before
// the press, 30 ms of moves, 1 ms to release, 16 ms to the frame), neither
// frozen by the glide nor restarted at release.
run_glide_clock :: proc() -> bool {
	c: ctl.Controller
	lim := ctl.Limits{columns = 4, panes = 4, stack = 2, title_bytes = 64, triggers = 2}
	if ctl.init(&c, lim, harness_config()) != .Ok {
		return false
	}
	defer ctl.release(&c)
	if ctl.measure(&c, gest.Pos{}, 1200, 524, nil).status != .Ok {
		return false
	}
	for _ in 0 ..< 4 {
		if ctl.add_pane(&c, .Custom, "g", strip.fixed_width(600)).status != .Ok {
			return false
		}
	}
	now: u64
	gen: u64
	idle := false
	for _ in 0 ..< 1000 {
		f, r := ctl.frame(&c, now)
		if f.status != .Ok || r.status != .Ok {
			return false
		}
		gen = f.generation
		if !f.animating {
			idle = true
			break
		}
		now += FRAME_STEP_MS
	}
	if !idle {
		return false
	}
	now += FRAME_STEP_MS
	if !ctl.action(&c, .Cycle_Column_Width).consumed {
		return false
	}
	start, sr := ctl.frame(&c, now)
	if start.status != .Ok || sr.status != .Ok || len(start.layout.transitions) == 0 {
		return false
	}
	e0 := start.layout.elapsed_ms
	gen = start.generation
	now += 10
	p := ctl.Pointer{button = .Right, pos = HIT, time_ms = now, generation = gen, over_strip = true, any_button = true}
	if !ctl.pointer_down(&c, p).consumed {
		return false
	}
	for _ in 0 ..< 6 {
		now += 5
		p.time_ms = now
		p.pos.x += 20
		if ctl.pointer_move(&c, p).status != .Ok {
			return false
		}
	}
	now += 1
	p.time_ms = now
	if !ctl.pointer_up(&c, p).consumed {
		return false
	}
	if _, gliding := ctl.glide_state(&c); !gliding {
		return false
	}
	now += FRAME_STEP_MS
	f, r := ctl.frame(&c, now)
	if f.status != .Ok || r.status != .Ok || len(f.layout.transitions) == 0 {
		return false
	}
	return abs(f.layout.elapsed_ms - (e0 + 57)) < 1.0
}

// ---------------------------------------------------------------------------
// Comparison

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "op", e.op, st.op)
	ok = q.check_field(diffs, "inp.t", e.inp.t, st.inp.t) && ok
	ok = q.check_field(diffs, "inp.x", e.inp.x, st.inp.x) && ok
	ok = q.check_field(diffs, "inp.y", e.inp.y, st.inp.y) && ok
	ok = q.check_field(diffs, "inp.z", e.inp.z, st.inp.z) && ok
	ok = q.check_list(diffs, "out", e.out, st.out[:]) && ok
	ok = q.check_field(diffs, "status", e.status, st.status) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	ctl.release(&st.rig.c)
	delete(st.out)
	st^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "emaki_strip_controller",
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
