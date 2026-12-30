#+build darwin
package main

// Real-implementation replay of odin/diagram_window/consumer.qnt ITF traces.
//
// Each trace opens a fresh production Host (headless: no window, no Metal) over one scripted
// library file, installs the production native consumer and drives host_watch_tick,
// host_reload_libraries, the menu delegate, consumer_receive and the stop path. Only the
// decoded action fields are inputs. The model's memory `m` is never read.

import "base:intrinsics"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import NS "core:sys/darwin/Foundation"
import win ".."
import catalog "../../diagram_catalog"
import input "../../diagram_input"
import watch "../../diagram_watch"
import q "../../../vendor/raven/quint-odin"

BUILTIN_SHAPES :: 11
INTERVAL :: u64(250_000_000)

Snap :: struct {
	opened:   bool,
	stopped:  bool,
	degraded: bool,
	warned:   bool,
	shapes:   int,
	commits:  int,
	reloaded: int,
	errors:   int,
	count:    int,
	outcome:  string,
	picked:   string,
}

Action :: struct {
	op: string,
	a:  int,
	b:  bool,
}

Expected :: struct {
	action: Action,
	st:     Snap,
}

Fake :: struct {
	files: [4]string, // index 2 is the missing file
	allocator: mem.Allocator,
	file:  int,
	now:   u64,
}

State :: struct {
	fake:     ^Fake,
	fake_allocator: mem.Allocator, // the context allocator when unset
	h:        ^win.Host,
	held:     ^NS.Object, // retained
	op:       string,
	outcome:  string,
	picked:   string,
	stopped:  bool,
	// Receiver counters, read while the registration lives and kept after its release.
	reloaded: int,
	errors:   int,
	count:    int,
}

// The fake, or nothing: a refused allocation releases what was built.
fake_make :: proc(allocator := context.allocator) -> (^Fake, bool) {
	f, err := new(Fake, allocator)
	if err != nil {
		return nil, false
	}
	f.allocator = allocator
	asset := catalog.BUILTIN_FLOWCHART_JSONL
	first := strings.index_byte(asset, '\n')
	rest := asset[first + 1:]
	second := strings.index_byte(rest, '\n')
	// Both substitutions match the asset, so each must have allocated.
	one, one_ok := strings.replace(rest[:second + 1], "flowchart/rect", "custom/rect", 1, allocator)
	f.files[0] = one if one_ok else ""
	other, other_ok := strings.replace(rest[:second + 1], "flowchart/rect", "custom/other", 1, allocator)
	defer if other_ok {delete(other, allocator)}
	if !one_ok || !other_ok {
		fake_free(f)
		return nil, false
	}
	both, berr := strings.concatenate({one, other}, allocator)
	broken, cerr := strings.clone("not json\n", allocator)
	f.files[1] = both
	f.files[3] = broken
	if berr != nil || cerr != nil {
		fake_free(f)
		return nil, false
	}
	return f, true
}

fake_free :: proc(f: ^Fake) {
	if f == nil {return}
	for s in f.files {delete(s, f.allocator)}
	free(f, f.allocator)
}

fake_ident :: proc(f: ^Fake) -> watch.Ident {
	return watch.Ident{dev = 1, ino = 1, size = i64(len(f.files[f.file])), mtime_s = i64(f.file) + 1}
}

fake_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: watch.Ident, st: watch.Read_Status) {
	f := (^Fake)(data)
	if f.file == 2 {return nil, {}, .Missing}
	src := f.files[f.file]
	out, err := make([]byte, len(src), a)
	if err != nil {return nil, {}, .Allocation}
	copy(out, src)
	return out, fake_ident(f), .Ok
}

fake_stat :: proc(data: rawptr, path: string) -> (id: watch.Ident, st: watch.Read_Status) {
	f := (^Fake)(data)
	if f.file == 2 {return {}, .Missing}
	return fake_ident(f), .Ok
}

outcome_name :: proc(o: win.Reload_Outcome) -> string {
	#partial switch o {
	case .Skipped:
		return "skipped"
	case .Unchanged:
		return "unchanged"
	case .Failed:
		return "failed"
	case .Committed:
		return "committed"
	}
	return "other"
}

read_receiver :: proc(s: ^State) {
	if s.h == nil || s.h.consumer == nil {return}
	c := s.h.consumer
	s.reloaded = c.reloaded
	s.errors = c.errors
	for i in 0 ..< min(c.nevents, len(c.events)) {
		if c.events[i].kind == .Libraries_Reloaded {
			s.count = c.events[i].count - BUILTIN_SHAPES
		}
	}
}

drop_host :: proc(s: ^State) {
	if s.held != nil {
		s.held->release()
		s.held = nil
	}
	if s.h != nil {
		win.host_free(s.h)
		s.h = nil
	}
	fake_free(s.fake)
	s.fake = nil
}

// The sender of one native selection, exactly as AppKit delivers it: a released registration
// leaves a retained item without a target.
pick_held :: proc(s: ^State) -> (picked: string, ok: bool) {
	if s.held == nil {return "", false}
	h := s.h
	target := intrinsics.objc_send(^NS.Object, s.held, "target")
	if h.consumer == nil {
		return "dropped", target == nil
	}
	if target != h.consumer.target && target != nil {return "", false}
	start := input.controller_camera(&h.ctrl)
	result := win.consumer_receive(h.consumer, s.held)
	moved := input.controller_camera(&h.ctrl) != start
	input.controller_set_camera(&h.ctrl, start) // repeated zooms must never saturate
	if moved != (result == .Done) {return "", false}
	#partial switch result {
	case .Done:
		return "done", true
	case .Stale:
		return "stale", true
	}
	return "", false
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.a < 0 || a.a > 3 {return false}
	drop_host(s)
	s^ = {op = "init", outcome = "none", picked = "none", fake_allocator = s.fake_allocator}
	h, err := win.host_make(false) // before the fake: a refusal leaves nothing to unwind
	if err != nil {return false}
	fake, made := fake_make(s.fake_allocator if s.fake_allocator.procedure != nil else context.allocator)
	if !made {
		win.host_free(h)
		return false
	}
	s.fake = fake
	s.fake.file = a.a
	h.recover = a.b
	h.reader = watch.Reader{data = s.fake, read = fake_read, stat = fake_stat}
	h.fake_clock = true
	if !win.host_open_document(h, win.SMOKE_FIXTURE, "replay", []string{"consumer-lib.jsonl"}) {
		win.host_free(h)
		return true // a refused open is an observation
	}
	win.host_resize(nil, h, win.HEADLESS_METRICS)
	if !win.consumer_install(h, nil) {
		win.host_free(h)
		return false
	}
	s.h = h
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	// A directed run may open again only after a refusal left no host. apply_init resets
	// every observation and fails on a consumer that does not install.
	if a.op == "init" {return s.h == nil && apply_init(s, a)}
	s.op = a.op
	s.outcome = "none"
	s.picked = "none"
	if a.op == "idle" {return s.h == nil}
	h := s.h
	if h == nil {return false}
	switch a.op {
	case "write":
		if a.a < 0 || a.a > 3 {return false}
		s.fake.file = a.a
	case "tick":
		s.fake.now += INTERVAL
		h.clock_value = s.fake.now
		s.outcome = outcome_name(win.host_watch_tick(h, s.fake.now))
	case "force":
		s.outcome = outcome_name(win.host_reload_libraries(h))
	case "open_menu":
		if h.consumer == nil {return false}
		delegate := intrinsics.objc_send(^NS.Object, h.consumer.menu, "delegate")
		intrinsics.objc_send(nil, delegate, "menuNeedsUpdate:", h.consumer.menu)
	case "hold":
		if h.consumer == nil {return false}
		item: ^NS.Object
		for it in h.consumer.items {
			if it.key == "zoom_in" {item = it.item}
		}
		if item == nil {return false}
		item->retain()
		if s.held != nil {s.held->release()}
		s.held = item
	case "select":
		picked, ok := pick_held(s)
		if !ok {return false}
		s.picked = picked
	case "stop":
		read_receiver(s)
		win.host_watch_stop(h)
		win.consumer_release(h)
		s.stopped = true
	case:
		return false
	}
	read_receiver(s)
	return true
}

snapshot :: proc(s: ^State) -> Snap {
	e := Snap{outcome = s.outcome, picked = s.picked}
	h := s.h
	if h == nil {return e}
	e.opened = true
	e.stopped = s.stopped
	e.degraded = h.degraded
	e.warned = h.warning_len > 0
	e.shapes = len(win.shape_defs(h)) - BUILTIN_SHAPES
	e.commits = h.reload.commits
	e.reloaded = s.reloaded
	e.errors = s.errors
	e.count = s.count
	return e
}

// ---------------------------------------------------------------------------
// Decoding

VARS := []string{"op", "a", "b", "st", "m"}
ST_FIELDS := []string{"opened", "stopped", "degraded", "warned", "shapes", "commits", "reloaded", "errors", "count", "outcome", "picked"}
OPS :: [?]string{"init", "write", "tick", "force", "open_menu", "hold", "select", "stop", "idle"}
WORDS :: [?]string{"none", "skipped", "unchanged", "failed", "committed", "done", "stale", "dropped"}

// The driver resets its decode arena between steps, so only literals are kept.
word :: proc(v: q.Value) -> (r: string, err: q.Decode_Error) {
	text := q.expect_string(v) or_return
	words := WORDS
	for literal in words {
		if literal == text {return literal, nil}
	}
	return "unknown", nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	op := q.expect_string(q.field_value(row, "op")) or_return
	ops := OPS
	for literal in ops {
		if op == literal {r.op = literal}
	}
	r.a = q.expect_int(q.field_value(row, "a"), int) or_return
	r.b = q.expect_bool(q.field_value(row, "b")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	rec := q.expect_record(q.field_value(row, "st")) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	r.st.opened = q.expect_bool(q.field_value(rec, "opened")) or_return
	r.st.stopped = q.expect_bool(q.field_value(rec, "stopped")) or_return
	r.st.degraded = q.expect_bool(q.field_value(rec, "degraded")) or_return
	r.st.warned = q.expect_bool(q.field_value(rec, "warned")) or_return
	r.st.shapes = q.expect_int(q.field_value(rec, "shapes"), int) or_return
	r.st.commits = q.expect_int(q.field_value(rec, "commits"), int) or_return
	r.st.reloaded = q.expect_int(q.field_value(rec, "reloaded"), int) or_return
	r.st.errors = q.expect_int(q.field_value(rec, "errors"), int) or_return
	r.st.count = q.expect_int(q.field_value(rec, "count"), int) or_return
	r.st.outcome = word(q.field_value(rec, "outcome")) or_return
	r.st.picked = word(q.field_value(rec, "picked")) or_return
	return r, nil
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	got := snapshot(s)
	ok := q.check_field(diffs, "op", e.action.op, s.op)
	ok = q.check_field(diffs, "st.opened", e.st.opened, got.opened) && ok
	ok = q.check_field(diffs, "st.stopped", e.st.stopped, got.stopped) && ok
	ok = q.check_field(diffs, "st.degraded", e.st.degraded, got.degraded) && ok
	ok = q.check_field(diffs, "st.warned", e.st.warned, got.warned) && ok
	ok = q.check_field(diffs, "st.shapes", e.st.shapes, got.shapes) && ok
	ok = q.check_field(diffs, "st.commits", e.st.commits, got.commits) && ok
	ok = q.check_field(diffs, "st.reloaded", e.st.reloaded, got.reloaded) && ok
	ok = q.check_field(diffs, "st.errors", e.st.errors, got.errors) && ok
	ok = q.check_field(diffs, "st.count", e.st.count, got.count) && ok
	ok = q.check_field(diffs, "st.outcome", e.st.outcome, got.outcome) && ok
	ok = q.check_field(diffs, "st.picked", e.st.picked, got.picked) && ok
	if s.h != nil {
		// The title carries the warning prefix exactly while a warning is held.
		sb: strings.Builder
		strings.builder_init(&sb)
		defer strings.builder_destroy(&sb)
		win.build_title(s.h, &sb)
		titled := strings.contains(strings.to_string(sb), "libraries: ")
		ok = q.check_field(diffs, fmt.tprintf("title(%s)", s.op), e.st.warned, titled) && ok
	}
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
		name            = "consumer",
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
