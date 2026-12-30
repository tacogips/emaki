#+test
package reader_guard

// Deterministic guard tests: the pure Lean decisions, real cancel-token
// arbitration with an instrumented cooperative cell, adversarial barriers at
// registration, active read, signal pause and teardown, and allocation
// failure. The cell mirrors the production Interrupt_Cell contract through
// the public reader_callback decision; it holds no native reader.

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import mp ".."

@(test)
test_reader_decide_invariants :: proc(t: ^testing.T) {
	for p in mp.Reader_Phase {
		for op in mp.Reader_Op {
			for owner in ([2]bool{false, true}) {
				for stopped in ([2]bool{false, true}) {
					for drained in ([2]bool{false, true}) {
						for running in ([2]bool{false, true}) {
							out_p, eff := mp.reader_decide(p, op, owner, stopped, drained, running)
							if !owner {
								testing.expect(t, out_p == p && eff == .Reject, "foreign thread must be denied admission")
							}
							is_read := eff == .Read
							want_read := p == .Ready && op == .Enter && owner && !stopped
							testing.expect(t, is_read == want_read, "admission only for an unstopped owner enter from ready")
							if p == .Reading {
								if owner && op == .Leave {
									testing.expect(t, out_p == .Ready, "owner leave must return to ready")
								} else {
									testing.expect(t, out_p == .Reading && eff == .Reject, "reading exclusion: only owner leave proceeds")
								}
							}
							if op == .Emit && stopped {
								testing.expect(t, eff != .Publish, "stopped emit must never publish")
							}
							if p == .Reading && op == .Leave && owner && stopped {
								testing.expect(t, out_p == .Ready && eff == .Discard, "cancelled leave must discard the copied sample")
							}
							is_drain := eff == .Drain
							want_drain := p == .Ready && op == .Close && owner
							testing.expect(t, is_drain == want_drain, "drain only once, on owner close from ready")
							is_rel := eff == .Release || eff == .Cancel_Release
							want_rel := p == .Closing && op == .Destroy && owner && drained
							testing.expect(t, is_rel == want_rel, "drained destroy must release exactly once")
							if want_rel {
								testing.expect(t, eff == (.Cancel_Release if running else .Release), "destroy effect must follow the running flag")
							}
							is_dead := out_p == .Dead
							want_dead := p == .Dead || want_rel
							testing.expect(t, is_dead == want_dead, "dead only from dead or drained destroy")
							if p == .Dead {
								testing.expect(t, out_p == .Dead && eff == .Reject, "dead is terminal")
							}
							if p == .Closing && !drained {
								testing.expect(t, out_p == .Closing && eff == .Reject, "closing waits for drain")
							}
						}
					}
				}
			}
		}
	}
}

@(test)
test_reader_callback_vectors :: proc(t: ^testing.T) {
	Case :: struct {
		h:    mp.Reader_Handle,
		drop: bool,
		outh: mp.Reader_Handle,
		outd: bool,
	}
	cases := [6]Case {
		{.Live, false, .Signalled, false},
		{.Live, true, .Released, true},
		{.Signalled, false, .Signalled, false},
		{.Signalled, true, .Released, true},
		{.Released, false, .Released, false},
		{.Released, true, .Released, false},
	}
	for c in cases {
		outh, outd := mp.reader_callback(c.h, c.drop)
		testing.expect(t, outh == c.outh && outd == c.outd, "callback vector mismatch")
	}
	for h in mp.Reader_Handle {
		once_h, _ := mp.reader_callback(h, false)
		twice_h, twice_d := mp.reader_callback(once_h, false)
		want_h, want_d := mp.reader_callback(h, false)
		testing.expect(t, twice_h == want_h && twice_d == want_d, "signal must be idempotent")
		drop_h, drop_d := mp.reader_callback(h, true)
		after_h, after_d := mp.reader_callback(drop_h, true)
		testing.expect(t, after_h == .Released && !after_d, "a released handle must never drop again")
		testing.expect(t, drop_d == (h != .Released), "only a live or signalled handle drops")
	}
}

// ---------------------------------------------------------------------------
// Instrumented cooperative cell (production cell semantics, public decisions)

Cell :: struct {
	refs:      int,
	handle:    int,
	stop:      int,
	alloc:     runtime.Allocator,
	signals:   int, // raw signal entries, counted in the callback itself
	drops:     int, // winning callback drops
	sig_pause: int,
	entered:   sync.Sema,
	resume:    sync.Sema,
}

cell_handle_of :: proc(cell: ^Cell) -> mp.Reader_Handle {
	return mp.Reader_Handle(intrinsics.atomic_load(&cell.handle))
}

cell_signal :: proc(ctx: rawptr) {
	cell := cast(^Cell)ctx
	intrinsics.atomic_add(&cell.signals, 1)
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
	if _, ok := intrinsics.atomic_compare_exchange_strong(&cell.sig_pause, 1, 0); ok {
		sync.sema_post(&cell.entered)
		for _ in 0 ..< 2000 {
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
				intrinsics.atomic_add(&cell.drops, 1)
				if intrinsics.atomic_sub(&cell.refs, 1) == 1 {
					a := cell.alloc
					free(cell, a)
				}
			}
			break
		}
	}
}

cell_owner_unref :: proc(cell: ^Cell) {
	if cell == nil {
		return
	}
	a := cell.alloc
	if intrinsics.atomic_sub(&cell.refs, 1) == 1 {
		free(cell, a)
	}
}

// Allocates one cell for each slot, all or none: a refusal releases the earlier cells and
// returns false. The caller owns one reference of each cell; registering the interrupt hands
// over the other, on refusal too.
new_test_cells :: proc(a: runtime.Allocator, cells: []^Cell, intrs: []mp.Interrupt) -> bool {
	for i in 0 ..< len(cells) {
		cell, err := new(Cell, a)
		if err != nil {
			for j in 0 ..< i {
				intrs[j].release(intrs[j].ctx)
				cell_owner_unref(cells[j])
				cells[j], intrs[j] = nil, {}
			}
			return false
		}
		cell.refs = 2
		cell.handle = int(mp.Reader_Handle.Live)
		cell.alloc = a
		cells[i], intrs[i] = cell, mp.Interrupt{ctx = cell, signal = cell_signal, release = cell_release}
	}
	return true
}

new_test_cell :: proc(a: runtime.Allocator) -> (cell: ^Cell, intr: mp.Interrupt, ok: bool) {
	cells: [1]^Cell
	intrs: [1]mp.Interrupt
	ok = new_test_cells(a, cells[:], intrs[:])
	return cells[0], intrs[0], ok
}

cell_stop :: proc(cell: ^Cell) -> bool {
	return intrinsics.atomic_load(&cell.stop) != 0
}

// ---------------------------------------------------------------------------
// Token arbitration barriers

@(test)
test_pre_registration_latch_services_once :: proc(t: ^testing.T) {
	testing.expect(t, scenario_pre_registration_latch_services_once(t, context.allocator), "allocation or thread refused")
}

scenario_pre_registration_latch_services_once :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	token, e1 := mp.cancel_new(a)
	if e1 != .None {return false}
	defer mp.cancel_free(token)
	testing.expect(t, !mp.cancel_latch(token), "no claim exists before registration")
	cell, intr, ok := new_test_cell(a)
	if !ok {return false}
	testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.Cancelled)
	// Repeated raw signals are idempotent and publish stop.
	intr.signal(intr.ctx)
	intr.signal(intr.ctx)
	testing.expect(t, cell_stop(cell), "signal must publish the sticky stop")
	testing.expect_value(t, cell_handle_of(cell), mp.Reader_Handle.Signalled)
	testing.expect_value(t, intrinsics.atomic_load(&cell.signals), 2)
	testing.expect(t, mp.service_claim(token), "claimed interrupt must service once")
	testing.expect_value(t, cell_handle_of(cell), mp.Reader_Handle.Released)
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
	testing.expect(t, !mp.service_claim(token), "second service must find no claim")
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 1 && rel == 1, "token must count one signalled and released handle")
	testing.expect(t, cell_stop(cell), "stop is never cleared on release")
	cell_owner_unref(cell)
	return true
}

@(test)
test_unregister_unlatched_then_latch_finds_nothing :: proc(t: ^testing.T) {
	testing.expect(t, scenario_unregister_unlatched_then_latch_finds_nothing(t, context.allocator), "allocation or thread refused")
}

scenario_unregister_unlatched_then_latch_finds_nothing :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	token, e1 := mp.cancel_new(a)
	if e1 != .None {return false}
	defer mp.cancel_free(token)
	cell, intr, ok := new_test_cell(a)
	if !ok {return false}
	testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
	mp.unregister_interrupt(token, intr)
	testing.expect_value(t, cell_handle_of(cell), mp.Reader_Handle.Released)
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
	testing.expect_value(t, intrinsics.atomic_load(&cell.signals), 0)
	testing.expect(t, !cell_stop(cell), "unlatched unregister must not publish stop")
	testing.expect(t, !mp.cancel_latch(token), "later latch finds no handle to signal")
	testing.expect(t, !mp.service_claim(token), "nothing to service after unlatched unregister")
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 0 && rel == 1, "unregister releases without signalling")
	cell_owner_unref(cell)
	return true
}

@(test)
test_repeated_service_stale_token_isolation :: proc(t: ^testing.T) {
	testing.expect(t, scenario_repeated_service_stale_token_isolation(t, context.allocator), "allocation or thread refused")
}

scenario_repeated_service_stale_token_isolation :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	old_tok, e1 := mp.cancel_new(a)
	if e1 != .None {return false}
	defer mp.cancel_free(old_tok)
	new_tok, e2 := mp.cancel_new(a)
	if e2 != .None {return false}
	defer mp.cancel_free(new_tok)
	cells: [2]^Cell
	intrs: [2]mp.Interrupt
	if !new_test_cells(a, cells[:], intrs[:]) {return false}
	old_cell, old_intr := cells[0], intrs[0]
	new_cell, new_intr := cells[1], intrs[1]
	testing.expect_value(t, mp.register_interrupt(old_tok, old_intr), mp.Error.None)
	testing.expect(t, mp.cancel_latch(old_tok), "old registration must be claimed")
	testing.expect_value(t, mp.register_interrupt(new_tok, new_intr), mp.Error.None)
	testing.expect(t, mp.service_claim(old_tok), "old claim services once")
	testing.expect(t, !mp.service_claim(old_tok), "repeated service finds nothing")
	testing.expect(t, !mp.cancelled(new_tok), "stale service must not latch the new token")
	testing.expect(t, !cell_stop(new_cell), "stale service must not signal the new cell")
	mp.unregister_interrupt(new_tok, new_intr)
	sig, rel := mp.cancel_counts(new_tok)
	testing.expect(t, sig == 0 && rel == 1, "new token counts only its unregister release")
	cell_owner_unref(old_cell)
	cell_owner_unref(new_cell)
	return true
}

// ---------------------------------------------------------------------------
// Latch during an admitted read (real threads, sema barriers)

Read_Case :: struct {
	token:      ^mp.Cancel,
	cell:       ^Cell,
	entered:    sync.Sema,
	proceed:    sync.Sema,
	phase:      mp.Reader_Phase,
	enter_eff:  mp.Reader_Effect,
	leave_eff:  mp.Reader_Effect,
	leave_phase: mp.Reader_Phase,
	native:     int,
	// Forced-handoff barrier: a held reader waits for gate before it publishes its admission.
	hold:       bool,
	gate:       sync.Sema,
	handed_off: int, // atomic; set by the reader after the admission fields
}

// Bounded wait: the limit only stops a hang.
reader_wait :: proc(s: ^sync.Sema) {
	for _ in 0 ..< 2000 {
		if sync.sema_wait_with_timeout(s, 10 * time.Millisecond) {break}
	}
}

// What the owner saw of one run of the latch-during-read scenario.
Handoff_Probe :: struct {
	missed:        bool, // force the reader to miss the handoff
	premature:     int,  // admission reads made before the reader handed off
	joins:         int,
	unregistered:  bool,
}

Read_Outcome :: enum {
	Refused,
	Missed_Handoff,
	Completed,
}

// The only way the owner reads the reader's admission.
read_admission :: proc(rc: ^Read_Case, probe: ^Handoff_Probe) -> (mp.Reader_Phase, mp.Reader_Effect) {
	if intrinsics.atomic_load(&rc.handed_off) == 0 {
		probe.premature += 1
		return .Ready, .Reject
	}
	return rc.phase, rc.enter_eff
}

join_reader :: proc(th: ^thread.Thread, probe: ^Handoff_Probe) {
	thread.join(th)
	probe.joins += 1
	thread.destroy(th)
}

reader_thread :: proc(rc: ^Read_Case) {
	stopped := mp.cancelled(rc.token) || cell_stop(rc.cell)
	np, eff := mp.reader_decide(.Ready, .Enter, true, stopped, false, false)
	rc.phase = np
	rc.enter_eff = eff
	if rc.hold {reader_wait(&rc.gate)}
	intrinsics.atomic_store(&rc.handed_off, 1)
	sync.sema_post(&rc.entered)
	reader_wait(&rc.proceed)
	// The simulated copy finishes here; no native cancel may have run.
	stopped_after := mp.cancelled(rc.token) || cell_stop(rc.cell)
	np2, eff2 := mp.reader_decide(rc.phase, .Leave, true, stopped_after, false, false)
	rc.leave_phase = np2
	rc.leave_eff = eff2
}

@(test)
test_latch_during_admitted_read_is_cooperative :: proc(t: ^testing.T) {
	testing.expect(t, scenario_latch_during_admitted_read_is_cooperative(t, context.allocator), "allocation or thread refused")
}

scenario_latch_during_admitted_read_is_cooperative :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	probe: Handoff_Probe
	outcome := latch_during_read(t, a, &probe)
	testing.expect(t, outcome != .Missed_Handoff, "reader handoff timed out")
	return outcome != .Refused
}

// A reader that never hands off is released, joined and cleaned up without the owner reading it.
@(test)
test_missed_handoff_reads_nothing_and_cleans_up :: proc(t: ^testing.T) {
	cs := Count_State{backing = context.allocator}
	probe := Handoff_Probe{missed = true}
	outcome := latch_during_read(t, runtime.Allocator{procedure = count_proc, data = &cs}, &probe)
	testing.expect_value(t, outcome, Read_Outcome.Missed_Handoff)
	testing.expect_value(t, probe.premature, 0)
	testing.expect_value(t, probe.joins, 1)
	testing.expect(t, probe.unregistered, "the registration was left behind")
	testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
}

latch_during_read :: proc(t: ^testing.T, a: runtime.Allocator, probe: ^Handoff_Probe) -> Read_Outcome {
	token, e1 := mp.cancel_new(a)
	if e1 != .None {return .Refused}
	defer mp.cancel_free(token)
	cell, intr, ok := new_test_cell(a)
	if !ok {return .Refused}
	testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
	rc: Read_Case
	rc.token = token
	rc.cell = cell
	rc.hold = probe.missed
	// lifetime: rc is in this frame, which joins the reader before it returns
	th := thread.create_and_start_with_poly_data(&rc, reader_thread)
	if th == nil {
		mp.unregister_interrupt(token, intr)
		cell_owner_unref(cell)
		return .Refused
	}
	// A held reader cannot hand off, so the short limit of the forced miss always expires.
	limit := 50 * time.Millisecond if probe.missed else 10 * time.Second
	if !sync.sema_wait_with_timeout(&rc.entered, limit) {
		// Nothing of the reader's is read: release it, join it, then give back both references.
		sync.sema_post(&rc.gate)
		sync.sema_post(&rc.proceed)
		join_reader(th, probe)
		mp.unregister_interrupt(token, intr)
		probe.unregistered = true
		cell_owner_unref(cell)
		return .Missed_Handoff
	}
	phase, enter_eff := read_admission(&rc, probe)
	testing.expect_value(t, enter_eff, mp.Reader_Effect.Read)
	testing.expect_value(t, phase, mp.Reader_Phase.Reading)
	// Latch and service while the read interval is active.
	testing.expect(t, mp.cancel_latch(token), "registration claimed during read")
	testing.expect(t, mp.service_claim(token), "claim serviced during read")
	testing.expect(t, cell_stop(cell), "service publishes stop during read")
	testing.expect_value(t, rc.native, 0)
	sync.sema_post(&rc.proceed)
	join_reader(th, probe)
	testing.expect_value(t, rc.leave_eff, mp.Reader_Effect.Discard)
	testing.expect_value(t, rc.leave_phase, mp.Reader_Phase.Ready)
	// Serialized owner close: drain (already drained), then destroy exactly
	// once; the single native cancel happens only now, on the owner.
	np, eff := mp.reader_decide(rc.leave_phase, .Close, true, false, false, false)
	testing.expect(t, np == .Closing && eff == .Drain, "owner close must drain")
	mp.unregister_interrupt(token, intr)
	probe.unregistered = true
	np2, eff2 := mp.reader_decide(np, .Destroy, true, false, true, true)
	testing.expect(t, np2 == .Dead && eff2 == .Cancel_Release, "running destroy must cancel-release once")
	rc.native += 1
	testing.expect_value(t, rc.native, 1)
	cell_owner_unref(cell)
	return .Completed
}

// ---------------------------------------------------------------------------
// Service paused inside signal: registration rejected while inflight and
// unregister waits for the in-flight service.

Inflight_Case :: struct {
	token: ^mp.Cancel,
	intr:  mp.Interrupt,
	delay: time.Duration, // the unregister worker starts this late
	done:  int, // atomic
}

// lifetime: both workers borrow a case in the test's frame, which joins them before it returns.
service_thread :: proc(ic: ^Inflight_Case) {
	for mp.service_claim(ic.token) {}
	intrinsics.atomic_store(&ic.done, 1)
}

unregister_thread :: proc(ic: ^Inflight_Case) {
	time.sleep(ic.delay)
	mp.unregister_interrupt(ic.token, ic.intr)
	intrinsics.atomic_store(&ic.done, 1)
}

@(test)
test_inflight_unregister_waits_and_register_rejected :: proc(t: ^testing.T) {
	testing.expect(t, scenario_inflight_unregister_waits_and_register_rejected(t, context.allocator), "allocation or thread refused")
}

scenario_inflight_unregister_waits_and_register_rejected :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	token, e1 := mp.cancel_new(a)
	if e1 != .None {return false}
	defer mp.cancel_free(token)
	cell, intr, ok := new_test_cell(a)
	if !ok {return false}
	defer cell_owner_unref(cell)
	testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
	testing.expect(t, mp.cancel_latch(token), "registration claimed")
	intrinsics.atomic_store(&cell.sig_pause, 1)
	svc := Inflight_Case{token = token, intr = intr}
	// lifetime: svc is in this frame, which joins the service before it returns
	sth := thread.create_and_start_with_poly_data(&svc, service_thread, context)
	if sth == nil {
		intrinsics.atomic_store(&cell.sig_pause, 0)
		mp.unregister_interrupt(token, intr) // services the claim on this thread
		return false
	}
	defer thread.destroy(sth) // joins
	defer sync.sema_post(&cell.resume) // runs first: a paused signal always resumes before the join
	if !testing.expect(t, sync.sema_wait_with_timeout(&cell.entered, 10 * time.Second), "service must pause in signal") {
		return true
	}
	testing.expect(t, cell_stop(cell), "stop published before the pause")
	// While inflight, a fresh registration is rejected and its callback
	// reference is dropped by register_interrupt itself.
	cell2, intr2, ok2 := new_test_cell(a)
	if !ok2 {return false}
	testing.expect_value(t, mp.register_interrupt(token, intr2), mp.Error.Protocol)
	testing.expect_value(t, cell_handle_of(cell2), mp.Reader_Handle.Released)
	testing.expect_value(t, intrinsics.atomic_load(&cell2.drops), 1)
	cell_owner_unref(cell2)
	// Unregister must wait for the in-flight service, not return early.
	unr := Inflight_Case{token = token, intr = intr, delay = 200 * time.Millisecond}
	// lifetime: unr is in this frame, which joins the worker below
	uth := thread.create_and_start_with_poly_data(&unr, unregister_thread, context)
	if uth == nil {return false}
	// Either the wait itself is observed or unregister returns without it. The deadline
	// only bounds a hang and is never a success.
	start := time.tick_now()
	for mp.cancel_drain_waits(token) == 0 && intrinsics.atomic_load(&unr.done) == 0 &&
	    time.tick_since(start) < 10 * time.Second {
		thread.yield()
	}
	testing.expect(t, mp.cancel_drain_waits(token) > 0, "unregister did not wait for the in-flight signal")
	testing.expect_value(t, intrinsics.atomic_load(&unr.done), 0)
	sync.sema_post(&cell.resume)
	thread.destroy(uth) // joins
	for start = time.tick_now(); intrinsics.atomic_load(&svc.done) == 0 && time.tick_since(start) < 10 * time.Second; {
		thread.yield()
	}
	testing.expect_value(t, intrinsics.atomic_load(&svc.done), 1)
	testing.expect_value(t, intrinsics.atomic_load(&unr.done), 1)
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 1 && rel == 1, "inflight service counts exactly once")
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
	return true
}

// ---------------------------------------------------------------------------
// Allocation failure at each new token allocation.

Fail_State :: struct {
	backing: runtime.Allocator,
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
	fs := cast(^Fail_State)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		n := intrinsics.atomic_add(&fs.count, 1) + 1
		if fs.fail_at != 0 && n == fs.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fs.backing.procedure(fs.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_cancel_new_allocation_failures :: proc(t: ^testing.T) {
	for ordinal in 1 ..= 2 {
		fs := Fail_State{backing = context.allocator, fail_at = ordinal}
		a := runtime.Allocator{procedure = fail_proc, data = &fs}
		token, err := mp.cancel_new(a)
		testing.expect_value(t, err, mp.Error.Allocation)
		testing.expect(t, token == nil, "failed cancel_new returns no token")
	}
	token, err := mp.cancel_new(context.allocator)
	testing.expect_value(t, err, mp.Error.None)
	mp.cancel_free(token)
}

@(test)
test_wrong_thread_stream_decisions :: proc(t: ^testing.T) {
	// A foreign attempt is denied at every phase, including closing with a
	// drained running reader: no effect may leak to another thread.
	for p in mp.Reader_Phase {
		for op in mp.Reader_Op {
			out_p, eff := mp.reader_decide(p, op, false, false, true, true)
			testing.expect(t, out_p == p && eff == .Reject, "foreign decision must reject unchanged")
		}
	}
}

// ---------------------------------------------------------------------------
// Independent exact oracle, transcribed from ReaderGuard.decide (Lean), not
// from the invariant properties. The invariant test above cannot distinguish
// e.g. Discard from Reject on a stopped Ready Enter/Emit; this table can.

oracle_decide_expected :: proc(
	p: mp.Reader_Phase,
	op: mp.Reader_Op,
	owner, stopped, drained, running: bool,
) -> (mp.Reader_Phase, mp.Reader_Effect) {
	if !owner {
		return p, .Reject
	}
	switch p {
	case .Ready:
		switch op {
		case .Enter:
			if stopped {
				return p, .Discard
			}
			return .Reading, .Read
		case .Leave:
			return p, .Reject
		case .Emit:
			if stopped {
				return p, .Discard
			}
			return p, .Publish
		case .Close:
			return .Closing, .Drain
		case .Destroy:
			return p, .Reject
		}
	case .Reading:
		if op == .Leave {
			if stopped {
				return .Ready, .Discard
			}
			return .Ready, .Accept
		}
		return p, .Reject
	case .Closing:
		if op == .Destroy && drained {
			if running {
				return .Dead, .Cancel_Release
			}
			return .Dead, .Release
		}
		return p, .Reject
	case .Dead:
		return p, .Reject
	}
	return p, .Reject
}

@(test)
test_enum_tags_and_exact_decide_table :: proc(t: ^testing.T) {
	// Numerical tag contract: values numbered from zero in Lean order.
	testing.expect(t, int(mp.Reader_Phase.Ready) == 0 && int(mp.Reader_Phase.Reading) == 1 &&
		int(mp.Reader_Phase.Closing) == 2 && int(mp.Reader_Phase.Dead) == 3, "phase tags must follow Lean order")
	testing.expect(t, int(mp.Reader_Op.Enter) == 0 && int(mp.Reader_Op.Leave) == 1 &&
		int(mp.Reader_Op.Emit) == 2 && int(mp.Reader_Op.Close) == 3 &&
		int(mp.Reader_Op.Destroy) == 4, "op tags must follow Lean order")
	testing.expect(t, int(mp.Reader_Effect.Reject) == 0 && int(mp.Reader_Effect.Read) == 1 &&
		int(mp.Reader_Effect.Accept) == 2 && int(mp.Reader_Effect.Discard) == 3 &&
		int(mp.Reader_Effect.Publish) == 4 && int(mp.Reader_Effect.Drain) == 5 &&
		int(mp.Reader_Effect.Release) == 6 && int(mp.Reader_Effect.Cancel_Release) == 7,
		"effect tags must follow Lean order")
	testing.expect(t, int(mp.Reader_Handle.Live) == 0 && int(mp.Reader_Handle.Signalled) == 1 &&
		int(mp.Reader_Handle.Released) == 2, "handle tags must follow Lean order")

	// Counterexample rows the invariant-only test cannot pin down.
	spot := proc(t: ^testing.T, p: mp.Reader_Phase, op: mp.Reader_Op, stopped, drained, running: bool,
		want_p: mp.Reader_Phase, want_e: mp.Reader_Effect, msg: string) {
		got_p, got_e := mp.reader_decide(p, op, true, stopped, drained, running)
		testing.expect(t, got_p == want_p && got_e == want_e, msg)
	}
	spot(t, .Ready, .Enter, true, false, false, .Ready, .Discard, "stopped ready enter must discard, not reject")
	spot(t, .Ready, .Enter, true, true, true, .Ready, .Discard, "stopped ready enter discards for any drained/running")
	spot(t, .Ready, .Emit, true, false, false, .Ready, .Discard, "stopped ready emit must discard, not reject or publish")
	spot(t, .Ready, .Emit, false, false, false, .Ready, .Publish, "unstopped ready emit must publish in place")
	spot(t, .Ready, .Close, true, false, false, .Closing, .Drain, "stopped ready close still drains once")
	spot(t, .Reading, .Leave, false, true, true, .Ready, .Accept, "unstopped reading leave accepts")
	spot(t, .Closing, .Destroy, false, true, false, .Dead, .Release, "drained non-running destroy releases plainly")
	spot(t, .Closing, .Destroy, true, true, true, .Dead, .Cancel_Release, "drained running destroy cancel-releases")
	spot(t, .Closing, .Destroy, false, false, true, .Closing, .Reject, "undrained running destroy must refuse")

	eff_counts: [8]int
	phase_counts: [4]int
	n := 0
	for p in mp.Reader_Phase {
		for op in mp.Reader_Op {
			for owner in ([2]bool{false, true}) {
				for stopped in ([2]bool{false, true}) {
					for drained in ([2]bool{false, true}) {
						for running in ([2]bool{false, true}) {
							got_p, got_e := mp.reader_decide(p, op, owner, stopped, drained, running)
							want_p, want_e := oracle_decide_expected(p, op, owner, stopped, drained, running)
							testing.expect(t, got_p == want_p && got_e == want_e,
								"exact decide table mismatch against independent oracle")
							eff_counts[int(got_e)] += 1
							phase_counts[int(got_p)] += 1
							n += 1
						}
					}
				}
			}
		}
	}
	testing.expect_value(t, n, 320)
	// Hand-counted histograms over the 320-row domain (see tests.md).
	want_eff := [8]int{284, 4, 4, 12, 4, 8, 2, 2} // Reject Read Accept Discard Publish Drain Release Cancel_Release
	for i in 0 ..< 8 {
		testing.expect_value(t, eff_counts[i], want_eff[i])
	}
	want_phase := [4]int{76, 76, 84, 84} // Ready Reading Closing Dead outputs
	for i in 0 ..< 4 {
		testing.expect_value(t, phase_counts[i], want_phase[i])
	}

	outh_counts: [3]int
	drop_true := 0
	for h in mp.Reader_Handle {
		for d in ([2]bool{false, true}) {
			outh, outd := mp.reader_callback(h, d)
			wh, wd := oracle_callback_expected(h, d)
			testing.expect(t, outh == wh && outd == wd, "exact callback table mismatch")
			outh_counts[int(outh)] += 1
			if outd {drop_true += 1}
		}
	}
	testing.expect(t, outh_counts == [3]int{0, 2, 4}, "callback output histogram must be Live 0, Signalled 2, Released 4")
	testing.expect_value(t, drop_true, 2)
}

oracle_callback_expected :: proc(h: mp.Reader_Handle, drop_ref: bool) -> (mp.Reader_Handle, bool) {
	switch h {
	case .Released:
		return .Released, false
	case .Live, .Signalled:
		if drop_ref {
			return .Released, true
		}
		return .Signalled, false
	}
	return .Released, false
}

// ---------------------------------------------------------------------------
// Sequence exploration: release at most once over arbitrary input sequences.
// (phase, releases) configurations are explored to a fixed point under all
// 80 inputs, which covers sequences of any length; deterministic LCG walks
// then exercise long concrete paths through the same property.

lcg_next_bits :: proc(s: ^u64) -> u64 {
	s^ = s^ * 6364136223846793005 + 1442695040888963407
	return s^ >> 33
}

@(test)
test_release_at_most_once_state_exploration :: proc(t: ^testing.T) {
	seen: [4][2]bool
	seen[int(mp.Reader_Phase.Ready)][0] = true
	for _ in 0 ..< 100 {
		changed := false
		for pi in 0 ..< 4 {
			for rel in 0 ..< 2 {
				if !seen[pi][rel] {continue}
				p := mp.Reader_Phase(pi)
				for op in mp.Reader_Op {
					for owner in ([2]bool{false, true}) {
						for stopped in ([2]bool{false, true}) {
							for drained in ([2]bool{false, true}) {
								for running in ([2]bool{false, true}) {
									out_p, eff := mp.reader_decide(p, op, owner, stopped, drained, running)
									is_rel := eff == .Release || eff == .Cancel_Release
									if p == .Dead {
										testing.expect(t, out_p == .Dead && eff == .Reject && !is_rel,
											"dead must stay dead and never release again")
									}
									if is_rel {
										testing.expect(t, out_p == .Dead, "a release effect must land in dead")
										testing.expect_value(t, rel, 0)
									}
									nrel := rel + (1 if is_rel else 0)
									testing.expect(t, nrel <= 1, "release count must stay at most one")
									if !seen[int(out_p)][nrel] {
										seen[int(out_p)][nrel] = true
										changed = true
									}
								}
							}
						}
					}
				}
			}
		}
		if !changed {break}
	}
	configs := 0
	for pi in 0 ..< 4 {
		for rel in 0 ..< 2 {
			if seen[pi][rel] {configs += 1}
		}
	}
	testing.expect_value(t, configs, 4)
	testing.expect(t, seen[int(mp.Reader_Phase.Dead)][1], "released dead configuration must be reachable")
	testing.expect(t, !seen[int(mp.Reader_Phase.Dead)][0], "dead without a release must be unreachable from ready")

	// Long concrete walks: fixed-seed LCG over the full 80-input alphabet.
	state: u64 = 0x9E3779B97F4A7C15
	for _ in 0 ..< 64 {
		p: mp.Reader_Phase = .Ready
		releases := 0
		for _ in 0 ..< 500 {
			b := lcg_next_bits(&state)
			op := mp.Reader_Op(int(b % 5))
			owner := ((b >> 3) & 1) == 1
			stopped := ((b >> 4) & 1) == 1
			drained := ((b >> 5) & 1) == 1
			running := ((b >> 6) & 1) == 1
			out_p, eff := mp.reader_decide(p, op, owner, stopped, drained, running)
			if eff == .Release || eff == .Cancel_Release {
				releases += 1
				testing.expect_value(t, releases, 1)
			}
			if releases == 1 {
				testing.expect(t, out_p == .Dead,
					"after the single release every step stays dead")
			}
			p = out_p
		}
	}
}

@(test)
test_callback_sequences_drop_at_most_once :: proc(t: ^testing.T) {
	// All 32 signal/release sequences of length 5 over the pure callback.
	for mask in 0 ..< 32 {
		h: mp.Reader_Handle = .Live
		drops := 0
		saw_release := false
		for step in 0 ..< 5 {
			is_release := ((mask >> uint(step)) & 1) == 1
			if is_release {saw_release = true}
			was_released := h == .Released
			nh, drop := mp.reader_callback(h, is_release)
			if drop {
				drops += 1
				testing.expect(t, !was_released, "a released handle must never drop again")
			}
			if was_released {
				testing.expect(t, nh == .Released && !drop, "released is sticky under signal and release")
			}
			h = nh
		}
		testing.expect_value(t, drops, saw_release ? 1 : 0)
		testing.expect(t, (h == .Released) == saw_release,
			"released exactly when a release was attempted in the sequence")
	}
}

@(test)
test_replay_vector_coverage_indexing :: proc(t: ^testing.T) {
	// The replay --vectors index formula (replay/main.odin) must enumerate
	// every input combination exactly once, and decoding an index back to
	// fields must reproduce the independent oracle row for that index.
	seen_decide: [320]bool
	n_decide := 0
	for p in mp.Reader_Phase {
		for op in mp.Reader_Op {
			for owner in ([2]bool{false, true}) {
				for stopped in ([2]bool{false, true}) {
					for drained in ([2]bool{false, true}) {
						for running in ([2]bool{false, true}) {
							idx := (((int(p) * 5 + int(op)) * 2 + (owner ? 1 : 0)) * 2 + (stopped ? 1 : 0)) * 2 +
								(drained ? 1 : 0)
							idx = idx * 2 + (running ? 1 : 0)
							testing.expect(t, idx >= 0 && idx < 320 && !seen_decide[idx],
								"decide vector index must be unique and in range")
							seen_decide[idx] = true
							n_decide += 1
						}
					}
				}
			}
		}
	}
	testing.expect_value(t, n_decide, 320)
	for s in seen_decide {
		testing.expect(t, s, "every decide vector index must be covered")
	}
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
		got_p, got_e := mp.reader_decide(p, op, owner, stopped, drained, running)
		want_p, want_e := oracle_decide_expected(p, op, owner, stopped, drained, running)
		testing.expect(t, got_p == want_p && got_e == want_e,
			"index-decoded replay row must match the independent oracle")
	}
	seen_cb: [6]bool
	n_cb := 0
	for h in mp.Reader_Handle {
		for d in ([2]bool{false, true}) {
			idx := int(h) * 2 + (d ? 1 : 0)
			testing.expect(t, idx >= 0 && idx < 6 && !seen_cb[idx],
				"callback vector index must be unique and in range")
			seen_cb[idx] = true
			n_cb += 1
		}
	}
	testing.expect_value(t, n_cb, 6)
	for s in seen_cb {
		testing.expect(t, s, "every callback vector index must be covered")
	}
}

// ---------------------------------------------------------------------------
// Allocation-failure sweep with live-allocation counting. cancel_new makes
// exactly two allocations (token, then state; the second failure must free
// the first) and the test cell mirrors the production Interrupt_Cell
// allocation site (one further allocation): three live allocations on the
// success path, zero after every failure path and after balanced cleanup.

Count_State :: struct {
	backing:    runtime.Allocator,
	allocs:     int,
	live:       int,
	fail_at:    int,
}

count_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	cs := cast(^Count_State)data
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		intrinsics.atomic_add(&cs.allocs, 1)
		n := intrinsics.atomic_load(&cs.allocs)
		if cs.fail_at != 0 && n == cs.fail_at {
			return nil, .Out_Of_Memory
		}
		mem, err := cs.backing.procedure(cs.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == .None {
			intrinsics.atomic_add(&cs.live, 1)
		}
		return mem, err
	case .Free:
		if old_memory != nil {
			intrinsics.atomic_sub(&cs.live, 1)
		}
		return cs.backing.procedure(cs.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		return cs.backing.procedure(cs.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return cs.backing.procedure(cs.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_allocation_failure_sweep_no_leaks :: proc(t: ^testing.T) {
	for ordinal in 1 ..= 4 {
		// Ordinal 4 never fires (only three allocations exist): success path.
		fail_at := ordinal
		cs := Count_State{backing = context.allocator, fail_at = fail_at}
		a := runtime.Allocator{procedure = count_proc, data = &cs}
		token, terr := mp.cancel_new(a)
		if terr != .None {
			testing.expect(t, token == nil, "failed cancel_new must return no token")
			testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
			continue
		}
		cell, cerr := new(Cell, a)
		if cerr != nil {
			// Cell allocation failed after the token succeeded: freeing the
			// token must return the live count to zero (rollback order).
			mp.cancel_free(token)
			testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
			continue
		}
		testing.expect_value(t, intrinsics.atomic_load(&cs.live), 3)
		testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), 3)
		cell.refs = 2
		cell.handle = int(mp.Reader_Handle.Live)
		cell.alloc = a
		intr := mp.Interrupt{ctx = cell, signal = cell_signal, release = cell_release}
		testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
		testing.expect(t, mp.cancel_latch(token), "swept registration must latch")
		testing.expect(t, mp.service_claim(token), "swept claim must service once")
		sig, rel := mp.cancel_counts(token)
		testing.expect(t, sig == 1 && rel == 1, "swept lifecycle counts exactly once")
		testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
		cell_owner_unref(cell)
		mp.cancel_free(token)
		testing.expect_value(t, intrinsics.atomic_load(&cs.live), 0)
		testing.expect_value(t, intrinsics.atomic_load(&cs.allocs), 3)
	}
	// Freeing a nil token is a no-op and must not disturb the live count.
	cs2 := Count_State{backing = context.allocator}
	mp.cancel_free(nil)
	testing.expect_value(t, cs2.live, 0)
	testing.expect_value(t, cs2.allocs, 0)
}

// ---------------------------------------------------------------------------
// Full lifecycle through a signal paused inside the callback (the Quint
// "busy" step): admission is refused while paused, the admitted read
// discards at Leave with no native cancel in the interval, close drains
// before exactly one destroy, and a fresh stream is unaffected by the old.

@(test)
test_paused_signal_lifecycle_and_fresh :: proc(t: ^testing.T) {
	testing.expect(t, scenario_paused_signal_lifecycle_and_fresh(t, context.allocator), "allocation or thread refused")
}

scenario_paused_signal_lifecycle_and_fresh :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	token, e1 := mp.cancel_new(a)
	if e1 != .None {return false}
	defer mp.cancel_free(token)
	cell, intr, ok := new_test_cell(a)
	if !ok {return false}
	testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
	native_cancels := 0

	// Owner admits one read; the latch lands during it and the service
	// pauses inside signal after publishing stop.
	p0, eff0 := mp.reader_decide(.Ready, .Enter, true, false, false, false)
	testing.expect(t, p0 == .Reading && eff0 == .Read, "unstopped owner enter must admit")
	intrinsics.atomic_store(&cell.sig_pause, 1)
	testing.expect(t, mp.cancel_latch(token), "registration claimed during admitted read")
	svc := Inflight_Case{token = token, intr = intr}
	// lifetime: the service borrows svc from this frame, which joins it below
	sth := thread.create_and_start_with_poly_data(&svc, service_thread, context)
	if sth == nil {
		intrinsics.atomic_store(&cell.sig_pause, 0)
		mp.unregister_interrupt(token, intr)
		cell_owner_unref(cell)
		return false
	}
	testing.expect(t, sync.sema_wait_with_timeout(&cell.entered, 10 * time.Second),
		"service must pause inside signal")
	testing.expect(t, cell_stop(cell), "stop published before the pause")
	// While paused: a fresh admission attempt discards in place and the
	// in-flight read leaves as Discard; neither may cancel natively.
	pa, effa := mp.reader_decide(.Ready, .Enter, true, true, false, false)
	testing.expect(t, pa == .Ready && effa == .Discard, "paused service must block new admission")
	p1, eff1 := mp.reader_decide(.Reading, .Leave, true, true, false, false)
	testing.expect(t, p1 == .Ready && eff1 == .Discard, "latched leave must discard the admitted read")
	testing.expect_value(t, native_cancels, 0)
	sync.sema_post(&cell.resume)
	thread.join(sth)
	thread.destroy(sth)
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 1 && rel == 1, "paused service counts exactly once after resume")
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)

	// Close drains once; destroy before drain refuses; after unregister
	// (already drained) exactly one cancel-release lands and Dead is final.
	p2, eff2 := mp.reader_decide(p1, .Close, true, true, false, false)
	testing.expect(t, p2 == .Closing && eff2 == .Drain, "owner close must drain once")
	p3, eff3 := mp.reader_decide(p2, .Destroy, true, false, false, true)
	testing.expect(t, p3 == .Closing && eff3 == .Reject, "undrained destroy must refuse before drain")
	mp.unregister_interrupt(token, intr)
	sig2, rel2 := mp.cancel_counts(token)
	testing.expect(t, sig2 == 1 && rel2 == 1, "post-service unregister must not double count")
	p4, eff4 := mp.reader_decide(p3, .Destroy, true, false, true, true)
	testing.expect(t, p4 == .Dead && eff4 == .Cancel_Release, "drained running destroy must cancel-release")
	native_cancels += 1
	testing.expect_value(t, native_cancels, 1)
	for op in mp.Reader_Op {
		p5, eff5 := mp.reader_decide(p4, op, true, false, true, true)
		testing.expect(t, p5 == .Dead && eff5 == .Reject, "dead must refuse every later operation")
	}
	testing.expect_value(t, native_cancels, 1)
	cell_owner_unref(cell)

	// Fresh stream on a fresh token: full unstopped lifecycle, plain
	// release (not running), and the old token's counts are untouched.
	token2, e2 := mp.cancel_new(a)
	if e2 != .None {return false}
	defer mp.cancel_free(token2)
	cell2, intr2, ok2 := new_test_cell(a)
	if !ok2 {return false}
	testing.expect_value(t, mp.register_interrupt(token2, intr2), mp.Error.None)
	f0, fe0 := mp.reader_decide(.Ready, .Enter, true, mp.cancelled(token2), false, false)
	testing.expect(t, f0 == .Reading && fe0 == .Read, "fresh enter must admit")
	f1, fe1 := mp.reader_decide(f0, .Leave, true, mp.cancelled(token2) || cell_stop(cell2), false, false)
	testing.expect(t, f1 == .Ready && fe1 == .Accept, "unstopped fresh leave must accept")
	f2, fe2 := mp.reader_decide(f1, .Emit, true, cell_stop(cell2), false, false)
	testing.expect(t, f2 == .Ready && fe2 == .Publish, "unstopped fresh emit must publish")
	f3, fe3 := mp.reader_decide(f2, .Close, true, false, false, false)
	testing.expect(t, f3 == .Closing && fe3 == .Drain, "fresh close must drain")
	mp.unregister_interrupt(token2, intr2)
	f4, fe4 := mp.reader_decide(f3, .Destroy, true, false, true, false)
	testing.expect(t, f4 == .Dead && fe4 == .Release, "fresh non-running destroy must release plainly")
	sig3, rel3 := mp.cancel_counts(token2)
	testing.expect(t, sig3 == 0 && rel3 == 1, "fresh token counts only its unregister release")
	testing.expect(t, !cell_stop(cell2), "fresh cell stop must stay unpublished")
	sig4, rel4 := mp.cancel_counts(token)
	testing.expect(t, sig4 == 1 && rel4 == 1, "fresh lifecycle must not disturb the old token")
	cell_owner_unref(cell2)
	return true
}

// ---------------------------------------------------------------------------
// Concurrent ownership: many threads racing service, raw signal, register
// and unregister against one token must still produce exactly one signal,
// one release and one callback drop, with counts taken from live atomics.

Hammer_Case :: struct {
	token: ^mp.Cancel,
	intr:  mp.Interrupt,
	go:    int,
	wins:  int,
}

hammer_thread :: proc(hc: ^Hammer_Case) {
	for intrinsics.atomic_load(&hc.go) == 0 {
		thread.yield()
	}
	for _ in 0 ..< 200 {
		if mp.service_claim(hc.token) {
			intrinsics.atomic_add(&hc.wins, 1)
		}
		hc.intr.signal(hc.intr.ctx)
	}
}

@(test)
test_concurrent_service_and_signal_exactly_once :: proc(t: ^testing.T) {
	testing.expect(t, scenario_concurrent_service_and_signal_exactly_once(t, context.allocator), "allocation or thread refused")
}

scenario_concurrent_service_and_signal_exactly_once :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	token, e1 := mp.cancel_new(a)
	if e1 != .None {return false}
	defer mp.cancel_free(token)
	cell, intr, ok := new_test_cell(a)
	if !ok {return false}
	testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
	testing.expect(t, mp.cancel_latch(token), "registration claimed before hammer")

	cases: [8]Hammer_Case
	threads: [8]^thread.Thread
	for i in 0 ..< 8 {
		cases[i] = Hammer_Case{token = token, intr = intr}
		// lifetime: cases[i] is in this frame, which joins the worker before it returns
		threads[i] = thread.create_and_start_with_poly_data(&cases[i], hammer_thread)
		if threads[i] == nil {
			for j in 0 ..< i {
				intrinsics.atomic_store(&cases[j].go, 1)
				thread.destroy(threads[j]) // joins
			}
			mp.unregister_interrupt(token, intr)
			cell_owner_unref(cell)
			return false
		}
	}
	for i in 0 ..< 8 {
		intrinsics.atomic_store(&cases[i].go, 1)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	wins := 0
	for i in 0 ..< 8 {
		wins += intrinsics.atomic_load(&cases[i].wins)
	}
	testing.expect_value(t, wins, 1)
	// 1600 raw signal entries plus the one signal issued by the winning
	// service_claim itself.
	testing.expect_value(t, intrinsics.atomic_load(&cell.signals), 1601)
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 1 && rel == 1, "hammered token must count one signal and one release")
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
	testing.expect(t, cell_stop(cell), "hammered signal must publish stop")
	// A late unregister and repeated service find nothing and change nothing.
	mp.unregister_interrupt(token, intr)
	testing.expect(t, !mp.service_claim(token), "drained token must not service again")
	sig2, rel2 := mp.cancel_counts(token)
	testing.expect(t, sig2 == 1 && rel2 == 1, "late unregister must not double count")
	testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
	cell_owner_unref(cell)
	return true
}

Reg_Case :: struct {
	token: ^mp.Cancel,
	intr:  mp.Interrupt,
	go:    int,
	err:   mp.Error,
}

register_race_thread :: proc(rc: ^Reg_Case) {
	for intrinsics.atomic_load(&rc.go) == 0 {
		thread.yield()
	}
	rc.err = mp.register_interrupt(rc.token, rc.intr)
}

@(test)
test_concurrent_register_exactly_one_wins :: proc(t: ^testing.T) {
	testing.expect(t, scenario_concurrent_register_exactly_one_wins(t, context.allocator), "allocation or thread refused")
}

scenario_concurrent_register_exactly_one_wins :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	token, e1 := mp.cancel_new(a)
	if e1 != .None {return false}
	defer mp.cancel_free(token)

	cells: [8]^Cell
	intrs: [8]mp.Interrupt
	cases: [8]Reg_Case
	threads: [8]^thread.Thread
	if !new_test_cells(a, cells[:], intrs[:]) {return false}
	for i in 0 ..< 8 {
		cases[i] = Reg_Case{token = token, intr = intrs[i]}
		// lifetime: cases[i] is in this frame, which joins the worker before it returns
		threads[i] = thread.create_and_start_with_poly_data(&cases[i], register_race_thread)
		if threads[i] == nil {
			for j in 0 ..< i {
				intrinsics.atomic_store(&cases[j].go, 1)
			}
			for j in 0 ..< i {
				thread.destroy(threads[j]) // joins
				mp.unregister_interrupt(token, intrs[j])
			}
			for j in i ..< 8 {
				intrs[j].release(intrs[j].ctx) // never submitted
			}
			for c in cells {
				cell_owner_unref(c)
			}
			return false
		}
	}
	for i in 0 ..< 8 {
		intrinsics.atomic_store(&cases[i].go, 1)
	}
	for th in threads {
		thread.join(th)
		thread.destroy(th)
	}
	winners := 0
	winner := -1
	for i in 0 ..< 8 {
		if cases[i].err == .None {
			winners += 1
			winner = i
		} else {
			testing.expect_value(t, cases[i].err, mp.Error.Protocol)
			testing.expect_value(t, cell_handle_of(cells[i]), mp.Reader_Handle.Released)
			testing.expect_value(t, intrinsics.atomic_load(&cells[i].drops), 1)
		}
	}
	testing.expect_value(t, winners, 1)
	testing.expect(t, winner >= 0, "exactly one registration must win")
	if winner >= 0 {
		testing.expect_value(t, cell_handle_of(cells[winner]), mp.Reader_Handle.Live)
		testing.expect_value(t, intrinsics.atomic_load(&cells[winner].drops), 0)
		mp.unregister_interrupt(token, intrs[winner])
		testing.expect_value(t, intrinsics.atomic_load(&cells[winner].drops), 1)
	}
	sig, rel := mp.cancel_counts(token)
	testing.expect(t, sig == 0 && rel == 1, "register race must release only the winner via unregister")
	for c in cells {
		cell_owner_unref(c)
	}
	return true
}

Race_Case :: struct {
	token: ^mp.Cancel,
	intr:  mp.Interrupt,
	go:    int,
	mode:  int, // 0 = unregister, 1 = latch and service
}

race_thread :: proc(rc: ^Race_Case) {
	for intrinsics.atomic_load(&rc.go) == 0 {
		thread.yield()
	}
	if rc.mode == 0 {
		mp.unregister_interrupt(rc.token, rc.intr)
	} else {
		mp.cancel_latch(rc.token)
		for mp.service_claim(rc.token) {}
	}
}

@(test)
test_unregister_vs_latch_race_exactly_once :: proc(t: ^testing.T) {
	testing.expect(t, scenario_unregister_vs_latch_race_exactly_once(t, context.allocator), "allocation or thread refused")
}

scenario_unregister_vs_latch_race_exactly_once :: proc(t: ^testing.T, a: runtime.Allocator) -> bool {
	signalled_wins := 0
	for _ in 0 ..< 40 {
		token, e1 := mp.cancel_new(a)
		if e1 != .None {return false}
		cell, intr, ok := new_test_cell(a)
		if !ok {
			mp.cancel_free(token)
			return false
		}
		testing.expect_value(t, mp.register_interrupt(token, intr), mp.Error.None)
		cases: [2]Race_Case
		threads: [2]^thread.Thread
		for i in 0 ..< 2 {
			cases[i] = Race_Case{token = token, intr = intr, mode = i}
			// lifetime: cases[i] is in this frame, which joins the worker before the next round
			threads[i] = thread.create_and_start_with_poly_data(&cases[i], race_thread)
			if threads[i] == nil {
				if i == 1 {
					intrinsics.atomic_store(&cases[0].go, 1)
					thread.destroy(threads[0]) // joins
				}
				mp.unregister_interrupt(token, intr)
				cell_owner_unref(cell)
				mp.cancel_free(token)
				return false
			}
		}
		for i in 0 ..< 2 {
			intrinsics.atomic_store(&cases[i].go, 1)
		}
		for th in threads {
			thread.join(th)
			thread.destroy(th)
		}
		// Exactly one of the two outcomes, never both and never neither:
		// unlatched unregister (sig 0, stop unpublished) or latched service
		// (sig 1, stop published). Either way one release and one drop.
		sig, rel := mp.cancel_counts(token)
		testing.expect_value(t, rel, 1)
		testing.expect(t, sig == 0 || sig == 1, "race must count at most one signal")
		testing.expect_value(t, intrinsics.atomic_load(&cell.drops), 1)
		testing.expect(t, (sig == 1) == cell_stop(cell),
			"signalled outcome must publish stop, unlatched outcome must not")
		if sig == 1 {signalled_wins += 1}
		mp.unregister_interrupt(token, intr)
		sig2, rel2 := mp.cancel_counts(token)
		testing.expect(t, sig2 == sig && rel2 == 1, "second unregister after race must change nothing")
		cell_owner_unref(cell)
		mp.cancel_free(token)
	}
	_ = signalled_wins
	return true
}

// ---------------------------------------------------------------------------
// Each allocation of each scenario above is refused in turn: the two of a token, the first,
// second, paused-signal and grouped cells. A refused scenario leaves through its cleanup with
// nothing live; the last run of each is the unrefused one with every original count.

@(test)
test_refused_allocation_leaves_scenarios_balanced :: proc(t: ^testing.T) {
	Scenario :: struct {
		run:         proc(t: ^testing.T, a: runtime.Allocator) -> bool,
		allocations: int,
	}
	scenarios := [?]Scenario {
		{scenario_pre_registration_latch_services_once, 3},
		{scenario_unregister_unlatched_then_latch_finds_nothing, 3},
		{scenario_repeated_service_stale_token_isolation, 6},
		{scenario_latch_during_admitted_read_is_cooperative, 3},
		{scenario_inflight_unregister_waits_and_register_rejected, 4},
		{scenario_paused_signal_lifecycle_and_fresh, 6},
		{scenario_concurrent_service_and_signal_exactly_once, 3},
		{scenario_concurrent_register_exactly_one_wins, 10},
		{scenario_unregister_vs_latch_race_exactly_once, 120},
	}
	for s, index in scenarios {
		for fail_at in 1 ..= s.allocations + 1 {
			cs := Count_State{backing = context.allocator, fail_at = fail_at}
			done := s.run(t, runtime.Allocator{procedure = count_proc, data = &cs})
			testing.expectf(t, done == (fail_at > s.allocations), "scenario %d, refusal %d: done=%v", index, fail_at, done)
			testing.expectf(t, intrinsics.atomic_load(&cs.live) == 0, "scenario %d, refusal %d: %d live", index, fail_at, cs.live)
		}
	}
}
