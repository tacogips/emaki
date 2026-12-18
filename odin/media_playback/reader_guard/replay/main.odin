package main

// External replay of reader_guard/interrupt.qnt ITF traces through the real
// production decisions (reader_decide/reader_callback) and the real cancel
// token (cancel_new/register_interrupt/cancel_latch/service_claim/
// unregister_interrupt/cancel_counts driving an instrumented cell).
//
// Only op/owner/running are decoded as inputs. The signal action runs the
// real service_claim on a helper thread paused after callback publication
// and before release; drop resumes and joins it (or unregisters an unclaimed
// registration on the closing path). Every field of the Quint state,
// including effect and the independent callback/cancel/free counters, is
// compared after init and after each action.
//
// A second mode, `--vectors FILE`, consumes tagged Lean oracle rows and
// checks reader_decide/reader_callback with exact unique coverage.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"
import mp "../.."
import q "../../../../vendor/raven/quint-odin"

VARS := []string{"s", "op", "owner", "running"}
S_FIELDS := []string{"phase", "token", "latched", "handle", "signals", "drops", "cancels", "frees", "active", "effect"}

KNOWN_OPS := []string{"init", "register", "latch", "signal", "drop", "enter", "leave", "emit", "close", "destroy", "fresh"}

Action :: struct {
	op:      string,
	owner:   bool,
	running: bool,
}

Expected :: struct {
	op:      string,
	owner:   bool,
	running: bool,
	phase:   string,
	token:   string,
	latched: bool,
	handle:  string,
	signals: int,
	drops:   int,
	cancels: int,
	frees:   int,
	active:  bool,
	effect:  string,
}

Counts :: struct {
	callbacks: int,
	drops:     int,
	frees:     int,
}

Cell :: struct {
	refs:    int,
	handle:  int,
	stop:    int,
	pause:   int,
	entered: sync.Sema,
	resume:  sync.Sema,
	counts:  ^Counts,
	alloc:   runtime.Allocator,
}

Helper_Data :: struct {
	token: ^mp.Cancel,
}

State :: struct {
	started:      bool,
	token:        ^mp.Cancel,
	cell:         ^Cell,
	intr:         mp.Interrupt,
	counts:       Counts,
	phase:        mp.Reader_Phase,
	token_s:      string,
	helper:       ^thread.Thread,
	helper_data:  Helper_Data,
	cancels:      int,
	final_handle: mp.Reader_Handle,
	effect:       string,
	op:           string,
	owner:        bool,
	running:      bool,
}

cell_handle_of :: proc(cell: ^Cell) -> mp.Reader_Handle {
	return mp.Reader_Handle(intrinsics.atomic_load(&cell.handle))
}

cell_signal :: proc(ctx: rawptr) {
	cell := cast(^Cell)ctx
	intrinsics.atomic_add(&cell.counts.callbacks, 1)
	for {
		cur := cell_handle_of(cell)
		nxt, _ := mp.reader_callback(cur, false)
		if _, ok := intrinsics.atomic_compare_exchange_strong(&cell.handle, int(cur), int(nxt)); ok {
			if nxt != .Released {
				intrinsics.atomic_store(&cell.stop, 1)
			}
			break
		}
	}
	if _, ok := intrinsics.atomic_compare_exchange_strong(&cell.pause, 1, 0); ok {
		sync.sema_post(&cell.entered)
		for _ in 0 ..< 3000 {
			if sync.sema_wait_with_timeout(&cell.resume, 10 * time.Millisecond) {break}
		}
	}
}

cell_release :: proc(ctx: rawptr) {
	cell := cast(^Cell)ctx
	for {
		cur := cell_handle_of(cell)
		nxt, drop := mp.reader_callback(cur, true)
		if _, ok := intrinsics.atomic_compare_exchange_strong(&cell.handle, int(cur), int(nxt)); ok {
			if drop {
				intrinsics.atomic_add(&cell.counts.drops, 1)
				if intrinsics.atomic_sub(&cell.refs, 1) == 1 {
					intrinsics.atomic_add(&cell.counts.frees, 1)
					a := cell.alloc
					free(cell, a)
				}
			}
			break
		}
	}
}

helper_proc :: proc(data: rawptr) {
	hd := cast(^Helper_Data)data
	for mp.service_claim(hd.token) {}
}

new_stream :: proc(s: ^State) -> bool {
	token, err := mp.cancel_new(context.allocator)
	if err != .None {
		return false
	}
	cell, cerr := new(Cell, context.allocator)
	if cerr != nil {
		mp.cancel_free(token)
		return false
	}
	cell.refs = 2
	cell.handle = int(mp.Reader_Handle.Live)
	cell.counts = &s.counts
	cell.alloc = context.allocator
	s.token = token
	s.cell = cell
	s.intr = mp.Interrupt{ctx = cell, signal = cell_signal, release = cell_release}
	s.phase = .Ready
	s.token_s = "new"
	s.final_handle = .Live
	return true
}

// cleanup_stream releases the helper thread, drains the token and drops all
// cell references; safe on partial traces (including a helper paused in
// signal and a cell that was never registered).
cleanup_stream :: proc(s: ^State) {
	if s.helper != nil {
		if s.cell != nil {
			sync.sema_post(&s.cell.resume)
		}
		thread.join(s.helper)
		thread.destroy(s.helper)
		s.helper = nil
	}
	if s.cell != nil {
		intrinsics.atomic_store(&s.cell.pause, 0)
	}
	if s.token != nil && s.cell != nil {
		mp.unregister_interrupt(s.token, s.intr)
	}
	for s.cell != nil {
		if intrinsics.atomic_load(&s.cell.refs) <= 0 {
			break
		}
		a := s.cell.alloc
		if intrinsics.atomic_sub(&s.cell.refs, 1) == 1 {
			intrinsics.atomic_add(&s.counts.frees, 1)
			free(s.cell, a)
			s.cell = nil
		}
	}
	if s.token != nil {
		mp.cancel_free(s.token)
		s.token = nil
	}
}

phase_name :: proc(p: mp.Reader_Phase) -> string {
	switch p {
	case .Ready:
		return "ready"
	case .Reading:
		return "reading"
	case .Closing:
		return "closing"
	case .Dead:
		return "dead"
	}
	return "?"
}

handle_name :: proc(h: mp.Reader_Handle) -> string {
	switch h {
	case .Live:
		return "live"
	case .Signalled:
		return "signalled"
	case .Released:
		return "released"
	}
	return "?"
}

effect_name :: proc(e: mp.Reader_Effect) -> string {
	switch e {
	case .Reject:
		return "reject"
	case .Read:
		return "read"
	case .Accept:
		return "accept"
	case .Discard:
		return "discard"
	case .Publish:
		return "publish"
	case .Drain:
		return "drain"
	case .Release:
		return "release"
	case .Cancel_Release:
		return "cancelRelease"
	}
	return "?"
}

op_of :: proc(name: string) -> mp.Reader_Op {
	switch name {
	case "enter":
		return .Enter
	case "leave":
		return .Leave
	case "emit":
		return .Emit
	case "close":
		return .Close
	case "destroy":
		return .Destroy
	}
	return .Enter
}

// ---------------------------------------------------------------------------
// Decoding

get_int :: proc(r: q.Record, name: string) -> (result: int, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_int(v, int)
}

get_bool :: proc(r: q.Record, name: string) -> (result: bool, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	return q.expect_bool(v)
}

get_str :: proc(r: q.Record, name: string, a: mem.Allocator) -> (result: string, err: q.Decode_Error) {
	v := q.require_field(r, name) or_return
	s := q.expect_string(v) or_return
	return fmt.aprintf("%s", s, allocator = a), nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (act: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	act.op = get_str(row, "op", a) or_return
	act.owner = get_bool(row, "owner") or_return
	act.running = get_bool(row, "running") or_return
	known := false
	for k in KNOWN_OPS {
		if k == act.op {
			known = true
		}
	}
	if !known {
		return {}, q.Decode_Fault{kind = .Bad_Trace, detail = "unknown op"}
	}
	return act, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (e: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	e.op = get_str(row, "op", a) or_return
	e.owner = get_bool(row, "owner") or_return
	e.running = get_bool(row, "running") or_return
	sv := q.require_field(row, "s") or_return
	s := q.expect_record(sv) or_return
	q.require_exact_fields(s, S_FIELDS) or_return
	e.phase = get_str(s, "phase", a) or_return
	e.token = get_str(s, "token", a) or_return
	e.latched = get_bool(s, "latched") or_return
	e.handle = get_str(s, "handle", a) or_return
	e.signals = get_int(s, "signals") or_return
	e.drops = get_int(s, "drops") or_return
	e.cancels = get_int(s, "cancels") or_return
	e.frees = get_int(s, "frees") or_return
	e.active = get_bool(s, "active") or_return
	e.effect = get_str(s, "effect", a) or_return
	return e, nil
}

// ---------------------------------------------------------------------------
// Applying actions

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || s.started {
		return false
	}
	s^ = {}
	if !new_stream(s) {
		return false
	}
	s.started = true
	s.op = a.op
	s.owner = a.owner
	s.running = a.running
	s.effect = "none"
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.started || a.op == "init" {
		return false
	}
	s.op = a.op
	s.owner = a.owner
	s.running = a.running
	switch a.op {
	case "register":
		if s.token_s != "new" {
			return false
		}
		err := mp.register_interrupt(s.token, s.intr)
		if err == .None {
			s.token_s = "registered"
			s.effect = "ok"
		} else if err == .Cancelled {
			s.token_s = "claimed"
			s.effect = "cancelled"
		} else {
			return false
		}
	case "latch":
		if s.phase == .Dead {
			return false
		}
		_ = mp.cancel_latch(s.token)
		if s.token_s == "registered" {
			s.token_s = "claimed"
		}
		s.effect = "none"
	case "signal":
		if s.token_s != "claimed" || s.cell == nil {
			return false
		}
		intrinsics.atomic_store(&s.cell.pause, 1)
		s.helper_data = Helper_Data{token = s.token}
		th := thread.create_and_start_with_data(&s.helper_data, helper_proc)
		if th == nil {
			return false
		}
		s.helper = th
		entered := false
		for _ in 0 ..< 1000 {
			if sync.sema_wait_with_timeout(&s.cell.entered, 10 * time.Millisecond) {
				entered = true
				break
			}
		}
		if !entered {
			return false
		}
		s.token_s = "busy"
		s.effect = "none"
	case "drop":
		if s.token_s == "busy" {
			if s.cell != nil {
				sync.sema_post(&s.cell.resume)
			}
			if s.helper != nil {
				thread.join(s.helper)
				thread.destroy(s.helper)
				s.helper = nil
			}
		} else if s.phase == .Closing && s.token_s == "registered" {
			mp.unregister_interrupt(s.token, s.intr)
		} else {
			return false
		}
		s.token_s = "drained"
		s.effect = "drop"
	case "enter", "leave", "emit", "close", "destroy":
		if s.token_s == "new" {
			return false
		}
		stopped := mp.cancelled(s.token)
		if s.cell != nil && intrinsics.atomic_load(&s.cell.stop) != 0 {
			stopped = true
		}
		drained := s.token_s == "drained"
		np, eff := mp.reader_decide(s.phase, op_of(a.op), a.owner, stopped, drained, a.running)
		s.phase = np
		s.effect = effect_name(eff)
		if eff == .Release || eff == .Cancel_Release {
			mp.unregister_interrupt(s.token, s.intr)
			if eff == .Cancel_Release {
				s.cancels += 1
			}
			if s.cell != nil {
				s.final_handle = cell_handle_of(s.cell)
				alloc := s.cell.alloc
				if intrinsics.atomic_sub(&s.cell.refs, 1) == 1 {
					intrinsics.atomic_add(&s.counts.frees, 1)
					free(s.cell, alloc)
				}
				s.cell = nil
			}
		}
	case "fresh":
		if s.phase != .Dead {
			return false
		}
		cleanup_stream(s)
		s.counts = {}
		s.cancels = 0
		s.effect = "none"
		if !new_stream(s) {
			return false
		}
		s.effect = "none"
	case:
		return false
	}
	return true
}

compare_state :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "owner", e.owner, s.owner) && ok
	ok = q.check_field(diffs, "running", e.running, s.running) && ok
	ok = q.check_field(diffs, "s.phase", e.phase, phase_name(s.phase)) && ok
	ok = q.check_field(diffs, "s.token", e.token, s.token_s) && ok
	latched := s.token != nil && mp.cancelled(s.token)
	ok = q.check_field(diffs, "s.latched", e.latched, latched) && ok
	hactual := handle_name(s.final_handle)
	if s.cell != nil {
		hactual = handle_name(cell_handle_of(s.cell))
	}
	ok = q.check_field(diffs, "s.handle", e.handle, hactual) && ok
	ok = q.check_field(diffs, "s.signals", e.signals, intrinsics.atomic_load(&s.counts.callbacks)) && ok
	ok = q.check_field(diffs, "s.drops", e.drops, intrinsics.atomic_load(&s.counts.drops)) && ok
	if s.token_s == "drained" {
		signals, drops := mp.cancel_counts(s.token)
		ok = q.check_field(diffs, "token.signals", e.signals, signals) && ok
		ok = q.check_field(diffs, "token.drops", e.drops, drops) && ok
	}
	ok = q.check_field(diffs, "s.cancels", e.cancels, s.cancels) && ok
	ok = q.check_field(diffs, "s.frees", e.frees, intrinsics.atomic_load(&s.counts.frees)) && ok
	ok = q.check_field(diffs, "s.active", e.active, s.phase == .Reading) && ok
	ok = q.check_field(diffs, "s.effect", e.effect, s.effect) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup_state :: proc(s: ^State) {
	if !s.started {
		return
	}
	cleanup_stream(s)
	s.started = false
}

// ---------------------------------------------------------------------------
// Lean vector mode: tagged rows from the proved definitions, exact coverage.
// Row grammar (single spaces):
//   decide <phase> <op> <owner> <stopped> <drained> <running> <out-phase> <effect>
//   callback <handle> <drop> <out-handle> <out-drop>
// All fields are decimal indices in the design.md enum order; booleans are 0/1.

parse_num :: proc(s: string) -> (int, bool) {
	if len(s) == 0 {
		return 0, false
	}
	for i in 0 ..< len(s) {
		if s[i] < '0' || s[i] > '9' {
			return 0, false
		}
	}
	v, ok := strconv.parse_int(s)
	return v, ok
}

run_vectors :: proc(args: []string) -> int {
	if len(args) != 3 {
		fmt.eprintfln("usage: %s --vectors FILE", args[0])
		return 2
	}
	data, err := os.read_entire_file(args[2], context.temp_allocator)
	if err != nil {
		fmt.eprintfln("vectors: cannot read %s: %v", args[2], err)
		return 1
	}
	seen_decide: [320]bool
	seen_cb: [6]bool
	n_decide := 0
	n_cb := 0
	bad := 0
	for line in strings.split_lines(string(data), context.temp_allocator) {
		if len(line) == 0 {
			continue
		}
		f := strings.split(line, " ", context.temp_allocator)
		if len(f) >= 1 && f[0] == "decide" {
			if len(f) != 9 {
				bad += 1
				fmt.eprintfln("vectors: bad decide row %q", line)
				continue
			}
			v: [8]int
			row_ok := true
			for i in 0 ..< 8 {
				n, ok := parse_num(f[i + 1])
				v[i] = n
				if !ok {
					row_ok = false
				}
			}
			if !row_ok || v[0] > 3 || v[1] > 4 || v[6] > 3 || v[7] > 7 || v[2] > 1 || v[3] > 1 || v[4] > 1 || v[5] > 1 {
				bad += 1
				fmt.eprintfln("vectors: out-of-range decide row %q", line)
				continue
			}
			idx := (((v[0] * 5 + v[1]) * 2 + v[2]) * 2 + v[3]) * 2 + v[4]
			idx = idx * 2 + v[5]
			if seen_decide[idx] {
				bad += 1
				fmt.eprintfln("vectors: duplicate decide row %q", line)
				continue
			}
			seen_decide[idx] = true
			n_decide += 1
			out_p, eff := mp.reader_decide(mp.Reader_Phase(v[0]), mp.Reader_Op(v[1]), v[2] == 1, v[3] == 1, v[4] == 1, v[5] == 1)
			if int(out_p) != v[6] || int(eff) != v[7] {
				bad += 1
				fmt.eprintfln("vectors: MISMATCH decide row %q actual phase=%v effect=%v", line, int(out_p), int(eff))
			}
		} else if len(f) >= 1 && f[0] == "callback" {
			if len(f) != 5 {
				bad += 1
				fmt.eprintfln("vectors: bad callback row %q", line)
				continue
			}
			v: [4]int
			row_ok := true
			for i in 0 ..< 4 {
				n, ok := parse_num(f[i + 1])
				v[i] = n
				if !ok {
					row_ok = false
				}
			}
			if !row_ok || v[0] > 2 || v[2] > 2 || v[1] > 1 || v[3] > 1 {
				bad += 1
				fmt.eprintfln("vectors: out-of-range callback row %q", line)
				continue
			}
			idx := v[0] * 2 + v[1]
			if seen_cb[idx] {
				bad += 1
				fmt.eprintfln("vectors: duplicate callback row %q", line)
				continue
			}
			seen_cb[idx] = true
			n_cb += 1
			outh, outd := mp.reader_callback(mp.Reader_Handle(v[0]), v[1] == 1)
			if int(outh) != v[2] || (outd ? 1 : 0) != v[3] {
				bad += 1
				fmt.eprintfln("vectors: MISMATCH callback row %q actual handle=%v drop=%v", line, int(outh), outd)
			}
		} else {
			bad += 1
			fmt.eprintfln("vectors: unexpected row %q", line)
		}
	}
	if n_decide != 320 || n_cb != 6 {
		bad += 1
		fmt.eprintfln("vectors: coverage decide=%d callback=%d, want 320 and 6", n_decide, n_cb)
	}
	if bad != 0 {
		fmt.eprintfln("vectors: FAILED problems=%d", bad)
		return 1
	}
	fmt.printfln("VECTORS OK decisions=320 callbacks=6")
	return 0
}

main :: proc() {
	args := os.args
	if len(args) >= 2 && args[1] == "--vectors" {
		os.exit(run_vectors(args))
	}
	if len(args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", args[0])
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)

	driver := q.Driver(State, Expected, Action) {
		name           = "reader_guard",
		decode_action  = decode_action,
		decode_expected = decode_expected,
		apply_init     = apply_init,
		apply_step     = apply_step,
		compare        = compare_state,
		action_name    = action_name,
		cleanup        = cleanup_state,
	}
	passed := 0
	code := 0
	for path in args[1:] {
		f: q.Failure
		if q.replay_file(driver, path, &f) {
			passed += 1
			continue
		}
		q.print_failure(f, args[0])
		q.destroy_failure(&f)
		code = 1
		break
	}
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		os.exit(3)
	}
	if code == 0 {
		fmt.printfln("Replayed %d traces", passed)
	}
	mem.tracking_allocator_destroy(&track)
	os.exit(code)
}
