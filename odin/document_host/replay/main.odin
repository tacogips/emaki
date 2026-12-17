package main

// Real Odin replay of odin/document_host/input.qnt ITF traces.
//
// ITF is decoded here with core:encoding/json only. The replay never imports vendor/raven.
// Each trace starts from the zero Vim_State. Only the decoded action fields (op, key, ctrl) reach
// the production reducer `document_host.vim_step`. The projected state (phase, count, digits), the
// previous phase and the effect (action, motion, count) are derived from the returned Vim_Step and
// compared with the trace after initialization and after every step. Nothing from the expected
// state is ever copied into the implementation.
//
// Run: python3 -B odin/document_host/check.py   (quint test --backend rust writes the traces).

import dh ".."
import "core:encoding/json"
import "core:fmt"
import "core:mem"
import "core:os"

VARS := []string{"op", "key", "ctrl", "pre", "phase", "count", "digits", "act", "motion", "mcount"}

Row :: struct {
	op:                  string,
	key:                 int,
	ctrl:                bool,
	pre, phase, count:   int,
	digits:              bool,
	act, motion, mcount: int,
}

Coverage :: struct {
	traces, steps, moves, denied, consumed, doc_start, capped, ctrl_redo, reject_g, reject_arg: int,
}

coverage: Coverage

State :: struct {
	ready: bool,
	vim:   dh.Vim_State,
	pre:   dh.Vim_Phase,
	step:  dh.Vim_Step,
	op:    string,
	key:   int,
	ctrl:  bool,
}

Failure :: struct {
	kind:  string, // READ, PARSE, BAD_TRACE, DECODE, ACTION_REJECTED or STATE_MISMATCH
	step:  int,
	field: string,
	text:  string,
}

fail :: proc(f: ^Failure, kind: string, step: int, field, text: string) -> bool {
	f^ = Failure{kind, step, field, text}
	return false
}

int_of :: proc(v: json.Value) -> (n: int, ok: bool) {
	obj, is_obj := v.(json.Object)
	if !is_obj || len(obj) != 1 {
		return 0, false
	}
	big, has := obj["#bigint"]
	if !has {
		return 0, false
	}
	str, is_str := big.(json.String)
	if !is_str || len(str) == 0 || len(str) > 10 {
		return 0, false
	}
	for c in str {
		if c < '0' || c > '9' {
			return 0, false
		}
	}
	out := 0
	for c in str {
		out = out * 10 + int(c - '0')
	}
	return out, true
}

decode_row :: proc(v: json.Value, f: ^Failure, step: int) -> (r: Row, ok: bool) {
	obj, is_obj := v.(json.Object)
	if !is_obj {
		return r, fail(f, "DECODE", step, "", "state is not an object")
	}
	// Exactly the model variables plus #meta; an unknown or missing variable is a decode error.
	for k in obj {
		known := k == "#meta"
		for name in VARS {
			known = known || k == name
		}
		if !known {
			return r, fail(f, "DECODE", step, k, "unexpected field")
		}
	}
	for name in VARS {
		if name not_in obj {
			return r, fail(f, "DECODE", step, name, "missing field")
		}
	}
	op, op_ok := obj["op"].(json.String)
	ctrl, ctrl_ok := obj["ctrl"].(json.Boolean)
	digits, digits_ok := obj["digits"].(json.Boolean)
	if !op_ok || !ctrl_ok || !digits_ok {
		return r, fail(f, "DECODE", step, "op/ctrl/digits", "wrong type")
	}
	r.op, r.ctrl, r.digits = op, bool(ctrl), bool(digits)
	Dst :: struct {
		name: string,
		dst:  ^int,
	}
	ints := [?]Dst {
		{"key", &r.key},
		{"pre", &r.pre},
		{"phase", &r.phase},
		{"count", &r.count},
		{"act", &r.act},
		{"motion", &r.motion},
		{"mcount", &r.mcount},
	}
	for e in ints {
		n, nok := int_of(obj[e.name])
		if !nok {
			return r, fail(f, "DECODE", step, e.name, "not a #bigint")
		}
		e.dst^ = n
	}
	return r, true
}

apply_init :: proc(s: ^State, r: Row) -> bool {
	if r.op != "init" || r.key != 0 || r.ctrl {
		return false
	}
	s^ = State {
		ready = true,
		op    = "init",
	}
	coverage.traces += 1
	return true
}

apply_step :: proc(s: ^State, r: Row) -> bool {
	if !s.ready || r.op != "key" || r.key < 0x20 || r.key > 0x10FFFF {
		return false
	}
	s.pre = s.vim.phase
	s.step = dh.vim_step(s.vim, rune(r.key), r.ctrl)
	s.vim = s.step.state
	s.op, s.key, s.ctrl = "key", r.key, r.ctrl
	coverage.steps += 1
	switch s.step.action {
	case .Consumed:
		coverage.consumed += 1
	case .Denied:
		coverage.denied += 1
	case .Move:
		coverage.moves += 1
	}
	if s.step.action == .Move && s.step.motion == .Doc_Start {
		coverage.doc_start += 1
	}
	if s.vim.count == dh.COUNT_MAX {
		coverage.capped += 1
	}
	if r.ctrl && r.key == 'r' {
		coverage.ctrl_redo += 1
	}
	if s.pre == .Reject_G {
		coverage.reject_g += 1
	}
	if s.pre == .Reject_Argument {
		coverage.reject_arg += 1
	}
	return true
}

b2i :: proc(b: bool) -> int {
	return 1 if b else 0
}

// compare reports the first differing projected field. Implementation values come only from s.
compare :: proc(s: ^State, e: Row, f: ^Failure, step: int) -> bool {
	Check :: struct {
		name:     string,
		expected: int,
		actual:   int,
	}
	checks := [?]Check {
		{"key", e.key, s.key},
		{"ctrl", b2i(e.ctrl), b2i(s.ctrl)},
		{"pre", e.pre, int(s.pre)},
		{"phase", e.phase, int(s.vim.phase)},
		{"count", e.count, int(s.vim.count)},
		{"digits", b2i(e.digits), b2i(s.vim.digits)},
		{"act", e.act, int(s.step.action)},
		{"motion", e.motion, int(s.step.motion)},
		{"mcount", e.mcount, int(s.step.count)},
	}
	if e.op != s.op {
		return fail(f, "STATE_MISMATCH", step, "op", fmt.aprintf("expected %q actual %q", e.op, s.op))
	}
	for c in checks {
		if c.expected != c.actual {
			return fail(f, "STATE_MISMATCH", step, c.name, fmt.aprintf("expected %d actual %d", c.expected, c.actual))
		}
	}
	return true
}

replay_trace :: proc(path: string, f: ^Failure) -> bool {
	data, rerr := os.read_entire_file(path, context.allocator)
	if rerr != nil {
		return fail(f, "READ", 0, "", path)
	}
	defer delete(data)
	root, perr := json.parse(data, .JSON, false, context.allocator)
	if perr != .None {
		return fail(f, "PARSE", 0, "", path)
	}
	defer json.destroy_value(root)
	obj, is_obj := root.(json.Object)
	if !is_obj {
		return fail(f, "BAD_TRACE", 0, "", "root is not an object")
	}
	vars, vars_ok := obj["vars"].(json.Array)
	states, states_ok := obj["states"].(json.Array)
	if !vars_ok || !states_ok || len(states) < 2 || len(vars) != len(VARS) - 0 {
		return fail(f, "BAD_TRACE", 0, "", "missing vars or states, or fewer than two states")
	}
	st := State{}
	for v, i in states {
		row, ok := decode_row(v, f, i)
		if !ok {
			return false
		}
		if i == 0 {
			if !apply_init(&st, row) {
				return fail(f, "ACTION_REJECTED", i, "op", "init rejected")
			}
		} else if !apply_step(&st, row) {
			return fail(f, "ACTION_REJECTED", i, "op", "step rejected")
		}
		if !compare(&st, row, f, i) {
			return false
		}
	}
	return true
}

coverage_ok :: proc(c: Coverage) -> bool {
	return c.moves > 0 && c.denied > 0 && c.consumed > 0 && c.doc_start > 0 && c.ctrl_redo > 0 && c.reject_g > 0 && c.reject_arg > 0
}

REQUIRE_COVERAGE_AT :: 20 // traces

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", os.args[0])
		os.exit(2)
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	code := 0
	passed := 0
	for path in os.args[1:] {
		f: Failure
		if replay_trace(path, &f) {
			passed += 1
		} else {
			fmt.printfln("%s: %s step=%d field=%s %s", path, f.kind, f.step, f.field, f.text)
			code = 1
		}
		if f.kind == "STATE_MISMATCH" {
			delete(f.text)
		}
	}
	fmt.printfln(
		"coverage: traces=%d steps=%d moves=%d denied=%d consumed=%d doc_start=%d capped=%d ctrl_redo=%d reject_g=%d reject_arg=%d",
		coverage.traces,
		coverage.steps,
		coverage.moves,
		coverage.denied,
		coverage.consumed,
		coverage.doc_start,
		coverage.capped,
		coverage.ctrl_redo,
		coverage.reject_g,
		coverage.reject_arg,
	)
	if code == 0 {
		fmt.printfln("Replayed %d traces (document_host_input) leaks=%d bad_frees=%d", passed, len(track.allocation_map), len(track.bad_free_array))
	}
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		code = 3
	}
	if code == 0 && coverage.traces >= REQUIRE_COVERAGE_AT && !coverage_ok(coverage) {
		fmt.eprintln("coverage: a random run left an effect unexercised")
		code = 1
	}
	os.exit(code)
}
