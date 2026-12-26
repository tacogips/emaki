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
//            emulated by acknowledging damage first (the replay's only direct write to the
//            host's lifecycle, documented in implementation.md); b false makes the reload
//            stage fail on the controller's exhausted counter; a = 2 makes the scripted file
//            change between Pass 1 and Pass 2
//   edit, undo, redo
//            the production host_key hook with a synthetic key (H flips the selected element,
//            Cmd+Z, Cmd+Shift+Z); the generation movement is observed, never asserted
//   busy     the host's busy guard is held
//   stop     host_watch_stop: the timer owner stops before any owner is freed
//   destroy  the whole host is freed (timer owner first); a later init reopens a fresh one
//
// After every action the observable post-state is compared with the model's: published
// versions (read from the active catalog), the retained observation (versions, parsed flags),
// the duplicate-conflict cache, generation delta, commit count, display requests during polls,
// the exact parse count, the clock, the pending retry flag, history depths and read-only flag.
// Independent invariants are checked as well: lc_invariants, single authority.
//
// Negative controls: with DIAGRAM_WATCH_NEGATIVE set to publication, epoch, authority, parses
// or quota the replay deliberately perturbs what it observes at the intended transition (a
// commit, an edit of a read-only document, an admitted poll, a commit); it must then FAIL.
// check.py runs each and requires a non-zero exit at the named field.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import win "../../diagram_window"
import catalog "../../diagram_catalog"
import edit "../../diagram_edit"
import input "../../diagram_input"
import watch ".."
import window "../../../vendor/gekko/window"
import q "../../../vendor/raven/quint-odin"

INTERVAL_NS :: u64(50_000_000) // one model time unit

Src_E :: struct {
	status: int,
	ver:    int,
}

Exp_S :: struct {
	src:       [2]Src_E,
	pub:       [2]int,
	seen:      [2]int,
	sp:        [2]bool,
	dupv:      bool,
	dk:        [2]int,
	now:       int,
	last:      int,
	gen:       int,
	commits:   int,
	parses:    int,
	redraws:   int,
	bad:       int,
	pending:   bool,
	busy:      bool,
	live:      bool,
	ro:        bool,
	hist:      int,
	redo_n:    int,
	edits:     int,
	destroyed: bool,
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
	reads:  [2]int, // read calls of source k since the last reset (one reset per tick)
	flaky:  bool, // every read after the first of a path in one tick returns changed bytes
}

BAD_TEXT :: "{bad\n"
FLAKY_TEXT :: "{flaky\n"

State :: struct {
	h:            ^win.Host,
	fake:         ^Fake,
	op:           string,
	ok:           bool,
	dec:          int,
	now:          int,
	base_gen:     int,
	base_parses:  int,
	last_epoch:   u64,
	committed:    bool,
	bad:          int,
	redraws:      int, // display requests issued while a poll tick ran
	edits:        int, // observed generation movements by edit, undo and redo
	destroyed:    bool,
	ready:        bool,
}

VARS := []string{"op", "a", "c", "b", "st", "ok", "dec"}
S_FIELDS := []string{
	"src0", "src1", "pub0", "pub1", "seen0", "seen1", "sp0", "sp1", "dupv", "dk0", "dk1", "now", "last",
	"gen", "commits", "parses", "redraws", "bad", "pending", "busy", "live", "ro", "hist", "redoN",
	"edits", "destroyed",
}
SRC_FIELDS := []string{"status", "ver"}
OPS :: [?]string{"init", "write", "corrupt", "remove", "poll", "busy", "stop", "back", "late", "edit", "undo", "redo", "destroy"}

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
	s.sp[0] = bool_field(rec, "sp0") or_return
	s.sp[1] = bool_field(rec, "sp1") or_return
	s.dupv = bool_field(rec, "dupv") or_return
	s.dk[0] = int_field(rec, "dk0") or_return
	s.dk[1] = int_field(rec, "dk1") or_return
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
	s.ro = bool_field(rec, "ro") or_return
	s.hist = int_field(rec, "hist") or_return
	s.redo_n = int_field(rec, "redoN") or_return
	s.edits = int_field(rec, "edits") or_return
	s.destroyed = bool_field(rec, "destroyed") or_return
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
	if ver == 3 {
		// Version 3 keeps the builtin shape id: merging it with the builtin catalog is a
		// duplicate-id conflict.
		out, _ := strings.clone(rest[:second + 1], context.temp_allocator)
		return out
	}
	id := fmt.tprintf("s%d/v%d", k, ver)
	out, _ := strings.replace(rest[:second + 1], "flowchart/rect", id, 1, context.temp_allocator)
	return out
}

fake_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: watch.Ident, st: watch.Read_Status) {
	f := (^Fake)(data)
	for k in 0 ..< 2 {
		if f.paths[k] != path {continue}
		f.reads[k] += 1
		if f.status[k] == 2 {return nil, {}, .Missing}
		text := BAD_TEXT if f.status[k] == 1 else shape_bytes(k, f.ver[k])
		if f.flaky && f.reads[k] >= 2 && f.status[k] == 0 {
			text = FLAKY_TEXT // the writer changes the file between Pass 1 and Pass 2
		}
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
		text := BAD_TEXT if f.status[k] == 1 else shape_bytes(k, f.ver[k])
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

// The record key of a retained record in the model's terms: the version of its bytes, 4 for the
// malformed bytes, -1 for no record and -3 for bytes the scripted library never produces.
record_key :: proc(k: int, rec: ^watch.Record) -> int {
	if rec == nil {return -1}
	text := string(rec.bytes)
	if text == BAD_TEXT {return 4}
	for v in 0 ..< 4 {
		if text == shape_bytes(k, v) {return v}
	}
	return -3
}

Observed :: struct {
	pub:     [2]int,
	seen:    [2]int,
	sp:      [2]bool,
	dupv:    bool,
	dk:      [2]int,
	gen:     int,
	commits: int,
	redraws: int,
	parses:  int,
	last:    int,
	pending: bool,
	live:    bool,
	busy:    bool,
	ro:      bool,
	hist:    int,
	redo_n:  int,
}

// Reads the actual host. Nothing here consults the expected state.
observe :: proc(s: ^State) -> Observed {
	h := s.h
	w := h.libs
	o: Observed
	o.pub[0] = published(h, 0)
	o.pub[1] = published(h, 1)
	o.gen = generation(h) - s.base_gen
	o.commits = int(h.reload.commits)
	o.redraws = s.redraws
	o.parses = int(w.stats.parses) - s.base_parses
	o.live = win.host_watch_live(h)
	o.busy = h.busy
	o.ro = h.read_only
	o.last = int(w.last_ns / INTERVAL_NS)
	o.pending = h.last_reload == .Rejected || h.last_reload == .Cached
	for k in 0 ..< 2 {
		o.seen[k] = record_key(k, w.obs[k])
		o.sp[k] = w.obs[k] != nil && w.obs[k].parsed
		o.dk[k] = record_key(k, w.dup_key[k])
	}
	o.dupv = w.dup_valid
	info := edit.history_info(&h.sess, false)
	o.hist = info.undo_depth
	o.redo_n = info.redo_depth
	switch negative() {
	case "publication":
		// A corrupted expected publication, injected at the commit transition only.
		if s.dec == 4 {o.pub[0] += 1}
	case "authority":
		// An unauthorized edit of a read-only document: the production hook refused it, and the
		// control then reports the generation moving anyway.
		if s.op == "edit" && h.read_only {o.gen += 1}
	case "parses":
		// One parse too many on an admitted poll (a decision other than skipped).
		if s.op == "poll" && s.dec != 1 {o.parses += 1}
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
	h, err := win.host_make(a.b) // b: read-only. Before the fake: a refusal leaves nothing to unwind
	if err != nil {
		return false
	}
	f := new(Fake)
	if f == nil {
		win.host_free(h)
		return false
	}
	f.paths = {"s0.jsonl", "s1.jsonl"}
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
	// Controller state the model abstracts: the canvas viewport and the selection the flip keys
	// act on, set by the real controller before the lifecycle is started again.
	_ = input.controller_set_viewport(&h.ctrl, {win.HEADLESS_METRICS.width, win.HEADLESS_METRICS.height})
	sel: input.Outcome
	sst := input.handle_event(&h.ctrl, input.Key_Event{cmd = .Select_All}, &sel, h.allocator)
	input.outcome_destroy(&sel)
	if sst != .Ok || len(input.controller_selection(&h.ctrl)) != 1 || !win.lc_open(&h.lc, h.binding.session_epoch, !h.read_only) {
		win.host_free(h)
		free(f)
		return false
	}
	s.h = h
	s.fake = f
	s.now = 0
	s.base_gen = generation(h)
	s.base_parses = int(h.libs.stats.parses)
	s.last_epoch = h.binding.catalog_epoch
	s.committed = false
	s.bad = 0
	s.redraws = 0
	s.edits = 0
	s.destroyed = false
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

apply_poll :: proc(s: ^State, dt: int, stage: bool, unstable: bool) -> bool {
	h := s.h
	s.now += dt
	// An idle window: every damage serial acknowledged and no request outstanding. This is the
	// replay's one direct write to the lifecycle: the real draw/complete cycle belongs to
	// the diagram_window replay, and a poll only needs the wake decision to start from idle.
	h.lc.req = false
	h.lc.ack = h.lc.demand
	h.ctrl.exhausted = !stage
	h.clock_value = u64(s.now) * INTERVAL_NS
	s.fake.reads = {}
	s.fake.flaky = unstable
	requests := h.display_requests
	out := win.host_watch_tick(h, h.clock_value)
	s.fake.flaky = false
	s.redraws += h.display_requests - requests
	h.ctrl.exhausted = false
	s.dec = outcome_code(out)
	if out == .Committed {
		s.committed = true
		// A commit must carry a strictly fresher catalog identity (checked in `compare`).
	}
	return out != .Skipped
}

// One synthetic key through the production key hook; true when the document generation moved.
apply_doc_key :: proc(s: ^State, code: u16, mods: window.Modifiers = {}) -> bool {
	h := s.h
	before := generation(h)
	_ = win.host_key(nil, h, window.Key{kind = .Down, key_code = code, modifiers = mods})
	moved := generation(h) != before
	if moved {s.edits += 1}
	return moved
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
		ok = apply_poll(s, a.c, a.b, a.a == 2)
	case "edit":
		ok = apply_doc_key(s, window.KEY_H)
	case "undo":
		ok = apply_doc_key(s, window.KEY_Z, {.Command})
	case "redo":
		ok = apply_doc_key(s, window.KEY_Z, {.Command, .Shift})
	case "destroy":
		drop_host(s) // the timer owner stops before any owner is freed (host_free)
		s.destroyed = true
		ok = true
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
	ok = q.check_field(diffs, "st.destroyed", e.st.destroyed, s.destroyed) && ok
	if s.destroyed {
		// A destroyed host has nothing left to observe: only the liveness model is compared.
		ok = q.check_field(diffs, "st.live", e.st.live, false) && ok
		return ok
	}
	if s.h == nil {
		return false
	}
	o := observe(s)
	ok = q.check_field(diffs, "st.seen0", e.st.seen[0], o.seen[0]) && ok
	ok = q.check_field(diffs, "st.seen1", e.st.seen[1], o.seen[1]) && ok
	ok = q.check_field(diffs, "st.sp0", e.st.sp[0], o.sp[0]) && ok
	ok = q.check_field(diffs, "st.sp1", e.st.sp[1], o.sp[1]) && ok
	ok = q.check_field(diffs, "st.dupv", e.st.dupv, o.dupv) && ok
	ok = q.check_field(diffs, "st.dk0", e.st.dk[0], o.dk[0]) && ok
	ok = q.check_field(diffs, "st.dk1", e.st.dk[1], o.dk[1]) && ok
	ok = q.check_field(diffs, "st.now", e.st.now, s.now) && ok
	ok = q.check_field(diffs, "st.last", e.st.last, o.last) && ok
	ok = q.check_field(diffs, "st.pending", e.st.pending, o.pending) && ok
	ok = q.check_field(diffs, "st.ro", e.st.ro, o.ro) && ok
	ok = q.check_field(diffs, "st.hist", e.st.hist, o.hist) && ok
	ok = q.check_field(diffs, "st.redoN", e.st.redo_n, o.redo_n) && ok
	ok = q.check_field(diffs, "st.edits", e.st.edits, s.edits) && ok
	ok = q.check_field(diffs, "st.bad", e.st.bad, s.bad) && ok
	ok = q.check_field(diffs, "st.pub0", e.st.pub[0], o.pub[0]) && ok
	ok = q.check_field(diffs, "st.pub1", e.st.pub[1], o.pub[1]) && ok
	ok = q.check_field(diffs, "st.gen", e.st.gen, o.gen) && ok
	ok = q.check_field(diffs, "st.commits", e.st.commits, o.commits) && ok
	ok = q.check_field(diffs, "st.redraws", e.st.redraws, o.redraws) && ok
	ok = q.check_field(diffs, "st.live", e.st.live, o.live) && ok
	ok = q.check_field(diffs, "st.busy", e.st.busy, o.busy) && ok
	// The retained service timer is needed exactly while the watcher is live.
	ok = q.check_field(diffs, "timer_needed", e.st.live, win.timer_needed(s.h)) && ok
	// The parse count is exact: the model keeps the same two retained records per source (the
	// active one and the latest observation), parses a record at most once and stops at the
	// first malformed one, exactly like the watcher.
	ok = q.check_field(diffs, "st.parses", e.st.parses, o.parses) && ok
	// The production quota allocator at its exact boundary. A block of 84 bytes costs
	// 16 + 84 = 100 bytes, exactly the limit; one more byte is refused and refunds nothing. The
	// "quota" negative control reports the exact fit refused, off by one, at a commit.
	{
		pq: watch.Quota
		watch.quota_init(&pq, context.allocator, 100)
		pa := watch.quota_allocator(&pq)
		exact, e1 := make([]u8, 84, pa)
		exact_ok := e1 == nil && pq.used == 100
		over, e2 := make([]u8, 1, pa)
		over_refused := e2 != nil && pq.used == 100 && pq.denied == 1
		if e2 == nil {delete(over, pa)}
		if e1 == nil {delete(exact, pa)}
		if negative() == "quota" && s.dec == 4 {
			exact_ok = !exact_ok
		}
		ok = q.check_field(diffs, "quota exact fit accepted", true, exact_ok) && ok
		ok = q.check_field(diffs, "quota one byte over refused", true, over_refused) && ok
		ok = q.check_field(diffs, "quota refunded to zero", u64(0), pq.used) && ok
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
