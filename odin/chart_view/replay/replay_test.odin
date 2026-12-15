package main

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import q "../../../vendor/raven/quint-odin"

// Scripted checks of the replay adapter, independent of any Quint trace: typed inputs drive
// the production chart and the actual snapshot is read back. The ITF-level tests replay
// hand-derived rows (never taken from the implementation) through q.replay_trace and mutate
// one expected field at a time: each mutation must fail at exactly that row and field. The
// last tests corrupt the implementation state and expect the comparison to notice.

labels_of :: proc(ids: ..int) -> Labels {
	l: Labels
	l.n = len(ids)
	for id, i in ids {
		l.ids[i] = id
	}
	return l
}

init_of :: proc(n, w: int, labels: Labels, mode: int) -> Action {
	return Action{op = "init", init = Snap{n = n, w = w, labels = labels, mode = mode}}
}

at :: proc(x, y: int) -> In_E {
	return In_E{x = x, y = y}
}

whl :: proc(x, y, dx, dy: int) -> In_E {
	return In_E{x = x, y = y, dx = dx, dy = dy}
}

fresh :: proc(t: ^testing.T, s: ^State, a: Action) -> bool {
	ok := apply_init(s, a)
	testing.expect(t, ok, "init accepted")
	return ok
}

act :: proc(t: ^testing.T, s: ^State, op: string, i: In_E = {}) -> bool {
	ok := apply_step(s, Action{op = op, inp = i})
	testing.expectf(t, ok, "action %s accepted by the adapter", op)
	return ok
}

snap_of :: proc(t: ^testing.T, s: ^State) -> Snap {
	clear_bad(&s.bad)
	r := snapshot(s)
	testing.expectf(t, len(s.bad) == 0, "observations are whole points: %v", s.bad[:])
	return r
}

expect_effs :: proc(t: ^testing.T, s: ^State, want: ..Eff_E) {
	testing.expect_value(t, s.effs.n, len(want))
	for w, i in want {
		if i < s.effs.n {
			testing.expect_value(t, s.effs.items[i], w)
		}
	}
}

// ---------------------------------------------------------------------------
// Input validation

@(test)
test_valid_inputs_accepts_and_rejects :: proc(t: ^testing.T) {
	testing.expect(t, valid_inputs(Action{op = "move", inp = at(100, 50)}))
	testing.expect(t, valid_inputs(Action{op = "wheel", inp = In_E{x = 1, y = 2, dx = -3, dy = 4, shift = true}}))
	testing.expect(t, valid_inputs(Action{op = "leave"}))
	testing.expect(t, valid_inputs(Action{op = "refresh", inp = In_E{n = 21, labels = labels_of(0, 1, 2)}}))
	testing.expect(t, valid_inputs(Action{op = "resize", inp = In_E{w = 200}}))
	testing.expect(t, valid_inputs(Action{op = "toggle", inp = In_E{idx = -1}}))

	testing.expect(t, !valid_inputs(Action{op = "nope"}), "unknown op")
	testing.expect(t, !valid_inputs(Action{}), "empty op literal")
	testing.expect(t, !valid_inputs(Action{op = "leave", inp = at(1, 0)}), "unused x must be reset")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = In_E{x = 1, dy = 1}}), "unused dy must be reset")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = In_E{shift = true}}), "unused shift must be reset")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = In_E{idx = 1}}), "unused idx must be reset")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = In_E{n = 1}}), "unused n must be reset")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = In_E{labels = labels_of(0)}}), "unused labels must be reset")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = In_E{w = 200}}), "unused w must be reset")
	testing.expect(t, !valid_inputs(Action{op = "move", inp = at(MAX_COORD + 1, 0)}), "x range")
	testing.expect(t, !valid_inputs(Action{op = "wheel", inp = whl(0, 0, 0, -MAX_COORD - 1)}), "dy range")
	testing.expect(t, !valid_inputs(Action{op = "refresh", inp = In_E{n = MAX_BUCKETS + 1}}), "bucket count range")
	testing.expect(t, !valid_inputs(Action{op = "refresh", inp = In_E{n = -1}}), "negative bucket count")
	testing.expect(t, !valid_inputs(Action{op = "refresh", inp = In_E{n = 1, labels = labels_of(10)}}), "label id range")
	testing.expect(t, !valid_inputs(Action{op = "refresh", inp = In_E{n = 1, labels = Labels{n = MAX_LABELS + 1}}}), "label count")
	testing.expect(t, !valid_inputs(Action{op = "refresh", inp = In_E{n = 1, labels = labels_of(-1)}}), "negative label id")
	testing.expect(t, !valid_inputs(Action{op = "resize"}), "resize needs a width")
	testing.expect(t, !valid_inputs(Action{op = "resize", inp = In_E{w = MAX_PLOT_W + 1}}), "width range")
	testing.expect(t, !valid_inputs(Action{op = "toggle", inp = In_E{idx = 10}}), "toggle index range")
	testing.expect(t, !valid_inputs(Action{op = "toggle", inp = In_E{idx = -2}}), "toggle index lower range")
	bad_pad := Action{op = "leave"}
	bad_pad.inp.labels.ids[3] = 1 // a stale id past the declared count
	testing.expect(t, !valid_inputs(bad_pad), "label padding must be zero")
}

@(test)
test_init_validation_and_reset_inputs :: proc(t: ^testing.T) {
	testing.expect(t, valid_init(init_of(20, 300, labels_of(0, 1, 2), 1)))
	testing.expect(t, valid_init(init_of(0, 200, labels_of(), 0)))
	testing.expect(t, !valid_init(init_of(-1, 300, labels_of(), 1)), "bucket count")
	testing.expect(t, !valid_init(init_of(MAX_BUCKETS + 1, 300, labels_of(), 1)), "bucket count upper")
	testing.expect(t, !valid_init(init_of(1, 0, labels_of(), 1)), "plot width")
	testing.expect(t, !valid_init(init_of(1, 300, labels_of(), 3)), "mode upper")
	testing.expect(t, !valid_init(init_of(1, 300, labels_of(), -1)), "mode lower")
	testing.expect(t, !valid_init(init_of(1, 300, labels_of(11), 1)), "label id")
	not_init := init_of(1, 300, labels_of(), 1)
	not_init.op = "move"
	testing.expect(t, !valid_init(not_init), "wrong op")
	set_input := init_of(1, 300, labels_of(), 1)
	set_input.inp.x = 5
	testing.expect(t, !valid_init(set_input), "an init row must carry the reset input")

	s: State
	defer cleanup(&s)
	testing.expect(t, !apply_init(&s, init_of(1, 300, labels_of(), 7)), "bad mode is rejected, not clamped")
	testing.expect(t, !apply_step(&s, Action{op = "leave"}), "a step before init is rejected")
}

// ---------------------------------------------------------------------------
// Scripted flows (the named model traces re-derived by hand against production)

@(test)
test_refresh_pin_and_legend_flags :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0, 1, 2), 1)) {return}
	defer cleanup(&s)

	e := snap_of(t, &s)
	testing.expect_value(t, e.off, 500)
	testing.expect(t, e.pin)
	testing.expect_value(t, e.n, 20)
	testing.expect_value(t, e.w, 300)
	testing.expect_value(t, e.labels, labels_of(0, 1, 2))
	testing.expect_value(t, e.mode, 1)

	act(t, &s, "wheel", whl(100, 50, 60, 0))
	e = snap_of(t, &s)
	testing.expect_value(t, e.off, 440)
	testing.expect(t, !e.pin)
	testing.expect(t, s.cons)
	expect_effs(t, &s)

	act(t, &s, "refresh", In_E{n = 21, labels = labels_of(0, 1, 2)})
	e = snap_of(t, &s)
	testing.expect_value(t, e.off, 440)
	testing.expect(t, !e.pin)
	testing.expect_value(t, e.n, 21)

	act(t, &s, "latest")
	e = snap_of(t, &s)
	testing.expect_value(t, e.off, 540)
	testing.expect(t, e.pin && s.cons)

	act(t, &s, "start")
	e = snap_of(t, &s)
	testing.expect_value(t, e.off, 0)
	testing.expect(t, !e.pin && s.cons)

	act(t, &s, "toggle", In_E{idx = 1})
	e = snap_of(t, &s)
	testing.expect(t, e.vis.flag[0] && !e.vis.flag[1] && e.vis.flag[2])
	expect_effs(t, &s, Eff_E{1, 1, 0})

	act(t, &s, "refresh", In_E{n = 20, labels = labels_of(0, 1, 2)})
	e = snap_of(t, &s)
	testing.expect(t, !e.vis.flag[1], "same ordered labels keep the flags")

	act(t, &s, "refresh", In_E{n = 20, labels = labels_of(1, 0, 2)})
	e = snap_of(t, &s)
	testing.expect(t, e.vis.flag[0] && e.vis.flag[1] && e.vis.flag[2], "new label order resets the flags")

	act(t, &s, "toggle", In_E{idx = 7})
	expect_effs(t, &s)
	testing.expect_value(t, len(s.bad), 0)
}

@(test)
test_hover_dedup_and_dismissal :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0, 1), 1)) {return}
	defer cleanup(&s)

	act(t, &s, "move", at(100, 50))
	e := snap_of(t, &s)
	testing.expect(t, e.hov_has)
	testing.expect_value(t, e.hov_idx, 13)
	expect_effs(t, &s, Eff_E{0, 1, 13})
	testing.expect(t, !s.cons)

	act(t, &s, "move", at(100, 50))
	expect_effs(t, &s)

	act(t, &s, "move", at(300, 50))
	e = snap_of(t, &s)
	testing.expect_value(t, e.hov_idx, 18)
	expect_effs(t, &s, Eff_E{0, 1, 18})

	act(t, &s, "move", at(349, 50)) // one point past the plot
	e = snap_of(t, &s)
	testing.expect(t, !e.hov_has)
	expect_effs(t, &s, Eff_E{0, 0, 0})

	act(t, &s, "move", at(300, 50))
	act(t, &s, "leave")
	expect_effs(t, &s, Eff_E{0, 0, 0})

	act(t, &s, "move", at(100, 50))
	act(t, &s, "resize", In_E{w = 200})
	e = snap_of(t, &s)
	testing.expect(t, !e.hov_has, "a resize that moves the slot dismisses the hover")
	expect_effs(t, &s, Eff_E{0, 0, 0})
	testing.expect_value(t, e.w, 200)
	testing.expect_value(t, e.off, 600)
}

@(test)
test_click_pan_and_legend_press :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0, 1), 1)) {return}
	defer cleanup(&s)

	act(t, &s, "down", at(100, 50))
	e := snap_of(t, &s)
	testing.expect(t, e.cp.act && e.cp.click && s.cons)
	testing.expect_value(t, e.cp.cidx, 13)
	act(t, &s, "drag", at(101, 50))
	testing.expect(t, s.cons)
	testing.expect_value(t, snap_of(t, &s).off, 500)
	act(t, &s, "up", at(101, 50))
	expect_effs(t, &s, Eff_E{2, 13, 0})
	testing.expect(t, !snap_of(t, &s).cp.act && s.cons)

	act(t, &s, "down", at(100, 50))
	act(t, &s, "drag", at(120, 50))
	e = snap_of(t, &s)
	testing.expect(t, e.cp.latched)
	testing.expect_value(t, e.off, 480)
	act(t, &s, "drag", at(100, 50))
	act(t, &s, "up", at(100, 50))
	expect_effs(t, &s)

	act(t, &s, "down", at(10, 190))
	e = snap_of(t, &s)
	testing.expect(t, e.press_has && e.press_idx == 0 && s.cons)
	act(t, &s, "up", at(10, 190))
	expect_effs(t, &s, Eff_E{1, 0, 0})
	e = snap_of(t, &s)
	testing.expect(t, !e.vis.flag[0] && e.vis.flag[1])

	act(t, &s, "down", at(10, 190))
	act(t, &s, "up", at(60, 190)) // released on another entry
	expect_effs(t, &s)
	testing.expect(t, !snap_of(t, &s).vis.flag[0])
}

@(test)
test_edge_pan_and_cancel :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0), 1)) {return}
	defer cleanup(&s)

	act(t, &s, "start")
	act(t, &s, "down", at(100, 50))
	act(t, &s, "drag", at(140, 50))
	expect_effs(t, &s)
	testing.expect_value(t, snap_of(t, &s).cp.acc, -40)
	act(t, &s, "drag", at(180, 50))
	expect_effs(t, &s, Eff_E{3, -1, 0})
	testing.expect_value(t, snap_of(t, &s).cp.acc, 0)
	act(t, &s, "up", at(180, 50))

	act(t, &s, "latest")
	act(t, &s, "down", at(100, 50))
	act(t, &s, "cancel")
	e := snap_of(t, &s)
	testing.expect(t, !e.cp.act && !e.cp.click)
	act(t, &s, "up", at(100, 50))
	expect_effs(t, &s)
	testing.expect(t, !s.cons, "a stale release is not consumed")

	act(t, &s, "move", at(100, 50))
	act(t, &s, "cancel")
	testing.expect(t, !snap_of(t, &s).hov_has)
	expect_effs(t, &s, Eff_E{0, 0, 0})
}

@(test)
test_tooltip_panel_modes :: proc(t: ^testing.T) {
	// RowsOnly: travel at most 20.
	{
		s: State
		if !fresh(t, &s, init_of(20, 300, labels_of(0, 1), 1)) {return}
		defer cleanup(&s)
		act(t, &s, "move", at(200, 60))
		testing.expect_value(t, snap_of(t, &s).hov_idx, 16)
		act(t, &s, "move", at(90, 50)) // the bridge keeps the hover
		testing.expect(t, snap_of(t, &s).hov_has)
		expect_effs(t, &s)
		act(t, &s, "wheel", whl(120, 50, 0, -5))
		testing.expect_value(t, snap_of(t, &s).trav, 5)
		testing.expect(t, s.cons)
		act(t, &s, "wheel", whl(120, 50, 0, -50))
		testing.expect_value(t, snap_of(t, &s).trav, 20)
		act(t, &s, "wheel", whl(120, 50, 0, 50))
		testing.expect_value(t, snap_of(t, &s).trav, 0)
		act(t, &s, "wheel", whl(120, 50, 0, 0))
		testing.expect(t, !s.cons)
		act(t, &s, "down", at(120, 50)) // a panel press pans and never clicks
		e := snap_of(t, &s)
		testing.expect(t, e.cp.act && !e.cp.click && !e.hov_has && s.cons)
		expect_effs(t, &s, Eff_E{0, 0, 0})
	}
	// WholePanel: travel at most 35, a bucket transition resets it.
	{
		s: State
		if !fresh(t, &s, init_of(20, 300, labels_of(0, 1), 2)) {return}
		defer cleanup(&s)
		act(t, &s, "move", at(200, 60))
		act(t, &s, "wheel", whl(120, 50, 0, -50))
		testing.expect_value(t, snap_of(t, &s).trav, 35)
		act(t, &s, "wheel", whl(120, 50, 0, -20))
		testing.expect_value(t, snap_of(t, &s).trav, 35)
		act(t, &s, "wheel", whl(120, 50, 0, 100))
		testing.expect_value(t, snap_of(t, &s).trav, 0)
		act(t, &s, "wheel", whl(120, 50, 0, -20))
		testing.expect_value(t, snap_of(t, &s).trav, 20)
		act(t, &s, "move", at(300, 60))
		e := snap_of(t, &s)
		testing.expect_value(t, e.hov_idx, 18)
		testing.expect_value(t, e.trav, 0)
		expect_effs(t, &s, Eff_E{0, 1, 18})
	}
	// None: a panel that fits never captures the wheel.
	{
		s: State
		if !fresh(t, &s, init_of(20, 300, labels_of(0, 1), 0)) {return}
		defer cleanup(&s)
		act(t, &s, "move", at(200, 60))
		act(t, &s, "wheel", whl(120, 50, 0, -10))
		testing.expect(t, !s.cons)
		testing.expect_value(t, snap_of(t, &s).trav, 0)
		act(t, &s, "wheel", whl(120, 50, 60, 0))
		testing.expect(t, !s.cons)
		e := snap_of(t, &s)
		testing.expect(t, e.hov_has)
		testing.expect_value(t, e.off, 500)
	}
}

@(test)
test_resize_to_same_width_keeps_the_press :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0, 1), 1)) {return}
	defer cleanup(&s)
	act(t, &s, "down", at(100, 50))
	act(t, &s, "resize", In_E{w = 300})
	e := snap_of(t, &s)
	testing.expect(t, e.cp.act && e.cp.click, "an unchanged placement keeps the press")
	testing.expect(t, !s.cons)
	expect_effs(t, &s)
	act(t, &s, "resize", In_E{w = 200})
	e = snap_of(t, &s)
	testing.expect(t, e.cp.act && !e.cp.click, "a real resize cancels only the click")
	testing.expect_value(t, e.off, 600)
	testing.expect(t, e.pin)
	act(t, &s, "up", at(100, 50))
	expect_effs(t, &s)
	testing.expect(t, !snap_of(t, &s).cp.act && s.cons)
}

@(test)
test_empty_chart_is_inert :: proc(t: ^testing.T) {
	s: State
	if !fresh(t, &s, init_of(0, 200, labels_of(), 0)) {return}
	defer cleanup(&s)
	for op in ([?]string{"move", "down", "drag", "up"}) {
		act(t, &s, op, at(100, 50))
	}
	act(t, &s, "wheel", whl(100, 50, 10, 0))
	e := snap_of(t, &s)
	testing.expect(t, !e.hov_has && !e.cp.act && !e.press_has)
	testing.expect_value(t, e.off, 0)
}

// ---------------------------------------------------------------------------
// ITF-level mutation checks

Row :: struct {
	op:   string,
	inp:  In_E,
	st:   Snap,
	pre:  Snap,
	effs: Effs,
	cons: bool,
}

ROWS :: 4

one_eff :: proc(k, a, b: int) -> Effs {
	e: Effs
	e.n = 1
	e.items[0] = Eff_E{k, a, b}
	return e
}

// init, wheel (unpins), move (hover), toggle (legend): derived from the model by hand.
good_rows :: proc() -> [ROWS]Row {
	s0 := Snap {
		n      = 20,
		w      = 300,
		labels = labels_of(0, 1, 2),
		vis    = Vis{3, {true, true, true, false}},
		off    = 500,
		pin    = true,
		mode   = 1,
	}
	s1 := s0
	s1.off = 440
	s1.pin = false
	s2 := s1
	s2.hov_has = true
	s2.hov_idx = 12 // (440 + (100 - 48)) / 40
	s3 := s2
	s3.vis.flag[1] = false
	return [ROWS]Row {
		{op = "init", st = s0, pre = s0},
		{op = "wheel", inp = whl(100, 50, 60, 0), st = s1, pre = s0, cons = true},
		{op = "move", inp = at(100, 50), st = s2, pre = s1, effs = one_eff(0, 1, 12)},
		{op = "toggle", inp = In_E{idx = 1}, st = s3, pre = s2, effs = one_eff(1, 1, 0)},
	}
}

write_int_list :: proc(sb: ^strings.Builder, ids: [MAX_LABELS]int, n: int) {
	strings.write_string(sb, "[")
	for i in 0 ..< n {
		if i > 0 {
			strings.write_string(sb, ",")
		}
		fmt.sbprintf(sb, "%d", ids[i])
	}
	strings.write_string(sb, "]")
}

write_bool_list :: proc(sb: ^strings.Builder, flags: [MAX_LABELS]bool, n: int) {
	strings.write_string(sb, "[")
	for i in 0 ..< n {
		if i > 0 {
			strings.write_string(sb, ",")
		}
		fmt.sbprintf(sb, "%t", flags[i])
	}
	strings.write_string(sb, "]")
}

write_in :: proc(sb: ^strings.Builder, i: In_E) {
	fmt.sbprintf(sb, `{{"x":%d,"y":%d,"dx":%d,"dy":%d,"shift":%t,"n":%d,"w":%d,"labels":`, i.x, i.y, i.dx, i.dy, i.shift, i.n, i.w)
	write_int_list(sb, i.labels.ids, i.labels.n)
	fmt.sbprintf(sb, `,"idx":%d}}`, i.idx)
}

write_snap :: proc(sb: ^strings.Builder, e: Snap) {
	fmt.sbprintf(sb, `{{"n":%d,"w":%d,"labels":`, e.n, e.w)
	write_int_list(sb, e.labels.ids, e.labels.n)
	strings.write_string(sb, `,"vis":`)
	write_bool_list(sb, e.vis.flag, e.vis.n)
	fmt.sbprintf(
		sb,
		`,"off":%d,"pin":%t,"hov":{{"has":%t,"idx":%d}},"cp":{{"act":%t,"last":%d,"down":%d,"latched":%t,"maxd":%d,"click":%t,"cidx":%d,"acc":%d}},"press":{{"has":%t,"idx":%d}},"trav":%d,"mode":%d}}`,
		e.off, e.pin, e.hov_has, e.hov_idx,
		e.cp.act, e.cp.last, e.cp.down, e.cp.latched, e.cp.maxd, e.cp.click, e.cp.cidx, e.cp.acc,
		e.press_has, e.press_idx, e.trav, e.mode,
	)
}

write_effs :: proc(sb: ^strings.Builder, e: Effs) {
	strings.write_string(sb, "[")
	for i in 0 ..< e.n {
		if i > 0 {
			strings.write_string(sb, ",")
		}
		fmt.sbprintf(sb, `{{"k":%d,"a":%d,"b":%d}}`, e.items[i].k, e.items[i].a, e.items[i].b)
	}
	strings.write_string(sb, "]")
}

trace_json :: proc(rows: [ROWS]Row) -> string {
	sb := strings.builder_make(context.temp_allocator)
	strings.write_string(&sb, `{"#meta":{"source":"hand-derived from chart.qnt"},"vars":["op","inp","st","pre","effs","cons"],"states":[`)
	for r, i in rows {
		if i > 0 {
			strings.write_string(&sb, ",\n")
		}
		fmt.sbprintf(&sb, `{{"#meta":{{"index":%d}},"op":"%s","inp":`, i, r.op)
		write_in(&sb, r.inp)
		strings.write_string(&sb, `,"st":`)
		write_snap(&sb, r.st)
		strings.write_string(&sb, `,"pre":`)
		write_snap(&sb, r.pre)
		strings.write_string(&sb, `,"effs":`)
		write_effs(&sb, r.effs)
		fmt.sbprintf(&sb, `,"cons":%t}}`, r.cons)
	}
	strings.write_string(&sb, "]}")
	return strings.to_string(sb)
}

run_trace :: proc(t: ^testing.T, src: string) -> (ok: bool, f: q.Failure, track: ^mem.Tracking_Allocator) {
	track = new(mem.Tracking_Allocator)
	mem.tracking_allocator_init(track, context.allocator)
	context.allocator = mem.tracking_allocator(track)
	tr: q.Trace
	err := q.parse_trace(&tr, transmute([]byte)src, context.allocator)
	testing.expectf(t, err == nil, "trace should parse: %s", q.error_string(err))
	if err != nil {
		return false, {}, track
	}
	ok = q.replay_trace(driver(), &tr, "inline.itf.json", &f)
	q.destroy_trace(&tr)
	return
}

finish :: proc(t: ^testing.T, f: ^q.Failure, track: ^mem.Tracking_Allocator) {
	backing := track.backing
	context.allocator = mem.tracking_allocator(track)
	q.destroy_failure(f)
	testing.expectf(t, len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
	testing.expectf(t, len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
	mem.tracking_allocator_destroy(track)
	free(track, backing)
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "chart",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
}

@(test)
test_good_hand_derived_trace_replays_without_leaks :: proc(t: ^testing.T) {
	ok, f, track := run_trace(t, trace_json(good_rows()))
	testing.expectf(t, ok, "failure: kind %v step %d diffs %v", f.kind, f.step, f.diffs)
	finish(t, &f, track)
}

Mutation :: struct {
	row:      int,
	field:    string,
	expected: string,
	actual:   string,
	mutate:   proc(r: ^[ROWS]Row),
}

@(test)
test_mutated_rows_fail_at_the_intended_row_and_field :: proc(t: ^testing.T) {
	cases := [?]Mutation {
		// The init row: every group of modeled fields.
		{0, "st.off", "499", "500", proc(r: ^[ROWS]Row) {r[0].st.off = 499}},
		{0, "st.pin", "false", "true", proc(r: ^[ROWS]Row) {r[0].st.pin = false}},
		{0, "st.vis[1]", "false", "true", proc(r: ^[ROWS]Row) {r[0].st.vis.flag[1] = false}},
		{0, "st.hov.has", "true", "false", proc(r: ^[ROWS]Row) {r[0].st.hov_has = true}},
		{0, "st.cp.act", "true", "false", proc(r: ^[ROWS]Row) {r[0].st.cp.act = true}},
		{0, "st.cp.acc", "7", "0", proc(r: ^[ROWS]Row) {r[0].st.cp.acc = 7}},
		{0, "st.press.has", "true", "false", proc(r: ^[ROWS]Row) {r[0].st.press_has = true}},
		{0, "st.trav", "3", "0", proc(r: ^[ROWS]Row) {r[0].st.trav = 3}},
		{0, "pre.off", "0", "500", proc(r: ^[ROWS]Row) {r[0].pre.off = 0}},
		{0, "effs.len", "1", "0", proc(r: ^[ROWS]Row) {r[0].effs = one_eff(0, 0, 0)}},
		{0, "cons", "true", "false", proc(r: ^[ROWS]Row) {r[0].cons = true}},
		// The wheel row.
		{1, "st.off", "441", "440", proc(r: ^[ROWS]Row) {r[1].st.off = 441}},
		{1, "st.pin", "true", "false", proc(r: ^[ROWS]Row) {r[1].st.pin = true}},
		{1, "cons", "false", "true", proc(r: ^[ROWS]Row) {r[1].cons = false}},
		{1, "effs.len", "1", "0", proc(r: ^[ROWS]Row) {r[1].effs = one_eff(0, 1, 3)}},
		{1, "pre.off", "499", "500", proc(r: ^[ROWS]Row) {r[1].pre.off = 499}},
		{1, "pre.pin", "false", "true", proc(r: ^[ROWS]Row) {r[1].pre.pin = false}},
		// The hover row.
		{2, "st.hov.idx", "13", "12", proc(r: ^[ROWS]Row) {r[2].st.hov_idx = 13}},
		{2, "st.hov.has", "false", "true", proc(r: ^[ROWS]Row) {r[2].st.hov_has = false}},
		{2, "effs[0].b", "13", "12", proc(r: ^[ROWS]Row) {r[2].effs.items[0].b = 13}},
		{2, "effs[0].a", "0", "1", proc(r: ^[ROWS]Row) {r[2].effs.items[0].a = 0}},
		{2, "effs[0].k", "1", "0", proc(r: ^[ROWS]Row) {r[2].effs.items[0].k = 1}},
		{2, "effs.len", "0", "1", proc(r: ^[ROWS]Row) {r[2].effs = {}}},
		{2, "cons", "true", "false", proc(r: ^[ROWS]Row) {r[2].cons = true}},
		{2, "st.cp.act", "true", "false", proc(r: ^[ROWS]Row) {r[2].st.cp.act = true}},
		{2, "st.trav", "5", "0", proc(r: ^[ROWS]Row) {r[2].st.trav = 5}},
		{2, "pre.hov.has", "true", "false", proc(r: ^[ROWS]Row) {r[2].pre.hov_has = true}},
		// The legend row.
		{3, "st.vis[1]", "true", "false", proc(r: ^[ROWS]Row) {r[3].st.vis.flag[1] = true}},
		{3, "st.vis.len", "2", "3", proc(r: ^[ROWS]Row) {r[3].st.vis.n = 2}},
		{3, "effs.len", "0", "1", proc(r: ^[ROWS]Row) {r[3].effs = {}}},
		{3, "effs[0].a", "2", "1", proc(r: ^[ROWS]Row) {r[3].effs.items[0].a = 2}},
		{3, "effs[0].b", "1", "0", proc(r: ^[ROWS]Row) {r[3].effs.items[0].b = 1}},
		{3, "st.press.has", "true", "false", proc(r: ^[ROWS]Row) {r[3].st.press_has = true}},
		{3, "pre.vis[1]", "false", "true", proc(r: ^[ROWS]Row) {r[3].pre.vis.flag[1] = false}},
		{3, "st.hov.idx", "11", "12", proc(r: ^[ROWS]Row) {r[3].st.hov_idx = 11}},
	}
	for c in cases {
		// The init choice (st.n, st.w, st.labels, st.mode of row 0) configures the chart that
		// is built, so it is not mutated here; see test_init_choice_mismatch_is_detected.
		rows := good_rows()
		c.mutate(&rows)
		ok, f, track := run_trace(t, trace_json(rows))
		testing.expectf(t, !ok, "mutation of %s at row %d replayed clean", c.field, c.row)
		testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
		testing.expect_value(t, f.step, c.row)
		found := false
		for d in f.diffs {
			if d.field == c.field {
				found = true
				testing.expect_value(t, d.expected, c.expected)
				testing.expect_value(t, d.actual, c.actual)
			}
		}
		testing.expectf(t, found, "no diff for %s at row %d (diffs %v)", c.field, c.row, f.diffs)
		finish(t, &f, track)
	}
}

@(test)
test_init_choice_mismatch_is_detected :: proc(t: ^testing.T) {
	// The init row carries the model's random choice. If a trace claims an inconsistent
	// initial state for that choice (the offset of a different width), the comparison fails.
	rows := good_rows()
	rows[0].st.w = 200 // the chart is built 200 wide, so off = 600, not the claimed 500
	ok, f, track := run_trace(t, trace_json(rows))
	testing.expect(t, !ok)
	testing.expect_value(t, f.kind, q.Failure_Kind.State_Mismatch)
	testing.expect_value(t, f.step, 0)
	found := false
	for d in f.diffs {
		if d.field == "st.off" {
			found = true
			testing.expect_value(t, d.expected, "500")
			testing.expect_value(t, d.actual, "600")
		}
	}
	testing.expectf(t, found, "no st.off diff: %v", f.diffs)
	finish(t, &f, track)
}

@(test)
test_malformed_rows_are_rejected_with_the_right_kind :: proc(t: ^testing.T) {
	good := strings.clone(trace_json(good_rows()))
	defer delete(good)
	Bad :: struct {
		from, to: string,
		kind:     q.Failure_Kind,
		step:     int,
	}
	cases := [?]Bad {
		{`"labels":[],"idx":0}`, `"labels":[]}`, .Decode, 0}, // a missing input field
		{`"hov":{"has":false,"idx":0}`, `"hov":{"has":false,"idx":0,"extra":1}`, .Decode, 0}, // an extra nested field
		{`"shift":false`, `"shift":0`, .Decode, 0}, // a mistyped input
		{`"pin":true`, `"pin":1`, .Decode, 0}, // a mistyped state field
		{`"labels":[0,1,2],"vis"`, `"labels":[0,1,2,3,4],"vis"`, .Decode, 0}, // too many labels
		{`"hov":{"has":false,"idx":0}`, `"hov":{"has":false}`, .Decode, 0}, // a missing nested field
		{`"mode":1}`, `"mode":3}`, .Action_Rejected, 0}, // init mode out of range
		{`"op":"wheel"`, `"op":"bogus"`, .Action_Rejected, 1}, // an unknown op
		{`"op":"wheel"`, `"op":"init"`, .Action_Rejected, 1}, // init mid trace
		{`"x":100,`, `"x":20000,`, .Action_Rejected, 1}, // a coordinate out of range
		{`"op":"toggle","inp":{"x":0`, `"op":"toggle","inp":{"x":5`, .Action_Rejected, 3}, // an unused input set
		{`"labels":[],"idx":1}`, `"labels":[],"idx":10}`, .Action_Rejected, 3}, // an index out of range
	}
	for c in cases {
		src, _ := strings.replace(good, c.from, c.to, 1, context.temp_allocator)
		testing.expectf(t, src != good, "the mutation %q applied", c.from)
		ok, f, track := run_trace(t, src)
		testing.expectf(t, !ok, "malformed trace (%s) replayed clean", c.from)
		testing.expect_value(t, f.kind, c.kind)
		testing.expect_value(t, f.step, c.step)
		finish(t, &f, track)
	}
}

// ---------------------------------------------------------------------------
// Corrupted implementation state must fail the comparison

Corruption :: struct {
	field:   string,
	corrupt: proc(s: ^State),
}

@(test)
test_corrupted_implementation_state_is_detected :: proc(t: ^testing.T) {
	cases := [?]Corruption {
		{"st.pin", proc(s: ^State) {s.c.pinned = !s.c.pinned}},
		{"st.hov.has", proc(s: ^State) {s.c.hover_has = true}},
		{"st.cp.act", proc(s: ^State) {s.c.cap.active = true}},
		{"st.cp.acc", proc(s: ^State) {s.c.cap.edge_accum = 5}},
		{"st.press.has", proc(s: ^State) {s.c.press_has = true}},
		{"st.vis[0]", proc(s: ^State) {s.c.data.visible[0] = false}},
		{"st.mode", proc(s: ^State) {s.c.fixture.scroll_mode = .WholePanel}},
		{"st.trav", proc(s: ^State) {s.c.tt_travel = 4}},
		{"st.w", proc(s: ^State) {s.c.bounds.width += 10}},
	}
	for c in cases {
		s: State
		if !fresh(t, &s, init_of(20, 300, labels_of(0, 1, 2), 1)) {return}
		want := snap_of(t, &s)
		e := Expected {
			action = Action{op = "init"},
			st     = want,
			pre    = want,
		}
		diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
		testing.expectf(t, compare(&s, e, &diffs), "the untouched state agrees: %v", diffs[:])

		c.corrupt(&s)
		clear(&diffs)
		testing.expectf(t, !compare(&s, e, &diffs), "corrupting %s was not detected", c.field)
		found := false
		for d in diffs {
			if d.field == c.field {
				found = true
			}
		}
		testing.expectf(t, found, "no diff for %s: %v", c.field, diffs[:])
		cleanup(&s)
	}
}

@(test)
test_independent_invariant_catches_a_wrong_model :: proc(t: ^testing.T) {
	// A model that agrees with a corrupted chart still fails: hover during capture is
	// outside the invariants even when expected equals actual.
	s: State
	if !fresh(t, &s, init_of(20, 300, labels_of(0), 1)) {return}
	defer cleanup(&s)
	s.c.hover_has = true
	s.c.hover_index = 3
	s.c.cap.active = true
	want := snap_of(t, &s)
	e := Expected {
		action = Action{op = "init"},
		st     = want,
		pre    = want,
	}
	diffs := make([dynamic]q.Field_Diff, context.temp_allocator)
	testing.expect(t, !compare(&s, e, &diffs))
	found := false
	for d in diffs {
		if d.field == "invariant no hover during capture" {
			found = true
		}
	}
	testing.expectf(t, found, "invariant diff missing: %v", diffs[:])
}

@(test)
test_state_replay_has_no_leaks_after_many_steps :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	s: State
	if !fresh(t, &s, init_of(21, 300, labels_of(0, 1, 2, 3), 2)) {
		return
	}
	ops := [?]string{"move", "down", "drag", "up", "wheel", "cancel", "latest", "start", "leave"}
	for i in 0 ..< 200 {
		op := ops[i % len(ops)]
		in_ := whl((i * 37) % 400, (i * 53) % 220, (i % 7) * 20 - 60, (i % 5) * 10 - 20)
		if op == "leave" || op == "cancel" || op == "latest" || op == "start" {
			in_ = {}
		} else if op != "wheel" {
			in_ = at(in_.x, in_.y)
		}
		testing.expect(t, apply_step(&s, Action{op = op, inp = in_}))
		clear_bad(&s.bad)
		snap := snapshot(&s)
		testing.expectf(t, len(s.bad) == 0, "step %d (%s): %v", i, op, s.bad[:])
		testing.expect(t, snap.off >= 0)
	}
	cleanup(&s)
	testing.expectf(t, len(track.allocation_map) == 0, "%d leaked allocations", len(track.allocation_map))
	testing.expectf(t, len(track.bad_free_array) == 0, "%d bad frees", len(track.bad_free_array))
}
