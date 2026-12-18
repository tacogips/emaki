#+test
package font_catalog

// Independent battery: bit-level numeric boundaries, alias/generic
// counterexamples, Unicode duplicate keys, hash probing over many
// entries, tampered tickets, allocation-balance rollback, exact size
// limits and a deterministic replay-style operation sequence. Expected
// values are constants computed in the test, never via production code.
// Execution evidence is owned by the coordinator verify step.

import "base:runtime"
import "core:testing"
import t "../typography"

@(test)
battery_numeric_bit_boundaries :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	bits100 := transmute(u32)f32(100)
	bits900 := transmute(u32)f32(900)
	// One ULP below 100 clamps up; one ULP above 100 is preserved exactly.
	sel, err := resolve(&c, named_spec("Menlo", 16, transmute(f32)(bits100 - 1)), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.weight, f32(100))
	sel, err = resolve(&c, named_spec("Menlo", 16, transmute(f32)(bits100 + 1)), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.weight, bits100 + 1)
	// One ULP below 900 is preserved; one ULP above 900 clamps down.
	sel, err = resolve(&c, named_spec("Menlo", 16, transmute(f32)(bits900 - 1)), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.weight, bits900 - 1)
	sel, err = resolve(&c, named_spec("Menlo", 16, transmute(f32)(bits900 + 1)), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.weight, f32(900))
	// Denormal inputs: smallest positive weight clamps, size is preserved.
	sel, err = resolve(&c, named_spec("Menlo", transmute(f32)u32(1), transmute(f32)u32(1)), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.size, u32(1))
	testing.expect_value(tt, sel.weight, f32(100))
	// Size one ULP below 4096 passes; one ULP above is rejected.
	bits4096 := transmute(u32)f32(4096)
	_, err = resolve(&c, named_spec("Menlo", transmute(f32)(bits4096 - 1)), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	_, err = resolve(&c, named_spec("Menlo", transmute(f32)(bits4096 + 1)), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	// Negative zero size is rejected; negative zero tracking and line
	// height keep their sign bit while resolving through the fallback.
	_, err = resolve(&c, named_spec("Menlo", transmute(f32)u32(0x80000000)), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	spec := named_spec("Menlo")
	spec.tracking = transmute(f32)u32(0x80000000)
	spec.line_height = transmute(f32)u32(0x80000000)
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.tracking, u32(0x80000000))
	testing.expect_value(tt, transmute(u32)sel.line_height, u32(0x80000000))
	// Largest finite tracking value is preserved bit-exactly.
	spec = named_spec("Menlo")
	spec.tracking = transmute(f32)u32(0x7F7FFFFF)
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.tracking, u32(0x7F7FFFFF))
	// The clamp and style fields also apply to System selections,
	// including System-slot specs, and italic round-trips on both kinds.
	sel, err = resolve(&c, named_spec("Missing", 13.5, 50), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	testing.expect_value(tt, sel.weight, f32(100))
	testing.expect_value(tt, sel.size, f32(13.5))
	spec = named_spec("Menlo")
	spec.italic = true
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, sel.italic)
	spec.family = t.Font_Slot{kind = .System}
	spec.weight = transmute(f32)u32(0x7FC00000) // quiet NaN
	_, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
}

@(test)
battery_alias_generic_counterexamples :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Inter"}, context.allocator), Error.None)
	// Direct lookup never expands aliases or generics: each is a plain
	// miss (found=false, zero selection, Error.None).
	for query in ([?]string{"system-ui", "-apple-system", "monospace", "ui-monospace", "sans-serif", "SF Pro Text"}) {
		sel, found, err := lookup(&c, query)
		testing.expect_value(tt, err, Error.None)
		testing.expect(tt, !found, query)
		testing.expect_value(tt, sel.index, 0)
		testing.expect_value(tt, sel.generation, u64(0))
	}
	// An exhausted generic continues outward to a later system stop;
	// it neither terminates as a literal nor skips the stop.
	_, sel := resolve_named(tt, &c, "serif, system-ui, Menlo")
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	// A generic that resolves wins over a later system alias, and an
	// ordinary miss before a generic still reaches the generic hit.
	name, _ := resolve_named(tt, &c, "monospace, system-ui")
	testing.expect_value(tt, name, "Menlo")
	name, _ = resolve_named(tt, &c, "Missing, monospace")
	testing.expect_value(tt, name, "Menlo")
	// Generic triggers are case-insensitive; the canonical spelling of
	// the installed candidate is preserved exactly as supplied.
	name, _ = resolve_named(tt, &c, "MONOSPACE")
	testing.expect_value(tt, name, "Menlo")
	name, _ = resolve_named(tt, &c, "Sans-Serif")
	testing.expect_value(tt, name, "Inter")
	testing.expect_value(tt, replace(&c, []string{"menlo"}, context.allocator), Error.None)
	name, _ = resolve_named(tt, &c, "monospace")
	testing.expect_value(tt, name, "menlo")
	// A literal installed "system-ui" is found by direct lookup but
	// resolve still stops at System before it.
	testing.expect_value(tt, replace(&c, []string{"system-ui", "Menlo"}, context.allocator), Error.None)
	lit, found, err := lookup(&c, "SYSTEM-UI")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, found)
	lname, rerr := read(&c, lit)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, lname, "system-ui")
	_, sel = resolve_named(tt, &c, "system-ui, Menlo")
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	testing.expect_value(tt, sel.index, 0)
	// A literal installed "monospace" is never selected by the generic;
	// the search continues to the next outer token.
	testing.expect_value(tt, replace(&c, []string{"monospace", "Menlo"}, context.allocator), Error.None)
	name, sel = resolve_named(tt, &c, "monospace, Menlo")
	testing.expect_value(tt, name, "Menlo")
	testing.expect_value(tt, sel.index, 2)
	// An installed SF alias wins over a later system alias.
	testing.expect_value(tt, replace(&c, []string{"SF Pro Text"}, context.allocator), Error.None)
	name, sel = resolve_named(tt, &c, "SF Pro Text, system-ui")
	testing.expect_value(tt, name, "SF Pro Text")
	testing.expect_value(tt, sel.kind, Selection_Kind.Installed)
	// A resolve token longer than 1024 trimmed bytes is skipped, not
	// an error, and the next token still resolves.
	long_tok := make([]u8, 1032)
	defer delete(long_tok)
	for i in 0 ..< 1025 {
		long_tok[i] = 'a'
	}
	long_tok[1025] = ','
	long_tok[1026] = ' '
	copy(long_tok[1027:], "Menlo")
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	name, _ = resolve_named(tt, &c, string(long_tok))
	testing.expect_value(tt, name, "Menlo")
}

@(test)
battery_unicode_duplicate_keys_trimming :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	// All sigma spellings share one key: first spelling wins, count 1.
	testing.expect_value(tt, replace(&c, []string{"\u039f\u03a3", "\u03bf\u03c3", "\u03bf\u03c2"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	name, _ := resolve_named(tt, &c, "\u03bf\u03c2")
	testing.expect_value(tt, name, "\u039f\u03a3")
	// U+0130 supplied and its i + combining-dot expansion deduplicate.
	testing.expect_value(tt, replace(&c, []string{"\u0130stanbul", "i\u0307stanbul"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	name, _ = resolve_named(tt, &c, "i\u0307stanbul")
	testing.expect_value(tt, name, "\u0130stanbul")
	// Composed and decomposed accents are distinct keys (no folding).
	testing.expect_value(tt, replace(&c, []string{"\u00e9", "e\u0301"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 2)
	s1, f1, _ := lookup(&c, "\u00e9")
	s2, f2, _ := lookup(&c, "e\u0301")
	testing.expect(tt, f1 && f2)
	testing.expect_value(tt, s1.index, 1)
	testing.expect_value(tt, s2.index, 2)
	n1, _ := read(&c, s1)
	n2, _ := read(&c, s2)
	testing.expect_value(tt, n1, "\u00e9")
	testing.expect_value(tt, n2, "e\u0301")
	// Unicode-whitespace trimming applies on index and query; the
	// trimmed first spelling is canonical and duplicates collapse.
	testing.expect_value(tt, replace(&c, []string{"  Menlo  ", "MENLO", "\u3000Menlo\u3000"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	sel, found, err := lookup(&c, "\u3000menlo\t")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, found)
	name, _ = read(&c, sel)
	testing.expect_value(tt, name, "Menlo")
	// Blank and control-only supplied names are ignored; a live empty
	// publication results when nothing survives.
	testing.expect_value(tt, replace(&c, []string{"", "   ", "\u00a0", "\x01\x02", "Menlo"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	_, found, err = lookup(&c, "\x01\x02")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, !found)
	_, found, err = lookup(&c, "   ")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, !found)
}

@(test)
battery_interleaved_duplicates_and_replacement_replay :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	// Later duplicates must neither consume an index nor replace the first
	// spelling, even when separated by many distinct staged entries.
	names := []string{"Alpha", "Beta", "Gamma", "Delta", "Epsilon", "Zeta", "Eta", "Theta", "Iota", "Kappa", "ALPHA", " beta ", "Lambda", "GAMMA", "Mu"}
	testing.expect_value(tt, replace(&c, names, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 12)
	queries := [?]string{"alpha", "BETA", "gamma", "lambda", "mu"}
	want_names := [?]string{"Alpha", "Beta", "Gamma", "Lambda", "Mu"}
	want_indices := [?]int{1, 2, 3, 11, 12}
	old: Selection
	for query, i in queries {
		sel, found, err := lookup(&c, query)
		testing.expect_value(tt, err, Error.None)
		testing.expect(tt, found)
		testing.expect_value(tt, sel.index, want_indices[i])
		name, read_err := read(&c, sel)
		testing.expect_value(tt, read_err, Error.None)
		testing.expect_value(tt, name, want_names[i])
		if i == 0 { old = sel }
	}
	// Replay a new publication in a different order: old tickets expire and
	// the first spelling and index belong to the new publication alone.
	testing.expect_value(tt, replace(&c, []string{"mu", "ALPHA", "Mu", "alpha"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 2)
	_, stale_err := read(&c, old)
	testing.expect_value(tt, stale_err, Error.Stale)
	name, sel := resolve_named(tt, &c, "Missing, alpha, mu")
	testing.expect_value(tt, name, "ALPHA")
	testing.expect_value(tt, sel.index, 2)
	name, sel = resolve_named(tt, &c, "mu, alpha")
	testing.expect_value(tt, name, "mu")
	testing.expect_value(tt, sel.index, 1)
}

@(test)
battery_many_entries_probe_every_index :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	bufs := make([][]u8, 300)
	defer delete(bufs)
	names := make([]string, 300)
	defer delete(names)
	for i in 0 ..< 300 {
		b := make([]u8, 7)
		bufs[i] = b
		b[0] = 'F'
		b[1] = 'o'
		b[2] = 'n'
		b[3] = 't'
		b[4] = u8(48 + i / 100)
		b[5] = u8(48 + (i / 10) % 10)
		b[6] = u8(48 + i % 10)
		names[i] = string(b)
	}
	testing.expect_value(tt, replace(&c, names, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 300)
	for i in 0 ..< 300 {
		sel, found, err := lookup(&c, names[i])
		testing.expect_value(tt, err, Error.None)
		testing.expect(tt, found, names[i])
		testing.expect_value(tt, sel.index, i + 1)
	}
	// Uppercase queries hit the same slots at sampled positions.
	for i in 0 ..< 300 {
		if i % 37 != 0 {
			continue
		}
		ub := make([]u8, 7)
		ub[0] = 'F'
		ub[1] = 'O'
		ub[2] = 'N'
		ub[3] = 'T'
		ub[4] = u8(48 + i / 100)
		ub[5] = u8(48 + (i / 10) % 10)
		ub[6] = u8(48 + i % 10)
		sel, found, err := lookup(&c, string(ub))
		delete(ub)
		testing.expect_value(tt, err, Error.None)
		testing.expect(tt, found)
		testing.expect_value(tt, sel.index, i + 1)
		name, rerr := read(&c, sel)
		testing.expect_value(tt, rerr, Error.None)
		testing.expect_value(tt, name, names[i])
	}
	for b in bufs {
		delete(b)
	}
	_, sel := resolve_named(tt, &c, "Font257")
	testing.expect_value(tt, sel.index, 258)
}

@(test)
battery_tampered_and_foreign_tickets :: proc(tt: ^testing.T) {
	c1: Catalog
	defer destroy(&c1)
	c2: Catalog
	defer destroy(&c2)
	// Both catalogs sit at generation 1, so only the owner differs.
	testing.expect_value(tt, replace(&c1, []string{"Menlo", "Georgia"}, context.allocator), Error.None)
	testing.expect_value(tt, replace(&c2, []string{"Menlo", "Georgia"}, context.allocator), Error.None)
	t1, f1, _ := lookup(&c1, "Menlo")
	t2, f2, _ := lookup(&c2, "Menlo")
	testing.expect(tt, f1 && f2)
	testing.expect_value(tt, t1.generation, t2.generation)
	_, err := read(&c2, t1)
	testing.expect_value(tt, err, Error.Stale)
	copy_t1 := t1
	name, rerr := read(&c1, copy_t1)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	// Each single-field corruption is independently stale.
	bad_gen := t1
	bad_gen.generation += 1
	_, err = read(&c1, bad_gen)
	testing.expect_value(tt, err, Error.Stale)
	bad_zero := t1
	bad_zero.index = 0
	_, err = read(&c1, bad_zero)
	testing.expect_value(tt, err, Error.Stale)
	bad_neg := t1
	bad_neg.index = -1
	_, err = read(&c1, bad_neg)
	testing.expect_value(tt, err, Error.Stale)
	bad_big := t1
	bad_big.index = 99
	_, err = read(&c1, bad_big)
	testing.expect_value(tt, err, Error.Stale)
	bad_kind := t1
	bad_kind.kind = .System // System tickets require index 0
	_, err = read(&c1, bad_kind)
	testing.expect_value(tt, err, Error.Stale)
	bad_enum := t1
	bad_enum.kind = transmute(Selection_Kind)u8(200)
	_, err = read(&c1, bad_enum)
	testing.expect_value(tt, err, Error.Stale)
	// System tickets follow the same rule in mirror image.
	sys, serr := resolve(&c1, named_spec("Missing"), {}, context.allocator)
	testing.expect_value(tt, serr, Error.None)
	sname, rerr2 := read(&c1, sys)
	testing.expect_value(tt, rerr2, Error.None)
	testing.expect_value(tt, sname, "")
	bad_sys_idx := sys
	bad_sys_idx.index = 1
	_, err = read(&c1, bad_sys_idx)
	testing.expect_value(tt, err, Error.Stale)
	bad_sys_gen := sys
	bad_sys_gen.generation = 0
	_, err = read(&c1, bad_sys_gen)
	testing.expect_value(tt, err, Error.Stale)
	// A lookup miss returns the zero ticket, which reads as stale.
	miss, found, lerr := lookup(&c1, "NoSuchFamilyXYZ")
	testing.expect_value(tt, lerr, Error.None)
	testing.expect(tt, !found)
	_, err = read(&c1, miss)
	testing.expect_value(tt, err, Error.Stale)
}

// Counting/failing allocator: forwards to a backing allocator, refuses
// one counted allocation ordinal, and tracks live block balance so a
// failed transaction must return to exactly its starting balance.
Battery_Tally :: struct {
	backing: A,
	count:   int,
	fail_at: int,
	live:    int,
}

battery_tally_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	state := (^Battery_Tally)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.fail_at != 0 && state.count == state.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		out, err := state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && size > 0 {
			state.live += 1
		}
		return out, err
	case .Free:
		if old_memory != nil {
			state.live -= 1
		}
		return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		out, err := state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && old_memory == nil && size > 0 {
			state.live += 1
		}
		return out, err
	case .Free_All, .Query_Features, .Query_Info:
		return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

battery_allocator :: proc(state: ^Battery_Tally) -> A {
	return A{battery_tally_proc, state}
}

@(test)
battery_allocation_balance_rollback :: proc(tt: ^testing.T) {
	state := Battery_Tally{backing = context.allocator}
	a := battery_allocator(&state)
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, a), Error.None)
	testing.expect(tt, state.live > 0)
	// Measure a three-name rebuild, restore the base publication, then
	// fail every allocation ordinal in turn.
	state.count = 0
	testing.expect_value(tt, replace(&c, []string{"Inter", "Arial", "Monaco"}, a), Error.None)
	total := state.count
	testing.expect(tt, total > 0)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, a), Error.None)
	for fail_at in 1 ..= total {
		ticket, _, _ := lookup(&c, "Menlo")
		gen := snapshot(&c).generation
		live_before := state.live
		state.count = 0
		state.fail_at = fail_at
		err := replace(&c, []string{"Inter", "Arial", "Monaco"}, a)
		state.fail_at = 0
		// The same input follows the measured allocation sequence on every
		// iteration. Each injected failure must actually be reached and must
		// abort publication, including failures during the final name copy.
		testing.expect_value(tt, state.count, fail_at)
		testing.expect_value(tt, err, Error.Out_Of_Memory)
		testing.expect_value(tt, snapshot(&c).generation, gen)
		testing.expect_value(tt, snapshot(&c).count, 2)
		testing.expect_value(tt, state.live, live_before)
		name, rerr := read(&c, ticket)
		testing.expect_value(tt, rerr, Error.None)
		testing.expect_value(tt, name, "Menlo")
		_, found, lerr := lookup(&c, "Inter")
		testing.expect_value(tt, lerr, Error.None)
		testing.expect(tt, !found)
	}
	// Malformed late inputs roll back with no net allocation either.
	ticket, _, _ := lookup(&c, "Menlo")
	gen := snapshot(&c).generation
	live_before := state.live
	testing.expect_value(tt, replace(&c, []string{"Good", "\xff"}, a), Error.Invalid_Utf8)
	testing.expect_value(tt, state.live, live_before)
	testing.expect_value(tt, snapshot(&c).generation, gen)
	testing.expect_value(tt, replace(&c, []string{"Good", "A\x00B"}, a), Error.Invalid_Data)
	testing.expect_value(tt, state.live, live_before)
	long_name := make([]u8, 1025)
	defer delete(long_name)
	for i in 0 ..< len(long_name) {
		long_name[i] = 'b'
	}
	testing.expect_value(tt, replace(&c, []string{"Good", string(long_name)}, a), Error.Overflow)
	testing.expect_value(tt, state.live, live_before)
	testing.expect_value(tt, snapshot(&c).generation, gen)
	name, rerr := read(&c, ticket)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	// Parser scratch: balance returns to zero on success and on every
	// injected failure ordinal of a multi-token resolve.
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	sstate := Battery_Tally{backing = context.allocator}
	sa := battery_allocator(&sstate)
	sstate.count = 0
	_, perr := resolve(&c, named_spec("Missing1, Missing2, Menlo"), {}, sa)
	testing.expect_value(tt, perr, Error.None)
	ptotal := sstate.count
	testing.expect(tt, ptotal > 0)
	testing.expect_value(tt, sstate.live, 0)
	for fail_at in 1 ..= ptotal {
		sstate.count = 0
		sstate.fail_at = fail_at
		_, err := resolve(&c, named_spec("Missing1, Missing2, Menlo"), {}, sa)
		sstate.fail_at = 0
		testing.expect(tt, err == .None || err == .Out_Of_Memory)
		testing.expect_value(tt, sstate.live, 0)
	}
	// A failed first publication leaves a dead, generation-zero catalog
	// with nothing allocated; success then destroy balances to zero.
	c2: Catalog
	defer destroy(&c2)
	dstate := Battery_Tally{backing = context.allocator, fail_at = 1}
	da := battery_allocator(&dstate)
	testing.expect_value(tt, replace(&c2, []string{"Menlo"}, da), Error.Out_Of_Memory)
	snap := snapshot(&c2)
	testing.expect(tt, !snap.ready)
	testing.expect_value(tt, snap.generation, u64(0))
	testing.expect_value(tt, dstate.live, 0)
	dstate.fail_at = 0
	testing.expect_value(tt, replace(&c2, []string{"Menlo"}, da), Error.None)
	testing.expect(tt, dstate.live > 0)
	destroy(&c2)
	testing.expect_value(tt, dstate.live, 0)
	destroy(&c)
	testing.expect_value(tt, state.live, 0)
}

@(test)
battery_exact_limit_boundaries :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	gen := snapshot(&c).generation
	// Exactly 65,536 supplied entries pass (all duplicates collapse);
	// 65,537 is Overflow before any work, generation untouched.
	dup_ok := make([]string, 65536)
	defer delete(dup_ok)
	for i in 0 ..< len(dup_ok) {
		dup_ok[i] = "Menlo"
	}
	testing.expect_value(tt, replace(&c, dup_ok, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	testing.expect_value(tt, snapshot(&c).generation, gen + 1)
	dup_bad := make([]string, 65537)
	defer delete(dup_bad)
	for i in 0 ..< len(dup_bad) {
		dup_bad[i] = "Menlo"
	}
	gen = snapshot(&c).generation
	testing.expect_value(tt, replace(&c, dup_bad, context.allocator), Error.Overflow)
	testing.expect_value(tt, snapshot(&c).generation, gen)
	// Exactly 16 MiB of raw names passes; one entry more overflows.
	long_ok := make([]u8, 1024)
	defer delete(long_ok)
	for i in 0 ..< len(long_ok) {
		long_ok[i] = 'a'
	}
	big_ok := make([]string, 16384)
	defer delete(big_ok)
	for i in 0 ..< len(big_ok) {
		big_ok[i] = string(long_ok)
	}
	testing.expect_value(tt, replace(&c, big_ok, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	big_bad := make([]string, 16385)
	defer delete(big_bad)
	for i in 0 ..< len(big_bad) {
		big_bad[i] = string(long_ok)
	}
	gen = snapshot(&c).generation
	testing.expect_value(tt, replace(&c, big_bad, context.allocator), Error.Overflow)
	testing.expect_value(tt, snapshot(&c).generation, gen)
	// The 1,024-byte name bound is in bytes, not runes: 512 copies of
	// the two-byte é fit exactly; 513 copies overflow.
	e512 := make([]u8, 1024)
	defer delete(e512)
	for i := 0; i < len(e512); i += 2 {
		e512[i] = 0xC3
		e512[i + 1] = 0xA9
	}
	testing.expect_value(tt, replace(&c, []string{string(e512)}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	e513 := make([]u8, 1026)
	defer delete(e513)
	for i := 0; i < len(e513); i += 2 {
		e513[i] = 0xC3
		e513[i + 1] = 0xA9
	}
	gen = snapshot(&c).generation
	testing.expect_value(tt, replace(&c, []string{string(e513)}, context.allocator), Error.Overflow)
	testing.expect_value(tt, snapshot(&c).generation, gen)
	// A 65,536-byte active list is accepted (limit is exclusive).
	list := make([]u8, 65536)
	defer delete(list)
	for i in 0 ..< len(list) {
		list[i] = 'x'
	}
	list[0] = 'M'
	list[1] = 'e'
	list[2] = 'n'
	list[3] = 'l'
	list[4] = 'o'
	list[5] = ','
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	name, _ := resolve_named(tt, &c, string(list))
	testing.expect_value(tt, name, "Menlo")
}

@(test)
battery_active_override_errors :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Inter"}, context.allocator), Error.None)
	spec := named_spec("")
	spec.family = t.Font_Slot{kind = .Mono}
	// Errors in the active override are errors, never misses.
	bad_utf8 := "\xff"
	_, err := resolve(&c, spec, Overrides{mono = &bad_utf8}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Utf8)
	with_nul := "A\x00B"
	_, err = resolve(&c, spec, Overrides{mono = &with_nul}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	huge := make([]u8, 65537)
	defer delete(huge)
	for i in 0 ..< len(huge) {
		huge[i] = 'y'
	}
	huge_s := string(huge)
	_, err = resolve(&c, spec, Overrides{mono = &huge_s}, context.allocator)
	testing.expect_value(tt, err, Error.Overflow)
	// Sans slot default resolves the sans generic when no override.
	spec.family = t.Font_Slot{kind = .Sans}
	sel, err2 := resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err2, Error.None)
	name, rerr := read(&c, sel)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Inter")
	// A Named spec ignores every override, valid or not.
	menlo_bad := "\xff"
	name, sel = resolve_named(tt, &c, "Menlo")
	_ = menlo_bad
	_ = sel
	sel2, err3 := resolve(&c, named_spec("Menlo"), Overrides{mono = &menlo_bad, sans = &menlo_bad}, context.allocator)
	testing.expect_value(tt, err3, Error.None)
	name, rerr = read(&c, sel2)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
}

// Deterministic operation sequence mirroring the Quint model's called
// out scenario: select, failed replace, read, identical replacement,
// stale read, double destroy, rebuild, stale read. Generation moves
// by exactly one per successful publication and never on failure.
@(test)
battery_replay_sequence_generations :: proc(tt: ^testing.T) {
	fs := Fail_State{backing = context.allocator}
	fa := fail_allocator(&fs)
	c: Catalog
	defer destroy(&c)
	snap := snapshot(&c)
	testing.expect(tt, !snap.ready)
	testing.expect_value(tt, snap.generation, u64(0))
	_, err := resolve(&c, named_spec("Menlo"), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	_, rerr := read(&c, {})
	testing.expect_value(tt, rerr, Error.Stale)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, fa), Error.None)
	testing.expect_value(tt, snapshot(&c).generation, u64(1))
	sel, serr := resolve(&c, named_spec("Missing, Menlo"), {}, context.allocator)
	testing.expect_value(tt, serr, Error.None)
	testing.expect_value(tt, sel.index, 1)
	name, rerr2 := read(&c, sel)
	testing.expect_value(tt, rerr2, Error.None)
	testing.expect_value(tt, name, "Menlo")
	// Forced first-allocation failure: epoch and ticket both survive.
	fs.count = 0
	fs.fail_at = 1
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, fa), Error.Out_Of_Memory)
	fs.fail_at = 0
	testing.expect_value(tt, snapshot(&c).generation, u64(1))
	name, rerr = read(&c, sel)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	// Identical replacement is still a new epoch and expires the ticket.
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, fa), Error.None)
	testing.expect_value(tt, snapshot(&c).generation, u64(2))
	_, rerr = read(&c, sel)
	testing.expect_value(tt, rerr, Error.Stale)
	// Double destroy keeps the epoch; every live operation fails dead.
	destroy(&c)
	destroy(&c)
	snap = snapshot(&c)
	testing.expect(tt, !snap.ready)
	testing.expect_value(tt, snap.generation, u64(2))
	_, _, lerr := lookup(&c, "Menlo")
	testing.expect_value(tt, lerr, Error.Invalid_Data)
	_, err = resolve(&c, named_spec("Menlo"), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	_, rerr = read(&c, sel)
	testing.expect_value(tt, rerr, Error.Stale)
	// Rebuild advances the epoch once; the old ticket stays stale while
	// a fresh serif selection reads the rebuilt publication.
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, fa), Error.None)
	testing.expect_value(tt, snapshot(&c).generation, u64(3))
	_, rerr = read(&c, sel)
	testing.expect_value(tt, rerr, Error.Stale)
	sel2, serr2 := resolve(&c, named_spec("serif"), {}, context.allocator)
	testing.expect_value(tt, serr2, Error.None)
	name, rerr = read(&c, sel2)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Georgia")
	// Generation exhaustion rejects before work and does not disturb
	// the live publication: a ticket minted at that generation reads.
	c2: Catalog
	defer destroy(&c2)
	testing.expect_value(tt, replace(&c2, []string{"Menlo"}, context.allocator), Error.None)
	ticket, found, _ := lookup(&c2, "Menlo")
	testing.expect(tt, found)
	ticket.generation = max(u64)
	c2.generation = max(u64)
	name, rerr = read(&c2, ticket)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	testing.expect_value(tt, replace(&c2, []string{"Georgia"}, context.allocator), Error.Overflow)
	snap = snapshot(&c2)
	testing.expect(tt, snap.ready)
	testing.expect_value(tt, snap.count, 1)
	testing.expect_value(tt, snap.generation, max(u64))
	name, rerr = read(&c2, ticket)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
}

// Numeric validation runs before the System-slot bypass and before the
// ready check's caller-visible success path: a System spec on a dead
// catalog is Invalid_Data (not a System selection), and nonfinite or
// out-of-range numerics reject even when no parsing would occur. A nil
// scratch allocator only matters when a family list must be parsed.
@(test)
battery_system_slot_and_scratch_gates :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	// Dead catalog: System slot still fails the ready gate.
	sys_spec := named_spec("ignored")
	sys_spec.family = t.Font_Slot{kind = .System}
	_, err := resolve(&c, sys_spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	nil_scratch: A
	// Live System slot needs no parser scratch and ignores its name.
	sel: Selection
	sel, err = resolve(&c, sys_spec, {}, nil_scratch)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	// Live Named list with nil scratch is Invalid_Data, never a miss.
	_, err = resolve(&c, named_spec("Menlo"), {}, nil_scratch)
	testing.expect_value(tt, err, Error.Invalid_Data)
	// System-slot numeric gates: size bound and finiteness of tracking
	// and line height reject before the bypass.
	bad_sys := sys_spec
	bad_sys.size = 4097
	_, err = resolve(&c, bad_sys, {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	bad_sys = sys_spec
	bad_sys.tracking = transmute(f32)u32(0x7FC00000) // quiet NaN
	_, err = resolve(&c, bad_sys, {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	bad_sys = sys_spec
	bad_sys.line_height = transmute(f32)u32(0x7F800000) // +Inf
	_, err = resolve(&c, bad_sys, {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	// Positive tiny raw line height is preserved bit-exactly on a hit,
	// and a zero raw height (resolved via the 1.35 fallback) succeeds
	// while keeping the raw zero in the ticket.
	spec := named_spec("Menlo")
	spec.line_height = transmute(f32)u32(1)
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.line_height, u32(1))
	spec.line_height = 0
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.line_height, f32(0))
	// Nil catalog and nil allocator procedure are Invalid_Data.
	_, err = resolve(nil, named_spec("Menlo"), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	testing.expect_value(tt, replace(nil, []string{"Menlo"}, context.allocator), Error.Invalid_Data)
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, nil_scratch), Error.Invalid_Data)
	name, rerr := read(&c, sel)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
}

// Old publication must be freed by its own allocator when the new one
// uses a different allocator, on both the failure and success paths:
// a failed cross-allocator replace changes neither balance, while a
// successful one drains the old tally to zero and destroy drains the new.
@(test)
battery_cross_allocator_ownership_balance :: proc(tt: ^testing.T) {
	old_state := Battery_Tally{backing = context.allocator}
	old_a := battery_allocator(&old_state)
	new_state := Battery_Tally{backing = context.allocator}
	new_a := battery_allocator(&new_state)
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, old_a), Error.None)
	testing.expect(tt, old_state.live > 0)
	testing.expect_value(tt, new_state.live, 0)
	ticket, found, _ := lookup(&c, "Menlo")
	testing.expect(tt, found)
	gen := snapshot(&c).generation
	old_live := old_state.live
	new_state.count = 0
	new_state.fail_at = 1
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, new_a), Error.Out_Of_Memory)
	new_state.fail_at = 0
	testing.expect_value(tt, snapshot(&c).generation, gen)
	testing.expect_value(tt, old_state.live, old_live)
	testing.expect_value(tt, new_state.live, 0)
	name, rerr := read(&c, ticket)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	// Successful cross-allocator commit frees the old publication via
	// the old allocator and expires the old ticket.
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, new_a), Error.None)
	testing.expect_value(tt, old_state.live, 0)
	testing.expect(tt, new_state.live > 0)
	_, rerr = read(&c, ticket)
	testing.expect_value(tt, rerr, Error.Stale)
	destroy(&c)
	testing.expect_value(tt, new_state.live, 0)
}

// Deterministic replay edges the seeded Quint traces reach only in
// combination: fail/select/read on a dead catalog, a saved System
// ticket surviving a failed replace (read-after-fail) yet expiring on
// the next successful publication, lookup tickets carrying zero style,
// and an empty live rebuild after double destroy.
@(test)
battery_replay_dead_and_system_ticket_sequence :: proc(tt: ^testing.T) {
	fs := Fail_State{backing = context.allocator}
	fa := fail_allocator(&fs)
	c: Catalog
	defer destroy(&c)
	// Dead: forced failure is oom with generation still zero; select
	// on dead is invalid; read of the zero ticket is stale.
	fs.fail_at = 1
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, fa), Error.Out_Of_Memory)
	fs.fail_at = 0
	snap := snapshot(&c)
	testing.expect(tt, !snap.ready)
	testing.expect_value(tt, snap.generation, u64(0))
	_, err := resolve(&c, named_spec("system-ui, Menlo"), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	_, rerr := read(&c, {})
	testing.expect_value(tt, rerr, Error.Stale)
	destroy(&c)
	testing.expect_value(tt, snapshot(&c).generation, u64(0))
	// Publish, then save a System ticket via the system-ui stop.
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, fa), Error.None)
	sys, serr := resolve(&c, named_spec("system-ui, Menlo"), {}, context.allocator)
	testing.expect_value(tt, serr, Error.None)
	testing.expect_value(tt, sys.kind, Selection_Kind.System)
	name, rerr2 := read(&c, sys)
	testing.expect_value(tt, rerr2, Error.None)
	testing.expect_value(tt, name, "")
	// Failed replace: epoch and saved System ticket both survive.
	fs.count = 0
	fs.fail_at = 1
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, fa), Error.Out_Of_Memory)
	fs.fail_at = 0
	testing.expect_value(tt, snapshot(&c).generation, u64(1))
	name, rerr = read(&c, sys)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "")
	// Identical successful replacement expires even a System ticket.
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, fa), Error.None)
	_, rerr = read(&c, sys)
	testing.expect_value(tt, rerr, Error.Stale)
	// Lookup tickets carry zero style; mutating a copy's style fields
	// does not change its identity, but clearing its owner does.
	ticket, found, _ := lookup(&c, "Menlo")
	testing.expect(tt, found)
	testing.expect_value(tt, ticket.size, f32(0))
	testing.expect_value(tt, ticket.weight, f32(0))
	copy_ticket := ticket
	copy_ticket.size = 99
	copy_ticket.weight = 123
	name, rerr = read(&c, copy_ticket)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	copy_ticket.owner = nil
	_, rerr = read(&c, copy_ticket)
	testing.expect_value(tt, rerr, Error.Stale)
	// Double destroy keeps the epoch; an empty rebuild is live at the
	// next epoch and the old ticket remains stale.
	destroy(&c)
	destroy(&c)
	testing.expect_value(tt, snapshot(&c).generation, u64(2))
	testing.expect_value(tt, replace(&c, nil, context.allocator), Error.None)
	snap = snapshot(&c)
	testing.expect(tt, snap.ready)
	testing.expect_value(tt, snap.count, 0)
	testing.expect_value(tt, snap.generation, u64(3))
	_, rerr = read(&c, ticket)
	testing.expect_value(tt, rerr, Error.Stale)
	_, sel := resolve_named(tt, &c, "Menlo")
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
}

// Every decision path (system stop, missing-SF stop, SF hit, generic
// hit, ordinary hit, exhaustion) carries the same style fields.
@(test)
battery_style_fields_on_every_decision_path :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "SF Pro Text", "Georgia"}, context.allocator), Error.None)
	Row :: struct {
		raw:       string,
		want_kind: Selection_Kind,
		want_idx:  int,
		want_name: string,
	}
	rows := [?]Row {
		{"system-ui, Menlo", .System, 0, ""},
		{"Missing, SF Pro Display, Menlo", .System, 0, ""},
		{"SF Pro Text, Menlo", .Installed, 2, "SF Pro Text"},
		{"monospace", .Installed, 1, "Menlo"},
		{"serif, Menlo", .Installed, 3, "Georgia"},
		{"Missing, Menlo", .Installed, 1, "Menlo"},
		{"Menlo, system-ui", .Installed, 1, "Menlo"},
		{"Missing", .System, 0, ""},
	}
	spec := named_spec("")
	spec.size = 13.5
	spec.weight = 450.25
	spec.italic = true
	spec.tracking = -1.25
	spec.line_height = 33
	for row in rows {
		spec.family.name = row.raw
		sel, err := resolve(&c, spec, {}, context.allocator)
		testing.expect_value(tt, err, Error.None)
		testing.expect_value(tt, sel.kind, row.want_kind)
		testing.expect_value(tt, sel.index, row.want_idx)
		testing.expect_value(tt, sel.size, f32(13.5))
		testing.expect_value(tt, sel.weight, f32(450.25))
		testing.expect(tt, sel.italic)
		testing.expect_value(tt, sel.tracking, f32(-1.25))
		testing.expect_value(tt, sel.line_height, f32(33))
		name, rerr := read(&c, sel)
		testing.expect_value(tt, rerr, Error.None)
		testing.expect_value(tt, name, row.want_name)
	}
}

// Error precedence at the gates: the ready check precedes lookup input
// validation; the 64 KiB query bound is Overflow above it and a plain
// miss at exactly it; a nil allocator is Invalid_Data even ahead of
// generation exhaustion; an empty publication needs no allocation and
// succeeds under a first-allocation-failing allocator.
@(test)
battery_lookup_resolve_error_precedence_and_empty_replace :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	// Dead catalog: Invalid_Data beats malformed input.
	_, found, err := lookup(&c, "\xff")
	testing.expect_value(tt, err, Error.Invalid_Data)
	testing.expect(tt, !found)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	// Exactly 64 KiB is a miss; one byte more is Overflow.
	q_ok := make([]u8, 65536)
	defer delete(q_ok)
	for i in 0 ..< len(q_ok) {
		q_ok[i] = 'x'
	}
	sel2, found2, err2 := lookup(&c, string(q_ok))
	testing.expect_value(tt, err2, Error.None)
	testing.expect(tt, !found2)
	testing.expect_value(tt, sel2.index, 0)
	q_big := make([]u8, 65537)
	defer delete(q_big)
	for i in 0 ..< len(q_big) {
		q_big[i] = 'x'
	}
	_, found, err = lookup(&c, string(q_big))
	testing.expect_value(tt, err, Error.Overflow)
	testing.expect(tt, !found)
	// Malformed UTF-8 in the active Named list is an error, not a miss.
	_, err = resolve(&c, named_spec("\xff"), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Utf8)
	// The nil-allocator gate precedes the generation-exhaustion gate.
	cmax: Catalog
	defer destroy(&cmax)
	testing.expect_value(tt, replace(&cmax, []string{"Menlo"}, context.allocator), Error.None)
	cmax.generation = max(u64)
	nil_scratch: A
	testing.expect_value(tt, replace(&cmax, []string{"Georgia"}, nil_scratch), Error.Invalid_Data)
	testing.expect_value(tt, replace(&cmax, []string{"Georgia"}, context.allocator), Error.Overflow)
	// An empty publication performs no allocation: it succeeds even
	// with the first allocation forced to fail, advancing one epoch.
	fs := Fail_State{backing = context.allocator}
	fa := fail_allocator(&fs)
	gen := snapshot(&c).generation
	fs.count = 0
	fs.fail_at = 1
	testing.expect_value(tt, replace(&c, nil, fa), Error.None)
	fs.fail_at = 0
	snap := snapshot(&c)
	testing.expect(tt, snap.ready)
	testing.expect_value(tt, snap.count, 0)
	testing.expect_value(tt, snap.generation, gen + 1)
	// Scratch sweep over a list that stops at its first token: every
	// refusal is Out_Of_Memory (or success) and the balance is zero.
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	sstate := Battery_Tally{backing = context.allocator}
	sa := battery_allocator(&sstate)
	sstate.count = 0
	_, serr := resolve(&c, named_spec("system-ui, Menlo"), {}, sa)
	testing.expect_value(tt, serr, Error.None)
	stotal := sstate.count
	testing.expect(tt, stotal > 0)
	testing.expect_value(tt, sstate.live, 0)
	for fail_at in 1 ..= stotal {
		sstate.count = 0
		sstate.fail_at = fail_at
		_, rerr2 := resolve(&c, named_spec("system-ui, Menlo"), {}, sa)
		sstate.fail_at = 0
		testing.expect(tt, rerr2 == .None || rerr2 == .Out_Of_Memory)
		testing.expect_value(tt, sstate.live, 0)
	}
}

// Numeric extremes and trimming counterexamples with independent bit
// expectations: the largest finite weight clamps, the most negative
// finite tracking/line height survive, size 4096 with raw zero height
// resolves through the 1.35 fallback, zero-width space is not trimmed,
// DEL-only names are ignored, and interior spacing is significant.
@(test)
battery_numeric_extremes_and_trimming_counterexamples :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	sel, err := resolve(&c, named_spec("Menlo", 16, transmute(f32)u32(0x7F7FFFFF)), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.weight, f32(900))
	sel, err = resolve(&c, named_spec("Menlo", 16, transmute(f32)u32(0xFF7FFFFF)), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.weight, f32(100))
	spec := named_spec("Menlo")
	spec.tracking = transmute(f32)u32(0xFF7FFFFF)
	spec.line_height = transmute(f32)u32(0xFF7FFFFF)
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.tracking, u32(0xFF7FFFFF))
	testing.expect_value(tt, transmute(u32)sel.line_height, u32(0xFF7FFFFF))
	spec = named_spec("Menlo", 4096)
	spec.line_height = 0
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.size, f32(4096))
	testing.expect_value(tt, sel.line_height, f32(0))
	// Zero-width space (U+200B) is not White_Space: it is a real
	// distinct name, and the bare name misses it.
	testing.expect_value(tt, replace(&c, []string{"\u200bMenlo"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	_, found, lerr := lookup(&c, "Menlo")
	testing.expect_value(tt, lerr, Error.None)
	testing.expect(tt, !found)
	_, found, lerr = lookup(&c, "\u200bMENLO")
	testing.expect_value(tt, lerr, Error.None)
	testing.expect(tt, found)
	// A DEL-only supplied name is control-only and ignored; the
	// resulting publication is live and empty.
	testing.expect_value(tt, replace(&c, []string{"\x7f"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 0)
	_, found, lerr = lookup(&c, "\x7f")
	testing.expect_value(tt, lerr, Error.None)
	testing.expect(tt, !found)
	// Interior spacing is significant: two spaces do not match one.
	testing.expect_value(tt, replace(&c, []string{"Menlo  Pro"}, context.allocator), Error.None)
	_, found, lerr = lookup(&c, "menlo pro")
	testing.expect_value(tt, lerr, Error.None)
	testing.expect(tt, !found)
	hit, found2, lerr2 := lookup(&c, "MENLO  PRO")
	testing.expect_value(tt, lerr2, Error.None)
	testing.expect(tt, found2)
	name, rerr := read(&c, hit)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo  Pro")
}

// Parser quoting and empty-token edges through resolve: single quotes
// behave like double quotes, an unmatched quote runs to the end of the
// list, quoting does not disable generic expansion, and empty or
// control-only tokens between commas are dropped by the parser rather
// than terminating or erroring the search.
@(test)
battery_parser_quoting_and_empty_tokens :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "A,B"}, context.allocator), Error.None)
	name, sel := resolve_named(tt, &c, "'A,B'")
	testing.expect_value(tt, name, "A,B")
	testing.expect_value(tt, sel.index, 2)
	name, sel = resolve_named(tt, &c, "\"Menlo")
	testing.expect_value(tt, name, "Menlo")
	name, sel = resolve_named(tt, &c, "'Menlo")
	testing.expect_value(tt, name, "Menlo")
	name, sel = resolve_named(tt, &c, "\"monospace\"")
	testing.expect_value(tt, name, "Menlo")
	name, sel = resolve_named(tt, &c, ",,Menlo,")
	testing.expect_value(tt, name, "Menlo")
	name, sel = resolve_named(tt, &c, "\x01, Menlo")
	testing.expect_value(tt, name, "Menlo")
	// A lowercase SF alias supplied verbatim is the canonical result
	// of an uppercase SF query.
	testing.expect_value(tt, replace(&c, []string{"sf pro text"}, context.allocator), Error.None)
	name, sel = resolve_named(tt, &c, "SF PRO TEXT, Menlo")
	testing.expect_value(tt, name, "sf pro text")
	testing.expect_value(tt, sel.kind, Selection_Kind.Installed)
}

// Each generic slot honours its own override while malformed pointers
// for the other two slots are ignored; a present-empty override for
// the active slot means an empty list (System) even when an inactive
// override names an installed family.
@(test)
battery_each_slot_override_and_inactive_garbage :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia", "Inter"}, context.allocator), Error.None)
	garbage := "\xff"
	georgia_ov := "Georgia"
	inter_ov := "Inter"
	empty_ov := ""
	spec := named_spec("")
	spec.family = t.Font_Slot{kind = .Serif}
	sel, err := resolve(&c, spec, Overrides{sans = &garbage, serif = &georgia_ov, mono = &garbage}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	name, rerr := read(&c, sel)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Georgia")
	spec.family = t.Font_Slot{kind = .Sans}
	sel, err = resolve(&c, spec, Overrides{sans = &inter_ov, serif = &garbage, mono = &garbage}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	name, rerr = read(&c, sel)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Inter")
	spec.family = t.Font_Slot{kind = .Mono}
	sel, err = resolve(&c, spec, Overrides{serif = &georgia_ov, mono = &empty_ov}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
}

// Fifth pass: denormal and signaling-NaN numeric edges. A negative
// one-ULP denormal line height and tracking keep their sign bits while
// resolving through the positive 1.35 fallback; a positive denormal
// raw height is itself the resolved height and is preserved; any
// exponent-all-ones pattern (quiet or signaling NaN) rejects with a
// zero selection; the largest finite size still exceeds the bound.
@(test)
battery_numeric_denormal_height_and_signaling_rejection :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	spec := named_spec("Menlo")
	spec.tracking = transmute(f32)u32(0x80000001)
	spec.line_height = transmute(f32)u32(0x80000001)
	sel, err := resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.tracking, u32(0x80000001))
	testing.expect_value(tt, transmute(u32)sel.line_height, u32(0x80000001))
	spec = named_spec("Menlo", transmute(f32)u32(1))
	spec.line_height = transmute(f32)u32(1)
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.size, u32(1))
	testing.expect_value(tt, transmute(u32)sel.line_height, u32(1))
	spec = named_spec("Menlo")
	spec.line_height = transmute(f32)u32(0x7F7FFFFF)
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, transmute(u32)sel.line_height, u32(0x7F7FFFFF))
	// Signaling NaN (exponent all ones, quiet bit clear) rejects in
	// weight and tracking exactly like quiet NaN, with no ticket.
	sel, err = resolve(&c, named_spec("Menlo", 16, transmute(f32)u32(0x7FC00001)), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	testing.expect(tt, sel.owner == nil)
	testing.expect_value(tt, sel.generation, u64(0))
	testing.expect_value(tt, sel.index, 0)
	spec = named_spec("Menlo")
	spec.tracking = transmute(f32)u32(0xFF800001)
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	testing.expect(tt, sel.owner == nil)
	// The largest finite size is far above the 4096 bound.
	spec = named_spec("Menlo", transmute(f32)u32(0x7F7FFFFF))
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	testing.expect(tt, sel.owner == nil)
}

// Fifth pass: literal alias names are ordinary entries for direct
// lookup (found at their own index, first spelling canonical) even
// though resolve never selects them literally; "SF Mono" as a token
// is the mono generic trigger and must not act as an SF stop when
// SF Mono itself is absent; quoted empty/space tokens do not stop
// the search; ticket identity fields match the live snapshot.
@(test)
battery_alias_literal_lookup_and_sf_mono_trigger :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	supplied := []string{"system-ui", "-apple-system", "SF Pro Text", "monospace", "sans-serif", "SF Mono", "Menlo"}
	testing.expect_value(tt, replace(&c, supplied, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 7)
	gen := snapshot(&c).generation
	queries := [?]string{"system-ui", "-APPLE-SYSTEM", "sf pro text", "MONOSPACE", "Sans-Serif", "sf mono", "menlo"}
	for query, qi in queries {
		sel_l, found_l, err_l := lookup(&c, query)
		testing.expect_value(tt, err_l, Error.None)
		testing.expect(tt, found_l, query)
		testing.expect_value(tt, sel_l.index, qi + 1)
		testing.expect_value(tt, sel_l.kind, Selection_Kind.Installed)
		testing.expect_value(tt, sel_l.generation, gen)
		testing.expect(tt, sel_l.owner == rawptr(&c))
		name_l, rerr_l := read(&c, sel_l)
		testing.expect_value(tt, rerr_l, Error.None)
		testing.expect_value(tt, name_l, supplied[qi])
	}
	// SF Mono token with SF Mono absent: generic probes continue to
	// Menlo instead of stopping at System.
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	name, sel := resolve_named(tt, &c, "SF Mono")
	testing.expect_value(tt, name, "Menlo")
	testing.expect_value(tt, sel.index, 1)
	testing.expect(tt, sel.owner == rawptr(&c))
	testing.expect_value(tt, sel.generation, snapshot(&c).generation)
	// Generic hit returns the first supplied spelling of the candidate.
	testing.expect_value(tt, replace(&c, []string{"MENLO", "Menlo"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
	name, sel = resolve_named(tt, &c, "monospace")
	testing.expect_value(tt, name, "MENLO")
	testing.expect_value(tt, sel.index, 1)
	// Quoted empty and quoted-whitespace tokens are dropped or miss;
	// either way the following name resolves.
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	name, sel = resolve_named(tt, &c, "\"\", \"   \", Menlo")
	testing.expect_value(tt, name, "Menlo")
	// A whitespace-wrapped, mixed-case system alias still stops.
	_, sel = resolve_named(tt, &c, "  System-UI  , Menlo")
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	testing.expect_value(tt, sel.index, 0)
	testing.expect(tt, sel.owner == rawptr(&c))
	testing.expect_value(tt, sel.generation, snapshot(&c).generation)
}

// Fifth pass: a scratch failure during resolve changes nothing in
// the catalog (generation, count, prior ticket), a saved System
// ticket stays stale across destroy-twice plus an identical rebuild,
// and a nil-procedure allocator on a dead catalog is Invalid_Data
// leaving it dead at generation zero.
@(test)
battery_scratch_failure_preserves_catalog_and_replay_edges :: proc(tt: ^testing.T) {
	state := Battery_Tally{backing = context.allocator}
	a := battery_allocator(&state)
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, a), Error.None)
	ticket, found, _ := lookup(&c, "Menlo")
	testing.expect(tt, found)
	gen := snapshot(&c).generation
	sstate := Battery_Tally{backing = context.allocator}
	sa := battery_allocator(&sstate)
	sstate.count = 0
	_, merr := resolve(&c, named_spec("Missing1, Missing2, Menlo"), {}, sa)
	testing.expect_value(tt, merr, Error.None)
	stotal := sstate.count
	testing.expect(tt, stotal > 0)
	for fail_at in 1 ..= stotal {
		sstate.count = 0
		sstate.fail_at = fail_at
		sel_s, err_s := resolve(&c, named_spec("Missing1, Missing2, Menlo"), {}, sa)
		sstate.fail_at = 0
		testing.expect(tt, err_s == .None || err_s == .Out_Of_Memory)
		testing.expect_value(tt, sstate.live, 0)
		snap_s := snapshot(&c)
		testing.expect_value(tt, snap_s.generation, gen)
		testing.expect_value(tt, snap_s.count, 2)
		name_s, rerr_s := read(&c, ticket)
		testing.expect_value(tt, rerr_s, Error.None)
		testing.expect_value(tt, name_s, "Menlo")
		if err_s == .None {
			name2_s, rerr2_s := read(&c, sel_s)
			testing.expect_value(tt, rerr2_s, Error.None)
			testing.expect_value(tt, name2_s, "Menlo")
		}
	}
	// Saved System ticket: stale after destroy twice and an identical
	// rebuild, while a fresh lookup reads the rebuilt publication.
	sys_s, serr_s := resolve(&c, named_spec("system-ui, Menlo"), {}, context.allocator)
	testing.expect_value(tt, serr_s, Error.None)
	testing.expect_value(tt, sys_s.kind, Selection_Kind.System)
	destroy(&c)
	destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, a), Error.None)
	_, rerr_s2 := read(&c, sys_s)
	testing.expect_value(tt, rerr_s2, Error.Stale)
	fresh_s, found_s, _ := lookup(&c, "Menlo")
	testing.expect(tt, found_s)
	name_s2, rerr_s3 := read(&c, fresh_s)
	testing.expect_value(tt, rerr_s3, Error.None)
	testing.expect_value(tt, name_s2, "Menlo")
	// Nil-procedure allocator on a dead catalog: Invalid_Data, and
	// the catalog remains dead at generation zero.
	cdead: Catalog
	defer destroy(&cdead)
	nil_a: A
	testing.expect_value(tt, replace(&cdead, []string{"Menlo"}, nil_a), Error.Invalid_Data)
	snap_d := snapshot(&cdead)
	testing.expect(tt, !snap_d.ready)
	testing.expect_value(tt, snap_d.generation, u64(0))
}

// Sixth pass: the SF alias matrix and the failed-case regression. Each
// SF alias requires its own exact installed entry ("sf pro" does not
// match "SF Pro Text"); without it the alias stops at System, and a
// near-miss spelling is an ordinary miss that continues the search.
@(test)
battery_sf_alias_exact_matrix_regression :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	Row :: struct {
		exact: string,
		query: string,
		list:  string,
	}
	rows := [?]Row {
		{"SF Pro", "sf pro", "sf pro, Menlo"},
		{"SF Pro Text", "sf pro text", "sf pro text, Menlo"},
		{"SF Pro Display", "sf pro display", "sf pro display, Menlo"},
		{"San Francisco", "san francisco", "san francisco, Menlo"},
	}
	for row in rows {
		testing.expect_value(tt, replace(&c, []string{"Menlo", row.exact}, context.allocator), Error.None)
		name_m, sel_m := resolve_named(tt, &c, row.list)
		testing.expect_value(tt, sel_m.kind, Selection_Kind.Installed)
		testing.expect_value(tt, sel_m.index, 2)
		testing.expect_value(tt, name_m, row.exact)
		testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
		_, sel_a := resolve_named(tt, &c, row.list)
		testing.expect_value(tt, sel_a.kind, Selection_Kind.System)
		testing.expect_value(tt, sel_a.index, 0)
		_ = row.query
	}
	// Near misses are ordinary names: they miss and the search continues.
	testing.expect_value(tt, replace(&c, []string{"Menlo", "SF Pro Text"}, context.allocator), Error.None)
	name_n, sel_n := resolve_named(tt, &c, "SF Pro Tex, Menlo")
	testing.expect_value(tt, name_n, "Menlo")
	testing.expect_value(tt, sel_n.index, 1)
	name_n, sel_n = resolve_named(tt, &c, "San Franciscoo, Menlo")
	testing.expect_value(tt, name_n, "Menlo")
	testing.expect_value(tt, sel_n.index, 1)
}

// Sixth pass: every system alias literally installed is still a stop
// in resolve (index 0), while direct lookup finds each literal entry.
@(test)
battery_every_installed_system_alias_still_stops :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	supplied := []string{"system-ui", "-apple-system", "BlinkMacSystemFont", ".AppleSystemUIFont", "Menlo"}
	testing.expect_value(tt, replace(&c, supplied, context.allocator), Error.None)
	lists := [?]string{
		"system-ui, Menlo", "-apple-system, Menlo", "BlinkMacSystemFont, Menlo", ".AppleSystemUIFont, Menlo",
	}
	for listed, qi in lists {
		sel_q, found_q, err_q := lookup(&c, supplied[qi])
		testing.expect_value(tt, err_q, Error.None)
		testing.expect(tt, found_q, supplied[qi])
		testing.expect_value(tt, sel_q.index, qi + 1)
		_, sel_r := resolve_named(tt, &c, listed)
		testing.expect_value(tt, sel_r.kind, Selection_Kind.System)
		testing.expect_value(tt, sel_r.index, 0)
	}
}

// Sixth pass: a name of exactly 1,024 bytes is a lookup hit and a
// resolve hit at its own index (the bound is inclusive for names).
@(test)
battery_exact_1024_byte_name_lookup_and_resolve :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	name_buf := make([]u8, 1024)
	defer delete(name_buf)
	for i in 0 ..< len(name_buf) {
		name_buf[i] = 'a'
	}
	testing.expect_value(tt, replace(&c, []string{string(name_buf)}, context.allocator), Error.None)
	sel_b, found_b, err_b := lookup(&c, string(name_buf))
	testing.expect_value(tt, err_b, Error.None)
	testing.expect(tt, found_b)
	testing.expect_value(tt, sel_b.index, 1)
	name_b, sel_rb := resolve_named(tt, &c, string(name_buf))
	testing.expect_value(tt, name_b, string(name_buf))
	testing.expect_value(tt, sel_rb.index, 1)
}

// Sixth pass: resolved-height extremes at the size bound. A raw height
// of the largest finite value is itself positive and preserved; the
// most negative finite raw height resolves through the 1.35 fallback
// at size 4096 while the raw bits are preserved in the ticket.
@(test)
battery_height_extremes_at_size_bound :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	spec := named_spec("Menlo", 4096)
	spec.line_height = transmute(f32)u32(0x7F7FFFFF)
	sel_h, err_h := resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err_h, Error.None)
	testing.expect_value(tt, sel_h.size, f32(4096))
	testing.expect_value(tt, transmute(u32)sel_h.line_height, u32(0x7F7FFFFF))
	spec.line_height = transmute(f32)u32(0xFF7FFFFF)
	sel_h, err_h = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err_h, Error.None)
	testing.expect_value(tt, transmute(u32)sel_h.line_height, u32(0xFF7FFFFF))
}

// Sixth pass: one Quint-shaped sequence combining the foreign ticket,
// failed replacement, identical replacement, double destroy, rebuild
// and generation exhaustion, with the epoch moving exactly once per
// successful publication and the saved ticket checked at every step.
@(test)
battery_replay_foreign_fail_destroy_exhaust_sequence :: proc(tt: ^testing.T) {
	fs := Fail_State{backing = context.allocator}
	fa := fail_allocator(&fs)
	c: Catalog
	defer destroy(&c)
	other: Catalog
	defer destroy(&other)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, fa), Error.None)
	testing.expect_value(tt, replace(&other, []string{"Menlo", "Georgia"}, fa), Error.None)
	saved_q, serr_q := resolve(&c, named_spec("Missing, Menlo"), {}, context.allocator)
	testing.expect_value(tt, serr_q, Error.None)
	foreign_q, ffound_q, _ := lookup(&other, "Menlo")
	testing.expect(tt, ffound_q)
	_, rerr_q := read(&c, foreign_q)
	testing.expect_value(tt, rerr_q, Error.Stale)
	name_q, rerr_q2 := read(&c, saved_q)
	testing.expect_value(tt, rerr_q2, Error.None)
	testing.expect_value(tt, name_q, "Menlo")
	fs.count = 0
	fs.fail_at = 1
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, fa), Error.Out_Of_Memory)
	fs.fail_at = 0
	testing.expect_value(tt, snapshot(&c).generation, u64(1))
	name_q, rerr_q = read(&c, saved_q)
	testing.expect_value(tt, rerr_q, Error.None)
	testing.expect_value(tt, name_q, "Menlo")
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, fa), Error.None)
	_, rerr_q = read(&c, saved_q)
	testing.expect_value(tt, rerr_q, Error.Stale)
	destroy(&c)
	destroy(&c)
	testing.expect_value(tt, snapshot(&c).generation, u64(2))
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, fa), Error.None)
	testing.expect_value(tt, snapshot(&c).generation, u64(3))
	_, rerr_q = read(&c, saved_q)
	testing.expect_value(tt, rerr_q, Error.Stale)
	fresh_q, ffound_q2, _ := lookup(&c, "georgia")
	testing.expect(tt, ffound_q2)
	name_q, rerr_q = read(&c, fresh_q)
	testing.expect_value(tt, rerr_q, Error.None)
	testing.expect_value(tt, name_q, "Georgia")
	// Exhaustion in the same catalog: a ticket minted at max(u64) reads,
	// the next publication is Overflow, and the ticket still reads.
	fresh_q.generation = max(u64)
	c.generation = max(u64)
	name_q, rerr_q = read(&c, fresh_q)
	testing.expect_value(tt, rerr_q, Error.None)
	testing.expect_value(tt, name_q, "Georgia")
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, fa), Error.Overflow)
	name_q, rerr_q = read(&c, fresh_q)
	testing.expect_value(tt, rerr_q, Error.None)
	testing.expect_value(tt, name_q, "Georgia")
	c.generation = 3
}





