#+build darwin
#+test
package video_host

// Independent tests for the ordered video host, written from the three
// contracts (proofs/VideoHost.lean, host.qnt, design.md "Executable
// correspondence") rather than from the production implementation.
// Expected values below are literal oracle tables and hand-derived
// postconditions; failures here indict production, not this file.

import "base:runtime"
import "core:mem"
import "core:sync"
import "core:testing"
import d "decisions"
import re "../rich_editor"
import vp "../video_pass"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import mp "../media_playback"

@(private)
indep_key :: proc() -> d.Key {
	return {lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
}

@(private)
indep_flip :: proc(k: d.Key, field: int) -> d.Key {
	out := k
	switch field {
	case 0: out.lifetime ~= 1
	case 1: out.surface ~= 1
	case 2: out.frame ~= 1
	case 3: out.batch ~= 1
	case 4: out.layout ~= 1
	case 5: out.damage ~= 1
	case 6: out.placements ~= 1
	}
	return out
}

@(private)
indep_step :: proc(t: ^testing.T, s: ^d.State, op_name: string, serial: int, mismatch: int, good: bool) -> (accepted, published: bool) {
	op, ok := d.op_from_string(op_name)
	testing.expect(t, ok, op_name)
	return d.apply_event(s, op, serial, mismatch, good)
}

// Independent oracle step over the literal INDEP_ADVANCE table below
// (declared further down; Odin declarations are unordered): exact keys
// advance through the table, stale keys never move.
@(private)
indep_oracle_step :: proc(owner, supplied: d.Key, phase, fact: int) -> int {
	if owner != supplied {return phase}
	return INDEP_ADVANCE[phase][fact]
}

// Independent oracle folds: the Lean release condition (step reaches
// Gone from a non-Gone phase) and publication condition (release from
// Succeeded with exact live authority and all three flags), restated
// here from proofs/VideoHost.lean rather than by calling production
// releases/publish/count_*.
@(private)
indep_oracle_counts :: proc(owner: d.Key, start: int, events: []d.Key_Event, observations: []d.Observation) -> (int, int) {
	rel := 0
	pub := 0
	ph := start
	for e in events {
		nxt := indep_oracle_step(owner, e.key, ph, int(e.fact))
		if e.key == owner && ph != 7 && nxt == 7 {rel += 1}
		ph = nxt
	}
	ph_pub := start
	for o in observations {
		nxt := indep_oracle_step(owner, o.key, ph_pub, int(o.fact))
		if o.key == owner && ph_pub != 7 && nxt == 7 && ph_pub == 5 && owner == o.live && o.token && o.pass_ok && o.open_now {pub += 1}
		ph_pub = nxt
	}
	return rel, pub
}

// ---------------------------------------------------------------------------
// Numerical: the Lean advance table as literal oracle (proofs/VideoHost.lean
// match arms; Idle is the Odin-only identity phase 0). Rows are phases
// 0..7, columns facts 0..5 (authorize, abandon, submit, success, error,
// drained).
@(private)
INDEP_ADVANCE := [8][6]int{
	{0, 0, 0, 0, 0, 0},
	{2, 4, 1, 1, 1, 1},
	{2, 4, 3, 5, 6, 2},
	{3, 3, 3, 5, 6, 3},
	{4, 4, 4, 4, 4, 7},
	{5, 5, 5, 5, 5, 7},
	{6, 6, 6, 6, 6, 7},
	{7, 7, 7, 7, 7, 7},
}

@(test)
numerical_advance_table_exact :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 6)
	release_count := 0
	for pi in 0 ..< 8 {
		for fi in 0 ..< 6 {
			want := INDEP_ADVANCE[pi][fi]
			p := d.Phase(pi)
			f := d.Fact(fi)
			testing.expect_value(t, int(d.advance(p, f)), want)
			testing.expect_value(t, int(d.step(k, k, p, f)), want)
			testing.expect_value(t, int(d.step(k, stale, p, f)), pi)
			want_release := want == 7 && pi != 7
			testing.expect_value(t, d.releases(k, k, p, f), want_release)
			testing.expect(t, !d.releases(k, stale, p, f))
			if want_release {release_count += 1}
		}
	}
	// Exactly the three terminal phases release, only on drained.
	testing.expect_value(t, release_count, 3)
	// Exclusive paths: recording reaches neither submitted nor any
	// terminal phase; submitted never crosses to discarded.
	for fi in 0 ..< 6 {
		got := int(d.advance(.Recording, d.Fact(fi)))
		testing.expect(t, got != 3 && got != 5 && got != 6)
		testing.expect(t, int(d.advance(.Submitted, d.Fact(fi))) != 4)
		testing.expect_value(t, int(d.advance(.Gone, d.Fact(fi))), 7)
		testing.expect_value(t, int(d.advance(.Idle, d.Fact(fi))), 0)
	}
	// Enum numbering is the replay wire format (Quint phases, Lean facts).
	testing.expect_value(t, int(d.Phase.Idle), 0)
	testing.expect_value(t, int(d.Phase.Gone), 7)
	testing.expect_value(t, int(d.Fact.Authorize), 0)
	testing.expect_value(t, int(d.Fact.Drained), 5)
}

// Numerical: boundary keys (zero, all-max, single-field-max, alternating
// bits, small consecutive) and per-field identity independence.
@(test)
numerical_key_boundaries_and_field_independence :: proc(t: ^testing.T) {
	keys := [12]d.Key{
		{},
		{lifetime = max(u64), surface = max(u64), frame = max(u64), batch = max(u64), layout = max(u64), damage = max(u64), placements = max(u64)},
		{lifetime = max(u64)},
		{surface = max(u64)},
		{frame = max(u64)},
		{batch = max(u64)},
		{layout = max(u64)},
		{damage = max(u64)},
		{placements = max(u64)},
		{lifetime = 0xAAAAAAAAAAAAAAAA, surface = 0x5555555555555555, frame = 0xAAAAAAAAAAAAAAAA, batch = 0x5555555555555555, layout = 0xAAAAAAAAAAAAAAAA, damage = 0x5555555555555555, placements = 0xAAAAAAAAAAAAAAAA},
		{lifetime = 1, surface = 2, frame = 3, batch = 4, layout = 5, damage = 6, placements = 7},
		indep_key(),
	}
	phases := [8]d.Phase{.Idle, .Recording, .Uncertain, .Submitted, .Discarded, .Succeeded, .Failed, .Gone}
	facts := [6]d.Fact{.Authorize, .Abandon, .Submit, .Success, .Error, .Drained}
	for k in keys {
		twin := d.Key{lifetime = k.lifetime, surface = k.surface, frame = k.frame, batch = k.batch, layout = k.layout, damage = k.damage, placements = k.placements}
		testing.expect_value(t, twin, k)
		for tp in ([3]d.Phase{.Discarded, .Succeeded, .Failed}) {
			testing.expect(t, d.releases(k, k, tp, .Drained))
		}
		testing.expect(t, !d.releases(k, k, .Gone, .Drained))
		testing.expect(t, d.publish(k, k, k, .Succeeded, .Drained, true, true, true))
		// Flipping any single field (value differs in that field only)
		// makes the supplied identity stale for every phase/fact pair.
		for field in 0 ..< 7 {
			stale := indep_flip(k, field)
			testing.expect(t, stale != k)
			for p in phases {
				for f in facts {
					testing.expect_value(t, d.step(k, stale, p, f), p)
					testing.expect(t, !d.releases(k, stale, p, f))
					testing.expect(t, !d.publish(k, stale, k, p, f, true, true, true))
					testing.expect(t, !d.publish(k, k, stale, p, f, true, true, true))
				}
			}
		}
	}
}

// Numerical: initial state, active/fresh predicates, exact counter
// arithmetic, and op-name decoding.
@(test)
numerical_state_counters_and_op_names :: proc(t: ^testing.T) {
	s0 := d.initial_state()
	testing.expect_value(t, s0, d.State{layout = 1, damage = 1, surface = 1})
	testing.expect(t, !d.active(s0))
	testing.expect(t, !d.fresh(s0)) // saved counters are still 0
	for pv in ([7]int{-1, 0, 1, 3, 6, 7, 8}) {
		st := d.State{phase = pv}
		testing.expect_value(t, d.active(st), pv > 0 && pv < 7)
	}
	s := d.initial_state()
	_, _ = indep_step(t, &s, "begin", 1, 0, true)
	testing.expect(t, d.active(s) && d.fresh(s))
	expect_fresh := s
	testing.expect(t, d.fresh(expect_fresh))
	mut := expect_fresh; mut.closing = true
	testing.expect(t, !d.fresh(mut))
	mut = expect_fresh; mut.layout += 1
	testing.expect(t, !d.fresh(mut))
	mut = expect_fresh; mut.damage += 1
	testing.expect(t, !d.fresh(mut))
	mut = expect_fresh; mut.surface += 1
	testing.expect(t, !d.fresh(mut))
	mut = expect_fresh; mut.saved_layout += 1
	testing.expect(t, !d.fresh(mut))
	mut = expect_fresh; mut.saved_damage += 1
	testing.expect(t, !d.fresh(mut))
	mut = expect_fresh; mut.saved_surface += 1
	testing.expect(t, !d.fresh(mut))

	for _ in 0 ..< 3 {_, _ = indep_step(t, &s, "edit", 1, 0, true)}
	for _ in 0 ..< 2 {_, _ = indep_step(t, &s, "seek", 1, 0, true)}
	for _ in 0 ..< 5 {_, _ = indep_step(t, &s, "resize", 1, 0, true)}
	testing.expect_value(t, s.layout, 4)
	testing.expect_value(t, s.damage, 6)
	testing.expect_value(t, s.surface, 6)
	testing.expect_value(t, s.saved_layout, 1)
	testing.expect_value(t, s.saved_damage, 1)
	testing.expect_value(t, s.saved_surface, 1)
	testing.expect_value(t, s.serial, 1)
	testing.expect_value(t, s.seq, 1)
	testing.expect_value(t, s.creates, 1)
	testing.expect_value(t, s.releases, 0)
	testing.expect(t, s.layout <= s.damage)
	testing.expect(t, s.saved_layout <= s.saved_damage)

	names := [14]string{"begin", "close", "edit", "seek", "resize", "authorize", "discard", "submit", "success", "failure", "fault", "quarantine", "pending", "drained"}
	for i in 0 ..< 14 {
		op, ok := d.op_from_string(names[i])
		testing.expect(t, ok, names[i])
		testing.expect_value(t, int(op), i)
	}
	for bad in ([10]string{"", "Begin", "BEGIN", "drain", "pendingg", "init", " begin", "begin ", "beg", "pending "}) {
		_, ok := d.op_from_string(bad)
		testing.expect(t, !ok, bad)
	}
}

// Numerical: count folds over long storms stay bounded at exactly one;
// stale drains do not consume the single release; empty folds are zero.
@(test)
numerical_count_storms_bounded :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 0)
	events: [64]d.Key_Event
	for i in 0 ..< 64 {events[i] = {key = k, fact = .Drained}}
	testing.expect_value(t, d.count_releases(k, .Succeeded, events[:]), 1)
	testing.expect_value(t, d.count_releases(k, .Failed, events[:]), 1)
	testing.expect_value(t, d.count_releases(k, .Discarded, events[:]), 1)
	testing.expect_value(t, d.count_releases(k, .Gone, events[:]), 0)
	testing.expect_value(t, d.count_releases(k, .Recording, events[:]), 0)

	mixed: [16]d.Key_Event
	for i in 0 ..< 10 {mixed[i] = {key = stale, fact = .Drained}}
	mixed[10] = {key = k, fact = .Drained}
	mixed[11] = {key = k, fact = .Drained}
	testing.expect_value(t, d.count_releases(k, .Succeeded, mixed[:12]), 1)

	obs: [32]d.Observation
	for i in 0 ..< 32 {obs[i] = {key = k, fact = .Drained, live = k, token = true, pass_ok = true, open_now = true}}
	testing.expect_value(t, d.count_publications(k, .Succeeded, obs[:]), 1)
	testing.expect_value(t, d.count_publications(k, .Gone, obs[:]), 0)
	for i in 0 ..< 32 {obs[i].live = stale}
	testing.expect_value(t, d.count_publications(k, .Succeeded, obs[:]), 0)
	for i in 0 ..< 32 {obs[i].live = k; obs[i].token = false}
	testing.expect_value(t, d.count_publications(k, .Succeeded, obs[:]), 0)
	for i in 0 ..< 32 {obs[i].token = true; obs[i].pass_ok = false}
	testing.expect_value(t, d.count_publications(k, .Succeeded, obs[:]), 0)
	for i in 0 ..< 32 {obs[i].pass_ok = true; obs[i].open_now = false}
	testing.expect_value(t, d.count_publications(k, .Succeeded, obs[:]), 0)

	testing.expect_value(t, d.count_releases(k, .Succeeded, []d.Key_Event{}), 0)
	testing.expect_value(t, d.count_publications(k, .Succeeded, []d.Observation{}), 0)
	testing.expect_value(t, d.count_releases(k, .Succeeded, nil), 0)
}

// ---------------------------------------------------------------------------
// Counterexample search: publish has exactly one witness in the full
// 8 phases x 6 facts x supplied x live x 3 flags space (Lean
// publication_contract); every single-deviation attempt fails.
@(test)
counterexample_publish_unique_witness :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 3)
	keys2 := [2]d.Key{k, stale}
	witnesses := 0
	w_p, w_f, w_sup, w_live, w_flags := -1, -1, -1, -1, -1
	for pi in 0 ..< 8 {
		for fi in 0 ..< 6 {
			for si in 0 ..< 2 {
				for li in 0 ..< 2 {
					for flags in 0 ..< 8 {
						tok := flags & 1 == 1
						pok := flags & 2 == 2
						opn := flags & 4 == 4
						if d.publish(k, keys2[si], keys2[li], d.Phase(pi), d.Fact(fi), tok, pok, opn) {
							witnesses += 1
							w_p, w_f, w_sup, w_live, w_flags = pi, fi, si, li, flags
						}
					}
				}
			}
		}
	}
	testing.expect_value(t, witnesses, 1)
	testing.expect_value(t, w_p, 5) // Succeeded
	testing.expect_value(t, w_f, 5) // Drained
	testing.expect_value(t, w_sup, 0) // exact supplied
	testing.expect_value(t, w_live, 0) // exact live authority
	testing.expect_value(t, w_flags, 7) // token && pass_ok && open_now
}

// Counterexample search: no length-3 event sequence releases or
// publishes twice, from any start phase (Lean once / publish_once).
// Release alphabet covers stale and exact keys with every fact;
// publication alphabet additionally varies the live key.
@(test)
counterexample_no_double_release_or_publish :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 5)
	rel_keys := [2]d.Key{k, stale}
	saw_release_from_live := false
	for start in 0 ..< 8 {
		ps := d.Phase(start)
		for a in 0 ..< 12 {
			for b in 0 ..< 12 {
				for c in 0 ..< 12 {
					ev := [3]d.Key_Event{
						{key = rel_keys[a / 6], fact = d.Fact(a % 6)},
						{key = rel_keys[b / 6], fact = d.Fact(b % 6)},
						{key = rel_keys[c / 6], fact = d.Fact(c % 6)},
					}
					n := d.count_releases(k, ps, ev[:])
					testing.expect(t, n <= (0 if ps == .Gone else 1))
					if ps != .Gone && n == 1 {saw_release_from_live = true}
				}
			}
		}
	}
	testing.expect(t, saw_release_from_live)
	pub_keys := [2]d.Key{k, stale}
	for start in 0 ..< 8 {
		ps := d.Phase(start)
		for a in 0 ..< 24 {
			for b in 0 ..< 24 {
				for c in 0 ..< 24 {
					syms := [3]int{a, b, c}
					obs: [3]d.Observation
					for i in 0 ..< 3 {
						s := syms[i]
						obs[i] = {
							key     = pub_keys[s / 12],
							fact    = d.Fact((s / 2) % 6),
							live    = pub_keys[s % 2],
							token   = true,
							pass_ok = true,
							open_now = true,
						}
					}
					n := d.count_publications(k, ps, obs[:])
					testing.expect(t, n <= (0 if ps == .Gone else 1))
				}
			}
		}
	}
	// Drain admission truth table (Lean drain_contract).
	testing.expect(t, d.admit_drain(false, true))
	testing.expect(t, !d.admit_drain(true, true))
	testing.expect(t, !d.admit_drain(false, false))
	testing.expect(t, !d.admit_drain(true, false))
}

// ---------------------------------------------------------------------------
// Allocation failure: the decisions package takes no allocator, so its
// procs must make zero allocation attempts and return identical results
// under a zero-budget allocator and inside a tracking allocator.
@(private)
Indep_Fail_Allocator :: struct {
	remaining: int,
	calls:     int,
	inner:     runtime.Allocator,
}

@(private)
indep_fail_allocator_proc :: proc(allocator_data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	fa := (^Indep_Fail_Allocator)(allocator_data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fa.calls += 1
		if fa.remaining <= 0 {return nil, .Out_Of_Memory}
		fa.remaining -= 1
	}
	return fa.inner.procedure(fa.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private)
indep_alloc_walk :: proc() -> (int, int, int, bool) {
	k := indep_key()
	events: [8]d.Key_Event
	events[0] = {key = k, fact = .Authorize}
	events[1] = {key = k, fact = .Success}
	events[2] = {key = k, fact = .Drained}
	events[3] = {key = k, fact = .Drained}
	s := d.initial_state()
	_, _ = d.apply_event(&s, .Begin, 1, 0, true)
	_, _ = d.apply_event(&s, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s, .Submit, 1, 0, true)
	_, _ = d.apply_event(&s, .Success, 1, 0, true)
	_, pub := d.apply_event(&s, .Drained, 1, 0, true)
	return d.count_releases(k, .Recording, events[:]), s.releases, s.creates, pub
}

@(test)
allocation_failure_pure_decisions_unchanged :: proc(t: ^testing.T) {
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	n_rel, n_releases, n_creates, pub := indep_alloc_walk()
	context.allocator = old
	testing.expect_value(t, n_rel, 1)
	testing.expect_value(t, n_releases, 1)
	testing.expect_value(t, n_creates, 1)
	testing.expect(t, pub)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)
	before := track.total_allocation_count
	_, _, _, _ = indep_alloc_walk()
	after := track.total_allocation_count
	context.allocator = old
	testing.expect_value(t, after, before)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// ---------------------------------------------------------------------------
// Ownership: callback-key guards. Wrong serials and any nonzero
// mismatch reject callback ops with the state byte-identical; global
// ops (begin/edit/seek/resize/close) ignore the callback key entirely.
@(test)
ownership_stale_serial_and_mismatch_battery :: proc(t: ^testing.T) {
	s := d.initial_state()
	_, _ = indep_step(t, &s, "begin", 1, 0, true)
	_, _ = indep_step(t, &s, "authorize", 1, 0, true)
	for bad_serial in ([5]int{-1, 0, 2, 999, max(int)}) {
		pre := s
		acc, pub := indep_step(t, &s, "submit", bad_serial, 0, true)
		testing.expect(t, !acc && !pub)
		testing.expect_value(t, s, pre)
	}
	for bad_mismatch in ([4]int{-1, 1, 2, max(int)}) {
		pre := s
		acc, pub := indep_step(t, &s, "submit", 1, bad_mismatch, true)
		testing.expect(t, !acc && !pub)
		testing.expect_value(t, s, pre)
	}
	acc, _ := indep_step(t, &s, "submit", 1, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.phase, 3)
	pre := s
	acc, _ = indep_step(t, &s, "success", 1, 1, true)
	testing.expect(t, !acc)
	testing.expect_value(t, s, pre)
	acc, _ = indep_step(t, &s, "discard", 1, 0, true) // submitted cannot discard
	testing.expect(t, !acc)
	testing.expect_value(t, s, pre)
}

@(test)
ownership_global_ops_ignore_callback_key :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc, _ := indep_step(t, &s, "begin", 999, 7, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.serial, 1)
	acc, _ = indep_step(t, &s, "edit", 123, 9, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.layout, 2)
	testing.expect_value(t, s.damage, 2)
	testing.expect_value(t, s.saved_layout, 1)
	acc, _ = indep_step(t, &s, "resize", -5, -1, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.surface, 2)
	acc, _ = indep_step(t, &s, "seek", 0, 3, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.damage, 3)
	acc, _ = indep_step(t, &s, "close", 42, 0, true)
	testing.expect(t, acc && s.closing)
	pre := s
	acc, _ = indep_step(t, &s, "close", 42, 0, true)
	testing.expect(t, !acc)
	testing.expect_value(t, s, pre)
}

// Ownership: transfer-token rules. From Uncertain the callback good
// flag is the transfer; from Submitted the stored token governs and
// the callback good flag is ignored.
@(test)
ownership_token_transfer_rules :: proc(t: ^testing.T) {
	{
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s, "success", 1, 0, false)
		testing.expect_value(t, s.phase, 5)
		testing.expect_value(t, s.outcome, 5)
		testing.expect(t, !s.token && s.veto)
		_, pub := indep_step(t, &s, "drained", 1, 0, true)
		testing.expect_value(t, s.releases, 1)
		testing.expect(t, !pub)
	}
	{
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s, "submit", 1, 0, false)
		testing.expect_value(t, s.phase, 3)
		testing.expect_value(t, s.submitted, 1)
		testing.expect(t, !s.token && s.veto)
		_, _ = indep_step(t, &s, "success", 1, 0, true)
		testing.expect(t, !s.token && s.veto)
		_, pub := indep_step(t, &s, "drained", 1, 0, true)
		testing.expect_value(t, s.releases, 1)
		testing.expect(t, !pub)
	}
	{
		// Stored token true survives a bad callback flag after submit.
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s, "submit", 1, 0, true)
		_, _ = indep_step(t, &s, "success", 1, 0, false)
		testing.expect(t, s.token && !s.veto)
		_, pub := indep_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, pub)
	}
}

// Ownership at the host seam: retire_record clears the occupied
// attempt exactly once and is idempotent; nil/zero hosts refuse
// purely without touching stored state.
@(test)
ownership_retire_record_and_nil_guards :: proc(t: ^testing.T) {
	h: Host
	h.has_ticket = true
	h.has_key = true
	h.ticket = {run = 9, slot = 1, inc = 5, seq = 7, active = true}
	h.key = indep_key()
	h.loan_serial = 42
	h.frozen_count = 2
	h.published_count = 2
	retire_record(&h)
	testing.expect(t, !h.has_ticket && !h.has_key)
	testing.expect_value(t, h.ticket, re.Frame_Ticket{})
	testing.expect_value(t, h.key, d.Key{})
	testing.expect_value(t, h.frozen_count, 0)
	testing.expect_value(t, h.published_count, 0)
	testing.expect_value(t, h.loan_serial, 42)
	retire_record(&h)
	testing.expect(t, !h.has_ticket && !h.has_key)
	testing.expect_value(t, h.frozen_count, 0)
	testing.expect_value(t, h.published_count, 0)

	h.dec.phase = 5
	h.has_ticket = true
	h.ticket = {run = 3, slot = 0, inc = 8, seq = 2, active = true}
	save_last(&h, .Stale, true)
	testing.expect_value(t, h.last.phase, d.Phase.Succeeded)
	testing.expect_value(t, h.last.err, re.Error.Stale)
	testing.expect(t, h.last.publish && h.last.has_ticket && h.last.ticket == h.ticket)

	lf := last_frame(nil)
	testing.expect(t, !lf.has_ticket && !lf.publish && lf.phase == .Idle)
	testing.expect_value(t, service(nil), re.Error.Invalid)
	testing.expect_value(t, close(nil), re.Error.None)
	testing.expect_value(t, drive_resize(nil), re.Error.Invalid)
	testing.expect_value(t, drive_shutdown(nil), re.Error.Invalid)
	testing.expect_value(t, reconcile_demand(nil), re.Error.Invalid)
	_, _, _, _, ok_visual := visual_snapshot(nil, 1)
	testing.expect(t, !ok_visual)
	z: Host
	testing.expect_value(t, close(&z), re.Error.None)
	testing.expect(t, !last_frame(&z).has_ticket)
	testing.expect_value(t, service(&z), re.Error.Invalid)
	testing.expect_value(t, attach(nil, nil, runtime.Allocator{}), re.Error.Invalid)
	testing.expect_value(t, attach(&z, nil, runtime.Allocator{}), re.Error.Invalid)
	panel := new(re.Panel)
	defer free(panel)
	testing.expect_value(t, attach(&z, panel, runtime.Allocator{}), re.Error.Invalid)
	_, cerr := client(nil, re.Client{})
	testing.expect_value(t, cerr, re.Error.Invalid)
	_, cerr2 := client(&z, re.Client{})
	testing.expect_value(t, cerr2, re.Error.Invalid)
	z.self = &z
	testing.expect_value(t, attach(&z, panel, context.allocator), re.Error.Busy)
	want_status := re.Window_Outcome{}.status
	if re.on_main_thread() {
		want_status = .Invalid
	} else {
		want_status = .Wrong_Thread
	}
	testing.expect_value(t, outcome(nil).status, want_status)
	testing.expect_value(t, progress(nil).status, want_status)
}

// ---------------------------------------------------------------------------
// Replay: scripted traces through production apply_event with
// hand-derived accepted/published and refusal postconditions
// (post == pre, captured before the refused step).
@(test)
replay_scripted_happy_and_second_episode :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc, pub := indep_step(t, &s, "begin", 1, 0, true)
	testing.expect(t, acc && !pub)
	testing.expect_value(t, s.serial, 1)
	testing.expect_value(t, s.seq, 1)
	testing.expect_value(t, s.phase, 1)
	testing.expect_value(t, s.creates, 1)
	testing.expect_value(t, s.saved_layout, 1)
	testing.expect_value(t, s.saved_damage, 1)
	testing.expect_value(t, s.saved_surface, 1)
	testing.expect(t, !s.veto && !s.token && s.outcome == 0)
	acc, _ = indep_step(t, &s, "authorize", 1, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.phase, 2)
	acc, _ = indep_step(t, &s, "submit", 1, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.phase, 3)
	testing.expect_value(t, s.submitted, 1)
	testing.expect(t, s.token)
	_, _ = indep_step(t, &s, "success", 1, 0, false) // stored token governs
	testing.expect_value(t, s.phase, 5)
	testing.expect_value(t, s.outcome, 5)
	testing.expect(t, s.token && !s.veto)
	acc, pub = indep_step(t, &s, "drained", 1, 0, true)
	testing.expect(t, acc && pub)
	testing.expect_value(t, s.phase, 7)
	testing.expect_value(t, s.releases, 1)
	pre := s
	acc, pub = indep_step(t, &s, "drained", 1, 0, true)
	testing.expect(t, !acc && !pub)
	testing.expect_value(t, s, pre)
	// Second episode on the same machine: seq follows submitted.
	acc, _ = indep_step(t, &s, "begin", 2, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.serial, 2)
	testing.expect_value(t, s.seq, 2)
	testing.expect_value(t, s.creates, 2)
	testing.expect_value(t, s.releases, 1)
	_, _ = indep_step(t, &s, "authorize", 2, 0, true)
	_, _ = indep_step(t, &s, "submit", 2, 0, true)
	_, _ = indep_step(t, &s, "failure", 2, 0, true)
	testing.expect_value(t, s.phase, 6)
	testing.expect_value(t, s.outcome, 6)
	_, _ = indep_step(t, &s, "close", 2, 0, true)
	acc, pub = indep_step(t, &s, "drained", 2, 0, true)
	testing.expect(t, acc && !pub)
	testing.expect_value(t, s.releases, 2)
}

@(test)
replay_scripted_refusals_battery :: proc(t: ^testing.T) {
	s := d.initial_state()
	for op_name in ([3]string{"authorize", "drained", "success"}) {
		pre := s
		acc, pub := indep_step(t, &s, op_name, 0, 0, true)
		testing.expect(t, !acc && !pub, op_name)
		testing.expect_value(t, s, pre)
	}
	acc, _ := indep_step(t, &s, "begin", 1, 0, false)
	testing.expect(t, acc && s.veto && s.phase == 1)
	for op_name in ([6]string{"authorize", "submit", "success", "fault", "quarantine", "drained"}) {
		pre := s
		acc_in, pub_in := indep_step(t, &s, op_name, 1, 0, true)
		testing.expect(t, !acc_in && !pub_in, op_name)
		testing.expect_value(t, s, pre)
	}
	acc, _ = indep_step(t, &s, "discard", 1, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s.phase, 4)
	testing.expect_value(t, s.outcome, 4)
	testing.expect(t, !s.token)
	pre := s
	acc, _ = indep_step(t, &s, "fault", 1, 0, true) // veto already set: no change
	testing.expect(t, !acc)
	testing.expect_value(t, s, pre)
	acc, _ = indep_step(t, &s, "quarantine", 1, 0, true)
	testing.expect(t, acc && s.pinned && s.veto)
	for _ in 0 ..< 2 {
		pre = s
		acc_r, pub_r := indep_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, !acc_r && !pub_r)
		testing.expect_value(t, s, pre)
	}
	pre = s
	acc, _ = indep_step(t, &s, "begin", 1, 0, true) // still active
	testing.expect(t, !acc)
	testing.expect_value(t, s, pre)
	_, _ = indep_step(t, &s, "close", 1, 0, true)
	for op_name in ([4]string{"edit", "seek", "resize", "begin"}) {
		pre = s
		acc, _ = indep_step(t, &s, op_name, 1, 0, true)
		testing.expect(t, !acc, op_name)
		testing.expect_value(t, s, pre)
	}
	testing.expect_value(t, s.releases, 0)
	testing.expect_value(t, s.creates, 1)
	testing.expect(t, s.pinned && s.phase == 4 && s.closing)
}

@(test)
replay_scripted_freshness_and_fault_gates :: proc(t: ^testing.T) {
	{
		// Seek before authorize vetoes; discard+drained retire unpublished.
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "seek", 1, 0, true)
		testing.expect_value(t, s.damage, 2)
		acc, _ := indep_step(t, &s, "authorize", 1, 0, true)
		testing.expect(t, acc && s.veto)
		testing.expect_value(t, s.phase, 1)
		_, _ = indep_step(t, &s, "discard", 1, 0, true)
		acc_d, pub := indep_step(t, &s, "drained", 1, 0, false)
		testing.expect(t, acc_d && !pub)
		testing.expect_value(t, s.releases, 1)
		testing.expect_value(t, s.phase, 7)
		testing.expect_value(t, s.outcome, 4)
	}
	{
		// Resize while submitted makes the placement stale at drain.
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s, "submit", 1, 0, true)
		_, _ = indep_step(t, &s, "resize", 1, 0, true)
		_, _ = indep_step(t, &s, "success", 1, 0, true)
		_, pub := indep_step(t, &s, "drained", 1, 0, true)
		testing.expect_value(t, s.releases, 1)
		testing.expect(t, !pub)
	}
	{
		// Seek after terminal success still blocks publication.
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s, "submit", 1, 0, true)
		_, _ = indep_step(t, &s, "success", 1, 0, true)
		_, _ = indep_step(t, &s, "seek", 1, 0, true)
		_, pub := indep_step(t, &s, "drained", 1, 0, true)
		testing.expect_value(t, s.releases, 1)
		testing.expect(t, !pub)
	}
	{
		// Fault at the discarded phase blocks publication at drain.
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "discard", 1, 0, true)
		acc, _ := indep_step(t, &s, "fault", 1, 0, true)
		testing.expect(t, acc && s.veto)
		testing.expect_value(t, s.phase, 4)
		_, pub := indep_step(t, &s, "drained", 1, 0, true)
		testing.expect_value(t, s.releases, 1)
		testing.expect(t, !pub)
	}
	{
		// Drained before a terminal phase is refused outright.
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "authorize", 1, 0, true)
		pre := s
		acc, _ := indep_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, !acc)
		testing.expect_value(t, s, pre)
		_, _ = indep_step(t, &s, "submit", 1, 0, true)
		pre = s
		acc, _ = indep_step(t, &s, "drained", 1, 0, true)
		testing.expect(t, !acc)
		testing.expect_value(t, s, pre)
		// Pending is a no-op in every phase sampled here.
		acc_p, pub := indep_step(t, &s, "pending", 1, 0, true)
		testing.expect(t, !acc_p && !pub)
		testing.expect_value(t, s, pre)
	}
}

// ---------------------------------------------------------------------------
// Replay invariant walk: a deterministic pseudo-random op stream through
// production apply_event, checking the Quint `safe` invariants and the
// published characterization at every step (host.qnt lines 96-120).
@(private)
indep_next :: proc(rng: ^u64) -> u64 {
	rng^ = rng^ * 6364136223846793005 + 1442695040888963407
	return rng^ >> 33
}

@(test)
replay_invariant_walk :: proc(t: ^testing.T) {
	ops := [14]d.Op{.Begin, .Close, .Edit, .Seek, .Resize, .Authorize, .Discard, .Submit, .Success, .Failure, .Fault, .Quarantine, .Pending, .Drained}
	s := d.initial_state()
	rng: u64 = 0x9E3779B97F4A7C15
	// One forced happy episode first, so coverage does not depend on
	// the random stream reaching begin before close.
	_, _ = indep_step(t, &s, "begin", 1, 0, true)
	_, _ = indep_step(t, &s, "authorize", 1, 0, true)
	_, _ = indep_step(t, &s, "submit", 1, 0, true)
	_, _ = indep_step(t, &s, "success", 1, 0, true)
	_, forced_pub := indep_step(t, &s, "drained", 1, 0, true)
	testing.expect(t, forced_pub)
	pubs := 1
	testing.expect_value(t, s.creates, s.releases + (1 if d.active(s) else 0))
	for _ in 0 ..< 6000 {
		pre := s
		op := ops[int(indep_next(&rng) % 14)]
		serial_pick := int(indep_next(&rng) % 4)
		serial := pre.serial
		if serial_pick == 1 {serial = pre.serial - 1}
		if serial_pick == 2 {serial = pre.serial + 1}
		if serial_pick == 3 {serial = 999}
		mismatch := 0
		if indep_next(&rng) % 5 == 0 {mismatch = 1}
		good := indep_next(&rng) % 4 != 0
		acc, pub := d.apply_event(&s, op, serial, mismatch, good)
		is_global := op == .Begin || op == .Close || op == .Edit || op == .Seek || op == .Resize
		// Core accounting: one live attempt between create and release.
		testing.expect_value(t, s.creates, s.releases + (1 if d.active(s) else 0))
		testing.expect_value(t, acc, s != pre)
		testing.expect(t, s.releases >= pre.releases && s.releases - pre.releases <= 1)
		testing.expect(t, s.layout <= s.damage)
		testing.expect(t, s.saved_layout <= s.saved_damage)
		testing.expect(t, s.submitted >= pre.submitted)
		if s.releases > pre.releases {
			testing.expect_value(t, op, d.Op.Drained)
			testing.expect(t, pre.phase >= 4 && pre.phase <= 6)
			testing.expect_value(t, s.phase, 7)
			testing.expect(t, !pre.pinned)
		}
		if pub {
			pubs += 1
			testing.expect_value(t, op, d.Op.Drained)
			testing.expect_value(t, pre.phase, 5)
			testing.expect_value(t, pre.outcome, 5)
			testing.expect(t, pre.token && good && !pre.veto)
			testing.expect(t, d.fresh(pre) && d.fresh(s))
			testing.expect_value(t, s.phase, 7)
		}
		if op != .Begin && pre.veto {testing.expect(t, s.veto)}
		if pre.pinned {
			testing.expect(t, s.pinned)
			testing.expect_value(t, s.releases, pre.releases)
			testing.expect(t, !pub)
		}
		if s.pinned {
			testing.expect(t, s.veto && s.phase >= 4 && s.phase <= 6)
		}
		if pre.closing {
			testing.expect(t, s.closing)
			testing.expect_value(t, s.creates, pre.creates)
		}
		if pre.outcome != 0 && op != .Begin {
			testing.expect_value(t, s.outcome, pre.outcome)
		}
		if pre.phase == 3 {
			testing.expect(t, s.phase == 3 || s.phase == 5 || s.phase == 6)
		}
		if s.outcome == 4 {
			testing.expect_value(t, s.seq, s.submitted + 1)
			testing.expect(t, !s.token)
		}
		if s.phase == 3 || s.outcome >= 5 {
			testing.expect_value(t, s.seq, s.submitted)
			testing.expect(t, s.token || s.veto)
		}
		if op == .Pending || !acc {
			testing.expect(t, !pub)
		}
		if op == .Pending {
			testing.expect_value(t, s, pre)
		}
		if !is_global && (!d.active(pre) || serial != pre.serial || mismatch != 0) {
			testing.expect_value(t, s, pre)
			testing.expect(t, !pub)
		}
	}
	testing.expect(t, pubs <= s.releases)
	testing.expect(t, s.creates >= 1)
}

// ---------------------------------------------------------------------------
// Allocation failure at the host seam: the pure record/guard operations
// (retire, save_last, nil/zero guards) must make zero allocation attempts
// under a zero-budget allocator and still retire/save exactly once.
@(test)
allocation_failure_host_seam_pure_ops :: proc(t: ^testing.T) {
	h: Host
	h.has_ticket = true
	h.has_key = true
	h.ticket = {run = 9, slot = 1, inc = 5, seq = 7, active = true}
	h.key = indep_key()
	h.loan_serial = 42
	h.frozen_count = 2
	h.published_count = 2
	h.dec.phase = 5
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	retire_record(&h)
	save_last(&h, .Stale, true)
	err_close_nil := close(nil)
	err_close_zero := close(&h)
	err_service := service(nil)
	err_resize := drive_resize(nil)
	err_shutdown := drive_shutdown(nil)
	err_reconcile := reconcile_demand(nil)
	_, _, _, _, ok_visual := visual_snapshot(nil, 1)
	lf_zero := last_frame(&h)
	context.allocator = old
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
	testing.expect(t, !h.has_ticket && !h.has_key)
	testing.expect_value(t, h.ticket, re.Frame_Ticket{})
	testing.expect_value(t, h.key, d.Key{})
	testing.expect_value(t, h.frozen_count, 0)
	testing.expect_value(t, h.published_count, 0)
	testing.expect_value(t, h.loan_serial, 42)
	testing.expect_value(t, h.dec.phase, 5)
	testing.expect_value(t, h.last.phase, d.Phase.Succeeded)
	testing.expect_value(t, h.last.err, re.Error.Stale)
	testing.expect(t, h.last.publish && !h.last.has_ticket)
	testing.expect_value(t, err_close_nil, re.Error.None)
	testing.expect_value(t, err_close_zero, re.Error.None)
	testing.expect_value(t, err_service, re.Error.Invalid)
	testing.expect_value(t, err_resize, re.Error.Invalid)
	testing.expect_value(t, err_shutdown, re.Error.Invalid)
	testing.expect_value(t, err_reconcile, re.Error.Invalid)
	testing.expect(t, !ok_visual)
	testing.expect(t, !lf_zero.has_ticket && !lf_zero.publish && lf_zero.phase == .Idle)
}

// Ownership: last_frame hands out an independent copy, and the offscreen
// surface epoch refuses to wrap at max(u64) without changing state.
@(test)
ownership_last_frame_copy_and_drive_resize_overflow :: proc(t: ^testing.T) {
	panel := new(re.Panel)
	defer free(panel)
	h: Host
	h.self = &h
	h.panel = panel
	h.thread = int(sync.current_thread_id())
	h.dec.phase = 5
	h.has_ticket = true
	h.ticket = {run = 3, slot = 0, inc = 8, seq = 2, active = true}
	save_last(&h, .Stale, true)
	lf := last_frame(&h)
	lf.publish = false
	lf.has_ticket = false
	lf.err = .None
	lf.phase = .Idle
	testing.expect(t, h.last.publish && h.last.has_ticket)
	testing.expect_value(t, h.last.err, re.Error.Stale)
	testing.expect_value(t, h.last.phase, d.Phase.Succeeded)
	lf2 := last_frame(&h)
	testing.expect(t, lf2.publish && lf2.has_ticket && lf2.ticket == h.ticket)
	h.off_surface = max(u64) - 1
	testing.expect_value(t, drive_resize(&h), re.Error.None)
	testing.expect_value(t, h.off_surface, max(u64))
	testing.expect_value(t, drive_resize(&h), re.Error.Overflow)
	testing.expect_value(t, h.off_surface, max(u64))
}

// Replay: one hand-derived golden trace compared as whole State values
// after every step (all counters, saved counters and flags), including a
// freshness veto, a refused re-authorize, and a second episode whose seq
// restarts from the still-unsubmitted counter.
@(test)
replay_exact_full_state_trace :: proc(t: ^testing.T) {
	s := d.initial_state()
	testing.expect_value(t, s, d.State{layout = 1, damage = 1, surface = 1})
	acc, pub := indep_step(t, &s, "edit", 77, 9, false) // global op ignores key
	testing.expect(t, acc && !pub)
	testing.expect_value(t, s, d.State{layout = 2, damage = 2, surface = 1})
	acc, _ = indep_step(t, &s, "begin", 77, 9, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 2, damage = 2, surface = 1, saved_layout = 2, saved_damage = 2, saved_surface = 1, creates = 1})
	acc, _ = indep_step(t, &s, "resize", -1, 4, false)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 2, damage = 2, surface = 2, saved_layout = 2, saved_damage = 2, saved_surface = 1, creates = 1})
	acc, _ = indep_step(t, &s, "authorize", 1, 0, true) // stale surface: veto, stays Recording
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 2, damage = 2, surface = 2, saved_layout = 2, saved_damage = 2, saved_surface = 1, veto = true, creates = 1})
	pre := s
	acc, _ = indep_step(t, &s, "authorize", 1, 0, true) // vetoed: refused outright
	testing.expect(t, !acc)
	testing.expect_value(t, s, pre)
	acc, _ = indep_step(t, &s, "seek", 1, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 1, serial = 1, seq = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 2, saved_surface = 1, veto = true, creates = 1})
	acc, _ = indep_step(t, &s, "discard", 1, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 4, serial = 1, seq = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 2, saved_surface = 1, veto = true, creates = 1, outcome = 4})
	acc, pub = indep_step(t, &s, "drained", 1, 0, false)
	testing.expect(t, acc && !pub)
	testing.expect_value(t, s, d.State{phase = 7, serial = 1, seq = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 2, saved_surface = 1, veto = true, releases = 1, creates = 1, outcome = 4})
	pre = s
	acc, pub = indep_step(t, &s, "drained", 1, 0, true)
	testing.expect(t, !acc && !pub)
	testing.expect_value(t, s, pre)
	// Episode 1 never submitted, so episode 2 seq is again submitted+1 = 1.
	acc, _ = indep_step(t, &s, "begin", 999, 3, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 1, serial = 2, seq = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 3, saved_surface = 2, releases = 1, creates = 2})
	acc, _ = indep_step(t, &s, "authorize", 2, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 2, serial = 2, seq = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 3, saved_surface = 2, releases = 1, creates = 2})
	acc, _ = indep_step(t, &s, "submit", 2, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 3, serial = 2, seq = 1, submitted = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 3, saved_surface = 2, token = true, releases = 1, creates = 2})
	acc, _ = indep_step(t, &s, "failure", 2, 0, false) // stored token governs: no veto
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 6, serial = 2, seq = 1, submitted = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 3, saved_surface = 2, token = true, releases = 1, creates = 2, outcome = 6})
	acc, _ = indep_step(t, &s, "fault", 2, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 6, serial = 2, seq = 1, submitted = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 3, saved_surface = 2, veto = true, token = true, releases = 1, creates = 2, outcome = 6})
	acc, pub = indep_step(t, &s, "drained", 2, 0, true)
	testing.expect(t, acc && !pub)
	testing.expect_value(t, s, d.State{phase = 7, serial = 2, seq = 1, submitted = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 3, saved_surface = 2, veto = true, token = true, releases = 2, creates = 2, outcome = 6})
	acc, _ = indep_step(t, &s, "close", 0, 0, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 7, serial = 2, seq = 1, submitted = 1, layout = 2, damage = 3, surface = 2, saved_layout = 2, saved_damage = 3, saved_surface = 2, closing = true, veto = true, token = true, releases = 2, creates = 2, outcome = 6})
}

// ---------------------------------------------------------------------------
// Additional independent tests (second test-writing pass). Oracle values
// are derived from the literal table and the Lean conditions restated in
// indep_oracle_counts, never from the production count folds.

// Numerical: production count folds agree with the independent oracle
// fold over long deterministic pseudo-random streams (96 events, four
// streams per case) for ordinary, maximum-u64 and zero owners from
// Recording, Uncertain, Succeeded and Gone starts.
@(test)
numerical_count_oracle_fold_long_streams :: proc(t: ^testing.T) {
	maxk := d.Key{lifetime = max(u64), surface = max(u64), frame = max(u64), batch = max(u64), layout = max(u64), damage = max(u64), placements = max(u64)}
	owners := [4]d.Key{indep_key(), maxk, d.Key{}, indep_key()}
	starts := [4]int{1, 2, 5, 7}
	for ci in 0 ..< 4 {
		owner := owners[ci]
		start := starts[ci]
		for stream in 0 ..< 4 {
			rng: u64 = 0x243F6A8885A308D3 + u64(ci * 131 + stream * 17 + 1) * 0x9E3779B97F4A7C15
			events: [96]d.Key_Event
			observations: [96]d.Observation
			for i in 0 ..< 96 {
				pick := indep_next(&rng) % 3
				key := owner
				if pick == 1 {key = indep_flip(owner, int(indep_next(&rng) % 7))}
				if pick == 2 {key = maxk}
				events[i] = {key = key, fact = d.Fact(int(indep_next(&rng) % 6))}
				pick_o := indep_next(&rng) % 3
				key_o := owner
				if pick_o == 1 {key_o = indep_flip(owner, int(indep_next(&rng) % 7))}
				if pick_o == 2 {key_o = maxk}
				live_pick := indep_next(&rng) % 3
				live := owner
				if live_pick == 1 {live = indep_flip(owner, int(indep_next(&rng) % 7))}
				if live_pick == 2 {live = maxk}
				observations[i] = {
					key     = key_o,
					fact    = d.Fact(int(indep_next(&rng) % 6)),
					live    = live,
					token   = indep_next(&rng) % 4 != 0,
					pass_ok = indep_next(&rng) % 4 != 0,
					open_now = indep_next(&rng) % 4 != 0,
				}
			}
			want_rel, want_pub := indep_oracle_counts(owner, start, events[:], observations[:])
			testing.expect_value(t, d.count_releases(owner, d.Phase(start), events[:]), want_rel)
			testing.expect_value(t, d.count_publications(owner, d.Phase(start), observations[:]), want_pub)
			testing.expect(t, want_rel <= (0 if start == 7 else 1))
			testing.expect(t, want_pub <= (0 if start == 7 else 1))
		}
	}
}

// Counterexample search at depth four: every exact-key fact sequence of
// length 4 (6^4 per start phase, all eight starts) must match the oracle
// fold for both releases and publications, never release twice, and at
// least one sequence must release and publish (Succeeded then Drained).
@(test)
counterexample_length4_exact_key_counts :: proc(t: ^testing.T) {
	k := indep_key()
	facts := [6]d.Fact{.Authorize, .Abandon, .Submit, .Success, .Error, .Drained}
	saw_rel := false
	saw_pub := false
	for start in 0 ..< 8 {
		for a in 0 ..< 6 {
			for b in 0 ..< 6 {
				for c in 0 ..< 6 {
					for e in 0 ..< 6 {
						ev := [4]d.Key_Event{
							{key = k, fact = facts[a]},
							{key = k, fact = facts[b]},
							{key = k, fact = facts[c]},
							{key = k, fact = facts[e]},
						}
						obs := [4]d.Observation{
							{key = k, fact = facts[a], live = k, token = true, pass_ok = true, open_now = true},
							{key = k, fact = facts[b], live = k, token = true, pass_ok = true, open_now = true},
							{key = k, fact = facts[c], live = k, token = true, pass_ok = true, open_now = true},
							{key = k, fact = facts[e], live = k, token = true, pass_ok = true, open_now = true},
						}
						want_rel, want_pub := indep_oracle_counts(k, start, ev[:], obs[:])
						testing.expect_value(t, d.count_releases(k, d.Phase(start), ev[:]), want_rel)
						testing.expect_value(t, d.count_publications(k, d.Phase(start), obs[:]), want_pub)
						testing.expect(t, want_rel <= (0 if start == 7 else 1))
						testing.expect(t, want_pub <= 1)
						if want_rel > 0 {saw_rel = true}
						if want_pub > 0 {saw_pub = true}
					}
				}
			}
		}
	}
	testing.expect(t, saw_rel && saw_pub)
}

// Replay: a new begin after a vetoed, discarded, drained episode resets
// veto/token/outcome and the saved freshness counters (whole-State
// comparison), and seq restarts from the still-unsubmitted counter.
@(test)
replay_begin_resets_veto_outcome_and_freshness :: proc(t: ^testing.T) {
	s := d.initial_state()
	acc, _ := indep_step(t, &s, "begin", 1, 0, false)
	testing.expect(t, acc && s.veto && s.phase == 1 && s.outcome == 0)
	pre := s
	acc, _ = indep_step(t, &s, "authorize", 1, 0, true)
	testing.expect(t, !acc)
	testing.expect_value(t, s, pre)
	acc, _ = indep_step(t, &s, "discard", 1, 0, true)
	testing.expect(t, acc && s.phase == 4 && s.outcome == 4 && s.veto)
	acc_d, pub := indep_step(t, &s, "drained", 1, 0, false)
	testing.expect(t, acc_d && !pub && s.phase == 7 && s.releases == 1 && s.veto && s.outcome == 4)
	acc, _ = indep_step(t, &s, "begin", 55, 9, true)
	testing.expect(t, acc)
	testing.expect_value(t, s, d.State{phase = 1, serial = 2, seq = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	acc, _ = indep_step(t, &s, "authorize", 2, 0, true)
	testing.expect(t, acc && s.phase == 2 && !s.veto)
	acc, _ = indep_step(t, &s, "submit", 2, 0, false)
	testing.expect(t, acc && s.phase == 3 && s.submitted == 1 && !s.token && s.veto)
	acc, _ = indep_step(t, &s, "success", 2, 0, true)
	testing.expect(t, acc && s.phase == 5 && s.outcome == 5 && !s.token && s.veto)
	acc, pub = indep_step(t, &s, "drained", 2, 0, true)
	testing.expect(t, acc && !pub && s.releases == 2)
	testing.expect_value(t, s, d.State{phase = 7, serial = 2, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, releases = 2, creates = 2, outcome = 5})
}

// Allocation failure: op-name lookup (the replay wire decoding) and both
// count folds stay exact and make zero allocation attempts under a
// zero-budget failing allocator.
@(test)
allocation_failure_op_lookup_and_folds :: proc(t: ^testing.T) {
	fa := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa}
	names := [14]string{"begin", "close", "edit", "seek", "resize", "authorize", "discard", "submit", "success", "failure", "fault", "quarantine", "pending", "drained"}
	bad_ops := 0
	for i in 0 ..< 14 {
		op, ok := d.op_from_string(names[i])
		if !ok || int(op) != i {bad_ops += 1}
	}
	for bad in ([3]string{"", "Begin", "drained "}) {
		_, bad_ok := d.op_from_string(bad)
		if bad_ok {bad_ops += 1}
	}
	k := indep_key()
	events := [4]d.Key_Event{
		{key = k, fact = .Authorize},
		{key = k, fact = .Success},
		{key = k, fact = .Drained},
		{key = k, fact = .Drained},
	}
	obs := [2]d.Observation{
		{key = k, fact = .Success, live = k, token = true, pass_ok = true, open_now = true},
		{key = k, fact = .Drained, live = k, token = true, pass_ok = true, open_now = true},
	}
	n_rel := d.count_releases(k, .Recording, events[:])
	n_pub := d.count_publications(k, .Uncertain, obs[:])
	walk_rel, walk_releases, walk_creates, walk_pub := indep_alloc_walk()
	context.allocator = old
	testing.expect_value(t, bad_ops, 0)
	testing.expect_value(t, n_rel, 1)
	testing.expect_value(t, n_pub, 1)
	testing.expect_value(t, walk_rel, 1)
	testing.expect_value(t, walk_releases, 1)
	testing.expect_value(t, walk_creates, 1)
	testing.expect(t, walk_pub)
	testing.expect_value(t, fa.calls, 0)
	testing.expect_value(t, fa.remaining, 0)
}

// Ownership: closing a zero Host is a pure no-op returning None; no
// field is set, the decisions state stays the zero state, and repeated
// closes behave identically.
@(test)
ownership_zero_host_close_is_pure_noop :: proc(t: ^testing.T) {
	zz: Host
	testing.expect_value(t, close(&zz), re.Error.None)
	testing.expect(t, zz.self == nil && !zz.closed_ok && zz.panel == nil)
	testing.expect_value(t, zz.dec, d.State{})
	lf := last_frame(&zz)
	testing.expect(t, !lf.has_ticket && !lf.publish && lf.phase == .Idle && lf.err == .None)
	testing.expect_value(t, close(&zz), re.Error.None)
	testing.expect(t, zz.self == nil && !zz.closed_ok && zz.panel == nil)
}

// ---------------------------------------------------------------------------
// Additional independent tests (third test-writing pass). Oracles are
// restated from proofs/VideoHost.lean theorems and host.qnt applyEvent
// in this file, not from the production decisions implementation.

// Numerical: the full Lean `exclusive` theorem plus
// `recording_excludes_submission`, exhaustively over phases x facts.
@(test)
numerical_exclusive_and_committed_exhaustive :: proc(t: ^testing.T) {
	for pi in 0 ..< 8 {
		p := d.Phase(pi)
		p_committed := p == .Submitted || p == .Succeeded || p == .Failed || p == .Gone
		for fi in 0 ..< 6 {
			f := d.Fact(fi)
			adv := d.advance(p, f)
			adv_committed := adv == .Submitted || adv == .Succeeded || adv == .Failed || adv == .Gone
			if p_committed {
				testing.expect(t, adv_committed)
			}
			if p == .Discarded {
				testing.expect(t, adv == .Discarded || adv == .Gone)
			}
			if adv == .Succeeded {
				testing.expect(t, p == .Succeeded || ((p == .Uncertain || p == .Submitted) && f == .Success))
			}
			if p == .Recording {
				testing.expect(t, adv == .Recording || adv == .Uncertain || adv == .Discarded)
			}
			if p == .Idle {
				testing.expect_value(t, adv, d.Phase.Idle)
			}
		}
	}
}

// Numerical: a 300-step global-op stream (edit/seek/resize with junk
// callback keys) tracks exact counter arithmetic at every step, and a
// later begin saves the grown counters exactly.
@(test)
numerical_global_counter_streams_exact :: proc(t: ^testing.T) {
	s := d.initial_state()
	n_edit, n_seek, n_resize := 0, 0, 0
	for i in 0 ..< 300 {
		rem := i % 3
		if rem == 0 {
			acc_g, _ := indep_step(t, &s, "edit", 999, 9, false)
			testing.expect(t, acc_g)
			n_edit += 1
		} else if rem == 1 {
			acc_g, _ := indep_step(t, &s, "seek", 999, 9, false)
			testing.expect(t, acc_g)
			n_seek += 1
		} else {
			acc_g, _ := indep_step(t, &s, "resize", 999, 9, false)
			testing.expect(t, acc_g)
			n_resize += 1
		}
		testing.expect(t, s.layout <= s.damage)
		testing.expect_value(t, s.layout, 1 + n_edit)
		testing.expect_value(t, s.damage, 1 + n_edit + n_seek)
		testing.expect_value(t, s.surface, 1 + n_resize)
		testing.expect_value(t, s.saved_layout, 0)
		testing.expect_value(t, s.saved_damage, 0)
		testing.expect_value(t, s.saved_surface, 0)
		testing.expect_value(t, s.serial, 0)
	}
	testing.expect_value(t, n_edit, 100)
	testing.expect_value(t, n_seek, 100)
	testing.expect_value(t, n_resize, 100)
	testing.expect_value(t, s.layout, 101)
	testing.expect_value(t, s.damage, 201)
	testing.expect_value(t, s.surface, 101)
	acc_b, _ := indep_step(t, &s, "begin", 5, 5, true)
	testing.expect(t, acc_b)
	testing.expect_value(t, s.saved_layout, 101)
	testing.expect_value(t, s.saved_damage, 201)
	testing.expect_value(t, s.saved_surface, 101)
	testing.expect(t, d.fresh(s))
}

// Counterexample search at depth four with mixed keys: every length-4
// sequence over the 12-symbol alphabet (exact/stale key x fact) from
// every start phase matches the independent oracle folds for both
// releases and publications.
@(test)
counterexample_length4_mixed_keys_oracle_counts :: proc(t: ^testing.T) {
	k := indep_key()
	stale := indep_flip(k, 2)
	keys2 := [2]d.Key{k, stale}
	facts := [6]d.Fact{.Authorize, .Abandon, .Submit, .Success, .Error, .Drained}
	saw_rel := false
	saw_pub := false
	for start in 0 ..< 8 {
		for a in 0 ..< 12 {
			for b in 0 ..< 12 {
				for c in 0 ..< 12 {
					for e in 0 ..< 12 {
						syms := [4]int{a, b, c, e}
						ev: [4]d.Key_Event
						obs: [4]d.Observation
						for i in 0 ..< 4 {
							sym := syms[i]
							ev[i] = {key = keys2[sym / 6], fact = facts[sym % 6]}
							obs[i] = {key = keys2[sym / 6], fact = facts[sym % 6], live = k, token = true, pass_ok = true, open_now = true}
						}
						want_rel, want_pub := indep_oracle_counts(k, start, ev[:], obs[:])
						testing.expect_value(t, d.count_releases(k, d.Phase(start), ev[:]), want_rel)
						testing.expect_value(t, d.count_publications(k, d.Phase(start), obs[:]), want_pub)
						testing.expect(t, want_rel <= (0 if start == 7 else 1))
						testing.expect(t, want_pub <= (0 if start == 7 else 1))
						if want_rel > 0 {saw_rel = true}
						if want_pub > 0 {saw_pub = true}
					}
				}
			}
		}
	}
	testing.expect(t, saw_rel && saw_pub)
}

// Replay: the published biconditional (host.qnt `safe`, last clause)
// in both directions. A drained step with good=false releases but
// never publishes; over all 128 combinations of token/veto/closing/
// freshness/serial/mismatch/good from a Succeeded state, published
// holds exactly under the Quint conjunction, and a pinned attempt
// refuses drained with the state identical.
@(test)
replay_published_biconditional_and_bad_good_drain :: proc(t: ^testing.T) {
	{
		s := d.initial_state()
		_, _ = indep_step(t, &s, "begin", 1, 0, true)
		_, _ = indep_step(t, &s, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s, "success", 1, 0, true)
		testing.expect(t, s.phase == 5 && s.token && !s.veto)
		acc_d, pub_d := indep_step(t, &s, "drained", 1, 0, false)
		testing.expect(t, acc_d && !pub_d)
		testing.expect_value(t, s.phase, 7)
		testing.expect_value(t, s.releases, 1)
		testing.expect(t, s.token && s.veto && s.outcome == 5)
	}
	for mask in 0 ..< 128 {
		tok_m := mask & 1 == 1
		veto_m := mask & 2 == 2
		closing_m := mask & 4 == 4
		fresh_m := mask & 8 == 8
		serial_ok := mask & 16 == 16
		mismatch_ok := mask & 32 == 32
		good_m := mask & 64 == 64
		st_m := d.State{phase = 5, serial = 7, seq = 3, submitted = 3, layout = 2, damage = 2, surface = 2, saved_layout = 2, saved_damage = 2, saved_surface = 2, closing = closing_m, veto = veto_m, token = tok_m, creates = 1, outcome = 5}
		if !fresh_m {st_m.damage = 3}
		serial_m := 7
		if !serial_ok {serial_m = 8}
		mismatch_m := 0
		if !mismatch_ok {mismatch_m = 1}
		want_pub_m := serial_ok && mismatch_ok && tok_m && good_m && !veto_m && !closing_m && fresh_m
		want_rel_m := serial_ok && mismatch_ok
		acc_m, pub_m := d.apply_event(&st_m, d.Op.Drained, serial_m, mismatch_m, good_m)
		testing.expect_value(t, pub_m, want_pub_m)
		testing.expect_value(t, acc_m, want_rel_m)
		testing.expect_value(t, st_m.releases, 1 if want_rel_m else 0)
		testing.expect_value(t, st_m.phase, 7 if want_rel_m else 5)
		testing.expect(t, st_m.veto == (veto_m || (want_rel_m && !good_m)))
	}
	for mask2 in 0 ..< 4 {
		tok_p := mask2 & 1 == 1
		good_p := mask2 & 2 == 2
		st_p := d.State{phase = 5, serial = 7, seq = 3, submitted = 3, layout = 2, damage = 2, surface = 2, saved_layout = 2, saved_damage = 2, saved_surface = 2, pinned = true, token = tok_p, creates = 1, outcome = 5}
		pre_p := st_p
		acc_p, pub_p := d.apply_event(&st_p, d.Op.Drained, 7, 0, good_p)
		testing.expect(t, !acc_p && !pub_p)
		testing.expect_value(t, st_p, pre_p)
	}
}

// Independent oracle for the Quint protocol: host.qnt applyEvent
// (lines 27-55) restated here in the test, so the differential walk
// below compares production apply_event against the contract text
// rather than against itself.
@(private)
indep_oracle_apply :: proc(s: d.State, op: d.Op, serial, mismatch: int, good: bool) -> d.State {
	n := s
	act_o := s.phase > 0 && s.phase < 7
	fresh_o := !s.closing && s.layout == s.saved_layout && s.damage == s.saved_damage && s.surface == s.saved_surface
	if op == .Begin && !act_o && !s.closing {
		n.serial = s.serial + 1
		n.seq = s.submitted + 1
		n.phase = 1
		n.creates = s.creates + 1
		n.saved_layout = s.layout
		n.saved_damage = s.damage
		n.saved_surface = s.surface
		n.veto = !good
		n.token = false
		n.outcome = 0
		return n
	} else if op == .Close {
		n.closing = true
		return n
	} else if op == .Edit && !s.closing {
		n.layout = s.layout + 1
		n.damage = s.damage + 1
		return n
	} else if op == .Seek && !s.closing {
		n.damage = s.damage + 1
		return n
	} else if op == .Resize && !s.closing {
		n.surface = s.surface + 1
		return n
	} else if !act_o || serial != s.serial || mismatch != 0 {
		return s
	} else if op == .Authorize && s.phase == 1 && !s.veto {
		if good && fresh_o {
			n.phase = 2
		} else {
			n.veto = true
		}
		return n
	} else if op == .Discard && (s.phase == 1 || s.phase == 2) {
		n.phase = 4
		n.outcome = 4
		return n
	} else if op == .Submit && s.phase == 2 {
		n.phase = 3
		n.submitted = s.seq
		n.token = good
		n.veto = s.veto || !good
		return n
	} else if (op == .Success || op == .Failure) && (s.phase == 2 || s.phase == 3) {
		transferred_o := good
		if s.phase == 3 {transferred_o = s.token}
		terminal_o := 5
		if op == .Failure {terminal_o = 6}
		n.phase = terminal_o
		n.submitted = s.seq
		n.token = transferred_o
		n.veto = s.veto || !transferred_o
		n.outcome = terminal_o
		return n
	} else if op == .Fault && s.phase >= 2 {
		n.veto = true
		return n
	} else if op == .Quarantine && s.phase >= 4 {
		n.pinned = true
		n.veto = true
		return n
	} else if op == .Drained && s.phase >= 4 && !s.pinned {
		n.phase = 7
		n.releases = s.releases + 1
		n.veto = s.veto || !good
		return n
	}
	return s
}

@(private)
indep_oracle_step_both :: proc(t: ^testing.T, s: ^d.State, op: d.Op, serial, mismatch: int, good: bool) -> (bool, bool) {
	pre_w := s^
	next_w := indep_oracle_apply(pre_w, op, serial, mismatch, good)
	acc_w, pub_w := d.apply_event(s, op, serial, mismatch, good)
	testing.expect_value(t, s^, next_w)
	testing.expect_value(t, acc_w, next_w != pre_w)
	fresh_w := !next_w.closing && next_w.layout == next_w.saved_layout && next_w.damage == next_w.saved_damage && next_w.surface == next_w.saved_surface
	want_pub_w := next_w.releases > pre_w.releases && next_w.outcome == 5 && next_w.token && !next_w.veto && fresh_w
	testing.expect_value(t, pub_w, want_pub_w)
	return acc_w, pub_w
}

// Replay: exact-State differential walk. A deterministic 3000-step
// stream (all 14 ops, perturbed serials/mismatches/good flags) must
// match the Quint-text oracle state, accepted and published after
// every single step, refusals included.
@(test)
replay_exact_state_differential_walk :: proc(t: ^testing.T) {
	ops_w := [14]d.Op{.Begin, .Close, .Edit, .Seek, .Resize, .Authorize, .Discard, .Submit, .Success, .Failure, .Fault, .Quarantine, .Pending, .Drained}
	s_w := d.initial_state()
	_, pub_w := indep_oracle_step_both(t, &s_w, .Begin, 1, 0, true)
	testing.expect(t, !pub_w)
	_, _ = indep_oracle_step_both(t, &s_w, .Authorize, 1, 0, true)
	_, _ = indep_oracle_step_both(t, &s_w, .Submit, 1, 0, true)
	_, _ = indep_oracle_step_both(t, &s_w, .Success, 1, 0, true)
	_, pub_w2 := indep_oracle_step_both(t, &s_w, .Drained, 1, 0, true)
	testing.expect(t, pub_w2)
	pubs_w := 1
	rng_w: u64 = 0xA0761D6478BD642F
	for _ in 0 ..< 3000 {
		pre_w := s_w
		op_w := ops_w[int(indep_next(&rng_w) % 14)]
		serial_pick_w := int(indep_next(&rng_w) % 4)
		serial_w := pre_w.serial
		if serial_pick_w == 1 {serial_w = pre_w.serial - 1}
		if serial_pick_w == 2 {serial_w = pre_w.serial + 1}
		if serial_pick_w == 3 {serial_w = 999}
		mismatch_w := 0
		if indep_next(&rng_w) % 5 == 0 {mismatch_w = 1}
		good_w := indep_next(&rng_w) % 4 != 0
		_, pub_step_w := indep_oracle_step_both(t, &s_w, op_w, serial_w, mismatch_w, good_w)
		if pub_step_w {pubs_w += 1}
	}
	testing.expect(t, pubs_w >= 1)
	testing.expect(t, pubs_w <= s_w.releases)
}

// Allocation failure at the remaining host-seam guards not covered by
// allocation_failure_host_seam_pure_ops: attach/client/outcome/
// progress refuse nil and zero hosts before any allocation attempt.
@(test)
allocation_failure_attach_client_and_outcome_guards :: proc(t: ^testing.T) {
	panel_a := new(re.Panel)
	defer free(panel_a)
	z_a: Host
	fa_a := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	failing_a := runtime.Allocator{indep_fail_allocator_proc, &fa_a}
	old_a := context.allocator
	context.allocator = failing_a
	err_nil_host := attach(nil, panel_a, failing_a)
	err_nil_panel := attach(&z_a, nil, failing_a)
	err_empty_alloc := attach(&z_a, panel_a, runtime.Allocator{})
	_, err_client_nil := client(nil, re.Client{})
	_, err_client_zero := client(&z_a, re.Client{})
	outcome_a := outcome(nil)
	progress_a := progress(nil)
	context.allocator = old_a
	testing.expect_value(t, err_nil_host, re.Error.Invalid)
	testing.expect_value(t, err_nil_panel, re.Error.Invalid)
	testing.expect_value(t, err_empty_alloc, re.Error.Invalid)
	testing.expect_value(t, err_client_nil, re.Error.Invalid)
	testing.expect_value(t, err_client_zero, re.Error.Invalid)
	want_status_a := re.Window_Outcome{}.status
	if re.on_main_thread() {
		want_status_a = .Invalid
	} else {
		want_status_a = .Wrong_Thread
	}
	testing.expect_value(t, outcome_a.status, want_status_a)
	testing.expect_value(t, progress_a.status, want_status_a)
	testing.expect_value(t, fa_a.calls, 0)
	testing.expect_value(t, fa_a.remaining, 0)
	testing.expect(t, z_a.self == nil && z_a.panel == nil)
}

// Ownership: two occupied hosts are independent. Retiring and
// re-saving one never touches the other's ticket, key, counts,
// decisions state or last-frame record.
@(test)
ownership_two_hosts_retire_independent :: proc(t: ^testing.T) {
	h1_o: Host
	h2_o: Host
	h1_o.has_ticket = true
	h1_o.has_key = true
	h1_o.ticket = {run = 9, slot = 1, inc = 5, seq = 7, active = true}
	h1_o.key = indep_key()
	h1_o.loan_serial = 42
	h1_o.frozen_count = 2
	h1_o.published_count = 2
	h1_o.dec.phase = 5
	h2_o.has_ticket = true
	h2_o.has_key = true
	h2_o.ticket = {run = 4, slot = 0, inc = 2, seq = 3, active = true}
	h2_o.key = indep_flip(indep_key(), 4)
	h2_o.loan_serial = 43
	h2_o.frozen_count = 1
	h2_o.published_count = 1
	h2_o.dec.phase = 6
	h2_o.dec.serial = 8
	save_last(&h2_o, .Overflow, false)
	testing.expect_value(t, h2_o.last.phase, d.Phase.Failed)
	retire_record(&h1_o)
	testing.expect(t, !h1_o.has_ticket && !h1_o.has_key)
	testing.expect_value(t, h1_o.ticket, re.Frame_Ticket{})
	testing.expect_value(t, h1_o.key, d.Key{})
	testing.expect_value(t, h1_o.frozen_count, 0)
	testing.expect_value(t, h1_o.published_count, 0)
	testing.expect_value(t, h1_o.loan_serial, 42)
	testing.expect_value(t, h1_o.dec.phase, 5)
	testing.expect(t, h2_o.has_ticket && h2_o.has_key)
	testing.expect_value(t, h2_o.ticket, re.Frame_Ticket{run = 4, slot = 0, inc = 2, seq = 3, active = true})
	testing.expect_value(t, h2_o.key, indep_flip(indep_key(), 4))
	testing.expect_value(t, h2_o.frozen_count, 1)
	testing.expect_value(t, h2_o.published_count, 1)
	testing.expect_value(t, h2_o.loan_serial, 43)
	testing.expect_value(t, h2_o.dec.phase, 6)
	testing.expect_value(t, h2_o.last.phase, d.Phase.Failed)
	testing.expect_value(t, h2_o.last.err, re.Error.Overflow)
	testing.expect(t, h2_o.last.has_ticket && !h2_o.last.publish)
	save_last(&h1_o, .None, true)
	testing.expect(t, !h1_o.last.has_ticket && h1_o.last.publish)
	testing.expect_value(t, h1_o.last.phase, d.Phase.Succeeded)
	testing.expect_value(t, h2_o.last.phase, d.Phase.Failed)
	testing.expect_value(t, h2_o.last.err, re.Error.Overflow)
	testing.expect(t, h2_o.last.has_ticket && !h2_o.last.publish)
}

// ---------------------------------------------------------------------------
// Additional independent tests (fourth test-writing pass): regression for
// the retry-4 verify failure in lean_vectors_and_counts. The Lean
// `publications` fold advances the phase by `step` on the supplied key
// alone, so a Drained whose live authority is stale still retires the
// attempt (Succeeded -> Gone) without publishing, and no later exact
// Drained can publish it. A stale supplied key, by contrast, never
// advances the phase, so a later exact Drained publishes exactly once.
// Oracles below are the literal expectations plus indep_oracle_counts,
// restated from proofs/VideoHost.lean, not from production.

// Numerical regression: the exact retry-4 trace and its complement,
// for every single-field stale key.
@(test)
regression_retry4_stale_live_drain_consumes_release :: proc(t: ^testing.T) {
	k_r4 := indep_key()
	for field_r4 in 0 ..< 7 {
		stale_r4 := indep_flip(k_r4, field_r4)
		// Single step: exact supplied releases Succeeded -> Gone even
		// when live authority is stale; publication requires live too.
		testing.expect(t, d.releases(k_r4, k_r4, .Succeeded, .Drained))
		testing.expect_value(t, d.step(k_r4, k_r4, .Succeeded, .Drained), d.Phase.Gone)
		testing.expect(t, !d.publish(k_r4, k_r4, stale_r4, .Succeeded, .Drained, true, true, true))
		testing.expect(t, d.publish(k_r4, k_r4, k_r4, .Succeeded, .Drained, true, true, true))
		// Trace A (the failed case): Success, Drained with stale live,
		// Drained exact. The stale-live drain consumes the release.
		obs_a_r4 := [3]d.Observation{
			{key = k_r4, fact = .Success, live = k_r4, token = true, pass_ok = true, open_now = true},
			{key = k_r4, fact = .Drained, live = stale_r4, token = true, pass_ok = true, open_now = true},
			{key = k_r4, fact = .Drained, live = k_r4, token = true, pass_ok = true, open_now = true},
		}
		ev_a_r4 := [3]d.Key_Event{
			{key = k_r4, fact = .Success},
			{key = k_r4, fact = .Drained},
			{key = k_r4, fact = .Drained},
		}
		want_rel_a_r4, want_pub_a_r4 := indep_oracle_counts(k_r4, 2, ev_a_r4[:], obs_a_r4[:])
		testing.expect_value(t, want_rel_a_r4, 1)
		testing.expect_value(t, want_pub_a_r4, 0)
		testing.expect_value(t, d.count_publications(k_r4, .Uncertain, obs_a_r4[:]), 0)
		testing.expect_value(t, d.count_releases(k_r4, .Uncertain, ev_a_r4[:]), 1)
		// Trace B (complement): the middle Drained has a stale supplied
		// key, so the phase stays Succeeded and the later exact Drained
		// publishes exactly once; a further exact Drained cannot.
		obs_b_r4 := [4]d.Observation{
			{key = k_r4, fact = .Success, live = k_r4, token = true, pass_ok = true, open_now = true},
			{key = stale_r4, fact = .Drained, live = k_r4, token = true, pass_ok = true, open_now = true},
			{key = k_r4, fact = .Drained, live = k_r4, token = true, pass_ok = true, open_now = true},
			{key = k_r4, fact = .Drained, live = k_r4, token = true, pass_ok = true, open_now = true},
		}
		ev_b_r4 := [4]d.Key_Event{
			{key = k_r4, fact = .Success},
			{key = stale_r4, fact = .Drained},
			{key = k_r4, fact = .Drained},
			{key = k_r4, fact = .Drained},
		}
		want_rel_b_r4, want_pub_b_r4 := indep_oracle_counts(k_r4, 2, ev_b_r4[:], obs_b_r4[:])
		testing.expect_value(t, want_rel_b_r4, 1)
		testing.expect_value(t, want_pub_b_r4, 1)
		testing.expect_value(t, d.count_publications(k_r4, .Uncertain, obs_b_r4[:]), 1)
		testing.expect_value(t, d.count_releases(k_r4, .Uncertain, ev_b_r4[:]), 1)
	}
	// Directly from Succeeded: stale-live Drained first still consumes.
	k2_r4 := indep_key()
	stale2_r4 := indep_flip(k2_r4, 6)
	obs_c_r4 := [2]d.Observation{
		{key = k2_r4, fact = .Drained, live = stale2_r4, token = true, pass_ok = true, open_now = true},
		{key = k2_r4, fact = .Drained, live = k2_r4, token = true, pass_ok = true, open_now = true},
	}
	testing.expect_value(t, d.count_publications(k2_r4, .Succeeded, obs_c_r4[:]), 0)
	testing.expect_value(t, d.step(k2_r4, k2_r4, .Gone, .Drained), d.Phase.Gone)
	testing.expect(t, !d.publish(k2_r4, k2_r4, k2_r4, .Gone, .Drained, true, true, true))
}

// Counterexample search: traces A/B above from every start phase and
// every stale field must match the independent oracle fold, with the
// literal Uncertain/Succeeded outcomes pinned.
@(test)
counterexample_stale_live_vs_supplied_exhaustive :: proc(t: ^testing.T) {
	k_x4 := indep_key()
	saw_pub_b_x4 := false
	saw_pub_a_x4 := false
	for start_x4 in 0 ..< 8 {
		for field_x4 in 0 ..< 7 {
			stale_x4 := indep_flip(k_x4, field_x4)
			ev_a_x4: [3]d.Key_Event
			obs_a_x4: [3]d.Observation
			ev_a_x4[0] = {key = k_x4, fact = .Success}
			ev_a_x4[1] = {key = k_x4, fact = .Drained}
			ev_a_x4[2] = {key = k_x4, fact = .Drained}
			obs_a_x4[0] = {key = k_x4, fact = .Success, live = k_x4, token = true, pass_ok = true, open_now = true}
			obs_a_x4[1] = {key = k_x4, fact = .Drained, live = stale_x4, token = true, pass_ok = true, open_now = true}
			obs_a_x4[2] = {key = k_x4, fact = .Drained, live = k_x4, token = true, pass_ok = true, open_now = true}
			ev_b_x4: [3]d.Key_Event
			obs_b_x4: [3]d.Observation
			ev_b_x4[0] = {key = k_x4, fact = .Success}
			ev_b_x4[1] = {key = stale_x4, fact = .Drained}
			ev_b_x4[2] = {key = k_x4, fact = .Drained}
			obs_b_x4[0] = {key = k_x4, fact = .Success, live = k_x4, token = true, pass_ok = true, open_now = true}
			obs_b_x4[1] = {key = stale_x4, fact = .Drained, live = k_x4, token = true, pass_ok = true, open_now = true}
			obs_b_x4[2] = {key = k_x4, fact = .Drained, live = k_x4, token = true, pass_ok = true, open_now = true}
			want_rel_a_x4, want_pub_a_x4 := indep_oracle_counts(k_x4, start_x4, ev_a_x4[:], obs_a_x4[:])
			want_rel_b_x4, want_pub_b_x4 := indep_oracle_counts(k_x4, start_x4, ev_b_x4[:], obs_b_x4[:])
			testing.expect_value(t, d.count_releases(k_x4, d.Phase(start_x4), ev_a_x4[:]), want_rel_a_x4)
			testing.expect_value(t, d.count_publications(k_x4, d.Phase(start_x4), obs_a_x4[:]), want_pub_a_x4)
			testing.expect_value(t, d.count_releases(k_x4, d.Phase(start_x4), ev_b_x4[:]), want_rel_b_x4)
			testing.expect_value(t, d.count_publications(k_x4, d.Phase(start_x4), obs_b_x4[:]), want_pub_b_x4)
			testing.expect(t, want_rel_a_x4 <= (0 if start_x4 == 7 else 1))
			testing.expect(t, want_pub_a_x4 <= (0 if start_x4 == 7 else 1))
			testing.expect(t, want_rel_b_x4 <= (0 if start_x4 == 7 else 1))
			testing.expect(t, want_pub_b_x4 <= (0 if start_x4 == 7 else 1))
			if start_x4 == 2 || start_x4 == 5 {
				testing.expect_value(t, want_pub_a_x4, 0)
				testing.expect_value(t, want_pub_b_x4, 1)
			}
			if want_pub_a_x4 > 0 {saw_pub_a_x4 = true}
			if want_pub_b_x4 > 0 {saw_pub_b_x4 = true}
		}
	}
	testing.expect(t, saw_pub_b_x4)
	testing.expect(t, !saw_pub_a_x4)
}

// Allocation failure: the retry-4 traces stay exact (0 and 1) and make
// zero allocation attempts under a zero-budget failing allocator.
@(test)
allocation_failure_retry4_traces_pure :: proc(t: ^testing.T) {
	k_f4 := indep_key()
	stale_f4 := indep_flip(k_f4, 6)
	fa_f4 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_f4 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_f4}
	obs_a_f4 := [3]d.Observation{
		{key = k_f4, fact = .Success, live = k_f4, token = true, pass_ok = true, open_now = true},
		{key = k_f4, fact = .Drained, live = stale_f4, token = true, pass_ok = true, open_now = true},
		{key = k_f4, fact = .Drained, live = k_f4, token = true, pass_ok = true, open_now = true},
	}
	ev_a_f4 := [3]d.Key_Event{
		{key = k_f4, fact = .Success},
		{key = k_f4, fact = .Drained},
		{key = k_f4, fact = .Drained},
	}
	obs_b_f4 := [3]d.Observation{
		{key = k_f4, fact = .Success, live = k_f4, token = true, pass_ok = true, open_now = true},
		{key = stale_f4, fact = .Drained, live = k_f4, token = true, pass_ok = true, open_now = true},
		{key = k_f4, fact = .Drained, live = k_f4, token = true, pass_ok = true, open_now = true},
	}
	pub_a_f4 := d.count_publications(k_f4, .Uncertain, obs_a_f4[:])
	rel_a_f4 := d.count_releases(k_f4, .Uncertain, ev_a_f4[:])
	pub_b_f4 := d.count_publications(k_f4, .Uncertain, obs_b_f4[:])
	context.allocator = old_f4
	testing.expect_value(t, pub_a_f4, 0)
	testing.expect_value(t, rel_a_f4, 1)
	testing.expect_value(t, pub_b_f4, 1)
	testing.expect_value(t, fa_f4.calls, 0)
	testing.expect_value(t, fa_f4.remaining, 0)
}

// Replay/ownership at the Quint protocol level: a drained refused for
// a stale serial or nonzero mismatch is state-identical and does not
// consume the release, so a later exact drained still publishes. This
// is the protocol-level counterpart of the stale-supplied trace; the
// stale-live Lean trace above differs because its supplied key is exact.
@(test)
replay_stale_serial_drain_refused_then_exact_publishes :: proc(t: ^testing.T) {
	s_p4 := d.initial_state()
	_, _ = indep_step(t, &s_p4, "begin", 1, 0, true)
	_, _ = indep_step(t, &s_p4, "authorize", 1, 0, true)
	_, _ = indep_step(t, &s_p4, "submit", 1, 0, true)
	_, _ = indep_step(t, &s_p4, "success", 1, 0, true)
	testing.expect_value(t, s_p4.phase, 5)
	pre_p4 := s_p4
	acc_p4, pub_p4 := indep_step(t, &s_p4, "drained", 2, 0, true)
	testing.expect(t, !acc_p4 && !pub_p4)
	testing.expect_value(t, s_p4, pre_p4)
	testing.expect_value(t, s_p4.releases, 0)
	acc_p4b, pub_p4b := indep_step(t, &s_p4, "drained", 1, 1, true)
	testing.expect(t, !acc_p4b && !pub_p4b)
	testing.expect_value(t, s_p4, pre_p4)
	testing.expect_value(t, s_p4.releases, 0)
	acc_p4c, pub_p4c := indep_step(t, &s_p4, "drained", 1, 0, true)
	testing.expect(t, acc_p4c && pub_p4c)
	testing.expect_value(t, s_p4.releases, 1)
	testing.expect_value(t, s_p4.phase, 7)
}

// ---------------------------------------------------------------------------
// Additional independent tests (fifth test-writing pass, after the
// retry-5 verify failure of the offscreen consumer: a seek issued
// before the scroll clip was configured was needed to re-present a
// frame after the resident had been revoked and re-admitted). The
// protocol-level analogue pinned below is ordering: global counter
// movement before `begin` is saved by `begin` and does not block
// publication, while the same movement after `begin` vetoes the
// episode. Oracles are literal states derived from host.qnt
// applyEvent, not from production.

// Numerical: every nonempty subset of flipped Key fields (127 stale
// masks) is stale for every phase x fact pair, as supplied and as
// live authority; only the exact twin releases/publishes.
@(test)
numerical_multi_field_stale_masks_never_release_or_publish :: proc(t: ^testing.T) {
	k_m5 := indep_key()
	phases_m5 := [8]d.Phase{.Idle, .Recording, .Uncertain, .Submitted, .Discarded, .Succeeded, .Failed, .Gone}
	facts_m5 := [6]d.Fact{.Authorize, .Abandon, .Submit, .Success, .Error, .Drained}
	for mask_m5 in 1 ..< 128 {
		stale_m5 := k_m5
		for field_m5 in 0 ..< 7 {
			if mask_m5 & (1 << uint(field_m5)) != 0 {
				stale_m5 = indep_flip(stale_m5, field_m5)
			}
		}
		testing.expect(t, stale_m5 != k_m5)
		for p_m5 in phases_m5 {
			for f_m5 in facts_m5 {
				testing.expect_value(t, d.step(k_m5, stale_m5, p_m5, f_m5), p_m5)
				testing.expect(t, !d.releases(k_m5, stale_m5, p_m5, f_m5))
				testing.expect(t, !d.publish(k_m5, stale_m5, k_m5, p_m5, f_m5, true, true, true))
				testing.expect(t, !d.publish(k_m5, k_m5, stale_m5, p_m5, f_m5, true, true, true))
			}
		}
	}
	maxk_m5 := d.Key{lifetime = max(u64), surface = max(u64), frame = max(u64), batch = max(u64), layout = max(u64), damage = max(u64), placements = max(u64)}
	testing.expect(t, d.publish(maxk_m5, maxk_m5, maxk_m5, .Succeeded, .Drained, true, true, true))
	testing.expect_value(t, d.step(maxk_m5, maxk_m5, .Succeeded, .Drained), d.Phase.Gone)
}

// Numerical: 37 consecutive episodes on one machine (publishing,
// failing and discarded kinds in rotation) end in one exact literal
// State: serial/creates/releases are exactly the episode count,
// submitted counts only submitted episodes, and seq follows it.
@(test)
numerical_many_episodes_exact_final_state :: proc(t: ^testing.T) {
	s_e5 := d.initial_state()
	want_submitted_e5 := 0
	want_pubs_e5 := 0
	for ep_e5 in 0 ..< 37 {
		kind_e5 := ep_e5 % 3
		acc_e5, _ := indep_step(t, &s_e5, "begin", 999, 9, true)
		testing.expect(t, acc_e5)
		testing.expect_value(t, s_e5.serial, ep_e5 + 1)
		testing.expect_value(t, s_e5.seq, want_submitted_e5 + 1)
		testing.expect_value(t, s_e5.phase, 1)
		testing.expect(t, !s_e5.veto && !s_e5.token && s_e5.outcome == 0)
		if kind_e5 == 2 {
			accd_e5, _ := indep_step(t, &s_e5, "discard", ep_e5 + 1, 0, true)
			testing.expect(t, accd_e5 && s_e5.phase == 4 && s_e5.outcome == 4)
			accdr_e5, pubdr_e5 := indep_step(t, &s_e5, "drained", ep_e5 + 1, 0, false)
			testing.expect(t, accdr_e5 && !pubdr_e5 && s_e5.veto)
		} else {
			acca_e5, _ := indep_step(t, &s_e5, "authorize", ep_e5 + 1, 0, true)
			testing.expect(t, acca_e5 && s_e5.phase == 2)
			accs_e5, _ := indep_step(t, &s_e5, "submit", ep_e5 + 1, 0, true)
			want_submitted_e5 += 1
			testing.expect(t, accs_e5 && s_e5.phase == 3 && s_e5.submitted == want_submitted_e5 && s_e5.token)
			if kind_e5 == 0 {
				_, _ = indep_step(t, &s_e5, "success", ep_e5 + 1, 0, true)
				_, pub_e5 := indep_step(t, &s_e5, "drained", ep_e5 + 1, 0, true)
				testing.expect(t, pub_e5)
				want_pubs_e5 += 1
			} else {
				_, _ = indep_step(t, &s_e5, "failure", ep_e5 + 1, 0, true)
				_, pub_e5b := indep_step(t, &s_e5, "drained", ep_e5 + 1, 0, true)
				testing.expect(t, !pub_e5b && s_e5.outcome == 6)
			}
		}
		testing.expect_value(t, s_e5.phase, 7)
		testing.expect_value(t, s_e5.creates, ep_e5 + 1)
		testing.expect_value(t, s_e5.releases, ep_e5 + 1)
		testing.expect_value(t, s_e5.submitted, want_submitted_e5)
	}
	testing.expect_value(t, want_pubs_e5, 13)
	testing.expect_value(t, want_submitted_e5, 25)
	testing.expect_value(t, s_e5, d.State{phase = 7, serial = 37, seq = 25, submitted = 25, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 37, creates = 37, outcome = 5})
}

// Counterexample search at depth five over a restricted alphabet
// (exact/stale key x authorize/abandon/success/drained): every
// length-5 sequence from every start phase matches the independent
// oracle folds and never releases or publishes twice.
@(test)
counterexample_length5_restricted_alphabet_oracle_counts :: proc(t: ^testing.T) {
	k_c5 := indep_key()
	stale_c5 := indep_flip(k_c5, 1)
	keys_c5 := [2]d.Key{k_c5, stale_c5}
	facts_c5 := [4]d.Fact{.Authorize, .Abandon, .Success, .Drained}
	saw_rel_c5 := false
	saw_pub_c5 := false
	for start_c5 in 0 ..< 8 {
		for a_c5 in 0 ..< 8 {
			for b_c5 in 0 ..< 8 {
				for c_c5 in 0 ..< 8 {
					for d_c5 in 0 ..< 8 {
						for e_c5 in 0 ..< 8 {
							syms_c5 := [5]int{a_c5, b_c5, c_c5, d_c5, e_c5}
							ev_c5: [5]d.Key_Event
							obs_c5: [5]d.Observation
							for i_c5 in 0 ..< 5 {
								sym_c5 := syms_c5[i_c5]
								ev_c5[i_c5] = {key = keys_c5[sym_c5 / 4], fact = facts_c5[sym_c5 % 4]}
								obs_c5[i_c5] = {key = keys_c5[sym_c5 / 4], fact = facts_c5[sym_c5 % 4], live = k_c5, token = true, pass_ok = true, open_now = true}
							}
							want_rel_c5, want_pub_c5 := indep_oracle_counts(k_c5, start_c5, ev_c5[:], obs_c5[:])
							testing.expect_value(t, d.count_releases(k_c5, d.Phase(start_c5), ev_c5[:]), want_rel_c5)
							testing.expect_value(t, d.count_publications(k_c5, d.Phase(start_c5), obs_c5[:]), want_pub_c5)
							testing.expect(t, want_rel_c5 <= (0 if start_c5 == 7 else 1))
							testing.expect(t, want_pub_c5 <= (0 if start_c5 == 7 else 1))
							if want_rel_c5 > 0 {saw_rel_c5 = true}
							if want_pub_c5 > 0 {saw_pub_c5 = true}
						}
					}
				}
			}
		}
	}
	testing.expect(t, saw_rel_c5 && saw_pub_c5)
}

// Allocation failure: twelve publishing episodes plus a 3000-step
// differential stream against the Quint-text oracle run under a
// zero-budget failing allocator with zero allocation attempts and
// zero oracle mismatches (mismatches are counted, not asserted, so
// no testing call runs inside the failing allocator context).
@(test)
allocation_failure_multi_episode_and_differential_pure :: proc(t: ^testing.T) {
	fa_p5 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p5 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p5}
	s_p5 := d.initial_state()
	pubs_p5 := 0
	for _ in 0 ..< 12 {
		_, _ = d.apply_event(&s_p5, .Begin, 999, 9, true)
		_, _ = d.apply_event(&s_p5, .Authorize, s_p5.serial, 0, true)
		_, _ = d.apply_event(&s_p5, .Submit, s_p5.serial, 0, true)
		_, _ = d.apply_event(&s_p5, .Success, s_p5.serial, 0, true)
		_, pub_p5 := d.apply_event(&s_p5, .Drained, s_p5.serial, 0, true)
		if pub_p5 {pubs_p5 += 1}
	}
	episodes_p5 := s_p5.serial
	releases_p5 := s_p5.releases
	mismatches_p5 := 0
	ops_p5 := [14]d.Op{.Begin, .Close, .Edit, .Seek, .Resize, .Authorize, .Discard, .Submit, .Success, .Failure, .Fault, .Quarantine, .Pending, .Drained}
	rng_p5: u64 = 0xD1B54A32D192ED03
	for _ in 0 ..< 3000 {
		pre_p5 := s_p5
		op_p5 := ops_p5[int(indep_next(&rng_p5) % 14)]
		serial_pick_p5 := int(indep_next(&rng_p5) % 4)
		serial_p5 := pre_p5.serial
		if serial_pick_p5 == 1 {serial_p5 = pre_p5.serial - 1}
		if serial_pick_p5 == 2 {serial_p5 = pre_p5.serial + 1}
		if serial_pick_p5 == 3 {serial_p5 = 999}
		mismatch_p5 := 0
		if indep_next(&rng_p5) % 5 == 0 {mismatch_p5 = 1}
		good_p5 := indep_next(&rng_p5) % 4 != 0
		want_next_p5 := indep_oracle_apply(pre_p5, op_p5, serial_p5, mismatch_p5, good_p5)
		fresh_p5 := !want_next_p5.closing && want_next_p5.layout == want_next_p5.saved_layout && want_next_p5.damage == want_next_p5.saved_damage && want_next_p5.surface == want_next_p5.saved_surface
		want_pub_p5 := want_next_p5.releases > pre_p5.releases && want_next_p5.outcome == 5 && want_next_p5.token && !want_next_p5.veto && fresh_p5
		_, pub_o5 := d.apply_event(&s_p5, op_p5, serial_p5, mismatch_p5, good_p5)
		if s_p5 != want_next_p5 || pub_o5 != want_pub_p5 {mismatches_p5 += 1}
		if pub_o5 {pubs_p5 += 1}
	}
	context.allocator = old_p5
	testing.expect_value(t, episodes_p5, 12)
	testing.expect_value(t, releases_p5, 12)
	testing.expect(t, pubs_p5 >= 12)
	testing.expect_value(t, mismatches_p5, 0)
	testing.expect_value(t, fa_p5.calls, 0)
	testing.expect_value(t, fa_p5.remaining, 0)
}

// Ownership: save_last copies phase/ticket/stage for every decisions
// phase and error, independently of later ticket mutation; and
// retire_record clears the command/target pointers and counts while
// preserving the decisions state, last frame, sticky error and loan
// serial, idempotently.
@(test)
ownership_save_last_all_phases_and_retire_preserves_decisions :: proc(t: ^testing.T) {
	h_o5: Host
	h_o5.has_ticket = true
	h_o5.ticket = {run = 7, slot = 1, inc = 3, seq = 11, active = true}
	h_o5.rec_stage = .Transfer
	errs_o5 := [5]re.Error{.None, .Stale, .Overflow, .Invalid, .Paint}
	for pi_o5 in 0 ..< 8 {
		h_o5.dec.phase = pi_o5
		for ei_o5 in 0 ..< 5 {
			save_last(&h_o5, errs_o5[ei_o5], pi_o5 % 2 == 0)
			testing.expect_value(t, h_o5.last.phase, d.Phase(pi_o5))
			testing.expect_value(t, h_o5.last.err, errs_o5[ei_o5])
			testing.expect_value(t, h_o5.last.publish, pi_o5 % 2 == 0)
			testing.expect(t, h_o5.last.has_ticket && h_o5.last.ticket == h_o5.ticket)
			testing.expect_value(t, h_o5.last.stage, vp.Stage.Transfer)
		}
	}
	save_last(&h_o5, .Stale, false)
	h_o5.ticket.seq = 99
	h_o5.ticket.run = 99
	testing.expect_value(t, h_o5.last.ticket.seq, 11)
	testing.expect_value(t, h_o5.last.ticket.run, 7)

	h_o5.dec = d.State{phase = 6, serial = 9, seq = 3, submitted = 3, layout = 4, damage = 5, surface = 2, saved_layout = 4, saved_damage = 4, saved_surface = 2, veto = true, token = true, releases = 2, creates = 3, outcome = 6}
	h_o5.ticket = {run = 7, slot = 1, inc = 3, seq = 11, active = true}
	save_last(&h_o5, .Overflow, false)
	before_last_o5 := h_o5.last
	h_o5.sticky = .Paint
	h_o5.loan_serial = 77
	h_o5.has_key = true
	h_o5.key = indep_key()
	h_o5.frozen_count = 2
	h_o5.published_count = 1
	cmd_o5: gpu.Command
	tgt_o5: gpu.Target
	h_o5.rec_cmd = &cmd_o5
	h_o5.rec_target = &tgt_o5
	retire_record(&h_o5)
	testing.expect(t, !h_o5.has_ticket && !h_o5.has_key)
	testing.expect_value(t, h_o5.ticket, re.Frame_Ticket{})
	testing.expect_value(t, h_o5.key, d.Key{})
	testing.expect(t, h_o5.rec_cmd == nil && h_o5.rec_target == nil)
	testing.expect_value(t, h_o5.frozen_count, 0)
	testing.expect_value(t, h_o5.published_count, 0)
	testing.expect_value(t, h_o5.dec, d.State{phase = 6, serial = 9, seq = 3, submitted = 3, layout = 4, damage = 5, surface = 2, saved_layout = 4, saved_damage = 4, saved_surface = 2, veto = true, token = true, releases = 2, creates = 3, outcome = 6})
	testing.expect_value(t, h_o5.last, before_last_o5)
	testing.expect_value(t, h_o5.sticky, re.Error.Paint)
	testing.expect_value(t, h_o5.loan_serial, u64(77))
	retire_record(&h_o5)
	testing.expect_value(t, h_o5.dec.phase, 6)
	testing.expect_value(t, h_o5.last, before_last_o5)
	testing.expect(t, h_o5.rec_cmd == nil && h_o5.rec_target == nil)
}

// Replay (retry-5 ordering regression): counter movement before
// `begin` is saved by `begin`, so the episode publishes; the same
// seek after `begin` vetoes authorization, and a further `begin`
// re-saves the grown damage so its episode publishes again. Whole
// hand-derived State values at every boundary.
@(test)
replay_seek_before_begin_publishes_after_representation :: proc(t: ^testing.T) {
	s_r5 := d.initial_state()
	acc_r5, _ := indep_step(t, &s_r5, "edit", 999, 9, false)
	testing.expect(t, acc_r5)
	_, _ = indep_step(t, &s_r5, "seek", 999, 9, false)
	_, _ = indep_step(t, &s_r5, "resize", 999, 9, false)
	_, _ = indep_step(t, &s_r5, "seek", 999, 9, false)
	_, _ = indep_step(t, &s_r5, "edit", 999, 9, false)
	testing.expect_value(t, s_r5, d.State{layout = 3, damage = 5, surface = 2})
	acc_r5, _ = indep_step(t, &s_r5, "begin", 999, 9, true)
	testing.expect(t, acc_r5)
	testing.expect_value(t, s_r5, d.State{phase = 1, serial = 1, seq = 1, layout = 3, damage = 5, surface = 2, saved_layout = 3, saved_damage = 5, saved_surface = 2, creates = 1})
	testing.expect(t, d.fresh(s_r5))
	_, _ = indep_step(t, &s_r5, "authorize", 1, 0, true)
	_, _ = indep_step(t, &s_r5, "submit", 1, 0, true)
	_, _ = indep_step(t, &s_r5, "success", 1, 0, true)
	_, pub_r5 := indep_step(t, &s_r5, "drained", 1, 0, true)
	testing.expect(t, pub_r5)
	testing.expect_value(t, s_r5, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 3, damage = 5, surface = 2, saved_layout = 3, saved_damage = 5, saved_surface = 2, token = true, releases = 1, creates = 1, outcome = 5})
	// Same seek after begin: vetoed, discarded, drained unpublished.
	_, _ = indep_step(t, &s_r5, "begin", 1, 0, true)
	_, _ = indep_step(t, &s_r5, "seek", 2, 0, true)
	acc_r5, _ = indep_step(t, &s_r5, "authorize", 2, 0, true)
	testing.expect(t, acc_r5 && s_r5.veto && s_r5.phase == 1)
	pre_r5 := s_r5
	acc_r5, _ = indep_step(t, &s_r5, "authorize", 2, 0, true)
	testing.expect(t, !acc_r5)
	testing.expect_value(t, s_r5, pre_r5)
	_, _ = indep_step(t, &s_r5, "discard", 2, 0, true)
	_, pub_r5b := indep_step(t, &s_r5, "drained", 2, 0, false)
	testing.expect(t, !pub_r5b && s_r5.releases == 2)
	testing.expect_value(t, s_r5, d.State{phase = 7, serial = 2, seq = 2, submitted = 1, layout = 3, damage = 6, surface = 2, saved_layout = 3, saved_damage = 5, saved_surface = 2, veto = true, releases = 2, creates = 2, outcome = 4})
	// A further begin re-saves the grown damage; its episode publishes.
	acc_r5, _ = indep_step(t, &s_r5, "begin", 1, 0, true)
	testing.expect(t, acc_r5)
	testing.expect_value(t, s_r5, d.State{phase = 1, serial = 3, seq = 2, submitted = 1, layout = 3, damage = 6, surface = 2, saved_layout = 3, saved_damage = 6, saved_surface = 2, releases = 2, creates = 3})
	_, _ = indep_step(t, &s_r5, "authorize", 3, 0, true)
	_, _ = indep_step(t, &s_r5, "submit", 3, 0, true)
	_, _ = indep_step(t, &s_r5, "success", 3, 0, true)
	_, pub_r5c := indep_step(t, &s_r5, "drained", 3, 0, true)
	testing.expect(t, pub_r5c)
	testing.expect_value(t, s_r5, d.State{phase = 7, serial = 3, seq = 2, submitted = 2, layout = 3, damage = 6, surface = 2, saved_layout = 3, saved_damage = 6, saved_surface = 2, token = true, releases = 3, creates = 3, outcome = 5})
}

// ---------------------------------------------------------------------------
// Additional independent tests (sixth test-writing pass, after the
// retry-6 compile repair in implementation.md). Oracles are literal
// states and tables hand-derived from proofs/VideoHost.lean and
// host.qnt applyEvent, not from production.

// Numerical: a terminal fact taken directly from Uncertain (no submit)
// still stamps submitted == seq; the callback good flag is the transfer
// there, so good=false loses the token and vetoes, good=true keeps it.
@(test)
numerical_direct_terminal_from_uncertain_submitted_counter_p6 :: proc(t: ^testing.T) {
	{
		s_p6 := d.initial_state()
		_, _ = indep_step(t, &s_p6, "begin", 1, 0, true)
		_, _ = indep_step(t, &s_p6, "authorize", 1, 0, true)
		acc_p6, _ := indep_step(t, &s_p6, "success", 1, 0, true)
		testing.expect(t, acc_p6)
		testing.expect_value(t, s_p6, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 5})
		_, pub_p6 := indep_step(t, &s_p6, "drained", 1, 0, true)
		testing.expect(t, pub_p6 && s_p6.releases == 1 && s_p6.phase == 7)
	}
	{
		s_p6b := d.initial_state()
		_, _ = indep_step(t, &s_p6b, "begin", 1, 0, true)
		_, _ = indep_step(t, &s_p6b, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s_p6b, "success", 1, 0, false)
		testing.expect_value(t, s_p6b, d.State{phase = 5, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, creates = 1, outcome = 5})
		_, pub_p6b := indep_step(t, &s_p6b, "drained", 1, 0, true)
		testing.expect(t, !pub_p6b && s_p6b.releases == 1)
	}
	{
		s_p6c := d.initial_state()
		_, _ = indep_step(t, &s_p6c, "begin", 1, 0, true)
		_, _ = indep_step(t, &s_p6c, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s_p6c, "failure", 1, 0, true)
		testing.expect_value(t, s_p6c, d.State{phase = 6, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, creates = 1, outcome = 6})
		_, pub_p6c := indep_step(t, &s_p6c, "drained", 1, 0, true)
		testing.expect(t, !pub_p6c && s_p6c.releases == 1 && s_p6c.phase == 7)
	}
}

// Counterexample search at depth six over a three-symbol alphabet
// (exact Success, exact Drained, stale Drained): every length-6
// sequence from every start phase matches the independent oracle folds
// and never releases or publishes twice.
@(test)
counterexample_length6_drain_success_alphabet_p6 :: proc(t: ^testing.T) {
	k_p6 := indep_key()
	stale_p6 := indep_flip(k_p6, 4)
	saw_rel_p6 := false
	saw_pub_p6 := false
	for start_p6 in 0 ..< 8 {
		for a_p6 in 0 ..< 3 {
			for b_p6 in 0 ..< 3 {
				for c_p6 in 0 ..< 3 {
					for d_p6 in 0 ..< 3 {
						for e_p6 in 0 ..< 3 {
							for f_p6 in 0 ..< 3 {
								syms_p6 := [6]int{a_p6, b_p6, c_p6, d_p6, e_p6, f_p6}
								ev_p6: [6]d.Key_Event
								obs_p6: [6]d.Observation
								for i_p6 in 0 ..< 6 {
									sym_p6 := syms_p6[i_p6]
									key_p6 := k_p6
									fact_p6 := d.Fact.Success
									if sym_p6 == 1 {fact_p6 = .Drained}
									if sym_p6 == 2 {key_p6 = stale_p6; fact_p6 = .Drained}
									ev_p6[i_p6] = {key = key_p6, fact = fact_p6}
									obs_p6[i_p6] = {key = key_p6, fact = fact_p6, live = k_p6, token = true, pass_ok = true, open_now = true}
								}
								want_rel_p6, want_pub_p6 := indep_oracle_counts(k_p6, start_p6, ev_p6[:], obs_p6[:])
								testing.expect_value(t, d.count_releases(k_p6, d.Phase(start_p6), ev_p6[:]), want_rel_p6)
								testing.expect_value(t, d.count_publications(k_p6, d.Phase(start_p6), obs_p6[:]), want_pub_p6)
								testing.expect(t, want_rel_p6 <= (0 if start_p6 == 7 else 1))
								testing.expect(t, want_pub_p6 <= (0 if start_p6 == 7 else 1))
								if want_rel_p6 > 0 {saw_rel_p6 = true}
								if want_pub_p6 > 0 {saw_pub_p6 = true}
							}
						}
					}
				}
			}
		}
	}
	testing.expect(t, saw_rel_p6 && saw_pub_p6)
}

// Allocation failure at the remaining offscreen seam guards: bind,
// drive_authorize and drive_observe refuse nil and zero hosts, and
// visual_snapshot of a zero host is inert, all before any allocation
// attempt under a zero-budget failing allocator.
@(test)
allocation_failure_bind_and_drive_guards_p6 :: proc(t: ^testing.T) {
	z_p6: Host
	fa_p6 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p6 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p6}
	err_bind_p6 := bind(nil, nil, nil)
	err_auth_p6 := drive_authorize(nil, re.Frame_Ticket{})
	err_auth_zero_p6 := drive_authorize(&z_p6, re.Frame_Ticket{})
	obs_nil_p6 := drive_observe(nil, re.Frame_Ticket{}, .Retry)
	obs_zero_p6 := drive_observe(&z_p6, re.Frame_Ticket{}, .Discard)
	_, _, _, _, ok_visual_p6 := visual_snapshot(&z_p6, 7)
	context.allocator = old_p6
	testing.expect_value(t, err_bind_p6, re.Error.Invalid)
	testing.expect_value(t, err_auth_p6, re.Error.Invalid)
	testing.expect_value(t, err_auth_zero_p6, re.Error.Invalid)
	testing.expect_value(t, obs_nil_p6.err, re.Error.Invalid)
	testing.expect_value(t, obs_zero_p6.err, re.Error.Invalid)
	testing.expect(t, !obs_nil_p6.retired && !obs_nil_p6.publish)
	testing.expect(t, !obs_zero_p6.retired && !obs_zero_p6.publish)
	testing.expect(t, !ok_visual_p6)
	testing.expect_value(t, fa_p6.calls, 0)
	testing.expect_value(t, fa_p6.remaining, 0)
	testing.expect(t, z_p6.self == nil && z_p6.panel == nil)
	testing.expect_value(t, z_p6.dec, d.State{})
}

// Ownership at the client/run_window seam: a second client installation
// is Busy, a nil-viewport or already-delegated base client is Invalid
// without marking the host made, and run_window on a nil or zero host
// refuses with the thread-appropriate status and no state change.
@(test)
ownership_client_second_install_and_run_window_guards_p6 :: proc(t: ^testing.T) {
	panel_p6 := new(re.Panel)
	defer free(panel_p6)
	h_p6: Host
	h_p6.self = &h_p6
	h_p6.panel = panel_p6
	h_p6.thread = int(sync.current_thread_id())
	_, err_plain_p6 := client(&h_p6, re.Client{})
	testing.expect_value(t, err_plain_p6, re.Error.Invalid)
	testing.expect(t, !h_p6.client_made)
	base_p6: re.Client
	base_p6.delegate.continuation = &h_p6.cont
	_, err_delegated_p6 := client(&h_p6, base_p6)
	testing.expect_value(t, err_delegated_p6, re.Error.Invalid)
	testing.expect(t, !h_p6.client_made)
	h_p6.client_made = true
	_, err_second_p6 := client(&h_p6, re.Client{})
	testing.expect_value(t, err_second_p6, re.Error.Busy)
	want_rw_p6 := re.Window_Outcome{}.status
	if re.on_main_thread() {
		want_rw_p6 = .Invalid
	} else {
		want_rw_p6 = .Wrong_Thread
	}
	rw_nil_p6 := run_window(nil, window.Config{}, re.Client{})
	testing.expect_value(t, rw_nil_p6.status, want_rw_p6)
	testing.expect_value(t, rw_nil_p6.host_err, re.Error.Invalid)
	z_rw_p6: Host
	rw_zero_p6 := run_window(&z_rw_p6, window.Config{}, re.Client{})
	testing.expect_value(t, rw_zero_p6.status, want_rw_p6)
	testing.expect_value(t, rw_zero_p6.host_err, re.Error.Invalid)
	testing.expect(t, !z_rw_p6.client_made && !z_rw_p6.run_active && z_rw_p6.self == nil)
}

// Ownership: the preserved final outcome is handed out by value, so
// mutating a returned copy never disturbs the stored terminal outcome.
// Once done, progress reports Stale with a zero result while outcome
// still returns the stored copy verbatim.
@(test)
ownership_final_outcome_copy_preserved_p6 :: proc(t: ^testing.T) {
	h_p6f: Host
	h_p6f.self = &h_p6f
	h_p6f.final_valid = true
	h_p6f.final_outcome = {status = .Done, timed_out = true, host_err = .None}
	h_p6f.cont.done = true
	h_p6f.cont.outcome = h_p6f.final_outcome
	out_p6 := outcome(&h_p6f)
	prog_p6 := progress(&h_p6f)
	want_st_p6 := re.Window_Outcome{}.status
	want_prog_p6 := window.Retirement_Status.Stale
	if re.on_main_thread() {
		want_st_p6 = .Done
	} else {
		want_st_p6 = .Wrong_Thread
		want_prog_p6 = .Wrong_Thread
	}
	testing.expect_value(t, out_p6.status, want_st_p6)
	testing.expect_value(t, prog_p6.status, want_prog_p6)
	if re.on_main_thread() {
		testing.expect(t, out_p6.timed_out && !prog_p6.timed_out)
		testing.expect_value(t, prog_p6.result, window.Result{})
		testing.expect_value(t, out_p6.host_err, h_p6f.final_outcome.host_err)
		testing.expect_value(t, prog_p6.host_err, h_p6f.final_outcome.host_err)
		out_p6.timed_out = false
		out_p6.host_err = .Stale
		out_again_p6 := outcome(&h_p6f)
		testing.expect(t, out_again_p6.timed_out)
		testing.expect_value(t, out_again_p6.host_err, re.Error.None)
		testing.expect_value(t, h_p6f.final_outcome.timed_out, true)
		testing.expect_value(t, h_p6f.final_outcome.host_err, re.Error.None)
	}
}

// Replay: close after terminal success still drains exactly once, but
// the closing machine is never fresh, so the drain releases without
// publishing even with token held and good=true (whole-State trace).
@(test)
replay_close_after_success_drain_releases_unpublished_p6 :: proc(t: ^testing.T) {
	s_p6 := d.initial_state()
	_, _ = indep_step(t, &s_p6, "begin", 1, 0, true)
	_, _ = indep_step(t, &s_p6, "authorize", 1, 0, true)
	_, _ = indep_step(t, &s_p6, "submit", 1, 0, true)
	_, _ = indep_step(t, &s_p6, "success", 1, 0, true)
	acc_p6, _ := indep_step(t, &s_p6, "close", 1, 0, true)
	testing.expect(t, acc_p6 && s_p6.closing && s_p6.phase == 5)
	testing.expect(t, !d.fresh(s_p6))
	acc_d_p6, pub_p6 := indep_step(t, &s_p6, "drained", 1, 0, true)
	testing.expect(t, acc_d_p6 && !pub_p6)
	testing.expect_value(t, s_p6, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, closing = true, token = true, releases = 1, creates = 1, outcome = 5})
	pre_p6 := s_p6
	acc_d2_p6, pub2_p6 := indep_step(t, &s_p6, "drained", 1, 0, true)
	testing.expect(t, !acc_d2_p6 && !pub2_p6)
	testing.expect_value(t, s_p6, pre_p6)
}

// Replay: fault and quarantine are idempotent pulses. Repeating either
// while its flags already hold changes nothing and is refused, and a
// quarantined (pinned) attempt still refuses drained state-identical.
@(test)
replay_fault_quarantine_idempotent_refusals_p6 :: proc(t: ^testing.T) {
	s_p6 := d.initial_state()
	_, _ = indep_step(t, &s_p6, "begin", 1, 0, true)
	_, _ = indep_step(t, &s_p6, "discard", 1, 0, true)
	testing.expect_value(t, s_p6.phase, 4)
	acc_f_p6, _ := indep_step(t, &s_p6, "fault", 1, 0, true)
	testing.expect(t, acc_f_p6 && s_p6.veto)
	pre_f_p6 := s_p6
	acc_f2_p6, _ := indep_step(t, &s_p6, "fault", 1, 0, true)
	testing.expect(t, !acc_f2_p6)
	testing.expect_value(t, s_p6, pre_f_p6)
	acc_q_p6, _ := indep_step(t, &s_p6, "quarantine", 1, 0, true)
	testing.expect(t, acc_q_p6 && s_p6.pinned && s_p6.veto)
	pre_q_p6 := s_p6
	acc_q2_p6, _ := indep_step(t, &s_p6, "quarantine", 1, 0, true)
	testing.expect(t, !acc_q2_p6)
	testing.expect_value(t, s_p6, pre_q_p6)
	acc_d_p6, pub_p6 := indep_step(t, &s_p6, "drained", 1, 0, true)
	testing.expect(t, !acc_d_p6 && !pub_p6)
	testing.expect_value(t, s_p6, pre_q_p6)
	testing.expect_value(t, s_p6.releases, 0)
	testing.expect_value(t, s_p6.outcome, 4)
}

// ---------------------------------------------------------------------------
// Seventh pass (after the retry-7 replay-line repair in implementation.md):
// the verify log passed Lean, Quint check, the dependency closure, both
// compiler modes of every suite, both consumer modes and both live runs,
// then stopped only because the replay success line carried a suffix the
// verifier's exact-line pattern rejects. Oracles below are again literal
// tables / hand-derived states from proofs/VideoHost.lean and host.qnt.

// Numerical: singleton counts over all 48 phase x fact pairs. Exactly
// three exact pairs release (Discarded/Succeeded/Failed x Drained) and
// exactly one publishes (Succeeded x Drained with exact live authority
// and all flags); every stale singleton neither releases nor publishes.
// Nil and empty event folds are both zero from every start phase.
@(test)
numerical_singleton_count_totals_p7 :: proc(t: ^testing.T) {
	k_p7 := indep_key()
	stale_p7 := indep_flip(k_p7, 2)
	rel_total_p7 := 0
	pub_total_p7 := 0
	stale_total_p7 := 0
	for start_p7 in 0 ..< 8 {
		testing.expect_value(t, d.count_releases(k_p7, d.Phase(start_p7), nil), 0)
		testing.expect_value(t, d.count_publications(k_p7, d.Phase(start_p7), nil), 0)
		empty_ev_p7: [0]d.Key_Event
		empty_obs_p7: [0]d.Observation
		testing.expect_value(t, d.count_releases(k_p7, d.Phase(start_p7), empty_ev_p7[:]), 0)
		testing.expect_value(t, d.count_publications(k_p7, d.Phase(start_p7), empty_obs_p7[:]), 0)
		for fact_p7 in 0 ..< 6 {
			ev_p7 := [1]d.Key_Event{{key = k_p7, fact = d.Fact(fact_p7)}}
			obs_p7 := [1]d.Observation{{key = k_p7, fact = d.Fact(fact_p7), live = k_p7, token = true, pass_ok = true, open_now = true}}
			want_rel_p7 := 1 if INDEP_ADVANCE[start_p7][fact_p7] == 7 && start_p7 != 7 else 0
			want_pub_p7 := 1 if start_p7 == 5 && fact_p7 == 5 else 0
			got_rel_p7 := d.count_releases(k_p7, d.Phase(start_p7), ev_p7[:])
			got_pub_p7 := d.count_publications(k_p7, d.Phase(start_p7), obs_p7[:])
			testing.expect_value(t, got_rel_p7, want_rel_p7)
			testing.expect_value(t, got_pub_p7, want_pub_p7)
			rel_total_p7 += got_rel_p7
			pub_total_p7 += got_pub_p7
			ev_stale_p7 := [1]d.Key_Event{{key = stale_p7, fact = d.Fact(fact_p7)}}
			obs_stale_p7 := [1]d.Observation{{key = stale_p7, fact = d.Fact(fact_p7), live = k_p7, token = true, pass_ok = true, open_now = true}}
			stale_total_p7 += d.count_releases(k_p7, d.Phase(start_p7), ev_stale_p7[:])
			stale_total_p7 += d.count_publications(k_p7, d.Phase(start_p7), obs_stale_p7[:])
		}
	}
	testing.expect_value(t, rel_total_p7, 3)
	testing.expect_value(t, pub_total_p7, 1)
	testing.expect_value(t, stale_total_p7, 0)
}

// Counterexample search at depth six over a four-symbol alphabet
// (exact Success, exact Error, exact Drained, stale Drained): every
// length-6 sequence from every start phase matches the independent
// oracle folds and never releases or publishes twice, with a
// release-without-publication witness (the Error -> Drained path).
@(test)
counterexample_length6_four_symbol_alphabet_p7 :: proc(t: ^testing.T) {
	k_p7 := indep_key()
	stale_p7 := indep_flip(k_p7, 5)
	saw_rel_p7 := false
	saw_pub_p7 := false
	saw_rel_no_pub_p7 := false
	for start_p7 in 0 ..< 8 {
		for code_p7 in 0 ..< 4096 {
			syms_p7: [6]int
			tmp_p7 := code_p7
			for i_p7 in 0 ..< 6 {
				syms_p7[i_p7] = tmp_p7 % 4
				tmp_p7 /= 4
			}
			ev_p7: [6]d.Key_Event
			obs_p7: [6]d.Observation
			for i_p7 in 0 ..< 6 {
				key_p7 := k_p7
				fact_p7 := d.Fact.Success
				if syms_p7[i_p7] == 1 {fact_p7 = .Error}
				if syms_p7[i_p7] == 2 {fact_p7 = .Drained}
				if syms_p7[i_p7] == 3 {key_p7 = stale_p7; fact_p7 = .Drained}
				ev_p7[i_p7] = {key = key_p7, fact = fact_p7}
				obs_p7[i_p7] = {key = key_p7, fact = fact_p7, live = k_p7, token = true, pass_ok = true, open_now = true}
			}
			want_rel_p7, want_pub_p7 := indep_oracle_counts(k_p7, start_p7, ev_p7[:], obs_p7[:])
			testing.expect_value(t, d.count_releases(k_p7, d.Phase(start_p7), ev_p7[:]), want_rel_p7)
			testing.expect_value(t, d.count_publications(k_p7, d.Phase(start_p7), obs_p7[:]), want_pub_p7)
			testing.expect(t, want_rel_p7 <= (0 if start_p7 == 7 else 1))
			testing.expect(t, want_pub_p7 <= (0 if start_p7 == 7 else 1))
			if want_rel_p7 > 0 {saw_rel_p7 = true}
			if want_pub_p7 > 0 {saw_pub_p7 = true}
			if want_rel_p7 > 0 && want_pub_p7 == 0 {saw_rel_no_pub_p7 = true}
		}
	}
	testing.expect(t, saw_rel_p7 && saw_pub_p7 && saw_rel_no_pub_p7)
}

// Allocation failure: replay wire decoding. All 14 op names round-trip
// to their enum ordinals and six malformed names (including the replay
// action name "init", which is not an op) reject, all under a
// zero-budget failing allocator with 0 allocation attempts; the fixed
// count fold and a repeated apply_event walk are unchanged there.
@(test)
allocation_failure_op_decode_and_walk_p7 :: proc(t: ^testing.T) {
	k_p7 := indep_key()
	fa_p7 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p7 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p7}
	names_p7 := [14]string{"begin", "close", "edit", "seek", "resize", "authorize", "discard", "submit", "success", "failure", "fault", "quarantine", "pending", "drained"}
	bad_p7 := [6]string{"", "init", "Begin", "begin ", "drained0", "success\n"}
	bad_ordinal_p7 := 0
	bad_reject_p7 := 0
	for i_p7 in 0 ..< 14 {
		op_p7, ok_p7 := d.op_from_string(names_p7[i_p7])
		if !ok_p7 || int(op_p7) != i_p7 {bad_ordinal_p7 += 1}
	}
	for i_p7 in 0 ..< 6 {
		_, ok_p7 := d.op_from_string(bad_p7[i_p7])
		if ok_p7 {bad_reject_p7 += 1}
	}
	ev_p7: [3]d.Key_Event
	ev_p7[0] = {key = k_p7, fact = .Success}
	ev_p7[1] = {key = k_p7, fact = .Drained}
	ev_p7[2] = {key = k_p7, fact = .Drained}
	obs_p7: [3]d.Observation
	for i_p7 in 0 ..< 3 {
		obs_p7[i_p7] = {key = k_p7, fact = ev_p7[i_p7].fact, live = k_p7, token = true, pass_ok = true, open_now = true}
	}
	rel_p7 := d.count_releases(k_p7, .Uncertain, ev_p7[:])
	pub_p7 := d.count_publications(k_p7, .Uncertain, obs_p7[:])
	s1_p7 := indep_walk_p7()
	s2_p7 := indep_walk_p7()
	context.allocator = old_p7
	testing.expect_value(t, bad_ordinal_p7, 0)
	testing.expect_value(t, bad_reject_p7, 0)
	testing.expect_value(t, rel_p7, 1)
	testing.expect_value(t, pub_p7, 1)
	testing.expect_value(t, s1_p7, s2_p7)
	testing.expect_value(t, s1_p7.releases, 1)
	testing.expect_value(t, fa_p7.calls, 0)
	testing.expect_value(t, fa_p7.remaining, 0)
}

@(private)
indep_walk_p7 :: proc() -> d.State {
	s_p7 := d.initial_state()
	_, _ = d.apply_event(&s_p7, .Begin, 1, 0, true)
	_, _ = d.apply_event(&s_p7, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&s_p7, .Submit, 1, 0, true)
	_, _ = d.apply_event(&s_p7, .Success, 1, 0, true)
	_, _ = d.apply_event(&s_p7, .Drained, 1, 0, true)
	return s_p7
}

// Ownership: last_frame hands out a deep copy. Mutating every scalar
// field of a returned copy (both places, ticket identity, count,
// phase, publish flag) never disturbs the stored record; nil and zero
// hosts return the empty record.
@(test)
ownership_last_frame_places_copy_independence_p7 :: proc(t: ^testing.T) {
	h_p7: Host
	h_p7.self = &h_p7
	h_p7.last.places[0] = {id = 101, slot = 3, incarnation = 9}
	h_p7.last.places[1] = {id = 102, slot = 4, incarnation = 10}
	h_p7.last.place_count = 2
	h_p7.last.phase = .Succeeded
	h_p7.last.publish = true
	h_p7.last.has_ticket = true
	h_p7.last.ticket.active = true
	h_p7.last.ticket.slot = 5
	got_p7 := last_frame(&h_p7)
	got_p7.places[0].slot = 999
	got_p7.places[1].id = 999
	got_p7.place_count = 0
	got_p7.publish = false
	got_p7.phase = .Gone
	got_p7.ticket.slot = 999
	stored_p7 := last_frame(&h_p7)
	testing.expect_value(t, stored_p7.places[0].id, u64(101))
	testing.expect_value(t, stored_p7.places[0].slot, 3)
	testing.expect_value(t, stored_p7.places[1].slot, 4)
	testing.expect_value(t, stored_p7.place_count, 2)
	testing.expect(t, stored_p7.publish && stored_p7.has_ticket)
	testing.expect_value(t, stored_p7.phase, d.Phase.Succeeded)
	testing.expect_value(t, stored_p7.ticket.slot, 5)
	nf_p7 := last_frame(nil)
	testing.expect(t, nf_p7.place_count == 0 && !nf_p7.publish && !nf_p7.has_ticket)
	testing.expect_value(t, nf_p7.phase, d.Phase.Idle)
	z_p7: Host
	zf_p7 := last_frame(&z_p7)
	testing.expect(t, zf_p7.place_count == 0 && !zf_p7.publish && !zf_p7.has_ticket)
	testing.expect_value(t, zf_p7.phase, d.Phase.Idle)
}

// Replay: a global counter movement (edit, seek or resize, each with a
// junk callback key) between terminal success and drained releases
// exactly once but never publishes, since the live counters no longer
// match the saved representation. A further edit and a fresh begin
// re-save the counters, and that second episode publishes on drain.
// Whole hand-derived states are pinned at both drains.
@(test)
replay_global_movement_between_success_and_drain_p7 :: proc(t: ^testing.T) {
	op_names_p7 := [3]string{"edit", "seek", "resize"}
	want_layout_p7 := [3]int{2, 1, 1}
	want_damage_p7 := [3]int{2, 2, 1}
	want_surface_p7 := [3]int{1, 1, 2}
	for gi_p7 in 0 ..< 3 {
		s_p7 := d.initial_state()
		_, _ = indep_step(t, &s_p7, "begin", 1, 0, true)
		_, _ = indep_step(t, &s_p7, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s_p7, "submit", 1, 0, true)
		_, _ = indep_step(t, &s_p7, "success", 1, 0, true)
		acc_g_p7, _ := indep_step(t, &s_p7, op_names_p7[gi_p7], 999, 7, true)
		testing.expect(t, acc_g_p7)
		testing.expect_value(t, s_p7.layout, want_layout_p7[gi_p7])
		testing.expect_value(t, s_p7.damage, want_damage_p7[gi_p7])
		testing.expect_value(t, s_p7.surface, want_surface_p7[gi_p7])
		acc_p7, pub_p7 := indep_step(t, &s_p7, "drained", 1, 0, true)
		testing.expect(t, acc_p7 && !pub_p7)
		testing.expect_value(t, s_p7.phase, 7)
		testing.expect_value(t, s_p7.releases, 1)
		testing.expect_value(t, s_p7.outcome, 5)
		testing.expect(t, s_p7.token && !s_p7.veto)
	}
	{
		s_p7 := d.initial_state()
		_, _ = indep_step(t, &s_p7, "begin", 1, 0, true)
		_, _ = indep_step(t, &s_p7, "authorize", 1, 0, true)
		_, _ = indep_step(t, &s_p7, "submit", 1, 0, true)
		_, _ = indep_step(t, &s_p7, "success", 1, 0, true)
		_, _ = indep_step(t, &s_p7, "edit", 999, 7, true)
		_, pub1_p7 := indep_step(t, &s_p7, "drained", 1, 0, true)
		testing.expect(t, !pub1_p7)
		testing.expect_value(t, s_p7, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 2, damage = 2, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 1, creates = 1, outcome = 5})
		_, _ = indep_step(t, &s_p7, "edit", 999, 0, true)
		_, _ = indep_step(t, &s_p7, "begin", 999, 0, true)
		_, _ = indep_step(t, &s_p7, "authorize", 2, 0, true)
		_, _ = indep_step(t, &s_p7, "submit", 2, 0, true)
		_, _ = indep_step(t, &s_p7, "success", 2, 0, true)
		_, pub2_p7 := indep_step(t, &s_p7, "drained", 2, 0, true)
		testing.expect(t, pub2_p7)
		testing.expect_value(t, s_p7, d.State{phase = 7, serial = 2, seq = 2, submitted = 2, layout = 3, damage = 3, surface = 1, saved_layout = 3, saved_damage = 3, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
	}
}

// ---------------------------------------------------------------------------
// Additional independent tests (eighth test-writing pass, after the
// retry-8 supervised live-mode repair in implementation.md). The
// retry-8 failure was a live-mode publication-matching failure: no
// terminal publication was recorded because a dropped transport Down
// never started playback and the frozen/receipt stamps diverged while
// playing. Production matching (observe.odin copy_published, full
// receipt-stamp equality) was unchanged by that repair and had no
// direct in-package test; the tests below pin it, the pass_ok_for
// gate that feeds it, and the remaining pure-operation corners.
// Oracles are hand-derived from observe.odin, proofs/VideoHost.lean
// and host.qnt, not from the consumer's live protocol (a separate
// main package the verify step exercises under supervision).

// Ownership: copy_published matches a decoded frozen place to an
// issued receipt only on the FULL Display_Stamp (session, binding and
// request generations, sequence and slot). A placeholder before a
// decoded video must not steal the latter's receipt; a differing
// sequence or a differing slot alone blocks the copy; a zero session
// never copies; duplicate issued stamps copy a place once; two
// decoded places copy in frozen order; frozen_count == 0 clears the
// count.
@(test)
ownership_copy_published_full_stamp_match_p8 :: proc(t: ^testing.T) {
	h_p8: Host
	stamp_p8 := mp.Display_Stamp{session_id = 7, id = {binding_gen = 11, request_gen = 22}, sequence = 33, slot = 44}
	stale_seq_p8 := stamp_p8
	stale_seq_p8.sequence += 1
	stale_slot_p8 := stamp_p8
	stale_slot_p8.slot += 1
	h_p8.frozen_count = 2
	h_p8.frozen[0] = {id = 101, slot = 0, incarnation = 1, decoded = false, stamp = stamp_p8}
	h_p8.frozen[1] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = stamp_p8}
	h_p8.issued[0] = true
	h_p8.issued_stamp[0] = stale_seq_p8
	h_p8.issued[1] = true
	h_p8.issued_stamp[1] = stamp_p8
	copy_published(&h_p8)
	testing.expect_value(t, h_p8.published_count, 1)
	testing.expect_value(t, h_p8.published[0].id, u64(102))
	testing.expect_value(t, h_p8.published[0].slot, 3)
	testing.expect_value(t, h_p8.published[0].incarnation, u64(9))
	testing.expect_value(t, h_p8.published[0].stamp, stamp_p8)
	// Slot-only divergence (the playing-session frozen/receipt case)
	// blocks the copy even with the session otherwise equal.
	h_p8.issued[1] = false
	h_p8.issued_stamp[0] = stale_slot_p8
	copy_published(&h_p8)
	testing.expect_value(t, h_p8.published_count, 0)
	// A decoded place whose stamp has a zero session is skipped even
	// when an issued stamp compares equal to it.
	zero_sess_p8 := stamp_p8
	zero_sess_p8.session_id = 0
	h_p8.frozen[1].stamp = zero_sess_p8
	h_p8.issued_stamp[0] = zero_sess_p8
	copy_published(&h_p8)
	testing.expect_value(t, h_p8.published_count, 0)
	// Two decoded places with distinct issued stamps copy in frozen
	// order, the placeholder's stale-slot stamp included.
	h_p8.frozen[0].decoded = true
	h_p8.frozen[0].stamp = stale_slot_p8
	h_p8.frozen[1].stamp = stamp_p8
	h_p8.issued[0] = true
	h_p8.issued_stamp[0] = stale_slot_p8
	h_p8.issued[1] = true
	h_p8.issued_stamp[1] = stamp_p8
	copy_published(&h_p8)
	testing.expect_value(t, h_p8.published_count, 2)
	testing.expect_value(t, h_p8.published[0].id, u64(101))
	testing.expect_value(t, h_p8.published[0].stamp, stale_slot_p8)
	testing.expect_value(t, h_p8.published[1].id, u64(102))
	testing.expect_value(t, h_p8.published[1].stamp, stamp_p8)
	// Duplicate issued stamps still copy the single place once.
	h_p8.frozen_count = 1
	h_p8.issued_stamp[1] = stale_slot_p8
	copy_published(&h_p8)
	testing.expect_value(t, h_p8.published_count, 1)
	testing.expect_value(t, h_p8.published[0].id, u64(101))
	// No frozen places clears the count.
	h_p8.frozen_count = 0
	copy_published(&h_p8)
	testing.expect_value(t, h_p8.published_count, 0)
}

// Ownership: pass_ok_for is the conjunction that feeds the drained
// fact's good flag in finish_retired: held transfer, no sticky error
// and a report at stage None. Exactly one of the eight combinations
// passes; a Transfer-stage report (the early-terminal transfer
// failure) and every other stage fail closed.
@(test)
ownership_pass_ok_for_gates_p8 :: proc(t: ^testing.T) {
	pass_count_p8 := 0
	for code_p8 in 0 ..< 8 {
		h_p8: Host
		h_p8.transfer_ok = (code_p8 & 1) != 0
		h_p8.sticky = .None if (code_p8 & 2) != 0 else .Paint
		r_p8 := vp.Report{stage = .None if (code_p8 & 4) != 0 else .Transfer}
		want_p8 := code_p8 == 7
		testing.expect_value(t, pass_ok_for(&h_p8, r_p8), want_p8)
		if pass_ok_for(&h_p8, r_p8) {pass_count_p8 += 1}
	}
	testing.expect_value(t, pass_count_p8, 1)
	h_p8: Host
	h_p8.transfer_ok = true
	h_p8.sticky = .None
	for stage_p8 in ([5]vp.Stage{.Scan, .Paint, .Video, .Authorize, .Transfer}) {
		testing.expect(t, !pass_ok_for(&h_p8, vp.Report{stage = stage_p8}))
	}
	testing.expect(t, pass_ok_for(&h_p8, vp.Report{stage = .None}))
	h_p8.sticky = .Stale
	testing.expect(t, !pass_ok_for(&h_p8, vp.Report{stage = .None}))
}

// Numerical: pending is a pure no-op in every phase, for exact and
// stale serials and both good flags (host.qnt has no pending arm), on
// a rich literal state whose counters must survive untouched; close
// is accepted exactly once and is then state-identical.
@(test)
numerical_pending_and_close_idempotence_p8 :: proc(t: ^testing.T) {
	for phase_p8 in 0 ..< 8 {
		for serial_p8 in ([2]int{1, 999}) {
			for good_p8 in ([2]bool{false, true}) {
				s_p8 := d.State{phase = phase_p8, serial = 1, seq = 4, submitted = 3, layout = 5, damage = 6, surface = 7, saved_layout = 5, saved_damage = 6, saved_surface = 7, veto = true, token = true, releases = 3, creates = 4, outcome = 5}
				pre_p8 := s_p8
				acc_p8, pub_p8 := d.apply_event(&s_p8, .Pending, serial_p8, 0, good_p8)
				testing.expect(t, !acc_p8 && !pub_p8)
				testing.expect_value(t, s_p8, pre_p8)
			}
		}
	}
	s_p8 := d.initial_state()
	_, _ = indep_step(t, &s_p8, "begin", 1, 0, true)
	acc_c_p8, _ := indep_step(t, &s_p8, "close", 999, 9, true)
	testing.expect(t, acc_c_p8 && s_p8.closing && s_p8.phase == 1)
	pre_c_p8 := s_p8
	acc_c2_p8, pub_c_p8 := indep_step(t, &s_p8, "close", 1, 0, false)
	testing.expect(t, !acc_c2_p8 && !pub_c_p8)
	testing.expect_value(t, s_p8, pre_c_p8)
}

// Counterexample search at depth seven over the no-success alphabet
// (exact Abandon, exact Authorize, exact Drained) from the five
// non-terminal starts Idle..Discarded: Succeeded is unreachable
// without a Success fact, so no sequence can publish, while
// Abandon -> Discarded -> Drained still releases exactly once.
// Every sequence matches the independent oracle folds.
@(test)
counterexample_length7_no_success_never_publishes_p8 :: proc(t: ^testing.T) {
	k_p8 := indep_key()
	saw_rel_p8 := false
	for start_p8 in 0 ..< 5 {
		for code_p8 in 0 ..< 2187 {
			syms_p8: [7]int
			tmp_p8 := code_p8
			for i_p8 in 0 ..< 7 {
				syms_p8[i_p8] = tmp_p8 % 3
				tmp_p8 /= 3
			}
			ev_p8: [7]d.Key_Event
			obs_p8: [7]d.Observation
			for i_p8 in 0 ..< 7 {
				fact_p8 := d.Fact.Abandon
				if syms_p8[i_p8] == 1 {fact_p8 = .Authorize}
				if syms_p8[i_p8] == 2 {fact_p8 = .Drained}
				ev_p8[i_p8] = {key = k_p8, fact = fact_p8}
				obs_p8[i_p8] = {key = k_p8, fact = fact_p8, live = k_p8, token = true, pass_ok = true, open_now = true}
			}
			want_rel_p8, want_pub_p8 := indep_oracle_counts(k_p8, start_p8, ev_p8[:], obs_p8[:])
			testing.expect_value(t, d.count_releases(k_p8, d.Phase(start_p8), ev_p8[:]), want_rel_p8)
			testing.expect_value(t, d.count_publications(k_p8, d.Phase(start_p8), obs_p8[:]), want_pub_p8)
			testing.expect_value(t, want_pub_p8, 0)
			testing.expect(t, want_rel_p8 <= 1)
			if want_rel_p8 > 0 {saw_rel_p8 = true}
		}
	}
	testing.expect(t, saw_rel_p8)
}

// Allocation failure: the publication-matching seam stays pure under
// a zero-budget failing allocator. copy_published run twice gives the
// same single copy, and pass_ok_for passes exactly one of its eight
// combinations, with 0 allocation attempts (assertions run after the
// real allocator is restored).
@(test)
allocation_failure_copy_published_and_pass_ok_p8 :: proc(t: ^testing.T) {
	h_p8: Host
	stamp_p8 := mp.Display_Stamp{session_id = 7, id = {binding_gen = 11, request_gen = 22}, sequence = 33, slot = 44}
	h_p8.frozen_count = 2
	h_p8.frozen[0] = {id = 101, slot = 0, incarnation = 1, decoded = false, stamp = stamp_p8}
	h_p8.frozen[1] = {id = 102, slot = 3, incarnation = 9, decoded = true, stamp = stamp_p8}
	h_p8.issued[0] = true
	h_p8.issued_stamp[0] = stamp_p8
	fa_p8 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p8 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p8}
	copy_published(&h_p8)
	count_first_p8 := h_p8.published_count
	copy_published(&h_p8)
	pass_count_p8 := 0
	for code_p8 in 0 ..< 8 {
		h_p8.transfer_ok = (code_p8 & 1) != 0
		h_p8.sticky = .None if (code_p8 & 2) != 0 else .Paint
		r_p8 := vp.Report{stage = .None if (code_p8 & 4) != 0 else .Transfer}
		if pass_ok_for(&h_p8, r_p8) {pass_count_p8 += 1}
	}
	context.allocator = old_p8
	testing.expect_value(t, count_first_p8, 1)
	testing.expect_value(t, h_p8.published_count, 1)
	testing.expect_value(t, h_p8.published[0].id, u64(102))
	testing.expect_value(t, h_p8.published[0].stamp, stamp_p8)
	testing.expect_value(t, pass_count_p8, 1)
	testing.expect_value(t, fa_p8.calls, 0)
	testing.expect_value(t, fa_p8.remaining, 0)
}

// Replay: a fault taken in the terminal Succeeded phase (after
// success, before drained) vetoes publication but not retirement --
// the drain still releases exactly once, unpublished, with outcome
// 5 and the token held. A stale-serial fault and a pending step are
// refused state-identical first. The next begin clears veto, token
// and outcome, and that episode publishes on drain. Whole
// hand-derived states are pinned at both drains.
@(test)
replay_fault_between_success_and_drain_then_rebegin_p8 :: proc(t: ^testing.T) {
	s_p8 := d.initial_state()
	_, _ = indep_step(t, &s_p8, "begin", 1, 0, true)
	_, _ = indep_step(t, &s_p8, "authorize", 1, 0, true)
	_, _ = indep_step(t, &s_p8, "submit", 1, 0, true)
	_, _ = indep_step(t, &s_p8, "success", 1, 0, true)
	testing.expect_value(t, s_p8.phase, 5)
	pre_p8 := s_p8
	acc_stale_p8, _ := indep_step(t, &s_p8, "fault", 999, 0, true)
	testing.expect(t, !acc_stale_p8)
	testing.expect_value(t, s_p8, pre_p8)
	acc_pend_p8, _ := indep_step(t, &s_p8, "pending", 1, 0, true)
	testing.expect(t, !acc_pend_p8)
	testing.expect_value(t, s_p8, pre_p8)
	acc_f_p8, _ := indep_step(t, &s_p8, "fault", 1, 0, true)
	testing.expect(t, acc_f_p8 && s_p8.veto && s_p8.phase == 5)
	acc_d_p8, pub_d_p8 := indep_step(t, &s_p8, "drained", 1, 0, true)
	testing.expect(t, acc_d_p8 && !pub_d_p8)
	testing.expect_value(t, s_p8, d.State{phase = 7, serial = 1, seq = 1, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, veto = true, token = true, releases = 1, creates = 1, outcome = 5})
	_, _ = indep_step(t, &s_p8, "begin", 999, 0, true)
	testing.expect_value(t, s_p8, d.State{phase = 1, serial = 2, seq = 2, submitted = 1, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, releases = 1, creates = 2})
	_, _ = indep_step(t, &s_p8, "authorize", 2, 0, true)
	_, _ = indep_step(t, &s_p8, "submit", 2, 0, true)
	_, _ = indep_step(t, &s_p8, "success", 2, 0, true)
	_, pub2_p8 := indep_step(t, &s_p8, "drained", 2, 0, true)
	testing.expect(t, pub2_p8)
	testing.expect_value(t, s_p8, d.State{phase = 7, serial = 2, seq = 2, submitted = 2, layout = 1, damage = 1, surface = 1, saved_layout = 1, saved_damage = 1, saved_surface = 1, token = true, releases = 2, creates = 2, outcome = 5})
}
