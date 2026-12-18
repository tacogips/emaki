#+test
package font_catalog

// Portable catalog tests: differential vectors from design.md, every alias
// and generic rank, Unicode keys, limits, numeric policy, ownership and
// allocation-failure rollback. Expected spellings are independent constants.

import "base:runtime"
import "core:math"
import "core:testing"
import t "../typography"

named_spec :: proc(raw: string, size: f32 = 16, weight: f32 = 400) -> t.Text_Style_Spec {
	return t.Text_Style_Spec{
		size = size, weight = weight, line_height = 20,
		family = t.Font_Slot{kind = .Named, name = raw},
	}
}

resolve_named :: proc(tt: ^testing.T, c: ^Catalog, raw: string) -> (string, Selection) {
	sel, err := resolve(c, named_spec(raw), {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	name, rerr := read(c, sel)
	testing.expect_value(tt, rerr, Error.None)
	return name, sel
}

// Independent position: scan the supplied slice for the canonical spelling.
scan_position :: proc(supplied: []string, canonical: string, kind: Selection_Kind) -> int {
	if kind == .System {
		return 0
	}
	for name, i in supplied {
		if name == canonical {
			return i + 1
		}
	}
	return -1
}

@(test)
differential_vectors_match_design_table :: proc(tt: ^testing.T) {
	Row :: struct {
		supplied: []string,
		raw:      string,
		want_pos: int,
	}
	rows := [?]Row {
		{[]string{"Menlo"}, "system-ui, Menlo", 0},
		{[]string{"Menlo"}, "\"Missing\", 'menlo'", 1},
		{[]string{"Menlo"}, "monospace", 1},
		{[]string{"Menlo", "SF Mono"}, "ui-monospace", 2},
		{[]string{"Arial", "Inter"}, "sans-serif", 2},
		{[]string{"Times New Roman", "Georgia"}, "ui-serif", 2},
		{[]string{"日本語"}, "monospace, '日本語'", 1},
		{[]string{"Menlo", "MENLO"}, "mEnLo", 1},
		{[]string{"Menlo"}, "SF Pro Text, Menlo", 0},
		{[]string{"Menlo", "SF Pro Text"}, "sf pro text, Menlo", 2},
		{[]string{"Menlo"}, "Missing", 0},
		{[]string{"Menlo"}, "Menlo, system-ui", 1},
		{nil, "", 0},
		{[]string{"Menlo"}, "Missing, system-ui, Menlo", 0},
	}
	for row in rows {
		c: Catalog
		defer destroy(&c)
		testing.expect_value(tt, replace(&c, row.supplied, context.allocator), Error.None)
		name, sel := resolve_named(tt, &c, row.raw)
		testing.expect_value(tt, scan_position(row.supplied, name, sel.kind), row.want_pos)
		testing.expect_value(tt, sel.index, row.want_pos)
		if row.want_pos > 0 {
			testing.expect_value(tt, name, row.supplied[row.want_pos - 1])
		}
	}
	// Duplicate case unique count.
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "MENLO"}, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).count, 1)
}

@(test)
every_system_alias_stops_and_every_sf_alias_stops :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	for listed in ([?]string{"system-ui, Menlo", "-apple-system, Menlo", "BlinkMacSystemFont, Menlo", ".AppleSystemUIFont, Menlo", "SYSTEM-UI, Menlo"}) {
		_, sel := resolve_named(tt, &c, listed)
		testing.expect_value(tt, sel.kind, Selection_Kind.System)
	}
	for listed in ([?]string{"SF Pro, Menlo", "SF Pro Text, Menlo", "SF Pro Display, Menlo", "San Francisco, Menlo"}) {
		_, sel := resolve_named(tt, &c, listed)
		testing.expect_value(tt, sel.kind, Selection_Kind.System)
	}
	for listed in ([?]string{"sf pro text, Menlo", "SF PRO TEXT, Menlo"}) {
		c2: Catalog
		defer destroy(&c2)
		testing.expect_value(tt, replace(&c2, []string{"Menlo", "SF Pro Text"}, context.allocator), Error.None)
		name, sel := resolve_named(tt, &c2, listed)
		testing.expect_value(tt, sel.kind, Selection_Kind.Installed)
		testing.expect_value(tt, name, "SF Pro Text")
	}
	// "sf pro" is a distinct SF alias: without an exact "SF Pro" entry it
	// stops at System even though "SF Pro Text" is installed.
	{
		c3: Catalog
		defer destroy(&c3)
		testing.expect_value(tt, replace(&c3, []string{"Menlo", "SF Pro Text"}, context.allocator), Error.None)
		_, sel3 := resolve_named(tt, &c3, "sf pro, Menlo")
		testing.expect_value(tt, sel3.kind, Selection_Kind.System)
	}
}

@(test)
every_generic_rank_resolves_in_order :: proc(tt: ^testing.T) {
	mono := [?]string{"SF Mono", "Menlo", "JetBrains Mono", "Monaco", "Cascadia Mono", "Consolas", "Courier New"}
	sans := [?]string{"Helvetica Neue", "Inter", "Arial", "Segoe UI"}
	serif := [?]string{"Georgia", "New York", "Times New Roman", "Palatino"}
	groups := [?][]string{mono[:], sans[:], serif[:]}
	triggers := [?]string{"monospace", "sans-serif", "serif"}
	triggers_followed := [?]string{"monospace, Menlo", "sans-serif, Menlo", "serif, Menlo"}
	for group, gi in groups {
		for rank in 0 ..< len(group) {
			c: Catalog
			defer destroy(&c)
			testing.expect_value(tt, replace(&c, group[rank:], context.allocator), Error.None)
			name, sel := resolve_named(tt, &c, triggers[gi])
			testing.expect_value(tt, sel.index, 1)
			testing.expect_value(tt, name, group[rank])
		}
		// Exhausted generic continues to the next outer token.
		c: Catalog
		defer destroy(&c)
		testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
		name, _ := resolve_named(tt, &c, triggers_followed[gi])
		testing.expect_value(tt, name, "Menlo")
	}
	// Generic triggers in alternate spellings.
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"ui-monospace"}, context.allocator), Error.None)
	_, sel := resolve_named(tt, &c, "ui-monospace")
	testing.expect_value(tt, sel.kind, Selection_Kind.System) // never a literal hit
	testing.expect_value(tt, replace(&c, []string{"SF Mono"}, context.allocator), Error.None)
	name, _ := resolve_named(tt, &c, "SF Mono")
	testing.expect_value(tt, name, "SF Mono")
	name, _ = resolve_named(tt, &c, "ui-sans-serif, SF Mono")
	testing.expect_value(tt, name, "SF Mono")
}

@(test)
slots_overrides_and_quoting :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia", "A,B"}, context.allocator), Error.None)
	// Slot defaults.
	spec := named_spec("")
	spec.family = t.Font_Slot{kind = .Mono}
	sel, err := resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.kind, Selection_Kind.Installed)
	spec.family = t.Font_Slot{kind = .Serif}
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	name, _ := read(&c, sel)
	testing.expect_value(tt, name, "Georgia")
	// Present empty override means an empty list: System.
	empty := ""
	spec.family = t.Font_Slot{kind = .Mono}
	sel, err = resolve(&c, spec, Overrides{mono = &empty}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	// Active override wins; inactive invalid override is ignored.
	menlo := "Menlo"
	bad := "\xff"
	sel, err = resolve(&c, spec, Overrides{mono = &menlo, sans = &bad}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	name, _ = read(&c, sel)
	testing.expect_value(tt, name, "Menlo")
	// Quoting does not disable aliases, and a quoted comma is one name.
	name, sel = resolve_named(tt, &c, "\"system-ui\", Menlo")
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	testing.expect_value(tt, name, "")
	name, _ = resolve_named(tt, &c, "\"A,B\"")
	testing.expect_value(tt, name, "A,B")
	// System slot bypasses parsing entirely.
	spec.family = t.Font_Slot{kind = .System, name = "\xff ignored"}
	sel, err = resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
}

@(test)
unicode_keys_without_normalization :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Éclair", "İstanbul", "ΟΣ", "日本語", "é"}, context.allocator), Error.None)
	name, _ := resolve_named(tt, &c, "éclair")
	testing.expect_value(tt, name, "Éclair")
	name, _ = resolve_named(tt, &c, "i̇stanbul")
	testing.expect_value(tt, name, "İstanbul")
	name, _ = resolve_named(tt, &c, "οσ")
	testing.expect_value(tt, name, "ΟΣ")
	name, _ = resolve_named(tt, &c, "ος")
	testing.expect_value(tt, name, "ΟΣ")
	name, _ = resolve_named(tt, &c, "日本語")
	testing.expect_value(tt, name, "日本語")
	// Composed é (supplied) vs decomposed query: no normalization, a miss.
	_, sel := resolve_named(tt, &c, "é")
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	// Direct lookup of the precomposed form still hits.
	got, found, err := lookup(&c, "É")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, found)
	gname, _ := read(&c, got)
	testing.expect_value(tt, gname, "é")
}

@(test)
malformed_limits_and_boundaries :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	gen := snapshot(&c).generation
	testing.expect_value(tt, replace(&c, []string{"\xff"}, context.allocator), Error.Invalid_Utf8)
	testing.expect_value(tt, replace(&c, []string{"A\x00B"}, context.allocator), Error.Invalid_Data)
	testing.expect_value(tt, snapshot(&c).generation, gen)
	name, _ := resolve_named(tt, &c, "Menlo")
	testing.expect_value(tt, name, "Menlo")
	_, _, lerr := lookup(&c, "\xff")
	testing.expect_value(tt, lerr, Error.Invalid_Utf8)
	_, _, lerr = lookup(&c, "A\x00B")
	testing.expect_value(tt, lerr, Error.Invalid_Data)
	// 1024-byte name accepted, 1025 rejected.
	long_ok := make([]u8, 1024)
	defer delete(long_ok)
	for i in 0 ..< len(long_ok) {
		long_ok[i] = 'a'
	}
	testing.expect_value(tt, replace(&c, []string{string(long_ok)}, context.allocator), Error.None)
	long_bad := make([]u8, 1025)
	defer delete(long_bad)
	for i in 0 ..< len(long_bad) {
		long_bad[i] = 'b'
	}
	testing.expect_value(tt, replace(&c, []string{string(long_bad)}, context.allocator), Error.Overflow)
	// Long direct query is a miss, not an error.
	_, found, err := lookup(&c, string(long_bad))
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, !found)
	// Entry-count and total-byte bounds.
	many := make([]string, 65537)
	defer delete(many)
	testing.expect_value(tt, replace(&c, many, context.allocator), Error.Overflow)
	big_total := make([]string, 17000)
	defer delete(big_total)
	for i in 0 ..< len(big_total) {
		big_total[i] = string(long_ok)
	}
	testing.expect_value(tt, replace(&c, big_total, context.allocator), Error.Overflow)
	// Active list over 64 KiB.
	huge := make([]u8, 65537)
	defer delete(huge)
	for i in 0 ..< len(huge) {
		huge[i] = 'x'
	}
	_, herr := resolve(&c, named_spec(string(huge)), {}, context.allocator)
	testing.expect_value(tt, herr, Error.Overflow)
	// Embedded NUL in the active list.
	_, nerr := resolve(&c, named_spec("Menlo\x00x"), {}, context.allocator)
	testing.expect_value(tt, nerr, Error.Invalid_Data)
	// Invalid slot tag.
	bad_spec := named_spec("Menlo")
	bad_spec.family.kind = transmute(t.Font_Kind)u8(200)
	_, serr := resolve(&c, bad_spec, {}, context.allocator)
	testing.expect_value(tt, serr, Error.Invalid_Data)
}

@(test)
numeric_policy_clamps_and_rejects :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	weights := [?]struct {
		input, want: f32,
	}{
		{99, 100}, {100, 100}, {100.5, 100.5}, {450.25, 450.25}, {899.5, 899.5}, {900, 900}, {901, 900}, {0, 100}, {-50, 100},
	}
	for row in weights {
		sel, err := resolve(&c, named_spec("Menlo", 16, row.input), {}, context.allocator)
		testing.expect_value(tt, err, Error.None)
		testing.expect_value(tt, sel.weight, row.want)
	}
	neg_zero := transmute(f32)u32(0x80000000)
	sel, _ := resolve(&c, named_spec("Menlo", 16, neg_zero), {}, context.allocator)
	testing.expect_value(tt, sel.weight, f32(100))
	for bad in ([?]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		_, err := resolve(&c, named_spec("Menlo", bad, 400), {}, context.allocator)
		testing.expect_value(tt, err, Error.Invalid_Data)
		_, err = resolve(&c, named_spec("Menlo", 16, bad), {}, context.allocator)
		testing.expect_value(tt, err, Error.Invalid_Data)
		spec := named_spec("Menlo")
		spec.tracking = bad
		_, err = resolve(&c, spec, {}, context.allocator)
		testing.expect_value(tt, err, Error.Invalid_Data)
		spec = named_spec("Menlo")
		spec.line_height = bad
		_, err = resolve(&c, spec, {}, context.allocator)
		testing.expect_value(tt, err, Error.Invalid_Data)
	}
	for row in ([?]struct {
		size: f32,
		err:  Error,
	}{
		{0, .Invalid_Data}, {-1, .Invalid_Data}, {4096, .None}, {4097, .Invalid_Data}, {0.001, .None}, {16, .None},
	}) {
		_, err := resolve(&c, named_spec("Menlo", row.size), {}, context.allocator)
		testing.expect_value(tt, err, row.err)
	}
	// Raw tracking and line height are preserved; negative height resolves.
	spec := named_spec("Menlo")
	spec.tracking = -2.5
	spec.line_height = -5
	sel2, err2 := resolve(&c, spec, {}, context.allocator)
	testing.expect_value(tt, err2, Error.None)
	testing.expect_value(tt, sel2.tracking, f32(-2.5))
	testing.expect_value(tt, sel2.line_height, f32(-5))
}

@(test)
ownership_staleness_and_destroy :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, context.allocator), Error.None)
	sel, found, err := lookup(&c, "menlo")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, found)
	name, rerr := read(&c, sel)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	// Identical replacement expires the ticket.
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, context.allocator), Error.None)
	_, rerr = read(&c, sel)
	testing.expect_value(tt, rerr, Error.Stale)
	// Foreign and zero tickets are stale.
	other: Catalog
	defer destroy(&other)
	testing.expect_value(tt, replace(&other, []string{"Menlo"}, context.allocator), Error.None)
	other_ticket, _, _ := lookup(&other, "Menlo")
	_, rerr = read(&c, other_ticket)
	testing.expect_value(tt, rerr, Error.Stale)
	_, rerr = read(&c, {})
	testing.expect_value(tt, rerr, Error.Stale)
	// Destroy expires, is repeatable, preserves generation; dead ops fail.
	live_sel, _, _ := lookup(&c, "Georgia")
	gen := snapshot(&c).generation
	destroy(&c)
	_, rerr = read(&c, live_sel)
	testing.expect_value(tt, rerr, Error.Stale)
	destroy(&c)
	snap := snapshot(&c)
	testing.expect(tt, !snap.ready)
	testing.expect_value(tt, snap.generation, gen)
	_, found, err = lookup(&c, "Menlo")
	testing.expect_value(tt, err, Error.Invalid_Data)
	testing.expect(tt, !found)
	_, err = resolve(&c, named_spec("Menlo"), {}, context.allocator)
	testing.expect_value(tt, err, Error.Invalid_Data)
	// Rebuild works and the pre-destroy ticket stays stale.
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.None)
	_, rerr = read(&c, live_sel)
	testing.expect_value(tt, rerr, Error.Stale)
	// Nil catalog handling.
	testing.expect_value(tt, snapshot(nil).generation, u64(0))
	destroy(nil)
	_, _, nerr := lookup(nil, "Menlo")
	testing.expect_value(tt, nerr, Error.Invalid_Data)
	_, nerr = read(nil, {})
	testing.expect_value(tt, nerr, Error.Stale)
	// Generation exhaustion rejects before work.
	c.generation = max(u64)
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, context.allocator), Error.Overflow)
	c.generation = 0
	destroy(&c)
}

@(test)
caller_buffers_are_copied_and_empty_catalog_is_live :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	buf := make([]u8, 5)
	defer delete(buf)
	copy(buf, "Menlo")
	names := []string{string(buf)}
	testing.expect_value(tt, replace(&c, names, context.allocator), Error.None)
	for i in 0 ..< len(buf) {
		buf[i] = 'Z'
	}
	name, _ := resolve_named(tt, &c, "Menlo")
	testing.expect_value(tt, name, "Menlo")
	// Empty supplied catalog is a live publication.
	testing.expect_value(tt, replace(&c, nil, context.allocator), Error.None)
	snap := snapshot(&c)
	testing.expect(tt, snap.ready && snap.count == 0)
	_, sel := resolve_named(tt, &c, "Menlo")
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
	// Inputs borrowed from the old publication survive until commit.
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, context.allocator), Error.None)
	georgia_sel, gfound, _ := lookup(&c, "Georgia")
	testing.expect(tt, gfound)
	old_name, _ := read(&c, georgia_sel)
	testing.expect_value(tt, old_name, "Georgia")
	testing.expect_value(tt, replace(&c, []string{old_name}, context.allocator), Error.None)
	name, _ = resolve_named(tt, &c, "georgia")
	testing.expect_value(tt, name, "Georgia")
}

// Failing allocator: forwards everything, refuses one ordinal.
Fail_State :: struct {
	backing: A,
	count:   int,
	fail_at: int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	state := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.fail_at != 0 && state.count == state.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(state: ^Fail_State) -> A {
	return A{fail_proc, state}
}

@(test)
allocation_failure_sweep_preserves_the_previous_publication :: proc(tt: ^testing.T) {
	state := Fail_State{backing = context.allocator}
	a := fail_allocator(&state)
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, a), Error.None)
	ticket, _, _ := lookup(&c, "Menlo")
	state.count = 0
	testing.expect_value(tt, replace(&c, []string{"Inter", "Arial", "Monaco"}, a), Error.None)
	total := state.count
	testing.expect(tt, total > 0)
	for fail_at in 1 ..= total {
		testing.expect_value(tt, replace(&c, []string{"Menlo", "Georgia"}, a), Error.None)
		ticket, _, _ = lookup(&c, "Menlo")
		gen := snapshot(&c).generation
		state.count = 0
		state.fail_at = fail_at
		err := replace(&c, []string{"Inter", "Arial", "Monaco"}, a)
		state.fail_at = 0
		testing.expect(tt, err == .None || err == .Out_Of_Memory)
		if err == .Out_Of_Memory {
			testing.expect_value(tt, snapshot(&c).generation, gen)
			name, rerr := read(&c, ticket)
			testing.expect_value(tt, rerr, Error.None)
			testing.expect_value(tt, name, "Menlo")
		}
	}
	// Parser scratch failures during resolve surface as Out_Of_Memory.
	testing.expect_value(tt, replace(&c, []string{"Menlo"}, a), Error.None)
	state.count = 0
	_, perr := resolve(&c, named_spec("Menlo"), {}, a)
	testing.expect_value(tt, perr, Error.None)
	ptotal := state.count
	testing.expect(tt, ptotal > 0)
	for fail_at in 1 ..= ptotal {
		state.count = 0
		state.fail_at = fail_at
		_, err := resolve(&c, named_spec("Menlo"), {}, a)
		state.fail_at = 0
		testing.expect(tt, err == .None || err == .Out_Of_Memory)
	}
	// Distinct old/new allocators: old publication frees with its own.
	state2 := Fail_State{backing = context.allocator}
	a2 := fail_allocator(&state2)
	testing.expect_value(tt, replace(&c, []string{"Georgia"}, a2), Error.None)
	name, _ := resolve_named(tt, &c, "Georgia")
	testing.expect_value(tt, name, "Georgia")
}
