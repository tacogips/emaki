package main

// Real Odin replay of odin/document_view/document_view.qnt ITF traces.
//
// Every trace gets a fresh document_view.View bound to the fixture feed (one
// entry, id 7, "猫"). The only inputs are the decoded action fields (op, itr,
// iser, ipass, igen, itok, ilast, ipr, ips, ipx); nothing from the expected
// state is ever copied into the implementation. Each step calls the production
// operations (publish, start, move, release, retry, tick, escape, set_source,
// invalidate) and then observes the view through its public queries: the
// generation, the stroke, the terminal event the call returned (including the
// copied media of an emitted selection), the returned Error and revision, and
// frame / is_current / block_text for the probe live. Probe checks use the
// production reads, which must not change state.
//
// Memory: values decoded for a step live in the driver's per-step arena. The
// view, its events and every selection use context.allocator, which run_cli
// wraps in a tracking allocator; cleanup releases everything.

import "core:mem"
import "core:os"
import dv ".."
import lasso "../../lasso"
import rich "../../rich"
import stream "../../stream"
import q "../../../vendor/raven/quint-odin"

VARS := []string{"op", "itr", "iser", "ipass", "igen", "itok", "ilast", "ipr", "ips", "ipx", "iarg", "s"}
S_FIELDS := []string{
	"gen", "hw", "win", "pair", "rev", "phase", "token", "ticks", "npts",
	"ver", "src", "qid", "hits", "rm", "pa",
	"evk", "evtok", "evwhy", "evmedia", "err", "rout", "pf", "prv",
}
HW_FIELDS := []string{"has", "tr", "ser", "gen"}
PAIR_FIELDS := []string{"has", "rev", "tr", "ser", "mid"}

ENTRY_ID :: 7
MEDIA_ID :: 42 // the media of a pass with iarg 0; iarg 1 publishes MEDIA_ID + 1

// The text of every fixture source and the queries named by the model:
// query 0 is "", 1 is "猫" (one hit in every source), 2 is "x" (no hit).
BODY :: "猫"
QUERIES := [3]string{"", "猫", "x"}
VIEWPORT :: lasso.Box{0, 0, 200, 200}

// The polygon of the model: a square enclosing media 42.
POLY := [4]lasso.Point{{-5, -5}, {30, -5}, {30, 30}, {-5, 30}}

Action :: struct {
	op:                                                         string,
	itr, iser, ipass, igen, itok, ilast, ipr, ips, ipx, iarg: int,
}

Obs :: struct {
	gen, win, rev, phase, token, ticks, npts: int,
	ver, src, qid, hits, rm, pair_mid:        int,
	evk, evtok, evwhy, err, rout, prv:        int,
	evmedia:                                  []int,
	pf:                                       bool,
}

Expected :: struct {
	action: Action,
	st:     Obs,
}

decode_ints :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

// hw and pair are model-internal: they are decoded strictly (exact fields) so a
// malformed trace is rejected, but only their consequences are compared.
decode_record_strict :: proc(v: q.Value, fields: []string) -> (err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, fields) or_return
	return nil
}

decode_state :: proc(v: q.Value, a: mem.Allocator) -> (s: Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	decode_record_strict(q.field_value(rec, "hw"), HW_FIELDS) or_return
	// The pair's other fields are model-internal; its media ID is observed in
	// the published frame.
	pair := q.expect_record(q.field_value(rec, "pair")) or_return
	q.require_exact_fields(pair, PAIR_FIELDS) or_return
	s.pair_mid = q.expect_int(q.field_value(pair, "mid"), int) or_return
	s.gen = q.expect_int(q.field_value(rec, "gen"), int) or_return
	s.win = q.expect_int(q.field_value(rec, "win"), int) or_return
	s.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	s.phase = q.expect_int(q.field_value(rec, "phase"), int) or_return
	s.token = q.expect_int(q.field_value(rec, "token"), int) or_return
	s.ticks = q.expect_int(q.field_value(rec, "ticks"), int) or_return
	s.npts = q.expect_int(q.field_value(rec, "npts"), int) or_return
	s.ver = q.expect_int(q.field_value(rec, "ver"), int) or_return
	s.src = q.expect_int(q.field_value(rec, "src"), int) or_return
	s.qid = q.expect_int(q.field_value(rec, "qid"), int) or_return
	s.hits = q.expect_int(q.field_value(rec, "hits"), int) or_return
	s.rm = q.expect_int(q.field_value(rec, "rm"), int) or_return
	// pa (the pending anchor) is model-internal: decoded strictly, observed
	// only through its consequences.
	_ = q.expect_bool(q.field_value(rec, "pa")) or_return
	s.evk = q.expect_int(q.field_value(rec, "evk"), int) or_return
	s.evtok = q.expect_int(q.field_value(rec, "evtok"), int) or_return
	s.evwhy = q.expect_int(q.field_value(rec, "evwhy"), int) or_return
	s.evmedia = decode_ints(q.field_value(rec, "evmedia"), a) or_return
	s.err = q.expect_int(q.field_value(rec, "err"), int) or_return
	s.rout = q.expect_int(q.field_value(rec, "rout"), int) or_return
	s.pf = q.expect_bool(q.field_value(rec, "pf")) or_return
	s.prv = q.expect_int(q.field_value(rec, "prv"), int) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.itr = q.expect_int(q.field_value(row, "itr"), int) or_return
	r.iser = q.expect_int(q.field_value(row, "iser"), int) or_return
	r.ipass = q.expect_int(q.field_value(row, "ipass"), int) or_return
	r.igen = q.expect_int(q.field_value(row, "igen"), int) or_return
	r.itok = q.expect_int(q.field_value(row, "itok"), int) or_return
	r.ilast = q.expect_int(q.field_value(row, "ilast"), int) or_return
	r.ipr = q.expect_int(q.field_value(row, "ipr"), int) or_return
	r.ips = q.expect_int(q.field_value(row, "ips"), int) or_return
	r.ipx = q.expect_int(q.field_value(row, "ipx"), int) or_return
	r.iarg = q.expect_int(q.field_value(row, "iarg"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_state(q.field_value(row, "s"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	v:      dv.View,
	up:     bool,
	store:  rich.Rich_Store, // the marked Rich_Source of source kind 2
	store_up: bool,
	op:     string, // a literal from the dispatch table
	inputs: Action, // echoed from the action; compared against the trace
	// Observations of the last step, taken from production results.
	evk:    int,
	evtok:  int,
	evwhy:  int,
	media:  [dynamic]int,
	err:    int,
	rout:   int,
}

err_code :: proc(e: dv.Error) -> int {
	#partial switch e {
	case .None:
		return 0
	case .Obsolete:
		return 1
	case .Unavailable:
		return 2
	case .Invalid_Data:
		return 3
	case .Wrong_Source:
		return 4
	}
	return 9
}

make_live :: proc(v: ^dv.View, tr, ser: int, back: u64 = 0) -> dv.Live {
	sel, _ := dv.selection(v)
	top, _ := dv.scroll_top(v)
	return dv.Live {
		lifetime_id = 1,
		text_revision = u64(tr),
		pass_serial = u64(ser),
		generation = dv.generation(v) - back,
		scroll_y = top,
		viewport = VIEWPORT,
		wrap = true,
		wrap_width = 200,
		selection = sel,
	}
}

// The probe live handed to every call: absent when ips == 0.
probe_live :: proc(s: ^State, a: Action) -> Maybe(dv.Live) {
	if a.ips == 0 {
		return nil
	}
	return make_live(&s.v, a.ipr, a.ips)
}

why_code :: proc(r: lasso.Cancel_Reason) -> int {
	switch r {
	case .None:
		return 0
	case .Escape:
		return 1
	case .Invalid_Polygon:
		return 2
	case .Stale_Layout:
		return 3
	}
	return -1
}

// Records the step's event and consumes its selection. An emitted selection
// must be media only: any range or text is recorded as an impossible media ID
// so the comparison fails with the real content visible.
record :: proc(s: ^State, ev: lasso.Event) {
	switch ev.kind {
	case .None:
	case .Emitted:
		s.evk, s.evtok, s.evwhy = 1, int(ev.token), 0
		for id in ev.selection.media {
			append(&s.media, int(id))
		}
		if len(ev.selection.ranges) != 0 || len(ev.selection.text) != 0 {
			append(&s.media, -1)
		}
	case .Cancelled:
		s.evk, s.evtok, s.evwhy = 2, int(ev.token), why_code(ev.reason)
	}
	sel := ev.selection
	lasso.selection_destroy(&sel)
}

feed := [1]stream.Entry_View{{id = ENTRY_ID, role = .User, content = "猫"}}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	if a.itr != 0 || a.iser != 0 || a.ipass != 0 || a.igen != 0 || a.itok != 0 || a.ilast != 0 || a.ipr != 0 || a.ips != 0 || a.ipx != 0 || a.iarg != 0 {
		return false
	}
	if dv.init(&s.v) != .None {
		return false
	}
	s.up = true
	// One bold span over the whole body: a Rich_Source built on it carries
	// exactly one rich mark.
	rich.store_init(&s.store)
	s.store_up = true
	added, aerr := rich.add_span(&s.store, rich.Rich_Span{from = 0, to = len(BODY), bold = {true, true}}, uint(len(BODY)))
	if aerr != .None || !added {
		return false
	}
	ev, err := dv.set_source(&s.v, feed[:])
	if err != .None || ev.kind != .None {
		return false
	}
	s.op = "init"
	s.inputs = a
	s.media = make([dynamic]int, 0, 2, context.allocator)
	return true
}

in_range :: proc(x, lo, hi: int) -> bool {
	return x >= lo && x <= hi
}

zero_except :: proc(a: Action, keep: bit_set[0 ..< 10]) -> bool {
	vals := [10]int{a.itr, a.iser, a.ipass, a.igen, a.itok, a.ilast, a.ipr, a.ips, a.ipx, a.iarg}
	for i in 0 ..< 10 {
		if i not_in keep && vals[i] != 0 {
			return false
		}
	}
	return true
}

// Indexes into the zero_except table.
I_TR :: 0
I_SER :: 1
I_PASS :: 2
I_GEN :: 3
I_TOK :: 4
I_LAST :: 5
I_PR :: 6
I_PS :: 7
I_PX :: 8
I_ARG :: 9

// source_of binds the fixture source of kind 0 (Entries feed), 1 (plain text) or 2
// (marked Rich_Source); the replacement of a bound source returns its
// cancellation event.
source_of :: proc(s: ^State, kind: int) -> (ev: lasso.Event, ok: bool) {
	err: dv.Error
	switch kind {
	case 0:
		ev, err = dv.set_source(&s.v, feed[:])
	case 1:
		ev, err = dv.set_source(&s.v, dv.Text_Source{text = BODY})
	case 2:
		ev, err = dv.set_source(&s.v, dv.Rich_Source{text = BODY, store = &s.store})
	case:
		return {}, false
	}
	return ev, err == .None
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.up {
		return false
	}
	if !in_range(a.ipr, 0, 3) || !in_range(a.ips, 0, 4) || !in_range(a.ipx, 0, 3) {
		return false
	}
	if (a.ips == 0) != (a.ipr == 0) {
		return false
	}
	s.evk, s.evtok, s.evwhy, s.err, s.rout = 0, 0, 0, 0, 0
	clear(&s.media)
	s.inputs = a
	v := &s.v
	live := probe_live(s, a)
	probe_keep := bit_set[0 ..< 10]{I_PR, I_PS}
	switch a.op {
	case "start":
		if !zero_except(a, probe_keep) || a.ipx != 0 {
			return false
		}
		ev, err := dv.start(v, POLY[0], live)
		if err != .None {
			return false
		}
		record(s, ev)
		s.op = "start"
	case "move":
		if !zero_except(a, probe_keep + {I_PX}) {
			return false
		}
		if dv.move(v, POLY[a.ipx]) != .None {
			return false
		}
		s.op = "move"
	case "release":
		if !zero_except(a, probe_keep + {I_LAST, I_PX}) || !in_range(a.ilast, 0, 1) {
			return false
		}
		last: Maybe(lasso.Point)
		if a.ilast == 1 {
			last = POLY[a.ipx]
		} else if a.ipx != 0 {
			return false
		}
		ev, err := dv.release(v, last, live)
		if err != .None {
			return false
		}
		record(s, ev)
		s.op = "release"
	case "retry", "tick":
		if !zero_except(a, probe_keep + {I_TOK}) || !in_range(a.itok, 0, 1) {
			return false
		}
		token := dv.stroke(v).token
		if a.itok == 1 {
			if token < 2 {
				return false
			}
			token -= 1 // the previous stroke's delayed event
		}
		ev: lasso.Event
		err: dv.Error
		if a.op == "retry" {
			ev, err = dv.retry(v, token, live)
			s.op = "retry"
		} else {
			ev, err = dv.tick(v, token, live)
			s.op = "tick"
		}
		if err != .None {
			return false
		}
		record(s, ev)
	case "escape":
		if !zero_except(a, probe_keep) {
			return false
		}
		ev, err := dv.escape(v)
		if err != .None {
			return false
		}
		record(s, ev)
		s.op = "escape"
	case "replace":
		if !zero_except(a, probe_keep + {I_ARG}) || !in_range(a.iarg, 0, 2) {
			return false
		}
		ev, ok := source_of(s, a.iarg)
		if !ok {
			return false
		}
		record(s, ev)
		s.op = "replace"
	case "refresh":
		if !zero_except(a, probe_keep + {I_ARG}) || !in_range(a.iarg, 1, 2) {
			return false
		}
		// Obsolete and Wrong_Source are modelled outcomes, recorded as err.
		s.err = err_code(dv.refresh_entries(v, feed[:], u64(a.iarg)))
		s.op = "refresh"
	case "search":
		if !zero_except(a, probe_keep + {I_ARG}) || !in_range(a.iarg, 0, 2) {
			return false
		}
		n, err := dv.search(v, QUERIES[a.iarg])
		if err != .None {
			return false
		}
		want := uint(1) if a.iarg == 1 else uint(0)
		if n != want {
			return false
		}
		s.op = "search"
	case "measure":
		if !zero_except(a, probe_keep) {
			return false
		}
		// Final measure of unchanged heights at the current generation.
		_, _, merr := dv.measure(v, dv.generation(v), nil, true)
		if merr != .None {
			return false
		}
		s.op = "measure"
	case "invalidate":
		if !zero_except(a, probe_keep) {
			return false
		}
		if dv.invalidate(v) != .None {
			return false
		}
		s.op = "invalidate"
	case "probe":
		if !zero_except(a, probe_keep) {
			return false
		}
		s.op = "probe"
	case "publish":
		if !zero_except(a, {I_TR, I_SER, I_PASS, I_GEN, I_PR, I_PS, I_ARG}) || a.ipr != a.itr || a.ips != a.iser {
			return false
		}
		if !in_range(a.itr, 1, 3) || !in_range(a.iser, 1, 4) || !in_range(a.ipass, 1, 4) || !in_range(a.igen, 0, 1) || !in_range(a.iarg, 0, 1) {
			return false
		}
		if a.igen == 1 && dv.generation(v) < 2 {
			return false
		}
		lv: Maybe(dv.Live)
		pass: Maybe(dv.Pass)
		media := [1]dv.Media{{id = u64(MEDIA_ID + a.iarg), box = {0, 0, 10, 10}}}
		if a.ipass != 1 {
			lv = make_live(v, a.itr, a.iser, u64(a.igen))
		}
		switch a.ipass {
		case 3:
			pass = dv.Pass{live = make_live(v, a.itr, a.iser, u64(a.igen)), media = media[:]}
		case 4:
			p := dv.Pass{live = make_live(v, a.itr, a.iser + 1, u64(a.igen)), media = media[:]}
			pass = p
		}
		rev, err := dv.publish(v, lv, pass)
		s.err = err_code(err)
		s.rout = int(rev)
		s.op = "publish"
	case:
		return false // unknown input
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	a := s.inputs
	x := e.action
	ok = q.check_field(diffs, "itr", x.itr, a.itr) && ok
	ok = q.check_field(diffs, "iser", x.iser, a.iser) && ok
	ok = q.check_field(diffs, "ipass", x.ipass, a.ipass) && ok
	ok = q.check_field(diffs, "igen", x.igen, a.igen) && ok
	ok = q.check_field(diffs, "itok", x.itok, a.itok) && ok
	ok = q.check_field(diffs, "ilast", x.ilast, a.ilast) && ok
	ok = q.check_field(diffs, "ipr", x.ipr, a.ipr) && ok
	ok = q.check_field(diffs, "ips", x.ips, a.ips) && ok
	ok = q.check_field(diffs, "ipx", x.ipx, a.ipx) && ok
	ok = q.check_field(diffs, "iarg", x.iarg, a.iarg) && ok

	v := &s.v
	st := dv.stroke(v)
	w := e.st
	ok = q.check_field(diffs, "s.gen", w.gen, int(dv.generation(v))) && ok
	ok = q.check_field(diffs, "s.phase", w.phase, int(st.phase)) && ok
	ok = q.check_field(diffs, "s.token", w.token, int(st.token)) && ok
	ok = q.check_field(diffs, "s.ticks", w.ticks, int(st.ticks)) && ok
	ok = q.check_field(diffs, "s.evk", w.evk, s.evk) && ok
	ok = q.check_field(diffs, "s.evtok", w.evtok, s.evtok) && ok
	ok = q.check_field(diffs, "s.evwhy", w.evwhy, s.evwhy) && ok
	ok = q.check_list(diffs, "s.evmedia", w.evmedia, s.media[:]) && ok
	ok = q.check_field(diffs, "s.err", w.err, s.err) && ok
	ok = q.check_field(diffs, "s.rout", w.rout, s.rout) && ok

	// Feed, source, query and mark observables, all through public reads.
	kind := dv.source_kind(v)
	src := -1
	#partial switch kind {
	case .Entries:
		src = 0
	case .Text:
		src = 1
	case .Rich:
		src = 2
	}
	qtext, _ := dv.query(v)
	qid := -1
	for qs, i in QUERIES {
		if qs == qtext {
			qid = i
		}
	}
	hits, _ := dv.mark_count(v, .Search)
	rm, _ := dv.mark_count(v, .Rich)
	ok = q.check_field(diffs, "s.ver", w.ver, int(dv.version(v))) && ok
	ok = q.check_field(diffs, "s.src", w.src, src) && ok
	ok = q.check_field(diffs, "s.qid", w.qid, qid) && ok
	ok = q.check_field(diffs, "s.hits", w.hits, int(hits)) && ok
	ok = q.check_field(diffs, "s.rm", w.rm, int(rm)) && ok
	// The text never changes in this fixture, and a replacement or refresh
	// leaves no pending scroll correction behind.
	body, bok := dv.text(v)
	ok = q.check_field(diffs, "text", BODY, body) && ok
	ok = q.check_field(diffs, "text.ok", true, bok) && ok
	top, tok2 := dv.scroll_top(v)
	ok = q.check_field(diffs, "scroll_top", f32(0), top) && ok
	ok = q.check_field(diffs, "scroll_top.ok", true, tok2) && ok

	// Frame observables for the probe live, through the production reads.
	live: Maybe(dv.Live)
	if a.ips != 0 {
		live = make_live(v, a.ipr, a.ips)
	}
	fr, has := dv.frame(v, live)
	ok = q.check_field(diffs, "s.pf", w.pf, has) && ok
	ok = q.check_field(diffs, "s.prv", w.prv, int(fr.revision) if has else 0) && ok
	ok = q.check_field(diffs, "is_current(nil)", w.pf, dv.is_current(v, live, nil)) && ok
	ok = q.check_field(diffs, "is_current(rev)", w.pf, dv.is_current(v, live, u64(w.prv)) if w.pf else false) && ok
	// A neighbouring revision never certifies the frame.
	ok = q.check_field(diffs, "is_current(rev+1)", false, dv.is_current(v, live, u64(w.prv) + 1)) && ok
	// Entries blocks are addressed by entry ID, Text/Rich blocks by line.
	block := u64(ENTRY_ID) if w.src == 0 else u64(0)
	text, tok := dv.block_text(v, live, u64(w.prv), block)
	ok = q.check_field(diffs, "block_text.ok", w.pf, tok) && ok
	if tok {
		ok = q.check_field(diffs, "block_text", BODY, text) && ok
	}
	// The published media is the one of the available pass.
	if has {
		got := -1
		for t in fr.targets {
			if t.kind == .Media {
				got = int(t.id)
			}
		}
		ok = q.check_field(diffs, "frame.media", int(w.pair_mid), got) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	delete(s.media)
	if s.store_up {
		rich.store_destroy(&s.store)
	}
	if s.up {
		dv.destroy(&s.v)
	}
	s^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "document_view",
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
