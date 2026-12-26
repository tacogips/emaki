#+test
package reader_guard

// Second supplementary pass: hand-counted per-flag effect marginals over
// the 320-row decide domain, the latch landing between an accepted Leave
// and the following Emit, nil-procedure Interrupt guards in the token
// arbitration, a two-cell allocation-failure sweep, the exact moment the
// instrumented cell storage is freed (last owner reference, not the
// callback drop), and replay index decode->encode round-trip with the
// Ready/Reading adjacency rows. Helpers (Cell, oracle_decide_expected,
// Count_State/count_proc) are defined in guard_test.odin, same package.

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import mp ".."

@(test)
test_reader_flag_marginals_handcounted :: proc(t: ^testing.T) {
	// Effect histograms conditioned on each single flag, hand-counted
	// from the decide table (effect order: Reject, Read, Accept, Discard,
	// Publish, Drain, Release, Cancel_Release). Each histogram covers
	// 160 of the 320 rows; complementary pairs sum to the known totals
	// (Reject 284, Read 4, Accept 4, Discard 12, Publish 4, Drain 8,
	// Release 2, Cancel_Release 2).
	owner_t: [8]int
	owner_f: [8]int
	stopped_t: [8]int
	stopped_f: [8]int
	drained_t: [8]int
	drained_f: [8]int
	running_t: [8]int
	running_f: [8]int
	n := 0
	for p in mp.Reader_Phase {
		for op in mp.Reader_Op {
			for owner in ([2]bool{false, true}) {
				for stopped in ([2]bool{false, true}) {
					for drained in ([2]bool{false, true}) {
						for running in ([2]bool{false, true}) {
							_, eff := mp.reader_decide(p, op, owner, stopped, drained, running)
							if owner {owner_t[int(eff)] += 1} else {owner_f[int(eff)] += 1}
							if stopped {stopped_t[int(eff)] += 1} else {stopped_f[int(eff)] += 1}
							if drained {drained_t[int(eff)] += 1} else {drained_f[int(eff)] += 1}
							if running {running_t[int(eff)] += 1} else {running_f[int(eff)] += 1}
							n += 1
						}
					}
				}
			}
		}
	}
	testing.expect_value(t, n, 320)
	testing.expect(t, owner_t == [8]int{124, 4, 4, 12, 4, 8, 2, 2}, "owner=true effect marginal")
	testing.expect(t, owner_f == [8]int{160, 0, 0, 0, 0, 0, 0, 0}, "foreign rows must all reject")
	testing.expect(t, stopped_t == [8]int{142, 0, 0, 12, 0, 4, 1, 1}, "stopped=true effect marginal")
	testing.expect(t, stopped_f == [8]int{142, 4, 4, 0, 4, 4, 1, 1}, "stopped=false effect marginal")
	testing.expect(t, drained_t == [8]int{140, 2, 2, 6, 2, 4, 2, 2}, "drained=true effect marginal")
	testing.expect(t, drained_f == [8]int{144, 2, 2, 6, 2, 4, 0, 0}, "undrained rows must never release")
	testing.expect(t, running_t == [8]int{142, 2, 2, 6, 2, 4, 0, 2}, "running=true effect marginal")
	testing.expect(t, running_f == [8]int{142, 2, 2, 6, 2, 4, 2, 0}, "running=false effect marginal")
}

@(test)
test_latch_between_accept_and_emit_discards :: proc(t: ^testing.T) {
	// The latch lands after an unstopped Leave accepted the copied sample
	// but before the queued Emit: the sample must then discard, never
	// publish, and no new Enter may admit. A pre-latch Emit publishes, so
	// the publish/discard boundary is exactly the latch.
	a := context.allocator
	token, e1 := mp.cancel_new(a)
	testing.expect_value(t, e1, mp.Error.None)
	defer mp.cancel_free(token)
	cell, intr, allocated := new_test_cell(a)
	if !testing.expect(t, allocated, "cell allocation") {return}
	testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
	releases := 0
	native_cancels := 0

	stopped0 := mp.cancelled(token) || cell_stop(cell)
	testing.expect(t, !stopped0, "fresh token and cell must be unstopped")
	p0, eff0 := mp.reader_decide(.Ready, .Enter, true, stopped0, false, false)
	testing.expect(t, p0 == .Reading && eff0 == .Read, "unstopped enter must admit")
	stopped1 := mp.cancelled(token) || cell_stop(cell)
	p1, eff1 := mp.reader_decide(p0, .Leave, true, stopped1, false, false)
	testing.expect(t, p1 == .Ready && eff1 == .Accept, "unstopped leave must accept the sample")
	stopped2 := mp.cancelled(token) || cell_stop(cell)
	p2, eff2 := mp.reader_decide(p1, .Emit, true, stopped2, false, false)
	testing.expect(t, p2 == .Ready && eff2 == .Publish, "pre-latch emit must publish")

	testing.expect(t, mp.cancel_latch(token), "latch must claim the registration")
	testing.expect(t, mp.service_claim(token), "claim must service exactly once")
	testing.expect(t, cell_stop(cell), "service must publish the sticky stop")
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 1 && rel == 1, "service must count 1/1")

	stopped3 := mp.cancelled(token) || cell_stop(cell)
	testing.expect(t, stopped3, "latched token or published stop must read stopped")
	for _ in 0 ..< 2 {
		p3, eff3 := mp.reader_decide(p2, .Emit, true, stopped3, false, false)
		testing.expect(t, p3 == .Ready && eff3 == .Discard, "post-latch emit must discard, never publish")
		p2 = p3
	}
	p4, eff4 := mp.reader_decide(p2, .Enter, true, stopped3, false, false)
	testing.expect(t, p4 == .Ready && eff4 == .Discard, "post-latch enter must not admit a new read")

	p5, eff5 := mp.reader_decide(p4, .Close, true, stopped3, false, false)
	testing.expect(t, p5 == .Closing && eff5 == .Drain, "owner close must drain once")
	p6, eff6 := mp.reader_decide(p5, .Destroy, true, stopped3, false, true)
	testing.expect(t, p6 == .Closing && eff6 == .Reject, "undrained destroy must refuse")
	mp.unregister_interrupt(token, intr)
	sig2, rel2 := mp.cancel_counts(token)
	testing.expect(t, sig2 == 1 && rel2 == 1, "drain after service must not double count")
	p7, eff7 := mp.reader_decide(p6, .Destroy, true, stopped3, true, false)
	testing.expect(t, p7 == .Dead && eff7 == .Release, "drained non-running destroy must release plainly")
	if eff7 == .Release || eff7 == .Cancel_Release {releases += 1}
	if eff7 == .Cancel_Release {native_cancels += 1}
	testing.expect_value(t, releases, 1)
	testing.expect_value(t, native_cancels, 0)
	p8, eff8 := mp.reader_decide(p7, .Emit, true, stopped3, true, false)
	testing.expect(t, p8 == .Dead && eff8 == .Reject, "dead must refuse a late emit")
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
	cell_owner_unref(cell)
}

@(test)
test_nil_interrupt_procs_are_guarded :: proc(t: ^testing.T) {
	// A zero Interrupt (nil ctx, nil signal/release procedures) exercises
	// every nil-procedure guard in the token arbitration: registration,
	// rejection, latch, service, unregister and counters must never call
	// through a nil procedure, and service still counts the claim once.
	a := context.allocator
	zero_intr: mp.Interrupt

	token, e1 := mp.cancel_new(a)
	testing.expect_value(t, e1, mp.Error.None)
	defer mp.cancel_free(token)
	testing.expect_value(t, mp.register_interrupt(token, zero_intr), mp.Error.None)
	testing.expect_value(t, mp.register_interrupt(token, zero_intr), mp.Error.Protocol)
	testing.expect(t, mp.cancel_latch(token), "zero registration must move to claim")
	testing.expect(t, mp.service_claim(token), "zero claim must service once without calling nil procs")
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 1 && rel == 1, "nil-proc service must still count 1/1")
	testing.expect(t, !mp.service_claim(token), "second service must find no claim")
	mp.unregister_interrupt(token, zero_intr)
	sig2, rel2 := mp.cancel_counts(token)
	testing.expect(t, sig2 == 1 && rel2 == 1, "post-service unregister must change nothing")

	token2, e2 := mp.cancel_new(a)
	testing.expect_value(t, e2, mp.Error.None)
	defer mp.cancel_free(token2)
	testing.expect_value(t, mp.register_interrupt(token2, zero_intr), mp.Error.None)
	mp.unregister_interrupt(token2, zero_intr)
	sig3, rel3 := mp.cancel_counts(token2)
	testing.expect(t, sig3 == 0 && rel3 == 0, "nil-release unregister must count no release")
	testing.expect(t, !mp.cancel_latch(token2), "unregistered token must report no claim to a latch")
	testing.expect(t, mp.cancelled(token2), "the latch must still stick on the token")
	testing.expect_value(t, mp.register_interrupt(token2, zero_intr), mp.Error.Cancelled)
	testing.expect(t, mp.service_claim(token2), "claimed zero handle must service once")
	sig4, rel4 := mp.cancel_counts(token2)
	testing.expect(t, sig4 == 1 && rel4 == 1, "nil-proc claimed service must count 1/1")
	testing.expect(t, !mp.cancel_latch(token2), "drained token must report no new claim")
	testing.expect(t, mp.cancelled(token2), "latch stays sticky after nil-proc service")
}

@(test)
test_two_cell_allocation_failure_sweep :: proc(t: ^testing.T) {
	// Four allocation sites in order: cancel_new token, cancel_new state,
	// cell A, cell B. Failure at any site leaves zero live allocations
	// after rollback of whatever succeeded; the never-firing ordinal 5
	// runs the full two-cell lifecycle (A services, B rejected Protocol)
	// to zero live with exactly four allocation attempts.
	for ordinal in 1 ..= 5 {
		cs := Count_State{backing = context.allocator, fail_at = ordinal}
		a := runtime.Allocator{procedure = count_proc, data = &cs}
		token, terr := mp.cancel_new(a)
		if terr != .None {
			testing.expect(t, token == nil, "failed cancel_new must return no token")
			testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
			testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), ordinal)
			continue
		}
		cell_a, cerr_a := new(Cell, a)
		if cerr_a != nil {
			testing.expect(t, cell_a == nil, "failed cell A allocation must return nil")
			testing.expect_value(t, intrinsics.atomic_load(&cs.live), 2)
			mp.cancel_free(token)
			testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
			testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), ordinal)
			continue
		}
		cell_a.refs = 2
		cell_a.handle = int(mp.Reader_Handle.Live)
		cell_a.alloc = a
		intr_a := mp.Interrupt{ctx = cell_a, signal = cell_signal, release = cell_release}
		cell_b, cerr_b := new(Cell, a)
		if cerr_b != nil {
			testing.expect(t, cell_b == nil, "failed cell B allocation must return nil")
			testing.expect_value(t, intrinsics.atomic_load(&cs.live), 3)
			testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), ordinal)
			intr_a.release(intr_a.ctx)
			testing.expect_value(t, intrinsics.atomic_load(&cell_a.drops), 1)
			cell_owner_unref(cell_a)
			mp.cancel_free(token)
			testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
			testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), ordinal)
			continue
		}
		cell_b.refs = 2
		cell_b.handle = int(mp.Reader_Handle.Live)
		cell_b.alloc = a
		intr_b := mp.Interrupt{ctx = cell_b, signal = cell_signal, release = cell_release}
		testing.expect_value(t, intrinsics.atomic_load(&cs.live), 4)
		testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), 4)
		testing.expect_value(t, mp.register_interrupt(token, intr_a), mp.Error.None)
		testing.expect_value(t, mp.register_interrupt(token, intr_b), mp.Error.Protocol)
		testing.expect_value(t, intrinsics.atomic_load(&cell_b.drops), 1)
		testing.expect(t, mp.cancel_latch(token), "cell A registration must latch")
		testing.expect(t, mp.service_claim(token), "cell A claim must service once")
		sig, rel := mp.cancel_counts(token)
		testing.expect(t, sig == 1 && rel == 1, "two-cell lifecycle must count only cell A service")
		testing.expect_value(t, intrinsics.atomic_load(&cell_a.drops), 1)
		testing.expect_value(t, intrinsics.atomic_load(&cell_a.signals), 1)
		testing.expect_value(t, intrinsics.atomic_load(&cell_b.signals), 0)
		cell_owner_unref(cell_a)
		cell_owner_unref(cell_b)
		mp.cancel_free(token)
		testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
		testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), 4)
	}
}

@(test)
test_cell_storage_freed_only_at_last_owner_ref :: proc(t: ^testing.T) {
	// Ownership timing under a counting allocator: the callback drop at
	// service releases one of the cell's two references but must not free
	// the storage while the owner reference is held; freeing happens
	// exactly at the final owner unref, after which only the token's two
	// allocations remain live.
	cs := Count_State{backing = context.allocator}
	a := runtime.Allocator{procedure = count_proc, data = &cs}
	token, terr := mp.cancel_new(a)
	testing.expect_value(t, terr, mp.Error.None)
	testing.expect_value(t, intrinsics.atomic_load(&cs.live), 2)
	testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), 2)
	cell, cerr := new(Cell, a)
	testing.expect_value(t, cerr, runtime.Allocator_Error.None)
	cell.refs = 2
	cell.handle = int(mp.Reader_Handle.Live)
	cell.alloc = a
	intr := mp.Interrupt{ctx = cell, signal = cell_signal, release = cell_release}
	testing.expect_value(t, intrinsics.atomic_load(&cs.live), 3)
	testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), 3)
	testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
	testing.expect(t, mp.cancel_latch(token), "registration must latch")
	testing.expect(t, mp.service_claim(token), "claim must service once")
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 1 && rel == 1, "service must count 1/1")
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
	testing.expect_value(t, cell.refs, 1)
	testing.expect_value(t, intrinsics.atomic_load(&cs.live), 3)
	intr.signal(intr.ctx)
	intr.signal(intr.ctx)
	testing.expect_value(t, intrinsics.atomic_load(&cell.signals), 3)
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
	testing.expect_value(t, cell.refs, 1)
	testing.expect_value(t, intrinsics.atomic_load(&cs.live), 3)
	testing.expect(t, cell_stop(cell), "stop stays published through the held owner ref")
	cell_owner_unref(cell)
	testing.expect_value(t, intrinsics.atomic_load(&cs.live), 2)
	testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), 3)
	mp.cancel_free(token)
	testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
	testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), 3)
}

@(test)
test_replay_index_roundtrip_and_adjacency :: proc(t: ^testing.T) {
	// Decode->encode direction for the replay --vectors index space:
	// every index 0..<320 decodes to fields that re-encode to the same
	// index and reproduce the independent oracle row. The Ready/Reading
	// adjacency rows 79 (last Ready: Destroy, all flags true, rejects in
	// place) and 80 (first Reading: Enter, all flags false, foreign,
	// rejects in place) are pinned by name.
	for idx in 0 ..< 320 {
		rest := idx
		running := (rest % 2) == 1
		rest /= 2
		drained := (rest % 2) == 1
		rest /= 2
		stopped := (rest % 2) == 1
		rest /= 2
		owner := (rest % 2) == 1
		rest /= 2
		op := mp.Reader_Op(rest % 5)
		p := mp.Reader_Phase(rest / 5)
		enc := (((int(p) * 5 + int(op)) * 2 + (owner ? 1 : 0)) * 2 + (stopped ? 1 : 0)) * 2 +
			(drained ? 1 : 0)
		enc = enc * 2 + (running ? 1 : 0)
		testing.expect_value(t, enc, idx)
		got_p, got_e := mp.reader_decide(p, op, owner, stopped, drained, running)
		want_p, want_e := oracle_decide_expected(p, op, owner, stopped, drained, running)
		testing.expect(t, got_p == want_p && got_e == want_e,
			"round-tripped replay row must match the independent oracle")
	}
	enc79 := (((int(mp.Reader_Phase.Ready) * 5 + int(mp.Reader_Op.Destroy)) * 2 + 1) * 2 + 1) * 2 + 1
	enc79 = enc79 * 2 + 1
	testing.expect_value(t, enc79, 79)
	got79_p, got79_e := mp.reader_decide(.Ready, .Destroy, true, true, true, true)
	testing.expect(t, got79_p == .Ready && got79_e == .Reject,
		"index 79 (last Ready row) must reject Destroy in place")
	enc80 := (((int(mp.Reader_Phase.Reading) * 5 + int(mp.Reader_Op.Enter)) * 2 + 0) * 2 + 0) * 2 + 0
	enc80 = enc80 * 2 + 0
	testing.expect_value(t, enc80, 80)
	got80_p, got80_e := mp.reader_decide(.Reading, .Enter, false, false, false, false)
	testing.expect(t, got80_p == .Reading && got80_e == .Reject,
		"index 80 (first Reading row) must reject a foreign Enter in place")
}


@(test)
test_cancelled_read_replay_counterexample :: proc(t: ^testing.T) {
	// A literal trace exercises the cancelled read and terminal retry as a
	// sequence, with expected states independent of the replay decoder.
	Step :: struct {
		op: mp.Reader_Op,
		stopped, drained, running: bool,
		want_phase: mp.Reader_Phase,
		want_effect: mp.Reader_Effect,
	}
	steps := [7]Step {
		{.Enter, false, false, true, .Reading, .Read},
		{.Close, true, false, true, .Reading, .Reject},
		{.Leave, true, false, true, .Ready, .Discard},
		{.Emit, true, false, true, .Ready, .Discard},
		{.Close, true, false, true, .Closing, .Drain},
		{.Destroy, true, true, true, .Dead, .Cancel_Release},
		{.Destroy, true, true, true, .Dead, .Reject},
	}
	phase := mp.Reader_Phase.Ready
	releases := 0
	for step in steps {
		next, effect := mp.reader_decide(phase, step.op, true, step.stopped, step.drained, step.running)
		testing.expect(t, next == step.want_phase && effect == step.want_effect, "cancelled read trace mismatch")
		if effect == .Release || effect == .Cancel_Release {releases += 1}
		phase = next
	}
	testing.expect_value(t, releases, 1)
}

@(test)
test_irrelevant_flags_do_not_change_decisions :: proc(t: ^testing.T) {
	// Drain completion and running status matter only for Destroy; stop
	// affects sample admission and publication, not Close or Destroy.
	// Compare paired inputs directly, independently of the table oracle.
	pairs := 0
	for phase in mp.Reader_Phase {
		for op in mp.Reader_Op {
			for owner in ([2]bool{false, true}) {
				for stopped in ([2]bool{false, true}) {
					for drained in ([2]bool{false, true}) {
						for running in ([2]bool{false, true}) {
							p, e := mp.reader_decide(phase, op, owner, stopped, drained, running)
							if op != .Destroy {
								p2, e2 := mp.reader_decide(phase, op, owner, stopped, !drained, running)
								testing.expect(t, p == p2 && e == e2, "drain flag changed a non-Destroy decision")
								p3, e3 := mp.reader_decide(phase, op, owner, stopped, drained, !running)
								testing.expect(t, p == p3 && e == e3, "running flag changed a non-Destroy decision")
								pairs += 2
							}
							if op == .Close || op == .Destroy {
								p4, e4 := mp.reader_decide(phase, op, owner, !stopped, drained, running)
								testing.expect(t, p == p4 && e == e4, "stop flag changed a teardown decision")
								pairs += 1
							}
						}
					}
				}
			}
		}
	}
	testing.expect_value(t, pairs, 640)
}
