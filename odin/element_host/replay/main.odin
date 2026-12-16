package main

// Real Odin replay of odin/element_host/host.qnt ITF traces (directed and randomized).
//
// Every trace starts with a fresh element_host.Registry. Kinds a and b are registered to the
// contextual table A, kind c to the distinct contextual table B and kind x stays unsupported.
// Both tables are instrumented test doubles that record the ordered renderer events (mount,
// draw, retire, vis, document, release_host) and keep their own per-host handle numbering,
// committing a number only on the first successful draw. The only inputs are the decoded
// action fields; the status, token, positions and events are read back from the real registry
// through its public operations and compared with the trace. Nothing expected is ever copied
// into the implementation.
//
// Compared after init and every action: op and all input fields, status and token, the last
// host serial, both positions through inspect (Stale for a closed one), retained token
// serials, revision presence and value, visibility, ordered complete keys with attached mount
// serials, the FIFO, the per-host mount counter and the complete ordered event list.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import eh ".."
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Typed decoding

Key_Exp :: struct {
	id:   u64,
	kind: int,
	pay:  int,
}

Row_Exp :: struct {
	key:   Key_Exp,
	mount: u64,
}

Pos_Exp :: struct {
	live:       bool,
	serial:     u64,
	has_rev:    bool,
	rev:        u64,
	visible:    bool,
	rows:       []Row_Exp,
	fifo:       []Row_Exp,
	last_mount: u64,
}

Ev_Exp :: struct {
	name: string,
	tbl:  int,
	host: u64,
	rev:  u64,
	id:   u64,
	h:    u64,
	on:   bool,
	ids:  []u64,
}

In_Exp :: struct {
	p:      int,
	rev:    u64,
	keys:   []Key_Exp,
	vis:    bool,
	key:    Key_Exp,
	failm:  bool,
	faild:  bool,
}

Res_Exp :: struct {
	status: string,
	token:  u64,
}

S_Exp :: struct {
	pos:         []Pos_Exp,
	last_serial: u64,
	events:      []Ev_Exp,
	res:         Res_Exp,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:  string,
	inp: In_Exp,
	s:   S_Exp,
}

VARS := []string{"op", "inp", "s"}
KEY_FIELDS := []string{"id", "kind", "pay"}
ROW_FIELDS := []string{"key", "mount"}
POS_FIELDS := []string{"live", "serial", "has_rev", "rev", "visible", "rows", "fifo", "last_mount"}
EV_FIELDS := []string{"name", "tbl", "host", "rev", "id", "h", "on", "ids"}
IN_FIELDS := []string{"p", "rev", "keys", "vis", "key", "failm", "faild"}
RES_FIELDS := []string{"status", "token"}
S_FIELDS := []string{"pos", "last_serial", "events", "res"}

decode_key :: proc(v: q.Value) -> (k: Key_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, KEY_FIELDS) or_return
	k.id = q.expect_int(q.field_value(rec, "id"), u64) or_return
	k.kind = q.expect_int(q.field_value(rec, "kind"), int) or_return
	k.pay = q.expect_int(q.field_value(rec, "pay"), int) or_return
	return k, nil
}

decode_keys :: proc(v: q.Value, a: mem.Allocator) -> (out: []Key_Exp, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(Key_Exp, len(list), a) or_return
	for item, i in list {
		out[i] = decode_key(item) or_return
	}
	return out, nil
}

decode_rows :: proc(v: q.Value, a: mem.Allocator) -> (out: []Row_Exp, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(Row_Exp, len(list), a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, ROW_FIELDS) or_return
		out[i].key = decode_key(q.field_value(rec, "key")) or_return
		out[i].mount = q.expect_int(q.field_value(rec, "mount"), u64) or_return
	}
	return out, nil
}

decode_u64s :: proc(v: q.Value, a: mem.Allocator) -> (out: []u64, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(u64, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, u64) or_return
	}
	return out, nil
}

decode_in :: proc(v: q.Value, a: mem.Allocator) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.p = q.expect_int(q.field_value(rec, "p"), int) or_return
	r.rev = q.expect_int(q.field_value(rec, "rev"), u64) or_return
	r.keys = decode_keys(q.field_value(rec, "keys"), a) or_return
	r.vis = q.expect_bool(q.field_value(rec, "vis")) or_return
	r.key = decode_key(q.field_value(rec, "key")) or_return
	r.failm = q.expect_bool(q.field_value(rec, "failm")) or_return
	r.faild = q.expect_bool(q.field_value(rec, "faild")) or_return
	return r, nil
}

decode_s :: proc(v: q.Value, a: mem.Allocator) -> (r: S_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	plist := q.expect_list(q.field_value(rec, "pos")) or_return
	r.pos = q.alloc_slice(Pos_Exp, len(plist), a) or_return
	for item, i in plist {
		pr := q.expect_record(item) or_return
		q.require_exact_fields(pr, POS_FIELDS) or_return
		r.pos[i].live = q.expect_bool(q.field_value(pr, "live")) or_return
		r.pos[i].serial = q.expect_int(q.field_value(pr, "serial"), u64) or_return
		r.pos[i].has_rev = q.expect_bool(q.field_value(pr, "has_rev")) or_return
		r.pos[i].rev = q.expect_int(q.field_value(pr, "rev"), u64) or_return
		r.pos[i].visible = q.expect_bool(q.field_value(pr, "visible")) or_return
		r.pos[i].rows = decode_rows(q.field_value(pr, "rows"), a) or_return
		r.pos[i].fifo = decode_rows(q.field_value(pr, "fifo"), a) or_return
		r.pos[i].last_mount = q.expect_int(q.field_value(pr, "last_mount"), u64) or_return
	}
	r.last_serial = q.expect_int(q.field_value(rec, "last_serial"), u64) or_return
	elist := q.expect_list(q.field_value(rec, "events")) or_return
	r.events = q.alloc_slice(Ev_Exp, len(elist), a) or_return
	for item, i in elist {
		er := q.expect_record(item) or_return
		q.require_exact_fields(er, EV_FIELDS) or_return
		r.events[i].name = q.expect_string(q.field_value(er, "name")) or_return
		r.events[i].tbl = q.expect_int(q.field_value(er, "tbl"), int) or_return
		r.events[i].host = q.expect_int(q.field_value(er, "host"), u64) or_return
		r.events[i].rev = q.expect_int(q.field_value(er, "rev"), u64) or_return
		r.events[i].id = q.expect_int(q.field_value(er, "id"), u64) or_return
		r.events[i].h = q.expect_int(q.field_value(er, "h"), u64) or_return
		r.events[i].on = q.expect_bool(q.field_value(er, "on")) or_return
		r.events[i].ids = decode_u64s(q.field_value(er, "ids"), a) or_return
	}
	rr := q.expect_record(q.field_value(rec, "res")) or_return
	q.require_exact_fields(rr, RES_FIELDS) or_return
	r.res.status = q.expect_string(q.field_value(rr, "status")) or_return
	r.res.token = q.expect_int(q.field_value(rr, "token"), u64) or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp"), a) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp"), a) or_return
	r.s = decode_s(q.field_value(row, "s"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Instrumented renderer doubles

Event :: struct {
	name: string,
	tbl:  int,
	host: u64,
	rev:  u64,
	id:   u64,
	h:    u64,
	on:   bool,
	ids:  [dynamic]u64,
}

Counter :: struct {
	host:  u64,
	count: u64,
}

Slot :: struct {
	alloc:   runtime.Allocator,
	tbl:     int,
	host:    u64,
	rev:     u64,
	id:      u64,
	ordinal: u64,
	drawn:   bool,
}

Table :: struct {
	fx:  ^State,
	idx: int,
}

// State owns the registry under test and everything the doubles record. It must stay at a
// stable address for the whole trace (the registry and the tables point into it).
State :: struct {
	reg:       eh.Registry,
	rend:      [2]eh.Renderer,
	tabs:      [2]Table,
	hosts:     [2]eh.Host,
	events:    [dynamic]Event,
	counts:    [dynamic]Counter,
	fail_m:    bool,
	fail_d:    bool,
	ready:     bool,
	op:        string,
	inp:       In_Exp,
	status:    string,
	token:     u64,
}

steps: int

committed_of :: proc(fx: ^State, host: u64) -> u64 {
	for c in fx.counts {
		if c.host == host {
			return c.count
		}
	}
	return 0
}

commit_one :: proc(fx: ^State, host: u64) {
	for i in 0 ..< len(fx.counts) {
		if fx.counts[i].host == host {
			fx.counts[i].count += 1
			return
		}
	}
	append(&fx.counts, Counter{host, 1})
}

push_event :: proc(fx: ^State, name: string, tbl: int, host, rev, id, h: u64, on: bool, ids: []u64 = nil) {
	ev := Event{name = name, tbl = tbl, host = host, rev = rev, id = id, h = h, on = on}
	for x in ids {
		append(&ev.ids, x)
	}
	append(&fx.events, ev)
}

clear_events :: proc(fx: ^State) {
	for ev in fx.events {
		delete(ev.ids)
	}
	clear(&fx.events)
}

direct_cb :: proc(_: rawptr, _, _: string, _: eh.Request) -> (eh.Result, eh.Error) {
	return {}, .Callback
}

mount_cb :: proc(user: rawptr, ctx: eh.Context, allocator: runtime.Allocator) -> (rawptr, eh.Error) {
	t := (^Table)(user)
	ord := committed_of(t.fx, ctx.host.serial) + 1
	if t.fx.fail_m {
		push_event(t.fx, "mount", t.idx, ctx.host.serial, ctx.rev, ctx.key.id, ord, false)
		return nil, .Callback
	}
	slot, merr := new(Slot, allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	slot^ = Slot{allocator, t.idx, ctx.host.serial, ctx.rev, ctx.key.id, ord, false}
	push_event(t.fx, "mount", t.idx, ctx.host.serial, ctx.rev, ctx.key.id, ord, true)
	return slot, .None
}

draw_cb :: proc(user: rawptr, ctx: eh.Context, slot_ptr: rawptr, _: eh.Request) -> (eh.Result, eh.Error) {
	t := (^Table)(user)
	slot := (^Slot)(slot_ptr)
	if t.fx.fail_d {
		push_event(t.fx, "draw", slot.tbl, slot.host, slot.rev, ctx.key.id, slot.ordinal, false)
		return {}, .Callback
	}
	if !slot.drawn {
		slot.drawn = true
		commit_one(t.fx, slot.host)
	}
	push_event(t.fx, "draw", slot.tbl, slot.host, slot.rev, ctx.key.id, slot.ordinal, true)
	return eh.Result{tag = .Token, token = slot.ordinal}, .None
}

retire_cb :: proc(user: rawptr, slot_ptr: rawptr) {
	t := (^Table)(user)
	slot := (^Slot)(slot_ptr)
	push_event(t.fx, "retire", slot.tbl, slot.host, slot.rev, slot.id, slot.ordinal, true)
	free(slot, slot.alloc)
}

vis_cb :: proc(user: rawptr, slot_ptr: rawptr, visible: bool) {
	t := (^Table)(user)
	slot := (^Slot)(slot_ptr)
	push_event(t.fx, "vis", slot.tbl, slot.host, slot.rev, slot.id, slot.ordinal, visible)
}

document_cb :: proc(user: rawptr, h: eh.Host, rev: u64, keys: []eh.Key) {
	t := (^Table)(user)
	ids := make([]u64, len(keys), context.temp_allocator)
	for k, i in keys {
		ids[i] = k.id
	}
	push_event(t.fx, "document", t.idx, h.serial, rev, 0, 0, true, ids)
}

release_cb :: proc(user: rawptr, h: eh.Host) {
	t := (^Table)(user)
	push_event(t.fx, "release_host", t.idx, h.serial, 0, 0, 0, true)
}

// ---------------------------------------------------------------------------
// Operations

kind_string :: proc(kind: int) -> (string, bool) {
	switch kind {
	case 1:
		return "a", true
	case 2:
		return "b", true
	case 3:
		return "c", true
	case 4:
		return "x", true
	}
	return "", false
}

to_key :: proc(k: Key_Exp) -> (eh.Key, bool) {
	kind, ok := kind_string(k.kind)
	if !ok {
		return {}, false
	}
	return eh.Key{k.id, kind, fmt.tprintf("p%d", k.pay)}, true
}

status_name :: proc(e: eh.Error) -> string {
	#partial switch e {
	case .None:
		return "ok"
	case .Stale:
		return "stale"
	case .Hidden:
		return "hidden"
	case .Missing:
		return "missing"
	case .Callback:
		return "callback"
	case .Duplicate_Id:
		return "duplicate"
	}
	return fmt.tprintf("%v", e)
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	if eh.init(&st.reg, context.allocator) != .None {
		return false
	}
	st.ready = true
	for i in 0 ..< 2 {
		st.tabs[i] = Table{st, i}
		st.rend[i] = eh.Renderer {
			user         = &st.tabs[i],
			draw         = direct_cb,
			mount        = mount_cb,
			draw_element = draw_cb,
			retire       = retire_cb,
			visibility   = vis_cb,
			document     = document_cb,
			release_host = release_cb,
		}
	}
	if eh.register(&st.reg, "a", &st.rend[0]) != .None ||
	   eh.register(&st.reg, "b", &st.rend[0]) != .None ||
	   eh.register(&st.reg, "c", &st.rend[1]) != .None {
		return false
	}
	st.op = "init"
	st.inp = {}
	st.status = "none"
	st.token = 0
	return true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready || a.inp.p < 0 || a.inp.p > 1 {
		return false
	}
	steps += 1
	clear_events(st)
	st.op = a.op
	st.inp = a.inp
	st.token = 0
	st.fail_m = a.inp.failm
	st.fail_d = a.inp.faild
	pos := a.inp.p
	err: eh.Error
	switch a.op {
	case "open":
		st.hosts[pos], err = eh.open(&st.reg)
	case "release":
		err = eh.release(&st.reg, st.hosts[pos])
	case "report":
		keys := make([]eh.Key, len(a.inp.keys), context.temp_allocator)
		for k, i in a.inp.keys {
			ok: bool
			keys[i], ok = to_key(k)
			if !ok {
				return false
			}
		}
		err = eh.report(&st.reg, st.hosts[pos], a.inp.rev, keys)
	case "visible":
		err = eh.set_visible(&st.reg, st.hosts[pos], a.inp.rev, a.inp.vis)
	case "render":
		key, ok := to_key(a.inp.key)
		if !ok {
			return false
		}
		req := eh.Request {
			width     = 64,
			height    = 64,
			allocator = context.allocator,
		}
		res: eh.Result
		res, err = eh.render_element(&st.reg, eh.Context{st.hosts[pos], a.inp.rev, key}, req)
		valid := false
		#partial switch err {
		case .None:
			valid = res.tag == .Token
			st.token = res.token
		case .Missing:
			valid = res.tag == .Placeholder && res.reason == .Missing && res.label == "Unsupported element: " && res.kind == key.kind
		case .Callback:
			valid = res.tag == .Placeholder && res.reason == .Callback && res.label == "Element renderer failed" && res.kind == ""
		case .Stale, .Hidden:
			valid = res.tag == .Empty
		case:
			valid = false
		}
		eh.result_destroy(&res)
		if !valid { return false }
	case:
		return false
	}
	st.fail_m = false
	st.fail_d = false
	st.status = status_name(err)
	return true
}

// ---------------------------------------------------------------------------
// Comparison

fname :: proc(pfx, f: string) -> string {
	return fmt.tprintf("%s.%s", pfx, f)
}

compare_key :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, e: Key_Exp, a: eh.Key) -> bool {
	kind, _ := kind_string(e.kind)
	ok := q.check_field(diffs, fname(pfx, "id"), e.id, a.id)
	ok = q.check_field(diffs, fname(pfx, "kind"), kind, a.kind) && ok
	ok = q.check_field(diffs, fname(pfx, "pay"), fmt.tprintf("p%d", e.pay), a.payload) && ok
	return ok
}

compare_rows :: proc(
	diffs: ^[dynamic]q.Field_Diff,
	pfx: string,
	snap: eh.Snapshot,
	e: []Row_Exp,
	fifo: bool,
) -> bool {
	count := snap.fifo_len if fifo else snap.rows_len
	ok := q.check_field(diffs, fname(pfx, "len"), len(e), count)
	for j in 0 ..< min(len(e), count) {
		key: eh.Key
		serial: u64
		if fifo {
			key, serial = eh.snapshot_fifo(snap, j)
		} else {
			key, serial = eh.snapshot_row(snap, j)
		}
		label := fmt.tprintf("%s[%d]", pfx, j)
		ok = compare_key(diffs, label, e[j].key, key) && ok
		ok = q.check_field(diffs, fname(label, "mount"), e[j].mount, serial) && ok
	}
	return ok
}

compare_pos :: proc(diffs: ^[dynamic]q.Field_Diff, st: ^State, i: int, e: Pos_Exp) -> bool {
	pfx := fmt.tprintf("s.pos[%d]", i)
	h := st.hosts[i]
	ok := q.check_field(diffs, fname(pfx, "serial"), e.serial, h.serial)
	if h.serial != 0 {
		ok = q.check_field(diffs, fname(pfx, "incarnation"), st.reg.incarnation, h.incarnation) && ok
	}
	snap, err := eh.inspect(&st.reg, h)
	live := err == .None
	ok = q.check_field(diffs, fname(pfx, "live"), e.live, live) && ok
	if !live {
		ok = q.check_field(diffs, fname(pfx, "stale"), true, err == .Stale) && ok
		ok = q.check_field(diffs, fname(pfx, "visible"), e.visible, false) && ok
		ok = q.check_field(diffs, fname(pfx, "has_rev"), e.has_rev, false) && ok
		ok = q.check_field(diffs, fname(pfx, "rows.len"), len(e.rows), 0) && ok
		ok = q.check_field(diffs, fname(pfx, "fifo.len"), len(e.fifo), 0) && ok
		return ok
	}
	ok = q.check_field(diffs, fname(pfx, "has_rev"), e.has_rev, snap.has_rev) && ok
	ok = q.check_field(diffs, fname(pfx, "rev"), e.rev, snap.rev) && ok
	ok = q.check_field(diffs, fname(pfx, "visible"), e.visible, snap.visible) && ok
	ok = q.check_field(diffs, fname(pfx, "last_mount"), e.last_mount, snap.host.last_mount) && ok
	ok = compare_rows(diffs, fname(pfx, "rows"), snap, e.rows, false) && ok
	ok = compare_rows(diffs, fname(pfx, "fifo"), snap, e.fifo, true) && ok
	return ok
}

compare_events :: proc(diffs: ^[dynamic]q.Field_Diff, st: ^State, e: []Ev_Exp) -> bool {
	ok := q.check_field(diffs, "s.events.len", len(e), len(st.events))
	for j in 0 ..< min(len(e), len(st.events)) {
		got := st.events[j]
		want := e[j]
		label := fmt.tprintf("s.events[%d]", j)
		ok = q.check_field(diffs, fname(label, "name"), want.name, got.name) && ok
		ok = q.check_field(diffs, fname(label, "tbl"), want.tbl, got.tbl) && ok
		ok = q.check_field(diffs, fname(label, "host"), want.host, got.host) && ok
		ok = q.check_field(diffs, fname(label, "rev"), want.rev, got.rev) && ok
		ok = q.check_field(diffs, fname(label, "id"), want.id, got.id) && ok
		ok = q.check_field(diffs, fname(label, "h"), want.h, got.h) && ok
		ok = q.check_field(diffs, fname(label, "on"), want.on, got.on) && ok
		ok = q.check_list(diffs, fname(label, "ids"), want.ids, got.ids[:]) && ok
	}
	return ok
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "op", e.op, st.op)
	ok = q.check_field(diffs, "inp.p", e.inp.p, st.inp.p) && ok
	ok = q.check_field(diffs, "inp.rev", e.inp.rev, st.inp.rev) && ok
	ok = q.check_field(diffs, "inp.vis", e.inp.vis, st.inp.vis) && ok
	ok = q.check_field(diffs, "inp.failm", e.inp.failm, st.inp.failm) && ok
	ok = q.check_field(diffs, "inp.faild", e.inp.faild, st.inp.faild) && ok
	ok = q.check_field(diffs, "inp.key", e.inp.key, st.inp.key) && ok
	ok = q.check_field(diffs, "inp.keys.len", len(e.inp.keys), len(st.inp.keys)) && ok
	ok = q.check_field(diffs, "s.res.status", e.s.res.status, st.status) && ok
	ok = q.check_field(diffs, "s.res.token", e.s.res.token, st.token) && ok
	ok = q.check_field(diffs, "s.last_serial", e.s.last_serial, st.reg.last_serial) && ok
	ok = q.check_field(diffs, "s.pos.len", len(e.s.pos), 2) && ok
	if len(e.s.pos) == 2 {
		for i in 0 ..< 2 {
			ok = compare_pos(diffs, st, i, e.s.pos[i]) && ok
		}
	}
	ok = compare_events(diffs, st, e.s.events) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	if st.ready {
		eh.destroy(&st.reg)
	}
	clear_events(st)
	delete(st.events)
	delete(st.counts)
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
		name            = "element_host",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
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
		if f.kind == .Bad_Trace {
			fmt.eprintfln("  note: empty trace, no states")
		}
		q.destroy_failure(&f)
		code = 1
		break
	}
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln(
			"memory error: %d leaked allocations, %d bad frees",
			len(track.allocation_map),
			len(track.bad_free_array),
		)
		for _, entry in track.allocation_map {
			fmt.eprintfln("  leak %d bytes at %v", entry.size, entry.location)
		}
		os.exit(3)
	}
	if code == 0 {
		fmt.printfln("Replayed %d traces (element_host) leaks=0 bad_frees=0 steps=%d", passed, steps)
	}
	os.exit(code)
}
