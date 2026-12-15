package main

// Real Odin replay of odin/strip_gesture/gesture.qnt ITF traces.
//
// Each trace runs against a fresh Drag_Pan, Up_Ownership and placement state
// held by value in State, so nothing is allocated on the event path. Every
// decoded input is validated (ranges, tags, canonical unused fields) and drives
// the public emaki_strip_gesture procedures through the same host sequences the
// model describes. The row's expected outputs are never copied into the
// implementation: the post-state, previous-state witness, outcome, gate and
// ownership results and the placement and click results are read back from the
// real values and compared field by field. Unknown ops, malformed rows, an
// illegal action sequence and out-of-range inputs are rejected. Decoded data
// lives in the per-row arena that the driver frees on every exit.
//
// Units match gesture.qnt: positions and cameras are whole pixels, times are
// ticks of 1/1024 s (f32 value = ticks / 1024), so every compared f32 is an
// exact integer or an exact multiple of 1/1024 and compares for equality.
//
// Host sequences (the replay is the host; the package is the library):
//   down:  clear stale ownership and interrupt an over-strip glide. Check
//          eligibility before observing a refused down. Only a new claim
//          transfers ownership, so cancelling a drag cannot reclaim it.
//   move:  clear ownership and cancel on a no-button move, otherwise move_to.
//   up:    always run up_on_up with the replay flag. Synthetic events pass
//          through without release.
//   capture/observe/click: Placement_Snapshot, placement_moved_step and
//          click_still_valid over the two modelled layouts.

import "core:fmt"
import "core:mem"
import "core:os"
import sg ".."
import q "../../../vendor/raven/quint-odin"

COORD_MAX :: 1 << 20

TRIGGERS := [2]sg.Pan_Trigger{{.Right, {}}, {.Left, {alt = true}}}

// ---------------------------------------------------------------------------
// Typed decoding

In_Exp :: struct {
	btn, mods:                                  int,
	over, chrome, other, nobtn, replaying:      bool,
	x, y, t, cam, scale, mx, rel:               int,
	upout, clickok:                             bool,
	dt, ox, epoch, lay:                         int,
	ida, idb, tgt:                              i128,
	anim, trans, spring, gl:                    bool,
	px, rx:                                     int,
}

Samp_Exp :: struct {
	t, c: int,
}

Glide_Exp :: struct {
	has:      bool,
	pos, vel: int,
}

St_Exp :: struct {
	phase, trig, owned:         int,
	px, py, ax, ac, cam:        int,
	scale, mx:                  int,
	hist:                       []Samp_Exp,
	glide:                      Glide_Exp,
}

Out_Exp :: struct {
	k, v: int,
}

Obs_Exp :: struct {
	elig, matched, gate, consumed, whas: bool,
	wval:                                int,
}

Pl_Exp :: struct {
	cam, ox, epoch: int,
	tgt:            i128,
	anim, moved:    bool,
}

Clk_Exp :: struct {
	valid:  bool,
	h1, h2: i128,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:    string,
	inp:   In_Exp,
	st:    St_Exp,
	pre:   St_Exp,
	res:   Out_Exp,
	obs:   Obs_Exp,
	pl:    Pl_Exp,
	plpre: Pl_Exp,
	clk:   Clk_Exp,
}

VARS := []string{"op", "inp", "st", "pre", "res", "obs", "pl", "plpre", "clk"}
IN_FIELDS := []string {
	"btn", "mods", "over", "chrome", "other", "nobtn", "replaying", "x", "y", "t", "cam", "scale", "mx", "rel",
	"upout", "clickok", "dt", "ox", "epoch", "lay", "ida", "idb", "tgt", "anim", "trans", "spring", "gl", "px", "rx",
}
SAMP_FIELDS := []string{"t", "c"}
GLIDE_FIELDS := []string{"has", "pos", "vel"}
ST_FIELDS := []string{"phase", "trig", "owned", "px", "py", "ax", "ac", "cam", "scale", "mx", "hist", "glide"}
OUT_FIELDS := []string{"k", "v"}
OBS_FIELDS := []string{"elig", "matched", "gate", "consumed", "whas", "wval"}
PL_FIELDS := []string{"cam", "ox", "epoch", "tgt", "anim", "moved"}
CLK_FIELDS := []string{"valid", "h1", "h2"}

ri :: proc(r: q.Record, name: string) -> (int, q.Decode_Error) {
	v, err := q.expect_int(q.field_value(r, name), int)
	return v, q.in_field(err, name)
}

rb :: proc(r: q.Record, name: string) -> (bool, q.Decode_Error) {
	v, err := q.expect_bool(q.field_value(r, name))
	return v, q.in_field(err, name)
}

rid :: proc(r: q.Record, name: string) -> (i128, q.Decode_Error) {
	v, err := q.expect_int(q.field_value(r, name), i128)
	return v, q.in_field(err, name)
}

decode_in :: proc(v: q.Value) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.btn = ri(rec, "btn") or_return
	r.mods = ri(rec, "mods") or_return
	r.over = rb(rec, "over") or_return
	r.chrome = rb(rec, "chrome") or_return
	r.other = rb(rec, "other") or_return
	r.nobtn = rb(rec, "nobtn") or_return
	r.replaying = rb(rec, "replaying") or_return
	r.x = ri(rec, "x") or_return
	r.y = ri(rec, "y") or_return
	r.t = ri(rec, "t") or_return
	r.cam = ri(rec, "cam") or_return
	r.scale = ri(rec, "scale") or_return
	r.mx = ri(rec, "mx") or_return
	r.rel = ri(rec, "rel") or_return
	r.upout = rb(rec, "upout") or_return
	r.clickok = rb(rec, "clickok") or_return
	r.dt = ri(rec, "dt") or_return
	r.ox = ri(rec, "ox") or_return
	r.epoch = ri(rec, "epoch") or_return
	r.lay = ri(rec, "lay") or_return
	r.ida = rid(rec, "ida") or_return
	r.idb = rid(rec, "idb") or_return
	r.tgt = rid(rec, "tgt") or_return
	r.anim = rb(rec, "anim") or_return
	r.trans = rb(rec, "trans") or_return
	r.spring = rb(rec, "spring") or_return
	r.gl = rb(rec, "gl") or_return
	r.px = ri(rec, "px") or_return
	r.rx = ri(rec, "rx") or_return
	return r, nil
}

decode_st :: proc(v: q.Value, a: mem.Allocator) -> (r: St_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	r.phase = ri(rec, "phase") or_return
	r.trig = ri(rec, "trig") or_return
	r.owned = ri(rec, "owned") or_return
	r.px = ri(rec, "px") or_return
	r.py = ri(rec, "py") or_return
	r.ax = ri(rec, "ax") or_return
	r.ac = ri(rec, "ac") or_return
	r.cam = ri(rec, "cam") or_return
	r.scale = ri(rec, "scale") or_return
	r.mx = ri(rec, "mx") or_return
	list := q.expect_list(q.field_value(rec, "hist")) or_return
	r.hist = q.alloc_slice(Samp_Exp, len(list), a) or_return
	for item, i in list {
		sr := q.expect_record(item) or_return
		q.require_exact_fields(sr, SAMP_FIELDS) or_return
		r.hist[i].t = ri(sr, "t") or_return
		r.hist[i].c = ri(sr, "c") or_return
	}
	gr := q.expect_record(q.field_value(rec, "glide")) or_return
	q.require_exact_fields(gr, GLIDE_FIELDS) or_return
	r.glide.has = rb(gr, "has") or_return
	r.glide.pos = ri(gr, "pos") or_return
	r.glide.vel = ri(gr, "vel") or_return
	return r, nil
}

decode_out :: proc(v: q.Value) -> (r: Out_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, OUT_FIELDS) or_return
	r.k = ri(rec, "k") or_return
	r.v = ri(rec, "v") or_return
	return r, nil
}

decode_obs :: proc(v: q.Value) -> (r: Obs_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, OBS_FIELDS) or_return
	r.elig = rb(rec, "elig") or_return
	r.matched = rb(rec, "matched") or_return
	r.gate = rb(rec, "gate") or_return
	r.consumed = rb(rec, "consumed") or_return
	r.whas = rb(rec, "whas") or_return
	r.wval = ri(rec, "wval") or_return
	return r, nil
}

decode_pl :: proc(v: q.Value) -> (r: Pl_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, PL_FIELDS) or_return
	r.cam = ri(rec, "cam") or_return
	r.ox = ri(rec, "ox") or_return
	r.epoch = ri(rec, "epoch") or_return
	r.tgt = rid(rec, "tgt") or_return
	r.anim = rb(rec, "anim") or_return
	r.moved = rb(rec, "moved") or_return
	return r, nil
}

decode_clk :: proc(v: q.Value) -> (r: Clk_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, CLK_FIELDS) or_return
	r.valid = rb(rec, "valid") or_return
	r.h1 = rid(rec, "h1") or_return
	r.h2 = rid(rec, "h2") or_return
	return r, nil
}

// The action needs only the op and the recorded inputs; everything else in the
// row is an expectation read by decode_expected.
decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	r.st = decode_st(q.field_value(row, "st"), a) or_return
	r.pre = decode_st(q.field_value(row, "pre"), a) or_return
	r.res = decode_out(q.field_value(row, "res")) or_return
	r.obs = decode_obs(q.field_value(row, "obs")) or_return
	r.pl = decode_pl(q.field_value(row, "pl")) or_return
	r.plpre = decode_pl(q.field_value(row, "plpre")) or_return
	r.clk = decode_clk(q.field_value(row, "clk")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Ops and validation

Op :: enum u8 {
	Init,
	Down,
	Move,
	Up,
	Cancel,
	Deactivate,
	Tick,
	Wheel,
	Capture,
	Observe,
	Click,
}

OP_NAMES := [Op]string {
	.Init       = "init",
	.Down       = "down",
	.Move       = "move",
	.Up         = "up",
	.Cancel     = "cancel",
	.Deactivate = "deactivate",
	.Tick       = "tick",
	.Wheel      = "wheel",
	.Capture    = "capture",
	.Observe    = "observe",
	.Click      = "click",
}

op_from_name :: proc(name: string) -> (Op, bool) {
	for n, op in OP_NAMES {
		if n == name {
			return op, true
		}
	}
	return .Init, false
}

// mask keeps only the inputs an op consumes; every other field must be the
// canonical zero or false of the model.
mask :: proc(op: Op, i: In_Exp) -> (m: In_Exp) {
	switch op {
	case .Init, .Cancel, .Deactivate, .Wheel:
	case .Down:
		m.btn, m.mods, m.over, m.chrome, m.other, m.x, m.y = i.btn, i.mods, i.over, i.chrome, i.other, i.x, i.y
	case .Move:
		m.nobtn, m.x, m.y, m.t, m.cam, m.scale, m.mx = i.nobtn, i.x, i.y, i.t, i.cam, i.scale, i.mx
	case .Up:
		m.btn, m.replaying, m.x, m.y, m.t, m.cam = i.btn, i.replaying, i.x, i.y, i.t, i.cam
		m.scale, m.mx, m.rel, m.upout, m.clickok = i.scale, i.mx, i.rel, i.upout, i.clickok
	case .Tick:
		m.dt = i.dt
	case .Capture:
		m.cam, m.ox, m.epoch, m.tgt, m.anim = i.cam, i.ox, i.epoch, i.tgt, i.anim
	case .Observe:
		m.ox, m.epoch, m.trans, m.spring, m.gl = i.ox, i.epoch, i.trans, i.spring, i.gl
	case .Click:
		m.cam, m.ox, m.epoch, m.trans, m.lay = i.cam, i.ox, i.epoch, i.trans, i.lay
		m.ida, m.idb, m.px, m.rx = i.ida, i.idb, i.px, i.rx
	}
	return
}

small :: proc(v: int) -> bool {
	return v >= -COORD_MAX && v <= COORD_MAX
}

valid_id :: proc(v: i128) -> bool {
	return v >= 0 && v <= i128(max(u64))
}

valid_input :: proc(op: Op, i: In_Exp) -> bool {
	if i.btn < -1 || i.btn > 2 || i.mods < 0 || i.mods > 15 || i.rel < 0 || i.rel > 1 || i.lay < 0 || i.lay > 2 {
		return false
	}
	if i.dt < 0 || i.epoch < 0 || i.scale < 0 || i.mx < 0 {
		return false
	}
	if !small(i.x) || !small(i.y) || !small(i.t) || !small(i.cam) || !small(i.scale) || !small(i.mx) {
		return false
	}
	if !small(i.dt) || !small(i.ox) || !small(i.epoch) || !small(i.px) || !small(i.rx) {
		return false
	}
	if !valid_id(i.ida) || !valid_id(i.idb) || i.tgt < -1 || i.tgt > i128(max(u64)) {
		return false
	}
	// The consumed axis of a move or up needs a positive scale.
	if (op == .Move || op == .Up) && i.scale < 1 {
		return false
	}
	return i == mask(op, i)
}

// ---------------------------------------------------------------------------
// Implementation state

Snap :: struct {
	phase, trig, owned:     int,
	px, py, ax, ac, cam:    f32,
	scale, mx:              f32,
	hist:                   [sg.MAX_SAMPLES]sg.Sample,
	n:                      int,
	glide_has:              bool,
	gpos, gvel:             f32,
}

Obs_Act :: struct {
	elig, matched, gate, consumed, whas: bool,
	wval:                                f32,
}

Pl_Act :: struct {
	snap:  sg.Placement_Snapshot,
	moved: bool,
}

Clk_Act :: struct {
	valid:  bool,
	h1, h2: i128,
}

State :: struct {
	ready: bool,
	d:     sg.Drag_Pan,
	up:    sg.Up_Ownership,
	pl:    Pl_Act,
	plpre: Pl_Act,
	clk:   Clk_Act,
	op:    Op,
	inp:   In_Exp,
	pre:   Snap,
	res:   sg.Outcome,
	obs:   Obs_Act,
}

btn_code :: proc(b: Maybe(sg.Pan_Button)) -> int {
	if v, ok := b.?; ok {
		return int(v)
	}
	return -1
}

to_btn :: proc(code: int) -> (Maybe(sg.Pan_Button), bool) {
	if code == -1 {
		return nil, true
	}
	if code < 0 || code > 2 {
		return nil, false
	}
	return sg.Pan_Button(code), true
}

to_mods :: proc(bits: int) -> sg.Pan_Modifiers {
	return sg.Pan_Modifiers{alt = bits & 1 != 0, shift = bits & 2 != 0, control = bits & 4 != 0, platform = bits & 8 != 0}
}

snap_of :: proc(d: ^sg.Drag_Pan, u: ^sg.Up_Ownership) -> (s: Snap) {
	s.phase = int(sg.drag_phase(d))
	s.trig = btn_code(sg.drag_trigger_button(d))
	s.owned = btn_code(sg.up_owned(u))
	p := sg.drag_press(d)
	s.px, s.py = p.x, p.y
	s.ax, s.ac, s.scale, s.mx = sg.drag_latched(d)
	s.cam = sg.drag_camera(d)
	s.n = sg.drag_sample_count(d)
	for i in 0 ..< s.n {
		smp, _ := sg.drag_sample(d, i)
		s.hist[i] = smp
	}
	g, has := sg.drag_glide(d)
	s.glide_has = has
	s.gpos, s.gvel = g.pos, g.vel
	return
}

press_snapshot :: proc(cam: f32, ox: f32, epoch: u64, tgt: Maybe(sg.Pane_Id), anim: bool) -> sg.Placement_Snapshot {
	return sg.Placement_Snapshot {
		mode = sg.mode_normal(),
		camera = cam,
		viewport = {1200, 800},
		origin = {ox, 0},
		layout_epoch = epoch,
		target = tgt,
		animating = anim,
	}
}

fresh :: proc(st: ^State) {
	sg.drag_init(&st.d, 4)
	st.up = {}
	st.pl = Pl_Act {
		snap = press_snapshot(0, 0, 0, nil, false),
	}
	st.plpre = st.pl
	st.clk = Clk_Act {
		h1 = -1,
		h2 = -1,
	}
	st.pre = snap_of(&st.d, &st.up)
	st.res = sg.Outcome {
		kind = .None,
	}
	st.obs = {}
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || st.ready || !valid_input(.Init, a.inp) {
		return false
	}
	fresh(st)
	st.ready = true
	st.op = .Init
	st.inp = a.inp
	return true
}

ticks :: proc(v: int) -> f32 {
	return f32(v) / 1024
}

apply_down :: proc(st: ^State, i: In_Exp) -> bool {
	b, ok := to_btn(i.btn)
	if !ok {
		return false
	}
	mods := to_mods(i.mods)
	sg.up_on_down(&st.up, b)
	res := sg.Outcome {
		kind = .None,
	}
	// Only an over-strip down interrupts a glide before eligibility.
	interrupted := false
	if sg.drag_phase(&st.d) == .Gliding && i.over {
		res = sg.observe_down(&st.d, b, i.over)
		interrupted = true
	}
	active := sg.drag_phase(&st.d) != .Idle
	elig := sg.press_eligible(i.other, i.chrome, active)
	trig, matched := sg.match_trigger(TRIGGERS[:], b, mods)
	gate := sg.claim_gate(i.over, i.chrome, elig, matched)
	if gate {
		res = sg.begin(&st.d, trig, sg.Pos{f32(i.x), f32(i.y)})
		if res.kind == .Claim {
			sg.up_claim(&st.up, trig.button)
		}
	} else {
		// A refused down cancels or observes without reclaiming the event.
		after := sg.observe_down(&st.d, b, i.over)
		if !interrupted {
			res = after
		}
	}
	st.res = res
	st.obs = Obs_Act {
		elig    = elig,
		matched = matched,
		gate    = gate,
	}
	return true
}

apply_move :: proc(st: ^State, i: In_Exp) -> bool {
	if i.nobtn {
		sg.up_on_move(&st.up, true)
		phase := sg.drag_phase(&st.d)
		if phase == .Pending || phase == .Panning {
			st.res = sg.cancel(&st.d)
		} else {
			st.res = sg.Outcome {
				kind = .None,
			}
		}
		return true
	}
	axis := sg.Pan_Axis {
		cam_now = f32(i.cam),
		scale   = f32(i.scale),
		max     = f32(i.mx),
	}
	st.res = sg.move_to(&st.d, sg.Pos{f32(i.x), f32(i.y)}, ticks(i.t), axis)
	return true
}

apply_up :: proc(st: ^State, i: In_Exp) -> bool {
	b, ok := to_btn(i.btn)
	if !ok {
		return false
	}
	consumed := sg.up_on_up(&st.up, b, i.replaying)
	if i.replaying {
		// Synthetic events are ignored while the host replays a click.
		st.res = sg.Outcome {
			kind = .Pass,
		}
		st.obs = Obs_Act {
			consumed = consumed,
		}
		return true
	}
	axis := sg.Pan_Axis {
		cam_now = f32(i.cam),
		scale   = f32(i.scale),
		max     = f32(i.mx),
	}
	rel := sg.Pan_Release.Free
	if i.rel == 1 {
		rel = .Snap_To_Column
	}
	st.res = sg.release(&st.d, b, sg.Pos{f32(i.x), f32(i.y)}, ticks(i.t), axis, rel, i.upout, i.clickok)
	st.obs = Obs_Act {
		consumed = consumed,
	}
	return true
}

layout_rects :: proc(i: In_Exp, out: ^[2]sg.Pane_Rect) -> int {
	ida, idb := u64(i.ida), u64(i.idb)
	switch i.lay {
	case 0:
		out^ = {{ida, {0, 10, 600, 100}}, {idb, {600, 10, 600, 100}}}
		return 2
	case 1:
		out^ = {{ida, {0, 10, 400, 100}}, {idb, {400, 10, 800, 100}}}
		return 2
	}
	return 0
}

id_code :: proc(id: sg.Pane_Id, ok: bool) -> i128 {
	if ok {
		return i128(id)
	}
	return -1
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	op, known := op_from_name(a.op)
	if !known || op == .Init || !valid_input(op, a.inp) {
		return false
	}
	i := a.inp
	st.pre = snap_of(&st.d, &st.up)
	st.plpre = st.pl
	st.op = op
	st.inp = i
	st.res = sg.Outcome {
		kind = .None,
	}
	st.obs = {}
	switch op {
	case .Init:
		return false
	case .Down:
		return apply_down(st, i)
	case .Move:
		return apply_move(st, i)
	case .Up:
		return apply_up(st, i)
	case .Cancel:
		st.res = sg.cancel(&st.d)
	case .Deactivate:
		st.res = sg.deactivate(&st.d)
	case .Tick:
		st.res = sg.step_glide(&st.d, ticks(i.dt))
	case .Wheel:
		pos, took := sg.abandon_glide_for_wheel(&st.d)
		st.obs = Obs_Act {
			whas = took,
			wval = pos,
		}
	case .Capture:
		tgt: Maybe(sg.Pane_Id)
		if i.tgt >= 0 {
			tgt = u64(i.tgt)
		}
		st.pl = Pl_Act {
			snap  = press_snapshot(f32(i.cam), f32(i.ox), u64(i.epoch), tgt, i.anim),
			moved = false,
		}
	case .Observe:
		now := st.pl.snap
		now.layout_epoch = u64(i.epoch)
		now.origin.x = f32(i.ox)
		st.pl.moved = sg.placement_moved_step(st.pl.moved, st.pl.snap, now, i.trans, i.spring, i.gl)
	case .Click:
		rects: [2]sg.Pane_Rect
		n := layout_rects(i, &rects)
		// The release snapshot's cached target is absent and its animation bit is
		// the recorded input: neither is an independent test.
		now := press_snapshot(f32(i.cam), f32(i.ox), u64(i.epoch), nil, i.trans)
		pp := sg.Pos{f32(i.px), 50}
		rp := sg.Pos{f32(i.rx), 50}
		valid := sg.click_still_valid(st.pl.snap, now, st.pl.moved, pp, rp, rects[:n])
		id1, ok1 := sg.pane_at(pp, rects[:n])
		id2, ok2 := sg.pane_at(rp, rects[:n])
		st.clk = Clk_Act {
			valid = valid,
			h1    = id_code(id1, ok1),
			h2    = id_code(id2, ok2),
		}
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

fname :: proc(pfx, f: string) -> string {
	return fmt.tprintf("%s.%s", pfx, f)
}

kind_code :: proc(k: sg.Outcome_Kind) -> int {
	switch k {
	case .Pass:
		return 0
	case .Claim:
		return 1
	case .Set_Visual:
		return 2
	case .Replay_Click:
		return 3
	case .Drop_Click:
		return 4
	case .Start_Glide:
		return 5
	case .Commit_Snap:
		return 6
	case .Settle:
		return 7
	case .None:
		return 8
	}
	return -1
}

// Exact comparison of an integer unit with the f32 that implements it.
cf :: proc(diffs: ^[dynamic]q.Field_Diff, field: string, expected: int, actual: f32) -> bool {
	return q.check_field(diffs, field, f32(expected), actual)
}

compare_in :: proc(diffs: ^[dynamic]q.Field_Diff, e, a: In_Exp) -> bool {
	ok := q.check_field(diffs, "inp.btn", e.btn, a.btn)
	ok = q.check_field(diffs, "inp.mods", e.mods, a.mods) && ok
	ok = q.check_field(diffs, "inp.over", e.over, a.over) && ok
	ok = q.check_field(diffs, "inp.chrome", e.chrome, a.chrome) && ok
	ok = q.check_field(diffs, "inp.other", e.other, a.other) && ok
	ok = q.check_field(diffs, "inp.nobtn", e.nobtn, a.nobtn) && ok
	ok = q.check_field(diffs, "inp.replaying", e.replaying, a.replaying) && ok
	ok = q.check_field(diffs, "inp.x", e.x, a.x) && ok
	ok = q.check_field(diffs, "inp.y", e.y, a.y) && ok
	ok = q.check_field(diffs, "inp.t", e.t, a.t) && ok
	ok = q.check_field(diffs, "inp.cam", e.cam, a.cam) && ok
	ok = q.check_field(diffs, "inp.scale", e.scale, a.scale) && ok
	ok = q.check_field(diffs, "inp.mx", e.mx, a.mx) && ok
	ok = q.check_field(diffs, "inp.rel", e.rel, a.rel) && ok
	ok = q.check_field(diffs, "inp.upout", e.upout, a.upout) && ok
	ok = q.check_field(diffs, "inp.clickok", e.clickok, a.clickok) && ok
	ok = q.check_field(diffs, "inp.dt", e.dt, a.dt) && ok
	ok = q.check_field(diffs, "inp.ox", e.ox, a.ox) && ok
	ok = q.check_field(diffs, "inp.epoch", e.epoch, a.epoch) && ok
	ok = q.check_field(diffs, "inp.lay", e.lay, a.lay) && ok
	ok = q.check_field(diffs, "inp.ida", e.ida, a.ida) && ok
	ok = q.check_field(diffs, "inp.idb", e.idb, a.idb) && ok
	ok = q.check_field(diffs, "inp.tgt", e.tgt, a.tgt) && ok
	ok = q.check_field(diffs, "inp.anim", e.anim, a.anim) && ok
	ok = q.check_field(diffs, "inp.trans", e.trans, a.trans) && ok
	ok = q.check_field(diffs, "inp.spring", e.spring, a.spring) && ok
	ok = q.check_field(diffs, "inp.gl", e.gl, a.gl) && ok
	ok = q.check_field(diffs, "inp.px", e.px, a.px) && ok
	ok = q.check_field(diffs, "inp.rx", e.rx, a.rx) && ok
	return ok
}

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, e: St_Exp, a: Snap) -> bool {
	ok := q.check_field(diffs, fname(pfx, "phase"), e.phase, a.phase)
	ok = q.check_field(diffs, fname(pfx, "trig"), e.trig, a.trig) && ok
	ok = q.check_field(diffs, fname(pfx, "owned"), e.owned, a.owned) && ok
	ok = cf(diffs, fname(pfx, "px"), e.px, a.px) && ok
	ok = cf(diffs, fname(pfx, "py"), e.py, a.py) && ok
	ok = cf(diffs, fname(pfx, "ax"), e.ax, a.ax) && ok
	ok = cf(diffs, fname(pfx, "ac"), e.ac, a.ac) && ok
	ok = cf(diffs, fname(pfx, "cam"), e.cam, a.cam) && ok
	ok = cf(diffs, fname(pfx, "scale"), e.scale, a.scale) && ok
	ok = cf(diffs, fname(pfx, "mx"), e.mx, a.mx) && ok
	ok = q.check_field(diffs, fname(pfx, "hist.len"), len(e.hist), a.n) && ok
	for i in 0 ..< min(len(e.hist), a.n) {
		lbl := fmt.tprintf("%s.hist[%d]", pfx, i)
		ok = q.check_field(diffs, fname(lbl, "t"), f32(e.hist[i].t) / 1024, a.hist[i].t) && ok
		ok = cf(diffs, fname(lbl, "c"), e.hist[i].c, a.hist[i].cam) && ok
	}
	ok = q.check_field(diffs, fname(pfx, "glide.has"), e.glide.has, a.glide_has) && ok
	ok = cf(diffs, fname(pfx, "glide.pos"), e.glide.pos, a.gpos) && ok
	ok = cf(diffs, fname(pfx, "glide.vel"), e.glide.vel, a.gvel) && ok
	return ok
}

compare_pl :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, e: Pl_Exp, a: Pl_Act) -> bool {
	tgt: i128 = -1
	if id, has := a.snap.target.?; has {
		tgt = i128(id)
	}
	ok := cf(diffs, fname(pfx, "cam"), e.cam, a.snap.camera)
	ok = cf(diffs, fname(pfx, "ox"), e.ox, a.snap.origin.x) && ok
	ok = q.check_field(diffs, fname(pfx, "epoch"), i128(e.epoch), i128(a.snap.layout_epoch)) && ok
	ok = q.check_field(diffs, fname(pfx, "tgt"), e.tgt, tgt) && ok
	ok = q.check_field(diffs, fname(pfx, "anim"), e.anim, a.snap.animating) && ok
	ok = q.check_field(diffs, fname(pfx, "moved"), e.moved, a.moved) && ok
	return ok
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "op", e.op, OP_NAMES[st.op])
	ok = compare_in(diffs, e.inp, st.inp) && ok
	ok = compare_snap(diffs, "pre", e.pre, st.pre) && ok
	ok = compare_snap(diffs, "st", e.st, snap_of(&st.d, &st.up)) && ok
	ok = q.check_field(diffs, "res.k", e.res.k, kind_code(st.res.kind)) && ok
	ok = cf(diffs, "res.v", e.res.v, st.res.value) && ok
	ok = q.check_field(diffs, "obs.elig", e.obs.elig, st.obs.elig) && ok
	ok = q.check_field(diffs, "obs.matched", e.obs.matched, st.obs.matched) && ok
	ok = q.check_field(diffs, "obs.gate", e.obs.gate, st.obs.gate) && ok
	ok = q.check_field(diffs, "obs.consumed", e.obs.consumed, st.obs.consumed) && ok
	ok = q.check_field(diffs, "obs.whas", e.obs.whas, st.obs.whas) && ok
	ok = cf(diffs, "obs.wval", e.obs.wval, st.obs.wval) && ok
	ok = compare_pl(diffs, "pl", e.pl, st.pl) && ok
	ok = compare_pl(diffs, "plpre", e.plpre, st.plpre) && ok
	ok = q.check_field(diffs, "clk.valid", e.clk.valid, st.clk.valid) && ok
	ok = q.check_field(diffs, "clk.h1", e.clk.h1, st.clk.h1) && ok
	ok = q.check_field(diffs, "clk.h2", e.clk.h2, st.clk.h2) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	st^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "emaki_strip_gesture",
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
