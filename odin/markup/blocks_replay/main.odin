#+build darwin
package main

// Replay of odin/markup/blocks.qnt against the production parser.
//
// Only the decoded action fields (op and a1) reach the implementation. The source is rebuilt
// from them and parsed as a whole after every step with depth limit 3. Compared are the error,
// each block's kind and line and, from a second parse with "\n[h][]\n" added, the address of
// that reference. Nothing of the expected state is copied into the implementation. The driver
// runs under a tracking allocator, so a leak fails the replay. check.py requires the counts of
// the coverage line to be positive.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import markup ".."
import q "../../../vendor/raven/quint-odin"

TOKENS := [11]string{"\n", "p\n", ":::\n", "::::\n", "{#k}\n", "# h\n", "- p\n", "  p\n", "  :::\n", "> p\n", "> :::\n"}

Action :: struct {
	op: string,
	a1: int,
}

Expected :: struct {
	n, last: int,
	failed:  bool,
	kinds:   []int,
	lines:   []int,
}

State :: struct {
	src: [dynamic]u8,
}

VARS := []string{"m", "op", "a1"}
M_FIELDS := []string{"n", "divs", "item", "fqd", "lz", "g", "gqd", "pend", "pqd", "pln", "id", "heads", "last", "failed", "blocks"}

cov: struct {
	states, failures, explicit, numbered, moved: int,
	tokens: [len(TOKENS)]int,
}

int_of :: proc(row: q.Record, name: string) -> (int, q.Decode_Error) {
	return q.expect_int(q.field_value(row, name), int)
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.a1 = int_of(row, "a1") or_return
	limit := len(TOKENS) if r.op == "append" else 1
	if r.a1 < 0 || r.a1 >= limit {
		return r, q.Decode_Fault{.Type_Mismatch, "a1 out of domain", 0}
	}
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	m := q.expect_record(q.field_value(row, "m")) or_return
	q.require_exact_fields(m, M_FIELDS) or_return
	// The retained quote depth is internal to the model. Subsequent blocks
	// exercise it through their kinds and line anchors.
	_ = int_of(m, "lz") or_return
	r.n = int_of(m, "n") or_return
	r.last = int_of(m, "last") or_return
	r.failed = q.expect_bool(q.field_value(m, "failed")) or_return
	l := q.expect_list(q.field_value(m, "blocks")) or_return
	r.kinds = q.alloc_slice(int, len(l), a) or_return
	r.lines = q.alloc_slice(int, len(l), a) or_return
	for item, i in l {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, {"k", "ln"}) or_return
		r.kinds[i] = int_of(rec, "k") or_return
		r.lines[i] = int_of(rec, "ln") or_return
	}
	return r, nil
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	clear(&s.src)
	return a.op == "init"
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	switch a.op {
	case "reset":
		clear(&s.src)
	case "append":
		append(&s.src, TOKENS[a.a1])
		cov.tokens[a.a1] += 1
	case "assert":
	case:
		return false
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	cov.states += 1
	limits := markup.DEFAULT_LIMITS
	limits.depth = 3
	doc, err := markup.parse(string(s.src[:]), context.allocator, .Djot, limits)
	defer markup.destroy(&doc)
	want := markup.Error.Depth_Limit if e.failed else markup.Error.None
	ok := q.check_field(diffs, "err", want, err)
	bs := markup.blocks(&doc)
	if !q.check_field(diffs, "blocks/len", len(e.kinds), len(bs)) {
		return false
	}
	if e.failed {
		cov.failures += 1
		return ok
	}
	for b, i in bs {
		ok = q.check_field(diffs, fmt.tprintf("blocks[%d]/kind", i), e.kinds[i], int(b.kind)) && ok
		ok = q.check_field(diffs, fmt.tprintf("blocks[%d]/line", i), e.lines[i], b.at.line) && ok
		if s.src[b.at.bytes.lo] == '{' {
			cov.moved += 1
		}
	}
	href := "h"
	if e.last == -1 {
		href = "#k"
		cov.explicit += 1
	} else if e.last == 0 {
		href = "#h"
	} else if e.last > 0 {
		href = fmt.tprintf("#h-%d", e.last)
		cov.numbered += 1
	}
	with := strings.concatenate({string(s.src[:]), "\n[h][]\n"}, context.temp_allocator)
	probe, perr := markup.parse(with, context.allocator, .Djot, limits)
	defer markup.destroy(&probe)
	if !q.check_field(diffs, "probe/err", markup.Error.None, perr) {
		return false
	}
	ps := markup.blocks(&probe)
	if !q.check_field(diffs, "probe/len", len(bs) + 1, len(ps)) {
		return false
	}
	runs := ps[len(ps) - 1].runs
	return q.check_field(diffs, "href", href, runs[0].href if len(runs) == 1 else "") && ok
}

run_replay :: proc() -> int {
	code := q.run_cli(q.Driver(State, Expected, Action) {
		name            = "blocks",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = proc(a: Action) -> string {return a.op},
		cleanup         = proc(s: ^State) {delete(s.src)},
	})
	if code == 0 {
		fmt.printfln("coverage: states=%d failures=%d explicit=%d numbered=%d moved=%d tokens=%v",
			cov.states, cov.failures, cov.explicit, cov.numbered, cov.moved, cov.tokens)
	}
	return code
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	outer := context.allocator
	context.allocator = mem.tracking_allocator(&track)
	code := run_replay()
	context.allocator = outer
	leaks, bads := len(track.allocation_map), len(track.bad_free_array)
	fmt.printfln("replay: tracker leaks=%d bad_frees=%d", leaks, bads)
	mem.tracking_allocator_destroy(&track)
	os.exit(1 if leaks != 0 || bads != 0 else code)
}
