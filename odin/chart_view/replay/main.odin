package main

// Independent replay of odin/chart_view/chart.qnt ITF traces against the real headless
// chart interaction package (odin/chart_view/interaction).
//
// Every trace builds a fresh production ci.Chart with the fixture geometry of chart.qnt.
// Nothing from the expected state ever initializes or repairs the actual state. The only
// values read from a trace row are:
//   * the operation inputs (op, inp), used to drive the production procedures, and
//   * on the init row only, the nondeterministic init choice (bucket count, plot width, label
//     ids, panel scroll mode) taken from `st`, because the model draws them at random.
// Every other expected field is compared, never applied.
//
// Fixture (matches the header of chart.qnt):
//   chart bounds {0, 0, 48 + w, 180}, window viewport {48 + w, 600}, y axis 48, x axis 22,
//   minimum slot 40, edge pan threshold 80, click slop 3. Series i is labeled "S<id>" and
//   measured at 10 points per rune so legend entry i is [45 i, 45 i + 33] x [186, 202].
//   Bucket b, series s carries ((7 b + 3 s) mod 11 + 1) * 10 (a deterministic positive value
//   so every bucket has a visible bar). The tooltip uses the fixture regions anchor
//   {60, 20, 20, 100}, panel {100, 20, 60, 100}; mode 0 None, 1 RowsOnly (extent 120 in
//   100), 2 WholePanel (extent 135 in 100).
//
// How each action reaches production code:
//   refresh  chart_set_data        resize   chart_set_bounds     toggle  chart_toggle_series
//   move down drag up leave cancel wheel start latest   chart_dispatch (status must be Ok)
// After every action chart_prepare runs (as the painter would) and must succeed. The full
// post-state is read back through the public queries and compared with the model's St, the
// witness pre-state, the ordered effects and the consumed flag.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import charts "../../charts"
import ci "../interaction"
import q "../../../vendor/raven/quint-odin"

MAX_LABELS :: 4
MAX_BUCKETS :: 64
MAX_PLOT_W :: 2000
MAX_COORD :: 10000
MAX_EFFS :: ci.MAX_EFFECTS

YW :: 48
BOUNDS_H :: 180
VIEW_H :: 600

Labels :: struct {
	n:   int,
	ids: [MAX_LABELS]int,
}

Vis :: struct {
	n:    int,
	flag: [MAX_LABELS]bool,
}

Cap_E :: struct {
	act:     bool,
	last:    int,
	down:    int,
	latched: bool,
	maxd:    int,
	click:   bool,
	cidx:    int,
	acc:     int,
}

Eff_E :: struct {
	k, a, b: int,
}

Effs :: struct {
	n:     int,
	items: [MAX_EFFS]Eff_E,
}

// The model's St.
Snap :: struct {
	n:         int,
	w:         int,
	labels:    Labels,
	vis:       Vis,
	off:       int,
	pin:       bool,
	hov_has:   bool,
	hov_idx:   int,
	cp:        Cap_E,
	press_has: bool,
	press_idx: int,
	trav:      int,
	mode:      int,
}

// The model's In.
In_E :: struct {
	x, y, dx, dy: int,
	shift:        bool,
	n, w:         int,
	labels:       Labels,
	idx:          int,
}

Action :: struct {
	op:   string, // one of OPS, or "" for an unknown literal
	inp:  In_E,
	init: Snap, // decoded from the row's st on the init row only; zero otherwise
}

Expected :: struct {
	action: Action,
	st:     Snap,
	pre:    Snap,
	effs:   Effs,
	cons:   bool,
}

State :: struct {
	c:       ^ci.Chart,
	ready:   bool,
	op:      string,
	cons:    bool,
	effs:    Effs,
	pre:     Snap,
	// Set when an observed number is not a whole point (the model has only whole points) or
	// an effect index does not fit; reported as a diff instead of being rounded away.
	// `bad` belongs to the snapshot being taken; `step_bad` keeps what apply_init/apply_step
	// saw (pre-state and effects) so that compare, which re-reads the post-state, never
	// discards it. Messages are owned clones.
	bad:      [dynamic]string,
	step_bad: [dynamic]string,
}

note_bad :: proc(bad: ^[dynamic]string, msg: string) {
	append(bad, strings.clone(msg))
}

clear_bad :: proc(bad: ^[dynamic]string) {
	for m in bad^ {
		delete(m)
	}
	clear(bad)
}

// Moves the faults recorded by the last observations into step_bad.
keep_bad :: proc(s: ^State) {
	for m in s.bad {
		append(&s.step_bad, m)
	}
	clear(&s.bad)
}

VARS := []string{"op", "inp", "st", "pre", "effs", "cons"}
IN_FIELDS := []string{"x", "y", "dx", "dy", "shift", "n", "w", "labels", "idx"}
ST_FIELDS := []string{"n", "w", "labels", "vis", "off", "pin", "hov", "cp", "press", "trav", "mode"}
HOV_FIELDS := []string{"has", "idx"}
CAP_FIELDS := []string{"act", "last", "down", "latched", "maxd", "click", "cidx", "acc"}
PRESS_FIELDS := []string{"has", "idx"}
EFF_FIELDS := []string{"k", "a", "b"}

OPS :: [?]string{"init", "refresh", "resize", "toggle", "move", "leave", "down", "drag", "up", "cancel", "wheel", "start", "latest"}

// ---------------------------------------------------------------------------
// Decoding

decode_int_list :: proc(v: q.Value, max_len: int, what: string) -> (ids: [MAX_LABELS]int, n: int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) > max_len {
		return ids, 0, q.Decode_Fault{.Type_Mismatch, what, 0}
	}
	for item, i in list {
		ids[i] = q.expect_int(item, int) or_return
	}
	return ids, len(list), nil
}

decode_labels :: proc(v: q.Value) -> (l: Labels, err: q.Decode_Error) {
	l.ids, l.n = decode_int_list(v, MAX_LABELS, "labels: more than four entries") or_return
	return l, nil
}

decode_vis :: proc(v: q.Value) -> (r: Vis, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) > MAX_LABELS {
		return r, q.Decode_Fault{.Type_Mismatch, "vis: more than four entries", 0}
	}
	for item, i in list {
		r.flag[i] = q.expect_bool(item) or_return
	}
	r.n = len(list)
	return r, nil
}

int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(rec, name), int)
}

bool_field :: proc(rec: q.Record, name: string) -> (bool, q.Decode_Error) {
	return q.expect_bool(q.field_value(rec, name))
}

decode_in :: proc(v: q.Value) -> (i: In_E, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	i.x = int_field(rec, "x") or_return
	i.y = int_field(rec, "y") or_return
	i.dx = int_field(rec, "dx") or_return
	i.dy = int_field(rec, "dy") or_return
	i.shift = bool_field(rec, "shift") or_return
	i.n = int_field(rec, "n") or_return
	i.w = int_field(rec, "w") or_return
	i.labels = decode_labels(q.field_value(rec, "labels")) or_return
	i.idx = int_field(rec, "idx") or_return
	return i, nil
}

decode_cap :: proc(v: q.Value) -> (c: Cap_E, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, CAP_FIELDS) or_return
	c.act = bool_field(rec, "act") or_return
	c.last = int_field(rec, "last") or_return
	c.down = int_field(rec, "down") or_return
	c.latched = bool_field(rec, "latched") or_return
	c.maxd = int_field(rec, "maxd") or_return
	c.click = bool_field(rec, "click") or_return
	c.cidx = int_field(rec, "cidx") or_return
	c.acc = int_field(rec, "acc") or_return
	return c, nil
}

decode_has_idx :: proc(v: q.Value, names: []string) -> (has: bool, idx: int, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, names) or_return
	has = bool_field(rec, "has") or_return
	idx = int_field(rec, "idx") or_return
	return has, idx, nil
}

decode_snap :: proc(v: q.Value) -> (s: Snap, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	s.n = int_field(rec, "n") or_return
	s.w = int_field(rec, "w") or_return
	s.labels = decode_labels(q.field_value(rec, "labels")) or_return
	s.vis = decode_vis(q.field_value(rec, "vis")) or_return
	s.off = int_field(rec, "off") or_return
	s.pin = bool_field(rec, "pin") or_return
	s.hov_has, s.hov_idx = decode_has_idx(q.field_value(rec, "hov"), HOV_FIELDS) or_return
	s.cp = decode_cap(q.field_value(rec, "cp")) or_return
	s.press_has, s.press_idx = decode_has_idx(q.field_value(rec, "press"), PRESS_FIELDS) or_return
	s.trav = int_field(rec, "trav") or_return
	s.mode = int_field(rec, "mode") or_return
	return s, nil
}

decode_effs :: proc(v: q.Value) -> (e: Effs, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) > MAX_EFFS {
		return e, q.Decode_Fault{.Type_Mismatch, "effs: more effects than a step can record", 0}
	}
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, EFF_FIELDS) or_return
		e.items[i].k = int_field(rec, "k") or_return
		e.items[i].a = int_field(rec, "a") or_return
		e.items[i].b = int_field(rec, "b") or_return
	}
	e.n = len(list)
	return e, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	op := q.expect_string(q.field_value(row, "op")) or_return
	// The driver resets its decode arena between steps; keep only the literal.
	names := OPS
	for literal in names {
		if op == literal {
			r.op = literal
			break
		}
	}
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	if r.op == "init" {
		r.init = decode_snap(q.field_value(row, "st")) or_return
	}
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st")) or_return
	r.pre = decode_snap(q.field_value(row, "pre")) or_return
	r.effs = decode_effs(q.field_value(row, "effs")) or_return
	r.cons = bool_field(row, "cons") or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Input validation: which raw fields an op reads. Every other field must be at its reset
// value (the model's NI), so a trace cannot smuggle an ignored input.

Uses :: struct {
	xy:      bool,
	dxdy:    bool, // dx, dy and shift
	refresh: bool, // n and labels
	resize:  bool, // w
	idx:     bool,
}

uses_of :: proc(op: string) -> (u: Uses, known: bool) {
	switch op {
	case "init", "leave", "cancel", "start", "latest":
		return Uses{}, true
	case "refresh":
		return Uses{refresh = true}, true
	case "resize":
		return Uses{resize = true}, true
	case "toggle":
		return Uses{idx = true}, true
	case "move", "down", "drag", "up":
		return Uses{xy = true}, true
	case "wheel":
		return Uses{xy = true, dxdy = true}, true
	}
	return {}, false
}

labels_valid :: proc(l: Labels) -> bool {
	if l.n < 0 || l.n > MAX_LABELS {
		return false
	}
	for i in 0 ..< l.n {
		if l.ids[i] < 0 || l.ids[i] > 9 {
			return false
		}
	}
	for i in l.n ..< MAX_LABELS {
		if l.ids[i] != 0 {
			return false
		}
	}
	return true
}

in_range :: proc(v, bound: int) -> bool {
	return v >= -bound && v <= bound
}

valid_inputs :: proc(a: Action) -> bool {
	u, known := uses_of(a.op)
	if !known {
		return false
	}
	i := a.inp
	if !labels_valid(i.labels) {
		return false
	}
	if u.xy {
		if !in_range(i.x, MAX_COORD) || !in_range(i.y, MAX_COORD) {
			return false
		}
	} else if i.x != 0 || i.y != 0 {
		return false
	}
	if u.dxdy {
		if !in_range(i.dx, MAX_COORD) || !in_range(i.dy, MAX_COORD) {
			return false
		}
	} else if i.dx != 0 || i.dy != 0 || i.shift {
		return false
	}
	if u.refresh {
		if i.n < 0 || i.n > MAX_BUCKETS {
			return false
		}
	} else if i.n != 0 || i.labels.n != 0 {
		return false
	}
	if u.resize {
		if i.w < 1 || i.w > MAX_PLOT_W {
			return false
		}
	} else if i.w != 0 {
		return false
	}
	if u.idx {
		if i.idx < -1 || i.idx > 9 {
			return false
		}
	} else if i.idx != 0 {
		return false
	}
	return true
}

valid_init :: proc(a: Action) -> bool {
	if a.op != "init" || !valid_inputs(a) {
		return false
	}
	s := a.init
	return s.n >= 0 && s.n <= MAX_BUCKETS && s.w >= 1 && s.w <= MAX_PLOT_W && labels_valid(s.labels) && s.mode >= 0 && s.mode <= 2
}

// ---------------------------------------------------------------------------
// The fixture font: 10 points per rune (legend entry width is 8 + 5 + 20 = 33).

RUNE_W :: f32(10)

fixture_width :: proc(user: rawptr, text: string, size: f32) -> f32 {
	n := 0
	for _ in text {
		n += 1
	}
	return f32(n) * RUNE_W
}

fixture_fit :: proc(user: rawptr, text: string, size: f32, max_width: f32) -> int {
	if !(max_width >= 0) {
		return 0
	}
	fit := int(max_width / RUNE_W)
	n := 0
	for _, byte_at in text {
		if n == fit {
			return byte_at
		}
		n += 1
	}
	return len(text)
}

fixture_measurer :: proc() -> ci.Measurer {
	return ci.Measurer{width = fixture_width, fit = fixture_fit}
}

fixture_for :: proc(mode: int) -> ci.Fixture {
	f := ci.Fixture {
		enabled = true,
		anchor  = charts.Rect2{60, 20, 20, 100},
		panel   = charts.Rect2{100, 20, 60, 100},
		extent  = 100,
		avail   = 100,
	}
	switch mode {
	case 1:
		f.scroll_mode = .RowsOnly
		f.extent = 120
	case 2:
		f.scroll_mode = .WholePanel
		f.extent = 135
	}
	return f
}

mode_of :: proc(f: ci.Fixture) -> int {
	if !f.enabled {
		return -1
	}
	return int(f.scroll_mode)
}

// ---------------------------------------------------------------------------
// Building the chart data for the fixture

// Static so no series label points into a stack local; labels_valid limits ids to 0..=9.
@(private)
SERIES_LABELS := [10]string{"S0", "S1", "S2", "S3", "S4", "S5", "S6", "S7", "S8", "S9"}

Data_Build :: struct {
	series:  [MAX_LABELS]ci.Series_In,
	n_ser:   int,
	buckets: []ci.Bucket_In,
	values:  []f64,
}

// The strings and slices stay valid until the temp allocator is reset; chart_set_data
// copies everything it keeps.
build_data :: proc(b: ^Data_Build, n: int, labels: Labels) {
	b.n_ser = labels.n
	for i in 0 ..< labels.n {
		label := SERIES_LABELS[labels.ids[i]]
		b.series[i] = ci.Series_In {
			label = label,
			color = ci.deterministic_key_color(label, true),
		}
	}
	b.values = make([]f64, n * labels.n, context.temp_allocator)
	b.buckets = make([]ci.Bucket_In, n, context.temp_allocator)
	for bi in 0 ..< n {
		row := b.values[bi * labels.n:(bi + 1) * labels.n]
		for si in 0 ..< labels.n {
			row[si] = f64(((7 * bi + 3 * si) % 11 + 1) * 10)
		}
		b.buckets[bi] = ci.Bucket_In {
			label  = fmt.tprintf("b%d", bi),
			values = row,
		}
	}
}

// ---------------------------------------------------------------------------
// The actual state in the model's terms

whole :: proc(s: ^State, what: string, v: f64) -> int {
	r := int(v)
	if f64(r) != v || v > 1.0e9 || v < -1.0e9 {
		note_bad(&s.bad, fmt.tprintf("%s=%v is not a whole point", what, v))
		return 0
	}
	return r
}

label_id :: proc(s: ^State, label: string) -> int {
	if len(label) == 2 && label[0] == 'S' && label[1] >= '0' && label[1] <= '9' {
		return int(label[1] - '0')
	}
	note_bad(&s.bad, fmt.tprintf("series label %q is not S<digit>", label))
	return -1
}

snapshot :: proc(s: ^State) -> Snap {
	c := s.c
	e: Snap
	e.n = ci.chart_bucket_count(c)
	b := ci.chart_bounds(c)
	e.w = whole(s, "bounds.width - 48", f64(b.width) - YW)
	ns := min(ci.chart_series_count(c), MAX_LABELS)
	if ci.chart_series_count(c) > MAX_LABELS {
		note_bad(&s.bad, fmt.tprintf("series count %d exceeds the fixture", ci.chart_series_count(c)))
	}
	e.labels.n = ns
	e.vis.n = ns
	for i in 0 ..< ns {
		e.labels.ids[i] = label_id(s, ci.chart_series_label(c, i))
		e.vis.flag[i] = ci.chart_series_visible(c, i)
	}
	e.off = whole(s, "offset", ci.chart_offset(c))
	e.pin = ci.chart_pinned(c)
	e.hov_idx, e.hov_has = ci.chart_hover(c)
	cp := ci.chart_capture(c)
	e.cp = Cap_E {
		act     = cp.active,
		last    = whole(s, "capture.last_x", cp.last_x),
		down    = whole(s, "capture.down_x", cp.down_x),
		latched = cp.latched,
		maxd    = whole(s, "capture.max_disp", cp.max_disp),
		click   = cp.click_has,
		cidx    = cp.click_bucket,
		acc     = whole(s, "capture.edge_accum", cp.edge_accum),
	}
	e.press_idx, e.press_has = ci.chart_legend_press(c)
	e.trav = whole(s, "tooltip travel", f64(ci.chart_tooltip_travel(c)))
	e.mode = observed_mode(s)
	return e
}

// The mode is the fixture the chart was built with; reading it back from the chart (not
// from the replay state) catches an implementation that drops or changes the fixture.
observed_mode :: proc(s: ^State) -> int {
	return mode_of(s.c.fixture)
}

effects_of :: proc(s: ^State, effs: []ci.Effect) -> Effs {
	r: Effs
	for e in effs {
		if r.n >= MAX_EFFS {
			note_bad(&s.bad, fmt.tprintf("more than %d effects", MAX_EFFS))
			break
		}
		switch v in e {
		case ci.Hover_Changed:
			r.items[r.n] = Eff_E{0, v.has ? 1 : 0, v.index}
		case ci.Legend_Toggled:
			r.items[r.n] = Eff_E{1, v.index, v.visible ? 1 : 0}
		case ci.Bucket_Clicked:
			r.items[r.n] = Eff_E{2, v.index, 0}
		case ci.Edge_Pan:
			r.items[r.n] = Eff_E{3, v.direction, 0}
		}
		r.n += 1
	}
	return r
}

// ---------------------------------------------------------------------------
// Implementation steps

drop_chart :: proc(s: ^State) {
	if s.c != nil {
		ci.chart_destroy(s.c)
		free(s.c)
		s.c = nil
	}
	s.ready = false
}

setup_chart :: proc(s: ^State, init: Snap) -> bool {
	c := new(ci.Chart)
	if ci.chart_init(c, context.allocator) != .Ok {
		free(c)
		return false
	}
	s.c = c
	cfg := ci.default_config()
	cfg.min_slot_width = charts.OptionalF32{value = 40, present = true}
	if ci.chart_set_config(c, cfg) != .Ok {
		return false
	}
	ci.chart_set_measurer(c, fixture_measurer())
	ci.chart_set_fixture(c, fixture_for(init.mode))
	w := f32(YW + init.w)
	if ci.chart_set_bounds(c, charts.Rect2{0, 0, w, BOUNDS_H}, charts.Size2{w, VIEW_H}) != .Ok {
		return false
	}
	b: Data_Build
	build_data(&b, init.n, init.labels)
	if ci.chart_set_data(c, b.series[:b.n_ser], b.buckets) != .Ok {
		return false
	}
	return ci.chart_prepare(c) == .Ok
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if !valid_init(a) {
		return false
	}
	drop_chart(s)
	clear_bad(&s.bad)
	clear_bad(&s.step_bad)
	if !setup_chart(s, a.init) {
		drop_chart(s)
		return false
	}
	s.ready = true
	s.op = "init"
	s.cons = false
	s.effs = {}
	s.pre = snapshot(s)
	keep_bad(s)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !valid_inputs(a) || a.op == "init" || !s.ready || s.c == nil {
		return false
	}
	c := s.c
	clear_bad(&s.bad)
	clear_bad(&s.step_bad)
	s.pre = snapshot(s)
	keep_bad(s)
	in_ := a.inp
	pos := [2]f64{f64(in_.x), f64(in_.y)}
	consumed := false
	effs: []ci.Effect

	dispatch :: proc(chart: ^ci.Chart, ev: ci.Event) -> (res: ci.Result, ok: bool) {
		res = ci.chart_dispatch(chart, ev)
		return res, res.status == .Ok
	}

	switch a.op {
	case "refresh":
		b: Data_Build
		build_data(&b, in_.n, in_.labels)
		if ci.chart_set_data(c, b.series[:b.n_ser], b.buckets) != .Ok {
			return false
		}
	case "resize":
		w := f32(YW + in_.w)
		if ci.chart_set_bounds(c, charts.Rect2{0, 0, w, BOUNDS_H}, charts.Size2{w, VIEW_H}) != .Ok {
			return false
		}
	case "toggle":
		_, _ = ci.chart_toggle_series(c, in_.idx)
	case:
		ev: ci.Event
		switch a.op {
		case "move":
			ev = ci.Move{pos}
		case "down":
			ev = ci.Down{pos}
		case "drag":
			ev = ci.Drag{pos}
		case "up":
			ev = ci.Up{pos}
		case "leave":
			ev = ci.Leave{}
		case "cancel":
			ev = ci.Cancel{}
		case "wheel":
			ev = ci.Wheel{pos = pos, dx = f64(in_.dx), dy = f64(in_.dy), shift = in_.shift}
		case "start":
			ev = ci.Start{}
		case "latest":
			ev = ci.Latest{}
		case:
			return false
		}
		res, ok := dispatch(c, ev)
		if !ok {
			return false
		}
		consumed = res.consumed
	}
	// Effects of this operation, read before the painter-style prepare.
	effs = ci.chart_effects(c)
	s.effs = effects_of(s, effs)
	keep_bad(s)
	s.cons = consumed
	s.op = a.op
	if ci.chart_prepare(c) != .Ok {
		return false
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare_labels :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, e, a: Labels) -> bool {
	ok := q.check_field(diffs, fmt.tprintf("%s.len", name), e.n, a.n)
	n := min(e.n, a.n)
	for i in 0 ..< n {
		ok = q.check_field(diffs, fmt.tprintf("%s[%d]", name, i), e.ids[i], a.ids[i]) && ok
	}
	return ok
}

compare_vis :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, e, a: Vis) -> bool {
	ok := q.check_field(diffs, fmt.tprintf("%s.len", name), e.n, a.n)
	n := min(e.n, a.n)
	for i in 0 ..< n {
		ok = q.check_field(diffs, fmt.tprintf("%s[%d]", name, i), e.flag[i], a.flag[i]) && ok
	}
	return ok
}

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, p: string, e, a: Snap) -> bool {
	ok := true
	f :: proc(diffs: ^[dynamic]q.Field_Diff, p, name: string, e, a: $T) -> bool {
		return q.check_field(diffs, fmt.tprintf("%s.%s", p, name), e, a)
	}
	ok = f(diffs, p, "n", e.n, a.n) && ok
	ok = f(diffs, p, "w", e.w, a.w) && ok
	ok = compare_labels(diffs, fmt.tprintf("%s.labels", p), e.labels, a.labels) && ok
	ok = compare_vis(diffs, fmt.tprintf("%s.vis", p), e.vis, a.vis) && ok
	ok = f(diffs, p, "off", e.off, a.off) && ok
	ok = f(diffs, p, "pin", e.pin, a.pin) && ok
	ok = f(diffs, p, "hov.has", e.hov_has, a.hov_has) && ok
	ok = f(diffs, p, "hov.idx", e.hov_idx, a.hov_idx) && ok
	ok = f(diffs, p, "cp.act", e.cp.act, a.cp.act) && ok
	ok = f(diffs, p, "cp.last", e.cp.last, a.cp.last) && ok
	ok = f(diffs, p, "cp.down", e.cp.down, a.cp.down) && ok
	ok = f(diffs, p, "cp.latched", e.cp.latched, a.cp.latched) && ok
	ok = f(diffs, p, "cp.maxd", e.cp.maxd, a.cp.maxd) && ok
	ok = f(diffs, p, "cp.click", e.cp.click, a.cp.click) && ok
	ok = f(diffs, p, "cp.cidx", e.cp.cidx, a.cp.cidx) && ok
	ok = f(diffs, p, "cp.acc", e.cp.acc, a.cp.acc) && ok
	ok = f(diffs, p, "press.has", e.press_has, a.press_has) && ok
	ok = f(diffs, p, "press.idx", e.press_idx, a.press_idx) && ok
	ok = f(diffs, p, "trav", e.trav, a.trav) && ok
	ok = f(diffs, p, "mode", e.mode, a.mode) && ok
	return ok
}

compare_effs :: proc(diffs: ^[dynamic]q.Field_Diff, e, a: Effs) -> bool {
	ok := q.check_field(diffs, "effs.len", e.n, a.n)
	n := min(e.n, a.n)
	for i in 0 ..< n {
		ok = q.check_field(diffs, fmt.tprintf("effs[%d].k", i), e.items[i].k, a.items[i].k) && ok
		ok = q.check_field(diffs, fmt.tprintf("effs[%d].a", i), e.items[i].a, a.items[i].a) && ok
		ok = q.check_field(diffs, fmt.tprintf("effs[%d].b", i), e.items[i].b, a.items[i].b) && ok
	}
	return ok
}

// Independent invariants of the actual chart, so a trace that agrees with a wrong model
// still fails: offset in range, hover and capture exclusive, pin consistent.
check_invariants :: proc(diffs: ^[dynamic]q.Field_Diff, s: ^State, snap: Snap) -> bool {
	c := s.c
	m := ci.chart_max_scroll(c)
	off := ci.chart_offset(c)
	ok := q.check_field(diffs, "invariant offset in [0, max_scroll]", true, off >= 0 && off <= m)
	ok = q.check_field(diffs, "invariant pinned implies offset == max_scroll", true, !snap.pin || off == m) && ok
	ok = q.check_field(diffs, "invariant no hover during capture", true, !(snap.hov_has && snap.cp.act)) && ok
	ok = q.check_field(diffs, "invariant vis/labels length", true, snap.vis.n == snap.labels.n) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	if s.c == nil || !s.ready {
		return false
	}
	ok := q.check_field(diffs, "op", e.action.op, s.op)
	clear_bad(&s.bad)
	snap := snapshot(s)
	for msg in s.step_bad {
		append(diffs, q.Field_Diff{"observation", "whole points", msg})
		ok = false
	}
	for msg in s.bad {
		append(diffs, q.Field_Diff{"observation", "whole points", msg})
		ok = false
	}
	ok = compare_snap(diffs, "st", e.st, snap) && ok
	ok = compare_snap(diffs, "pre", e.pre, s.pre) && ok
	ok = compare_effs(diffs, e.effs, s.effs) && ok
	ok = q.check_field(diffs, "cons", e.cons, s.cons) && ok
	ok = check_invariants(diffs, s, snap) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	drop_chart(s)
	clear_bad(&s.bad)
	clear_bad(&s.step_bad)
	delete(s.bad)
	delete(s.step_bad)
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "chart",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
