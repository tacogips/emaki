package main

// Independent replay of odin/bento_view/view.qnt ITF traces against the real headless
// package odin/bento_view/interaction.
//
// Every trace builds a fresh production View and a fresh Life record. Nothing from the
// expected state ever initializes or repairs the actual state. The only values read from a
// trace row to drive production are the operation and its inputs (op, inp) and, on the init
// row only, the nondeterministic window height st.rt.h. Every other expected field is
// compared, never applied. Unused inputs must be at their reset value, and every field of
// every record must be present exactly once, whole and in range, otherwise the step fails
// with the step, the record and the field named.
//
// Fixture (header of view.qnt): three panels (ids 1..3, design height 100), panel 1 holds an
// enabled and a disabled icon button, empty toolbar, force_single, window 400 x H, margin 16,
// row gap 8, a 10-points-per-rune measurer. Symbolic targets are resolved to the center of
// the live slot through the public queries view_slot_rect and view_snapshot; target 8 is the
// point (-5, -5), outside the viewport and the toolbar.
//
// How each op reaches production code:
//   move down drag up leave esc tab space blur cancel wheel   view_route (status is compared)
//   vis                                                       view_set_visible
//   reserve stage_failed staged discard enc_abort encoded
//   reconcile complete timeout close                          the matching life_* procedure
// The effect list is the production effect list with hover, focus and scroll effects dropped
// (they are compared as state) and encoded as in the header of view.qnt.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import bi "../interaction"
import q "../../../vendor/raven/quint-odin"

OWNER :: uintptr(0x1000)
MAX_EFFS :: bi.MAX_EFFECTS
MAX_ABS :: 1_000_000
TARGETS :: 9
OUTSIDE :: 8
WINDOW_W :: f32(400)

Eff_E :: struct {
	k, a, b: int,
}

Effs :: struct {
	n:     int,
	items: [MAX_EFFS]Eff_E,
}

Rt_E :: struct {
	vis:                               [3]bool,
	cap, ckey, cdrag, foc, hov:        int,
	last: int,
	ptr, ordk, hovk:                   bool,
	off, maxs, h:                      int,
}

Lf_E :: struct {
	phase:  int,
	closed: bool,
	gen:    int,
	seq:    int,
	acq:    int,
	ret:    int,
	reason: int,
	dirty:  bool,
	stale:  int,
	faults: int,
	lfail:  bool,
}

St_E :: struct {
	rt: Rt_E,
	lf: Lf_E,
}

In_E :: struct {
	tg, p:                       int,
	vv:                          bool,
	dy:                          int,
	shift:                       bool,
	tgen:                        int,
	foreign_owner:                     bool,
	seq, sub:                    int,
	settled, failed, ok, drained: bool,
}

Action :: struct {
	op:   string, // one of OPS, or "" for an unknown literal
	inp:  In_E,
	init: St_E, // decoded from the row's st on the init row only; zero otherwise
}

Expected :: struct {
	action: Action,
	st:     St_E,
	pre:    St_E,
	effs:   Effs,
	cons:   bool,
	stat:   int,
}

State :: struct {
	unknown_order, unknown_hover: bool,
	grip_hit: bool, // first-click query before a down changes capture
	last_target: int, // last pointer input, never read from expected state
	view:     ^bi.View,
	ready:    bool,
	life:     bi.Life,
	h:        int, // the fixture window height chosen by the init row
	op:       string,
	cons:     bool,
	stat:     int,
	effs:     Effs,
	pre:      St_E,
	// `bad` belongs to the snapshot being taken, `step_bad` keeps what apply_* saw. Messages
	// are owned clones.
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

keep_bad :: proc(s: ^State) {
	for m in s.bad {
		append(&s.step_bad, m)
	}
	clear(&s.bad)
}

VARS := []string{"op", "inp", "st", "pre", "effs", "cons", "stat"}
IN_FIELDS := []string{"tg", "p", "vv", "dy", "shift", "tgen", "foreign", "seq", "sub", "settled", "failed", "ok", "drained"}
ST_FIELDS := []string{"rt", "lf"}
RT_FIELDS := []string{"vis", "cap", "ckey", "cdrag", "foc", "hov", "ptr", "last", "ordk", "hovk", "off", "maxs", "h"}
LF_FIELDS := []string{"phase", "closed", "gen", "seq", "acq", "ret", "reason", "dirty", "stale", "faults", "lfail"}
EFF_FIELDS := []string{"k", "a", "b"}

OPS :: [?]string {
	"init", "move", "down", "drag", "up", "leave", "esc", "tab", "space", "blur", "cancel", "wheel", "vis",
	"reserve", "stage_failed", "staged", "discard", "enc_abort", "encoded", "reconcile", "complete", "timeout", "close",
}

// ---------------------------------------------------------------------------
// Decoding

int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(rec, name), int)
}

bool_field :: proc(rec: q.Record, name: string) -> (bool, q.Decode_Error) {
	return q.expect_bool(q.field_value(rec, name))
}

decode_in :: proc(v: q.Value) -> (i: In_E, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	i.tg = int_field(rec, "tg") or_return
	i.p = int_field(rec, "p") or_return
	i.vv = bool_field(rec, "vv") or_return
	i.dy = int_field(rec, "dy") or_return
	i.shift = bool_field(rec, "shift") or_return
	i.tgen = int_field(rec, "tgen") or_return
	i.foreign_owner = bool_field(rec, "foreign") or_return
	i.seq = int_field(rec, "seq") or_return
	i.sub = int_field(rec, "sub") or_return
	i.settled = bool_field(rec, "settled") or_return
	i.failed = bool_field(rec, "failed") or_return
	i.ok = bool_field(rec, "ok") or_return
	i.drained = bool_field(rec, "drained") or_return
	return i, nil
}

decode_vis :: proc(v: q.Value) -> (r: [3]bool, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) != 3 {
		return r, q.Decode_Fault{.Type_Mismatch, "rt.vis: exactly three entries", 0}
	}
	for item, i in list {
		r[i] = q.expect_bool(item) or_return
	}
	return r, nil
}

decode_rt :: proc(v: q.Value) -> (r: Rt_E, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, RT_FIELDS) or_return
	r.vis = decode_vis(q.field_value(rec, "vis")) or_return
	r.cap = int_field(rec, "cap") or_return
	r.ckey = int_field(rec, "ckey") or_return
	r.cdrag = int_field(rec, "cdrag") or_return
	r.foc = int_field(rec, "foc") or_return
	r.hov = int_field(rec, "hov") or_return
	r.last = int_field(rec, "last") or_return
	r.ptr = bool_field(rec, "ptr") or_return
	r.ordk = bool_field(rec, "ordk") or_return
	r.hovk = bool_field(rec, "hovk") or_return
	r.off = int_field(rec, "off") or_return
	r.maxs = int_field(rec, "maxs") or_return
	r.h = int_field(rec, "h") or_return
	return r, nil
}

decode_lf :: proc(v: q.Value) -> (l: Lf_E, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, LF_FIELDS) or_return
	l.phase = int_field(rec, "phase") or_return
	l.closed = bool_field(rec, "closed") or_return
	l.gen = int_field(rec, "gen") or_return
	l.seq = int_field(rec, "seq") or_return
	l.acq = int_field(rec, "acq") or_return
	l.ret = int_field(rec, "ret") or_return
	l.reason = int_field(rec, "reason") or_return
	l.dirty = bool_field(rec, "dirty") or_return
	l.stale = int_field(rec, "stale") or_return
	l.faults = int_field(rec, "faults") or_return
	l.lfail = bool_field(rec, "lfail") or_return
	return l, nil
}

decode_st :: proc(v: q.Value) -> (s: St_E, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	s.rt = decode_rt(q.field_value(rec, "rt")) or_return
	s.lf = decode_lf(q.field_value(rec, "lf")) or_return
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
		r.init = decode_st(q.field_value(row, "st")) or_return
	}
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_st(q.field_value(row, "st")) or_return
	r.pre = decode_st(q.field_value(row, "pre")) or_return
	r.effs = decode_effs(q.field_value(row, "effs")) or_return
	r.cons = bool_field(row, "cons") or_return
	r.stat = int_field(row, "stat") or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Input validation: an op reads only its own fields; every other field must be at its reset
// value (the model's NI), so a trace cannot smuggle an ignored input.

in_range :: proc(v, lo, hi: int) -> bool {
	return v >= lo && v <= hi
}

valid_inputs :: proc(a: Action) -> bool {
	i := a.inp
	want: In_E
	switch a.op {
	case "init", "leave", "esc", "space", "blur", "cancel", "reserve", "timeout":
	case "move", "down", "drag", "up":
		want.tg = i.tg
		if !in_range(i.tg, 0, TARGETS - 1) {
			return false
		}
	case "tab":
		want.shift = i.shift
	case "wheel":
		want.dy = i.dy
		if !in_range(i.dy, -MAX_ABS, MAX_ABS) {
			return false
		}
	case "vis":
		want.p = i.p
		want.vv = i.vv
		if !in_range(i.p, 1, 3) {
			return false
		}
	case "stage_failed", "staged", "discard", "enc_abort":
		want.tgen = i.tgen
		want.foreign_owner = i.foreign_owner
	case "encoded":
		want.tgen = i.tgen
		want.foreign_owner = i.foreign_owner
		want.seq = i.seq
	case "reconcile":
		want.sub = i.sub
		want.settled = i.settled
		want.failed = i.failed
	case "complete":
		want.tgen = i.tgen
		want.foreign_owner = i.foreign_owner
		want.ok = i.ok
	case "close":
		want.drained = i.drained
	case:
		return false
	}
	if want != i {
		return false
	}
	return in_range(i.tgen, 0, 100) && in_range(i.seq, 0, 100) && in_range(i.sub, 0, 100)
}

valid_init :: proc(a: Action) -> bool {
	if a.op != "init" || !valid_inputs(a) {
		return false
	}
	h := a.init.rt.h
	return h == 600 || h == 300 || h == 200
}

// ---------------------------------------------------------------------------
// The fixture

fix_width :: proc(user: rawptr, text: string, size: f32, bold: bool) -> f32 {
	return f32(utf8.rune_count_in_string(text)) * 10
}

fix_fit :: proc(user: rawptr, text: string, size: f32, bold: bool, max_width: f32) -> int {
	used: f32 = 0
	n := 0
	for r in text {
		if used + 10 > max_width + 0.001 {
			break
		}
		used += 10
		n += utf8.rune_size(r)
	}
	return n
}

FIX_ITEMS := [2]bi.Item {
	{kind = .Icon_Button, id = 1, icon = .Search},
	{kind = .Icon_Button, id = 2, icon = .Menu, disabled = true},
}

pkey :: proc "contextless" (panel: u64, role: bi.Role, local: u64 = 0) -> bi.Key {
	return bi.Key{scope = .Panel, has_panel = true, panel = panel, role = role, local = local}
}

// Target number -> live key (target 8 has none).
TARGET_KEYS := [OUTSIDE]bi.Key {
	pkey(1, .Grip),
	pkey(1, .Hide),
	pkey(1, .Icon_Button, 1),
	pkey(1, .Icon_Button, 2),
	pkey(2, .Grip),
	pkey(2, .Hide),
	pkey(3, .Grip),
	pkey(3, .Hide),
}

target_of_key :: proc(s: ^State, k: bi.Key, what: string) -> int {
	for t in 0 ..< OUTSIDE {
		if TARGET_KEYS[t] == k {
			return t
		}
	}
	note_bad(&s.bad, fmt.tprintf("%s: key %v is not a fixture target", what, k))
	return -2
}

setup_view :: proc(s: ^State, h: int) -> bool {
	v := new(bi.View)
	if bi.view_init(v, bi.Config{max_panels = 8}, context.allocator) != .Ok {
		free(v)
		return false
	}
	s.view = v
	bi.view_set_measurer(v, bi.Measurer{width = fix_width, fit = fix_fit})
	panels := [3]bi.Panel {
		{id = 1, height = 100, title = "A", items = FIX_ITEMS[:]},
		{id = 2, height = 100, title = "B"},
		{id = 3, height = 100, title = "C"},
	}
	if r := bi.view_load(v, bi.Content{panels = panels[:]}); r.status != .Ok {
		return false
	}
	m := bi.View_Metrics {
		width            = WINDOW_W,
		height           = f32(h),
		scale            = 1,
		margin           = 16,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 8,
		force_single     = true,
	}
	return bi.view_resize(v, m).status == .Ok
}

// ---------------------------------------------------------------------------
// The actual state in the model's terms

whole :: proc(s: ^State, what: string, v: f32) -> int {
	r := int(v)
	if f32(r) != v || v > 1.0e6 || v < -1.0e6 {
		note_bad(&s.bad, fmt.tprintf("%s=%v is not a whole point", what, v))
		return 0
	}
	return r
}

snapshot :: proc(s: ^State) -> St_E {
	e: St_E
	v := s.view
	for i in 0 ..< 3 {
		vis, known := bi.view_visibility(v, u64(i + 1))
		if !known {
			note_bad(&s.bad, fmt.tprintf("panel %d is unknown to the view", i + 1))
		}
		e.rt.vis[i] = vis
	}
	c := bi.view_capture(v)
	e.rt.cap = int(c.kind)
	e.rt.ckey = -1
	if c.kind != .Idle {
		e.rt.ckey = target_of_key(s, c.key, "capture key")
	}
	if c.kind == .Pointer_Drag || c.kind == .Keyboard_Drag {
		e.rt.cdrag = int(c.dragged)
	}
	e.rt.foc = -1
	if k, ok := bi.view_focus(v); ok {
		e.rt.foc = target_of_key(s, k, "focus key")
	}
	e.rt.hov = -1
	if k, ok := bi.view_hover(v); ok {
		e.rt.hov = target_of_key(s, k, "hover key")
	}
	e.rt.ptr = v.has_ptr
	e.rt.last = s.last_target if v.has_ptr else OUTSIDE
	e.rt.ordk = !s.unknown_order
	e.rt.hovk = !s.unknown_hover
	off, mx := bi.view_scroll(v)
	e.rt.off = whole(s, "scroll offset", off)
	e.rt.maxs = whole(s, "max scroll", mx)
	e.rt.h = whole(s, "window height", v.metrics.height)

	l := s.life
	e.lf = Lf_E {
		phase  = int(l.phase),
		closed = l.closed,
		gen    = int(l.gen),
		seq    = int(l.seq),
		acq    = int(l.acquired),
		ret    = int(l.retired),
		reason = int(l.reason),
		dirty  = l.dirty,
		stale  = int(l.stale),
		faults = int(l.faults),
		lfail  = l.lifetime_failure,
	}
	return e
}

// bento_grid.Modality is Pointer = 0, Keyboard = 1; replay does not import the grid.
modality_of :: proc(m: int) -> int {
	return 0 if m == 0 else 1
}

effects_of :: proc(s: ^State, effs: []bi.Effect) -> Effs {
	r: Effs
	for e in effs {
		item: Eff_E
		#partial switch e.kind {
		case .Activated:
			item = Eff_E{1, int(e.id), 1 if e.flag else 0}
		case .Chip_Remove:
			item = Eff_E{2, int(e.id), 0}
		case .Chip_Add:
			item = Eff_E{3, int(e.id), 0}
		case .Hide_Panel:
			item = Eff_E{4, int(e.id), 0}
		case .Drag_Started:
			item = Eff_E{5, int(e.id), modality_of(int(e.modality))}
		case .Drag_Committed:
			item = Eff_E{6, int(e.id), modality_of(int(e.modality))}
		case .Drag_Cancelled:
			item = Eff_E{7, int(e.id), int(e.reason) + 10 * modality_of(int(e.modality))}
		case:
			continue // hover, focus and scroll are compared as state
		}
		if r.n >= MAX_EFFS {
			note_bad(&s.bad, fmt.tprintf("more than %d effects", MAX_EFFS))
			break
		}
		r.items[r.n] = item
		r.n += 1
	}
	return r
}

// ---------------------------------------------------------------------------
// Implementation steps

drop_view :: proc(s: ^State) {
	if s.view != nil {
		bi.view_destroy(s.view)
		free(s.view)
		s.view = nil
	}
	s.ready = false
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if !valid_init(a) {
		return false
	}
	drop_view(s)
	clear_bad(&s.bad)
	clear_bad(&s.step_bad)
	bi.life_init(&s.life, OWNER)
	s.h = a.init.rt.h
	if !setup_view(s, s.h) {
		drop_view(s)
		return false
	}
	s.ready = true
	s.op = "init"
	s.cons = false
	s.stat = 0
	s.effs = {}
	s.pre = snapshot(s)
	keep_bad(s)
	return true
}

// Resolves a symbolic target to a window point through the public queries.
target_point :: proc(s: ^State, t: int) -> (x, y: f64, ok: bool) {
	if t == OUTSIDE {
		return -5, -5, true
	}
	if t < 0 || t >= OUTSIDE {
		return 0, 0, false
	}
	r, found := bi.view_slot_rect(s.view, TARGET_KEYS[t])
	if !found {
		return 0, 0, false
	}
	return f64(r.x + r.w * 0.5), f64(r.y + r.h * 0.5), true
}

take_result :: proc(s: ^State, r: bi.Result) {
	s.cons = r.consumed
	s.stat = 0 if r.status == .Ok else 100 + int(r.status)
	s.effs = effects_of(s, r.effects)
	keep_bad(s)
}

route :: proc(s: ^State, ev: bi.Event) {
	take_result(s, bi.view_route(s.view, ev))
}

key_down :: proc(code: bi.Key_Code, shift := false) -> bi.Key_Event {
	return bi.Key_Event{code = code, shift = shift, down = true}
}

life_result :: proc(s: ^State, r: bi.Life_Result) {
	s.stat = int(r)
	s.cons = false
	s.effs = {}
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !valid_inputs(a) || a.op == "init" || !s.ready || s.view == nil {
		return false
	}
	clear_bad(&s.bad)
	clear_bad(&s.step_bad)
	s.pre = snapshot(s)
	keep_bad(s)
	s.op = a.op
	s.cons = false
	s.stat = 0
	s.effs = {}
	i := a.inp
	tok := bi.Token {
		owner = OWNER + (1 if i.foreign_owner else 0),
		gen   = u64(i.tgen),
	}

	switch a.op {
	case "move", "down", "drag", "up":
		x, y, ok := target_point(s, i.tg)
		if !ok {
			return false
		}
		kind: bi.Pointer_Kind
		switch a.op {
		case "move":
			kind = .Move
		case "down":
			s.grip_hit = bi.view_grip_at(s.view, x, y)
			kind = .Down
		case "drag":
			kind = .Drag
		case:
			kind = .Up
		}
		s.last_target = i.tg
		route(s, bi.Pointer_Event{kind = kind, x = x, y = y})
	case "leave":
		route(s, bi.Pointer_Event{kind = .Leave})
	case "esc":
		route(s, key_down(.Escape))
	case "tab":
		route(s, key_down(.Tab, i.shift))
	case "space":
		route(s, key_down(.Space))
	case "blur":
		route(s, bi.Focus_Event{active = false})
	case "cancel":
		route(s, bi.Cancel_Event{})
	case "wheel":
		snap, ok := bi.view_snapshot(s.view)
		if !ok {
			return false
		}
		vp := snap.viewport
		route(s, bi.Scroll_Event{x = f64(vp.x + vp.w * 0.5), y = f64(vp.y + vp.h * 0.5), dy = f64(i.dy), precise = true})
	case "vis":
		take_result(s, bi.view_set_visible(s.view, u64(i.p), i.vv))
	case "reserve":
		_, r := bi.life_reserve(&s.life)
		life_result(s, r)
	case "stage_failed":
		life_result(s, bi.life_stage_failed(&s.life, tok))
	case "staged":
		life_result(s, bi.life_staged(&s.life, tok))
	case "discard":
		life_result(s, bi.life_discard(&s.life, tok))
	case "enc_abort":
		life_result(s, bi.life_encode_aborted(&s.life, tok))
	case "encoded":
		life_result(s, bi.life_encoded(&s.life, tok, u32(i.seq)))
	case "reconcile":
		life_result(s, bi.life_reconcile(&s.life, u32(i.sub), i.settled, i.failed))
	case "complete":
		life_result(s, bi.life_complete(&s.life, tok, i.ok))
	case "timeout":
		life_result(s, bi.life_timeout(&s.life))
	case "close":
		life_result(s, bi.life_close(&s.life, i.drained))
	case:
		return false
	}
	// Derive the model's observation limits from actual capture and inputs.
	// Trace fields cannot opt a failing comparison out of the replay.
	switch a.op {
	case "up":
		switch s.pre.rt.cap {
		case 1:
			s.unknown_hover = false
		case 2:
			s.unknown_hover = i.tg != OUTSIDE
			s.unknown_order = s.unknown_order || s.unknown_hover
		}
	case "move":
		if s.pre.rt.cap != 3 {
			s.unknown_hover = false
		}
	case "leave", "blur", "cancel":
		s.unknown_hover = false
	case "vis":
		s.unknown_order = s.unknown_order || i.vv
	case:
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare_rt :: proc(diffs: ^[dynamic]q.Field_Diff, p: string, e, a: Rt_E) -> bool {
	ok := true
	f :: proc(diffs: ^[dynamic]q.Field_Diff, p, name: string, e, a: $T) -> bool {
		return q.check_field(diffs, fmt.tprintf("%s.rt.%s", p, name), e, a)
	}
	for i in 0 ..< 3 {
		ok = q.check_field(diffs, fmt.tprintf("%s.rt.vis[%d]", p, i), e.vis[i], a.vis[i]) && ok
	}
	ok = f(diffs, p, "cap", e.cap, a.cap) && ok
	ok = f(diffs, p, "ckey", e.ckey, a.ckey) && ok
	ok = f(diffs, p, "cdrag", e.cdrag, a.cdrag) && ok
	ok = f(diffs, p, "foc", e.foc, a.foc) && ok
	ok = f(diffs, p, "hovk", e.hovk, a.hovk) && ok
	ok = f(diffs, p, "ordk", e.ordk, a.ordk) && ok
	if a.hovk {
		ok = f(diffs, p, "hov", e.hov, a.hov) && ok
	}
	ok = f(diffs, p, "last", e.last, a.last) && ok
	ok = f(diffs, p, "ptr", e.ptr, a.ptr) && ok
	ok = f(diffs, p, "off", e.off, a.off) && ok
	ok = f(diffs, p, "maxs", e.maxs, a.maxs) && ok
	ok = f(diffs, p, "h", e.h, a.h) && ok
	return ok
}

compare_lf :: proc(diffs: ^[dynamic]q.Field_Diff, p: string, e, a: Lf_E) -> bool {
	ok := true
	f :: proc(diffs: ^[dynamic]q.Field_Diff, p, name: string, e, a: $T) -> bool {
		return q.check_field(diffs, fmt.tprintf("%s.lf.%s", p, name), e, a)
	}
	ok = f(diffs, p, "phase", e.phase, a.phase) && ok
	ok = f(diffs, p, "closed", e.closed, a.closed) && ok
	ok = f(diffs, p, "gen", e.gen, a.gen) && ok
	ok = f(diffs, p, "seq", e.seq, a.seq) && ok
	ok = f(diffs, p, "acq", e.acq, a.acq) && ok
	ok = f(diffs, p, "ret", e.ret, a.ret) && ok
	ok = f(diffs, p, "reason", e.reason, a.reason) && ok
	ok = f(diffs, p, "dirty", e.dirty, a.dirty) && ok
	ok = f(diffs, p, "stale", e.stale, a.stale) && ok
	ok = f(diffs, p, "faults", e.faults, a.faults) && ok
	ok = f(diffs, p, "lfail", e.lfail, a.lfail) && ok
	return ok
}

compare_st :: proc(diffs: ^[dynamic]q.Field_Diff, p: string, e, a: St_E) -> bool {
	// After a commit the model does not know the hover target until the next pointer event.
	ok := compare_rt(diffs, p, e.rt, a.rt)
	return compare_lf(diffs, p, e.lf, a.lf) && ok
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

// Independent invariants of the actual state, so a trace that agrees with a wrong model still
// fails: the lifetime record's own safety predicate, a bounded scroll, exclusive capture, and
// a focus that is a live key.
check_invariants :: proc(diffs: ^[dynamic]q.Field_Diff, s: ^State, snap: St_E) -> bool {
	r := snap.rt
	ok := q.check_field(diffs, "invariant life_safe", true, bi.life_safe(&s.life))
	ok = q.check_field(diffs, "invariant scroll in [0, max]", true, r.off >= 0 && r.off <= r.maxs) && ok
	ok = q.check_field(diffs, "invariant idle iff no capture key", true, (r.cap == 0) == (r.ckey == -1)) && ok
	ok = q.check_field(diffs, "invariant drag iff dragged panel", true, (r.cap >= 2) == (r.cdrag > 0)) && ok
	if r.foc >= 0 {
		_, live := bi.view_slot_rect(s.view, TARGET_KEYS[r.foc])
		ok = q.check_field(diffs, "invariant focus is a live key", true, live) && ok
	}
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	if s.view == nil || !s.ready {
		return false
	}
	ok := q.check_field(diffs, "op", e.action.op, s.op)
	clear_bad(&s.bad)
	snap := snapshot(s)
	for msg in s.step_bad {
		append(diffs, q.Field_Diff{"observation", "fixture targets and whole points", msg})
		ok = false
	}
	for msg in s.bad {
		append(diffs, q.Field_Diff{"observation", "fixture targets and whole points", msg})
		ok = false
	}
	ok = compare_st(diffs, "st", e.st, snap) && ok
	ok = compare_st(diffs, "pre", e.pre, s.pre) && ok
	if s.op == "down" {
		// Quint rtDown emits Drag_Started (5) only for an idle, live grip.
		starts_drag := e.effs.n == 1 && e.effs.items[0].k == 5
		ok = q.check_field(diffs, "first_mouse.grip", starts_drag, s.grip_hit) && ok
	}
	ok = compare_effs(diffs, e.effs, s.effs) && ok
	ok = q.check_field(diffs, "cons", e.cons, s.cons) && ok
	ok = q.check_field(diffs, "stat", e.stat, s.stat) && ok
	ok = check_invariants(diffs, s, snap) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	drop_view(s)
	clear_bad(&s.bad)
	clear_bad(&s.step_bad)
	delete(s.bad)
	delete(s.step_bad)
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "bento_view",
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
