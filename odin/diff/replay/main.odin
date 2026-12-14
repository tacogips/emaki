package main

// Real Odin replay of odin/diff/diff.qnt ITF traces.
//
// Each step decodes only the action inputs (op and the `inp` record) and runs
// the actual package on them: myers_diff for "diff", apply_diff on the
// supplied script (valid or not) for "apply", align_hunk for "align". Actual
// results are read back from the library and compared with the model's
// expected record; nothing expected is ever copied into the implementation.
//
// Checks per step: op and all inputs, success and the exact status tag
// (Ok / Limit_Exceeded for search, Ok / Invalid_Script for application),
// full output, cost (non-Equal operations counted here, not by the library),
// source and target projections of an actual search result against the inputs,
// the checked round trip, and all five alignment fields.
//
// Ownership: values decoded for a step live in the driver's per-step arena.
// The State owns clones of the inputs and the output list (context.allocator)
// and releases them at the next step and in cleanup; nothing borrowed from the
// trace is retained across steps. Library results are released in the step.
// Sampled coverage only: not a proof and not Rust parity.

import "core:fmt"
import "core:mem"
import "core:os"
import diff ".."
import q "../../../vendor/raven/quint-odin"

Op_Exp :: struct {
	kind: int,
	v:    int,
}

In_Exp :: struct {
	a:      []int,
	b:      []int,
	ops:    []Op_Exp,
	budget: u64,
	a_from: u64,
	a_to:   u64,
	b_from: u64,
	b_to:   u64,
}

Res_Exp :: struct {
	ok:      bool,
	out:     []int,
	cost:    int,
	paired:  u64,
	removed: u64,
	added:   u64,
	a_fill:  u64,
	b_fill:  u64,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:  string,
	inp: In_Exp,
	res: Res_Exp,
}

VARS := []string{"op", "inp", "res"}
IN_FIELDS := []string{"a", "b", "ops", "budget", "a_from", "a_to", "b_from", "b_to"}
OP_FIELDS := []string{"kind", "v"}
RES_FIELDS := []string{"ok", "out", "cost", "paired", "removed", "added", "a_fill", "b_fill"}

// ---------------------------------------------------------------------------
// Typed decoding (reviewed adapters)

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_in :: proc(v: q.Value, a: mem.Allocator) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.a = decode_int_list(q.field_value(rec, "a"), a) or_return
	r.b = decode_int_list(q.field_value(rec, "b"), a) or_return
	ops := q.expect_list(q.field_value(rec, "ops")) or_return
	r.ops = q.alloc_slice(Op_Exp, len(ops), a) or_return
	for item, i in ops {
		or_rec := q.expect_record(item) or_return
		q.require_exact_fields(or_rec, OP_FIELDS) or_return
		r.ops[i].kind = q.expect_int(q.field_value(or_rec, "kind"), int) or_return
		r.ops[i].v = q.expect_int(q.field_value(or_rec, "v"), int) or_return
	}
	r.budget = q.expect_int(q.field_value(rec, "budget"), u64) or_return
	r.a_from = q.expect_int(q.field_value(rec, "a_from"), u64) or_return
	r.a_to = q.expect_int(q.field_value(rec, "a_to"), u64) or_return
	r.b_from = q.expect_int(q.field_value(rec, "b_from"), u64) or_return
	r.b_to = q.expect_int(q.field_value(rec, "b_to"), u64) or_return
	return r, nil
}

decode_res :: proc(v: q.Value, a: mem.Allocator) -> (r: Res_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, RES_FIELDS) or_return
	r.ok = q.expect_bool(q.field_value(rec, "ok")) or_return
	r.out = decode_int_list(q.field_value(rec, "out"), a) or_return
	r.cost = q.expect_int(q.field_value(rec, "cost"), int) or_return
	r.paired = q.expect_int(q.field_value(rec, "paired"), u64) or_return
	r.removed = q.expect_int(q.field_value(rec, "removed"), u64) or_return
	r.added = q.expect_int(q.field_value(rec, "added"), u64) or_return
	r.a_fill = q.expect_int(q.field_value(rec, "a_fill"), u64) or_return
	r.b_fill = q.expect_int(q.field_value(rec, "b_fill"), u64) or_return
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
	r.res = decode_res(q.field_value(row, "res"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Replay state: owned clones of the inputs and the actual results.

State :: struct {
	op:      string, // static literal
	inp:     In_Exp, // a, b, ops are owned clones
	status:  diff.Status,
	out:     []int, // owned
	cost:    int,
	src_ok:  bool, // source projection of the actual script equals a
	tgt_ok:  bool, // target projection equals b
	rt_ok:   bool, // checked application of the actual script succeeded
	al:      diff.Split_Hunk_Alignment,
}

release :: proc(s: ^State) {
	delete(s.inp.a)
	delete(s.inp.b)
	delete(s.inp.ops)
	delete(s.out)
	s^ = {}
}

clone_ints :: proc(x: []int) -> []int {
	r := make([]int, len(x))
	copy(r, x)
	return r
}

to_u64 :: proc(x: []int) -> (r: []u64, ok: bool) {
	r = make([]u64, len(x))
	for v, i in x {
		if v < 0 {
			delete(r)
			return nil, false
		}
		r[i] = u64(v)
	}
	return r, true
}

to_ints :: proc(x: []u64) -> []int {
	r := make([]int, len(x))
	for v, i in x {
		r[i] = int(v)
	}
	return r
}

// Independent projection check by filtering (no library call).
projection_is :: proc(ops: []diff.Diff_Op(u64), want: []u64, skip: diff.Op_Kind) -> bool {
	i := 0
	for o in ops {
		if o.kind == skip {
			continue
		}
		if i >= len(want) || want[i] != o.value {
			return false
		}
		i += 1
	}
	return i == len(want)
}

begin :: proc(s: ^State, name: string, a: Action) {
	release(s)
	s.op = name
	s.inp = a.inp
	s.inp.a = clone_ints(a.inp.a)
	s.inp.b = clone_ints(a.inp.b)
	ops := make([]Op_Exp, len(a.inp.ops))
	copy(ops, a.inp.ops)
	s.inp.ops = ops
	s.status = .Ok
	s.src_ok = true
	s.tgt_ok = true
	s.rt_ok = true
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	begin(s, "init", a)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	switch a.op {
	case "diff":
		begin(s, "diff", a)
		a64, ok1 := to_u64(a.inp.a)
		defer delete(a64)
		b64, ok2 := to_u64(a.inp.b)
		defer delete(b64)
		if !ok1 || !ok2 {
			return false
		}
		ops, st := diff.myers_diff(a64, b64, a.inp.budget)
		defer delete(ops)
		if st != .Ok && (st != .Limit_Exceeded || ops != nil) {
			return false // overflow and allocation failure fail an ordinary comparison
		}
		s.status = st
		if st == .Ok {
			for o in ops {
				if o.kind != .Equal {
					s.cost += 1
				}
			}
			s.src_ok = projection_is(ops, a64, .Insert)
			s.tgt_ok = projection_is(ops, b64, .Delete)
			applied, ast := diff.apply_diff(u64, ops, a64)
			defer delete(applied)
			s.rt_ok = ast == .Ok
			if ast == .Ok {
				s.out = to_ints(applied)
			}
		}
		return true
	case "apply":
		begin(s, "apply", a)
		a64, ok1 := to_u64(a.inp.a)
		defer delete(a64)
		if !ok1 {
			return false
		}
		ops := make([]diff.Diff_Op(u64), len(a.inp.ops))
		defer delete(ops)
		for o, i in a.inp.ops {
			if o.kind < 0 || o.kind > 2 || o.v < 0 {
				return false
			}
			ops[i] = diff.Diff_Op(u64){diff.Op_Kind(o.kind), u64(o.v)}
		}
		out, st := diff.apply_diff(u64, ops, a64)
		defer delete(out)
		if st != .Ok && (st != .Invalid_Script || out != nil) {
			return false
		}
		s.status = st
		if st == .Ok {
			for o in ops {
				if o.kind != .Equal {
					s.cost += 1
				}
			}
			s.out = to_ints(out)
		}
		return true
	case "align":
		begin(s, "align", a)
		s.al = diff.align_hunk(diff.Hunk{a.inp.a_from, a.inp.a_to, a.inp.b_from, a.inp.b_to})
		return true
	}
	return false // unknown operation
}

// ---------------------------------------------------------------------------
// Comparison

kinds_of :: proc(ops: []Op_Exp) -> []int {
	r := make([]int, len(ops), context.temp_allocator)
	for o, i in ops {
		r[i] = o.kind
	}
	return r
}

vals_of :: proc(ops: []Op_Exp) -> []int {
	r := make([]int, len(ops), context.temp_allocator)
	for o, i in ops {
		r[i] = o.v
	}
	return r
}

expected_tag :: proc(op: string, ok: bool) -> string {
	if ok {
		return "Ok"
	}
	switch op {
	case "diff":
		return "Limit_Exceeded"
	case "apply":
		return "Invalid_Script"
	}
	return "Ok" // init and align never fail
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_list(diffs, "inp.a", e.inp.a, s.inp.a) && ok
	ok = q.check_list(diffs, "inp.b", e.inp.b, s.inp.b) && ok
	ok = q.check_list(diffs, "inp.ops.kind", kinds_of(e.inp.ops), kinds_of(s.inp.ops)) && ok
	ok = q.check_list(diffs, "inp.ops.v", vals_of(e.inp.ops), vals_of(s.inp.ops)) && ok
	ok = q.check_field(diffs, "inp.budget", e.inp.budget, s.inp.budget) && ok
	ok = q.check_field(diffs, "inp.a_from", e.inp.a_from, s.inp.a_from) && ok
	ok = q.check_field(diffs, "inp.a_to", e.inp.a_to, s.inp.a_to) && ok
	ok = q.check_field(diffs, "inp.b_from", e.inp.b_from, s.inp.b_from) && ok
	ok = q.check_field(diffs, "inp.b_to", e.inp.b_to, s.inp.b_to) && ok

	// Success and the exact status tag.
	searched := s.op == "diff" || s.op == "apply"
	actual_ok := searched && s.status == .Ok
	ok = q.check_field(diffs, "res.ok", e.res.ok, actual_ok) && ok
	ok = q.check_field(diffs, "res.status", expected_tag(e.op, e.res.ok), fmt.tprintf("%v", s.status)) && ok

	ok = q.check_list(diffs, "res.out", e.res.out, s.out) && ok
	ok = q.check_field(diffs, "res.cost", e.res.cost, s.cost) && ok

	// Independent evidence on the actual search result.
	ok = q.check_field(diffs, "actual.source_projection", true, s.src_ok) && ok
	ok = q.check_field(diffs, "actual.target_projection", true, s.tgt_ok) && ok
	ok = q.check_field(diffs, "actual.round_trip", true, s.rt_ok) && ok

	ok = q.check_field(diffs, "res.paired", e.res.paired, s.al.paired) && ok
	ok = q.check_field(diffs, "res.removed", e.res.removed, s.al.removed) && ok
	ok = q.check_field(diffs, "res.added", e.res.added, s.al.added) && ok
	ok = q.check_field(diffs, "res.a_fill", e.res.a_fill, s.al.a_fillers) && ok
	ok = q.check_field(diffs, "res.b_fill", e.res.b_fill, s.al.b_fillers) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	release(s)
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "emaki_diff",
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
