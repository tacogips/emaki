// The vectors of ../proofs/CodeImeOracle.lean against the production splice and, through a real
// session, engine and history budget, the production settlement.
package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "../../document"
import ed "../../editor"
import ime "../../../vendor/gekko/ime"
import code_ime "../code_ime"

SPLICE_VECTORS :: 16
SETTLE_VECTORS :: 15
LARGE_BUDGET :: document.DEFAULT_HISTORY_BYTES

// "-" is the empty document. The bytes are in the temporary allocator.
unhex :: proc(s: string) -> (string, bool) {
	if s == "-" {return "", true}
	if len(s) % 2 != 0 {return "", false}
	out, err := make([]u8, len(s) / 2, context.temp_allocator)
	if err != nil {return "", false}
	for i in 0 ..< len(out) {
		v := strconv.parse_uint(s[2*i:2*i+2], 16) or_else 256
		if v > 255 {return "", false}
		out[i] = u8(v)
	}
	return string(out), true
}

// Rebuild_Refused is the one outcome that a comparison of the joined text cannot report.
@(private)
Splice_Outcome :: enum {
	Mismatch,
	Match,
	Rebuild_Refused,
}

splice_vector :: proc(f: []string) -> bool {
	return splice_outcome(f) == .Match
}

@(private)
splice_outcome :: proc(f: []string) -> Splice_Outcome {
	if len(f) != 7 {return .Mismatch}
	a, a_ok := unhex(f[1])
	z, z_ok := unhex(f[2])
	insert, insert_ok := unhex(f[5])
	rebuilt, rebuilt_ok := unhex(f[6])
	if !a_ok || !z_ok || !insert_ok || !rebuilt_ok {return .Mismatch}
	from, to, text := code_ime.replacement(a, z)
	if from != uint(strconv.parse_int(f[3]) or_else -1) || to != uint(strconv.parse_int(f[4]) or_else -1) ||
	   text != insert {return .Mismatch}
	joined, err := strings.concatenate({a[:from], text, a[to:]}, context.temp_allocator)
	if err != nil {return .Rebuild_Refused}
	return .Match if joined == rebuilt && rebuilt == z else .Mismatch
}

Settle :: struct {
	older, refused:                           bool,
	budget, depth, effects, retried, dropped: int,
	before, after:                            string,
}

// One marked composition settled under the vector's budget; a refused one is then retried
// with the budget restored or cancelled.
settle_run :: proc(v: Settle, cancel: bool) -> bool {
	// lifetime: settle_run owns the engine and the binding; settle_steps only borrows them.
	e: ed.Engine
	b: code_ime.Binding
	if ed.engine_init(&e, SEED, ed.config_default()) != .None {return false}
	defer ed.engine_destroy(&e)
	ed.engine_set_selection(&e, {8, 5})
	if code_ime.init(&b, &e, nil, {}, context.allocator) != .None {return false}
	ok := settle_steps(v, cancel, &e, &b)
	_ = code_ime.rollback(&b)
	code_ime.released(&b)
	// A binding that cannot be destroyed fails the vector.
	destroyed := code_ime.destroy(&b)
	return ok && destroyed
}

settle_steps :: proc(v: Settle, cancel: bool, e: ^ed.Engine, b: ^code_ime.Binding) -> bool {
	code_ime.publish(b)
	s := code_ime.capture(b)
	if v.older && code_ime.insert(b, s, "x", ime.MISSING) != .None {return false}
	// An equal settlement marks the letter it replaces; the others mark two kana.
	equal := v.before == v.after
	if code_ime.mark(b, s, "e\u0301" if equal else "かな", ime.MISSING, ime.MISSING) != .None {return false}
	history := ed.engine_history(e)
	history.budget = uint(v.budget)
	older := int(document.history_undo_depth(history))
	selection := ed.engine_selection(code_ime.visible(b, e))
	effects := b.projection
	got := code_ime.unmark(b, s)
	visible := code_ime.visible(b, e)
	_, marked := ed.engine_composition(visible)
	if (got != .None) != v.refused || marked != v.refused || code_ime.composing(b) != v.refused {return false}
	if ed.engine_text(visible) != v.after || ed.engine_text(e) != (v.before if v.refused else v.after) {return false}
	if int(document.history_undo_depth(history)) != v.depth || document.history_redo_depth(history) != 0 ||
	   int(b.projection - effects) != v.effects {return false}
	if !v.refused {return true}
	if older != v.dropped || ed.engine_selection(visible) != selection {return false}
	history.budget = LARGE_BUDGET
	if cancel {
		if code_ime.cancel(b, s) != .None {return false}
		return ed.engine_text(e) == v.before && !code_ime.composing(b) &&
		       int(document.history_undo_depth(history)) == v.dropped && b.projection - effects == 1
	}
	if code_ime.unmark(b, s) != .None {return false}
	return ed.engine_text(e) == v.after && !code_ime.composing(b) &&
	       int(document.history_undo_depth(history)) == v.retried && b.projection - effects == 1
}

settle_vector :: proc(f: []string) -> bool {
	if len(f) != 10 {return false}
	n: [7]int
	for i, at in ([7]int{1, 2, 5, 6, 7, 8, 9}) {
		n[at] = strconv.parse_int(f[i]) or_return
	}
	v := Settle {
		older = n[0] == 1, budget = n[1], refused = n[2] == 1, depth = n[3], effects = n[4],
		retried = n[5], dropped = n[6],
	}
	v.before = unhex(f[3]) or_return
	v.after = unhex(f[4]) or_return
	return settle_run(v, false) && (!v.refused || settle_run(v, true))
}

run_vectors :: proc(path: string) -> bool {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil {
		fmt.eprintln("cannot read", path)
		return false
	}
	defer delete(data)
	splices, settles, failures := 0, 0, 0
	rest := string(data)
	for line in strings.split_lines_iterator(&rest) {
		f := strings.fields(line, context.temp_allocator)
		ok := false
		if len(f) > 0 && f[0] == "splice" {
			splices += 1
			ok = splice_vector(f)
		} else if len(f) > 0 && f[0] == "settle" {
			settles += 1
			ok = settle_vector(f)
		}
		if !ok {
			fmt.eprintln("mismatch vector", line)
			failures += 1
		}
		free_all(context.temp_allocator)
	}
	if splices != SPLICE_VECTORS || settles != SETTLE_VECTORS {
		fmt.eprintln("incomplete vectors", splices, settles)
		return false
	}
	if failures == 0 {fmt.println("Matched", splices, "splice and", settles, "settlement vectors")}
	return failures == 0
}
