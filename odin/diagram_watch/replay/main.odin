#+build darwin
package main

// Independent real-implementation replay of odin/diagram_watch/watch.qnt ITF traces.
//
// Each trace builds a fresh production headless Host (no AppKit window, no Metal) from the
// smoke fixture with two scripted library files, the production watcher, the production reload
// transaction and the production lifecycle. Nothing from the expected state ever initializes
// or repairs the actual state; the only inputs are the decoded action fields.
//
// How each action reaches the production code:
//   init     host_open_document with two library paths and a scripted reader
//   write    the scripted file k now holds well formed bytes of version c. The identity
//            (device, inode, size, mtime) is the SAME for every version, so only the bytes
//            differ: this is "new bytes with unchanged size and time"
//   corrupt  the file holds malformed bytes
//   remove   the file is missing
//   poll     one service tick at model time `now` (50 ms units, fake clock); an idle window is
//            emulated by acknowledging damage first; b false makes the reload stage fail on
//            the controller's exhausted counter
//   busy     the host's busy guard is held
//   stop     host_watch_stop: the timer owner stops before any owner is freed
//
// After every action the observable post-state is compared with the model's: published
// versions (read from the active catalog), generation delta, commit count, display requests,
// and the parse count (as the documented upper bound parses + 2 * bad). Independent
// invariants are checked as well: lc_invariants, single authority.
//
// Negative controls: with DIAGRAM_WATCH_NEGATIVE set to publication, epoch, authority or
// parses the replay deliberately perturbs what it observes; it must then FAIL. check.py runs
// each and requires a non-zero exit.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import win "../../diagram_window"
import catalog "../../diagram_catalog"
import edit "../../diagram_edit"
import watch ".."
import q "../../../vendor/raven/quint-odin"

INTERVAL_NS :: u64(50_000_000) // one model time unit

Src_E :: struct {
	status: int,
	ver:    int,
}

Exp_S :: struct {
	src:      [2]Src_E,
	pub:      [2]int,
	seen:     [2]int,
	now:      int,
	last:     int,
	gen:      int,
	commits:  int,
	parses:   int,
	redraws:  int,
	bad:      int,
	pending:  bool,
	busy:     bool,
	live:     bool,
}

Action :: struct {
	op: string,
	a:  int,
	c:  int,
	b:  bool,
}

Expected :: struct {
	action: Action,
	st:     Exp_S,
	ok:     bool,
	dec:    int,
}

Fake :: struct {
	status: [2]int, // 0 good, 1 malformed, 2 missing
	ver:    [2]int,
	paths:  [2]string,
}

State :: struct {
	h:            ^win.Host,
	fake:         ^Fake,
	op:           string,
	ok:           bool,
	dec:          int,
	now:          int,
	base_gen:     int,
	base_display: int,
	base_parses:  int,
	last_parses:  int,
	last_epoch:   u64,
	committed:    bool,
	bad:          int,
	ready:        bool,
}

VARS := []string{"op", "a", "c", "b", "st", "ok", "dec"}
S_FIELDS := []string{"src0", "src1", "pub0", "pub1", "seen0", "seen1", "now", "last", "gen", "commits", "parses", "redraws", "bad", "pending", "busy", "live"}
SRC_FIELDS := []string{"status", "ver"}
OPS :: [?]string{"init", "write", "corrupt", "remove", "poll", "busy", "stop", "back", "late"}

// ---------------------------------------------------------------------------
// Decoding

decode_src :: proc(v: q.Value) -> (s: Src_E, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, SRC_FIELDS) or_return
	s.status = q.expect_int(q.field_value(rec, "status"), int) or_return
	s.ver = q.expect_int(q.field_value(rec, "ver"), int) or_return
	return s, nil
}

decode_snap :: proc(v: q.Value) -> (s: Exp_S, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
		return q.expect_int(q.field_value(rec, name), int)
	}
	bool_field :: proc(rec: q.Record, name: string) -> (bool, q.Decode_Error) {
		return q.expect_bool(q.field_value(rec, name))
	}
	s.src[0] = decode_src(q.field_value(rec, "src0")) or_return
	s.src[1] = decode_src(q.field_value(rec, "src1")) or_return
	s.pub[0] = int_field(rec, "pub0") or_return
	s.pub[1] = int_field(rec, "pub1") or_return
	s.seen[0] = int_field(rec, "seen0") or_return
	s.seen[1] = int_field(rec, "seen1") or_return
	s.now = int_field(rec, "now") or_return
	s.last = int_field(rec, "last") or_return
	s.gen = int_field(rec, "gen") or_return
	s.commits = int_field(rec, "commits") or_return
	s.parses = int_field(rec, "parses") or_return
	s.redraws = int_field(rec, "redraws") or_return
	s.bad = int_field(rec, "bad") or_return
	s.pending = bool_field(rec, "pending") or_return
	s.busy = bool_field(rec, "busy") or_return
	s.live = bool_field(rec, "live") or_return
	return s, nil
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
	r.a = q.expect_int(q.field_value(row, "a"), int) or_return
	r.c = q.expect_int(q.field_value(row, "c"), int) or_return
	r.b = q.expect_bool(q.field_value(row, "b")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st")) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	r.dec = q.expect_int(q.field_value(row, "dec"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// The scripted library files

shape_bytes :: proc(k, ver: int) -> string {
	asset := catalog.BUILTIN_FLOWCHART_JSONL
	first := strings.index_byte(asset, '\n')
	rest := asset[first + 1:]
	second := strings.index_byte(rest, '\n')
	id := fmt.tprintf("s%d/v%d", k, ver)
	out, _ := strings.replace(rest[:second + 1], "flowchart/rect", id, 1, context.temp_allocator)
	return out
}

fake_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: watch.Ident, st: watch.Read_Status) {
	f := (^Fake)(data)
	for k in 0 ..< 2 {
		if f.paths[k] != path {continue}
		if f.status[k] == 2 {return nil, {}, .Missing}
		text := "{bad\n" if f.status[k] == 1 else shape_bytes(k, f.ver[k])
		if u64(len(text)) > limit {return nil, {}, .Too_Large}
		// Same device, inode, size (for the well formed versions) and time for every version.
		ident := watch.Ident {
			dev     = 1,
			ino     = u64(k + 1),
			size    = i64(len(text)),
			mtime_s = 7,
		}
		out, err := make([]byte, len(text), a)
		if err != nil {return nil, {}, .Allocation}
		copy(out, text)
		return out, ident, .Ok
	}
	return nil, {}, .Missing
}

fake_stat :: proc(data: rawptr, path: string) -> (id: watch.Ident, st: watch.Read_Status) {
	f := (^Fake)(data)
	for k in 0 ..< 2 {
		if f.paths[k] != path {continue}
		if f.status[k] == 2 {return {}, .Missing}
		text := "{bad\n" if f.status[k] == 1 else shape_bytes(k, f.ver[k])
		return watch.Ident{dev = 1, ino = u64(k + 1), size = i64(len(text)), mtime_s = 7}, .Ok
	}
	return {}, .Missing
}

// ---------------------------------------------------------------------------
// The actual state in the model's terms

negative :: proc() -> string {
	return os.get_env("DIAGRAM_WATCH_NEGATIVE", context.temp_allocator)
}

// The version of source k in the published catalog, -1 when none or ambiguous.
published :: proc(h: ^win.Host, k: int) -> int {
	found := -1
	for v in 0 ..< 4 {
		if catalog.get(h.active_cat, fmt.tprintf("s%d/v%d", k, v)) != nil {
			if found >= 0 {return -2}
			found = v
		}
	}
	return found
}

generation :: proc(h: ^win.Host) -> int {
	return int(edit.snapshot(&h.sess).generation)
}

Observed :: struct {
	pub:     [2]int,
	gen:     int,
	commits: int,
	redraws: int,
	parses:  int,
	live:    bool,
	busy:    bool,
}

observe :: proc(s: ^State) -> Observed {
	h := s.h
	o: Observed
	o.pub[0] = published(h, 0)
	o.pub[1] = published(h, 1)
	o.gen = generation(h) - s.base_gen
	o.commits = int(h.reload.commits)
	o.redraws = int(h.display_requests) - s.base_display
	o.parses = int(h.libs.stats.parses) - s.base_parses if h.libs != nil else 0
	o.live = win.host_watch_live(h)
	o.busy = h.busy
	switch negative() {
	case "publication":
		// A corrupted expected publication, injected at the commit transition only.
		if s.dec == 4 {o.pub[0] += 1}
	case "authority":
		// An unauthorized document mutation (generation moves twice) at the commit transition.
		if s.dec == 4 {o.gen += 1}
	case "parses":
		o.parses += 2 * s.bad + 3 // far past the documented bound
	}
	return o
}

// ---------------------------------------------------------------------------
// Implementation steps

drop_host :: proc(s: ^State) {
	if s.h != nil {
		win.host_free(s.h)
		s.h = nil
	}
	if s.fake != nil {
		free(s.fake)
		s.fake = nil
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	drop_host(s)
	f := new(Fake)
	f.paths = {"s0.jsonl", "s1.jsonl"}
	h := win.host_make(false)
	h.reader = watch.Reader {
		data = f,
		read = fake_read,
		stat = fake_stat,
	}
	h.fake_clock = true
	if !win.host_open_document(h, win.SMOKE_FIXTURE, "replay", f.paths[:]) {
		win.host_free(h)
		free(f)
		return false
	}
	win.host_resize(nil, h, win.HEADLESS_METRICS)
	s.h = h
	s.fake = f
	s.now = 0
	s.base_gen = generation(h)
	s.base_display = int(h.display_requests)
	s.base_parses = int(h.libs.stats.parses)
	s.last_parses = 0
	s.last_epoch = h.binding.catalog_epoch
	s.committed = false
	s.bad = 0
	s.ready = true
	s.op = "init"
	s.ok = true
	s.dec = 0
	return true
}

outcome_code :: proc(o: win.Reload_Outcome) -> int {
	switch o {
	case .Skipped:
		return 1
	case .Unchanged:
		return 2
	case .Failed:
		return 3
	case .Committed:
		return 4
	case .Rejected, .Cached:
		return 5
	}
	return -1
}

apply_poll :: proc(s: ^State, dt: int, stage: bool) -> bool {
	h := s.h
	s.now += dt
	// An idle window: every damage serial acknowledged and no request outstanding.
	h.lc.req = false
	h.lc.ack = h.lc.demand
	h.ctrl.exhausted = !stage
	h.clock_value = u64(s.now) * INTERVAL_NS
	out := win.host_watch_tick(h, h.clock_value)
	h.ctrl.exhausted = false
	s.dec = outcome_code(out)
	if out == .Committed {
		s.committed = true
		// A commit must carry a strictly fresher catalog identity (checked in `compare`).
	}
	return out != .Skipped
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if a.op == "init" {
		if s.h != nil {
			return false
		}
		return apply_init(s, a)
	}
	if !s.ready || s.h == nil {
		return false
	}
	k := a.a
	s.dec = 0
	ok := false
	switch a.op {
	case "write":
		if k < 0 || k > 1 || a.c < 0 || a.c > 3 {return false}
		s.fake.status[k] = 0
		s.fake.ver[k] = a.c
		ok = true
	case "corrupt":
		if k < 0 || k > 1 {return false}
		s.fake.status[k] = 1
		s.bad += 1
		ok = true
	case "remove":
		if k < 0 || k > 1 {return false}
		s.fake.status[k] = 2
		ok = true
	case "poll":
		if a.c < 0 || a.c > 6 {return false}
		ok = apply_poll(s, a.c, a.b)
	case "busy":
		s.h.busy = a.b
		ok = true
	case "stop":
		win.host_watch_stop(s.h) // leaves the busy guard as the model does
		ok = true
	case "back":
		if a.a < 1 || a.a > 2 || s.now - a.a < 0 {return false}
		s.now -= a.a
		s.h.clock_value = u64(s.now) * INTERVAL_NS
		ok = true
	case "late":
		// A tick scheduled before stop that still runs: admission is closed, nothing may read.
		reads := s.h.libs.stats.reads + s.h.libs.stats.reads_pass2
		out := win.host_watch_tick(s.h, u64(s.now) * INTERVAL_NS)
		s.dec = outcome_code(out)
		ok = out != .Skipped
		if s.h.libs.stats.reads + s.h.libs.stats.reads_pass2 != reads {
			return false // a late tick read a library
		}
	case:
		return false
	}
	s.op = a.op
	s.ok = ok
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	ok = q.check_field(diffs, "dec", e.dec, s.dec) && ok
	if s.h == nil {
		return false
	}
	o := observe(s)
	ok = q.check_field(diffs, "st.pub0", e.st.pub[0], o.pub[0]) && ok
	ok = q.check_field(diffs, "st.pub1", e.st.pub[1], o.pub[1]) && ok
	ok = q.check_field(diffs, "st.gen", e.st.gen, o.gen) && ok
	ok = q.check_field(diffs, "st.commits", e.st.commits, o.commits) && ok
	ok = q.check_field(diffs, "st.redraws", e.st.redraws, o.redraws) && ok
	ok = q.check_field(diffs, "st.live", e.st.live, o.live) && ok
	ok = q.check_field(diffs, "st.busy", e.st.busy, o.busy) && ok
	// The retained service timer is needed exactly while the watcher is live.
	ok = q.check_field(diffs, "timer_needed", e.st.live, win.timer_needed(s.h)) && ok
	// The model's parse count is exact on identical bytes; the real count may exceed it only
	// by what malformed observations can cost (documented in watch.qnt).
	// The model charges a parse whenever bytes differ from the last observed version; the real
	// watcher also reuses a retained record with identical bytes (the active set or the previous
	// observation), so restoring an earlier version costs no parse. The model count is therefore
	// a cache-free upper bound: real <= model + 2*bad, and the real counter never decreases.
	within := o.parses >= s.last_parses && o.parses <= e.st.parses + 2 * e.st.bad
	ok = q.check_field(diffs, fmt.tprintf("st.parses within [previous, model + 2*bad] (previous %d, model %d, bad %d, real %d)", s.last_parses, e.st.parses, e.st.bad, o.parses), true, within) && ok
	s.last_parses = o.parses
	// Quota arithmetic against independent 128-bit arithmetic on the boundary vectors around the
	// real quota limit and the live usage. The "quota" negative control flips one result by one
	// at the commit transition.
	q_limit := watch.QUOTA_BYTES
	vectors := [?][3]u64{{q_limit - 1, q_limit, 1}, {q_limit, q_limit, 1}, {q_limit - 1, q_limit, 2}, {q_limit, q_limit, 0}, {0, q_limit, q_limit}, {1, q_limit, q_limit}}
	for v, i in vectors {
		got := watch.within(v[0], v[1], v[2])
		if negative() == "quota" && s.dec == 4 && i == 0 {
			got = !got // off by one at the boundary
		}
		want := u128(v[0]) + u128(v[2]) <= u128(v[1])
		ok = q.check_field(diffs, fmt.tprintf("quota boundary vector %d (used %d, limit %d, n %d)", i, v[0], v[1], v[2]), want, got) && ok
	}
	if s.h.libs != nil {
		ok = q.check_field(diffs, "quota used within limit", true, s.h.libs.q.used <= s.h.libs.q.limit) && ok
		ok = q.check_field(diffs, "quota underflow", 0, s.h.libs.q.underflow) && ok
	}
	// Independent properties of the host.
	inv, why := win.lc_invariants(&s.h.lc)
	ok = q.check_field(diffs, fmt.tprintf("lc_invariants(%s)", why), true, inv) && ok
	ok = q.check_field(diffs, "single authority", true, win.host_single_authority(s.h)) && ok
	// A commit moves the catalog identity strictly forward; anything else keeps it.
	epoch := s.h.binding.catalog_epoch
	fresher := epoch > s.last_epoch
	same := epoch == s.last_epoch
	if negative() == "epoch" && s.dec == 4 {
		fresher = false // a stale epoch after a commit
		same = true
	}
	if s.dec == 4 {
		ok = q.check_field(diffs, "catalog epoch advanced on commit", true, fresher) && ok
	} else {
		ok = q.check_field(diffs, "catalog epoch unchanged without a commit", true, same) && ok
	}
	s.last_epoch = epoch
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	drop_host(s)
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "watch",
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
