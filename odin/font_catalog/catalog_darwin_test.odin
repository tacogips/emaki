#+build darwin
#+test
package font_catalog

import "core:testing"
import CF "core:sys/darwin/CoreFoundation"

@(test)
darwin_conversion_budget_and_allocation_failure :: proc(tt: ^testing.T) {
	input := "A日本"
	value := CF.StringCreateWithBytes(nil, raw_data(input), CF.Index(len(input)), CF.StringEncoding(0x08000100), false)
	testing.expect(tt, value != nil)
	if value == nil { return }
	defer CF.Release(rawptr(value))
	state := Battery_Tally{backing = context.allocator}
	a := battery_allocator(&state)
	_, too_small := cf_to_owned(rawptr(value), a, u64(len(input) - 1))
	testing.expect_value(tt, too_small, Error.Overflow)
	testing.expect_value(tt, state.count, 0)
	testing.expect_value(tt, state.live, 0)
	state.fail_at = 1
	_, failed := cf_to_owned(rawptr(value), a, u64(len(input)))
	testing.expect_value(tt, failed, Error.Out_Of_Memory)
	testing.expect_value(tt, state.live, 0)
	state.fail_at = 0
	result, err := cf_to_owned(rawptr(value), a, u64(len(input)))
	testing.expect_value(tt, err, Error.None)
	testing.expect_value(tt, result, input)
	if len(result) > 0 { _ = delete(result, a) }
	testing.expect_value(tt, state.live, 0)
}

@(test)
darwin_refresh_enumerates_the_installed_catalog :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	ledger_before := native_ledger
	testing.expect_value(tt, refresh(&c, context.allocator), Error.None)
	testing.expect_value(tt, native_ledger.enumerations - ledger_before.enumerations, u64(1))
	testing.expect_value(tt, native_ledger.acquisitions - ledger_before.acquisitions, native_ledger.releases - ledger_before.releases)
	snap := snapshot(&c)
	testing.expect(tt, snap.ready)
	testing.expect(tt, snap.count > 0)
	testing.expect_value(tt, snap.generation, u64(1))
	_, found, err := lookup(&c, "Menlo")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, found, "Menlo is installed on macOS")
	// A second explicit refresh is a new publication.
	testing.expect_value(tt, refresh(&c, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).generation, u64(2))
	testing.expect_value(tt, snapshot(&c).count, snap.count)
}

@(test)
darwin_refresh_expires_tickets_and_lookup_stays_direct :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, refresh(&c, context.allocator), Error.None)
	ticket, found, err := lookup(&c, "Menlo")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, found, "Menlo is installed on macOS")
	name, rerr := read(&c, ticket)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	// Case and whitespace variants hit the same native slot.
	upper, ufound, uerr := lookup(&c, " MENLO ")
	testing.expect_value(tt, uerr, Error.None)
	testing.expect(tt, ufound)
	testing.expect_value(tt, upper.index, ticket.index)
	// Direct lookup never expands CSS keywords against the native set.
	_, sysfound, serr := lookup(&c, "system-ui")
	testing.expect_value(tt, serr, Error.None)
	testing.expect(tt, !sysfound)
	// A second refresh is a new epoch and expires the first ticket,
	// while resolve against the fresh publication still sees Menlo.
	gen := snapshot(&c).generation
	testing.expect_value(tt, refresh(&c, context.allocator), Error.None)
	testing.expect_value(tt, snapshot(&c).generation, gen + 1)
	_, rerr = read(&c, ticket)
	testing.expect_value(tt, rerr, Error.Stale)
	fresh, ffound, ferr := lookup(&c, "menlo")
	testing.expect_value(tt, ferr, Error.None)
	testing.expect(tt, ffound)
	fname, rerr3 := read(&c, fresh)
	testing.expect_value(tt, rerr3, Error.None)
	testing.expect_value(tt, fname, "Menlo")
	// system-ui stops before Menlo against the real native catalog.
	sel, rerr2 := resolve(&c, named_spec("system-ui, Menlo"), {}, context.allocator)
	testing.expect_value(tt, rerr2, Error.None)
	testing.expect_value(tt, sel.kind, Selection_Kind.System)
}

// A forced first-allocation failure inside refresh preserves the live
// publication, its generation and its tickets, and returns every
// tally allocation; a nil allocator and generation exhaustion are
// rejected the same way. A later successful tally refresh publishes
// through that allocator and destroy drains it to zero.
@(test)
darwin_refresh_failure_preserves_publication_and_balances :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, refresh(&c, context.allocator), Error.None)
	ticket, found, err := lookup(&c, "Menlo")
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, found, "Menlo is installed on macOS")
	gen := snapshot(&c).generation
	state := Battery_Tally{backing = context.allocator, fail_at = 1}
	ta := battery_allocator(&state)
	ledger_before := native_ledger
	testing.expect_value(tt, refresh(&c, ta), Error.Out_Of_Memory)
	testing.expect_value(tt, native_ledger.enumerations - ledger_before.enumerations, u64(1))
	testing.expect_value(tt, native_ledger.acquisitions - ledger_before.acquisitions, native_ledger.releases - ledger_before.releases)
	testing.expect_value(tt, state.live, 0)
	snap := snapshot(&c)
	testing.expect(tt, snap.ready)
	testing.expect_value(tt, snap.generation, gen)
	name, rerr := read(&c, ticket)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	nil_a: A
	ledger_before = native_ledger
	testing.expect_value(tt, refresh(&c, nil_a), Error.Invalid_Data)
	c.generation = max(u64)
	testing.expect_value(tt, refresh(&c, context.allocator), Error.Overflow)
	c.generation = gen
	testing.expect_value(tt, native_ledger.enumerations, ledger_before.enumerations)
	name, rerr = read(&c, ticket)
	testing.expect_value(tt, rerr, Error.None)
	testing.expect_value(tt, name, "Menlo")
	// Successful refresh through the tally allocator: the old ticket
	// expires, the new publication reads, and destroy balances to 0.
	state.fail_at = 0
	testing.expect_value(tt, refresh(&c, ta), Error.None)
	_, rerr = read(&c, ticket)
	testing.expect_value(tt, rerr, Error.Stale)
	fresh, ffound, ferr := lookup(&c, "menlo")
	testing.expect_value(tt, ferr, Error.None)
	testing.expect(tt, ffound)
	fname, rerr2 := read(&c, fresh)
	testing.expect_value(tt, rerr2, Error.None)
	testing.expect_value(tt, fname, "Menlo")
	destroy(&c)
	testing.expect_value(tt, state.live, 0)
}

// Sampled allocation ordinals of a full refresh (names-slice allocation,
// early/mid/late CF conversions, and the final replace-stage copies)
// each preserve the previous publication, generation and ticket with
// the tally balance back at zero and report Out_Of_Memory.
@(test)
darwin_refresh_sampled_failure_ordinals_preserve_publication :: proc(tt: ^testing.T) {
	c: Catalog
	defer destroy(&c)
	testing.expect_value(tt, refresh(&c, context.allocator), Error.None)
	state := Battery_Tally{backing = context.allocator}
	ta := battery_allocator(&state)
	state.count = 0
	testing.expect_value(tt, refresh(&c, ta), Error.None)
	total := state.count
	testing.expect(tt, total > 3)
	samples := [6]int{1, 2, 3, total / 2, total - 1, total}
	for sample in samples {
		if sample < 1 || sample > total {
			continue
		}
		testing.expect_value(tt, refresh(&c, context.allocator), Error.None)
		ticket_s, found_s, err_s := lookup(&c, "Menlo")
		testing.expect_value(tt, err_s, Error.None)
		testing.expect(tt, found_s, "Menlo is installed on macOS")
		gen_s := snapshot(&c).generation
		count_s := snapshot(&c).count
		state.count = 0
		state.fail_at = sample
		before_cf := native_ledger
		rerr_s := refresh(&c, ta)
		state.fail_at = 0
		testing.expect_value(tt, rerr_s, Error.Out_Of_Memory)
		testing.expect_value(tt, native_ledger.acquisitions - before_cf.acquisitions, native_ledger.releases - before_cf.releases)
		testing.expect_value(tt, state.live, 0)
		testing.expect_value(tt, snapshot(&c).generation, gen_s)
		testing.expect_value(tt, snapshot(&c).count, count_s)
		name_s, read_s := read(&c, ticket_s)
		testing.expect_value(tt, read_s, Error.None)
		testing.expect_value(tt, name_s, "Menlo")
	}
	// Restore through the context allocator (freeing any tally-owned
	// publication) and confirm the tally drains fully on destroy.
	testing.expect_value(tt, refresh(&c, context.allocator), Error.None)
	testing.expect_value(tt, state.live, 0)
	destroy(&c)
	testing.expect_value(tt, state.live, 0)
}

