#+build darwin
#+test
package emaki_diagram_window

// Independent differential tests.
//
// 1. `Ref` is a second implementation of the lifecycle contract, written from design.md
//    (invariants 2 to 5) with a different state encoding: slot stages are small integers,
//    occupancy is derived from them, and release obligations are counted by events instead
//    of arithmetic. It shares no code with lifecycle.odin. A seeded walk applies the same
//    operation to both and compares every observable field and every return value after
//    each step. Inputs are chosen from the reference state, never from production state.
// 2. The history model drives the real hooks (pointer, Cmd+Z, Cmd+Shift+Z) and compares the
//    element position, dirtiness, generation and canonical serialization with a plain
//    list-of-positions model of linear undo/redo.

import "core:testing"
import edit "../diagram_edit"
import window "../../vendor/gekko/window"

Ref_Slot :: struct {
	used:   bool,
	stage:  int, // 0 reserved, 1 encoded, 2 submitted
	inc:    u64,
	seq:    u32,
	serial: u64,
	sub:    bool,
}

Ref :: struct {
	phase:     Phase,
	editable:  bool,
	gen, dsc:  u64,
	demand:    u64,
	ack:       u64,
	prep:      bool,
	pg, pd:    u64,
	slots:     [2]Ref_Slot,
	next_inc:  u64,
	created:   u64, // obligations ever created
	retired:   u64, // obligations ever retired (counted when a slot with one is freed)
	deferred:  bool,
	req:       bool,
	susp:      bool,
	wakes:     u64,
	failed:    bool,
	pinned:    bool,
	violation: bool,
	clean:     bool,
	baseline:  u64,
	save_off:  bool,
	saving:    bool,
}

ref_open :: proc(epoch: u64, editable: bool) -> (r: Ref, ok: bool) {
	if epoch == 0 {
		return {}, false
	}
	return Ref{phase = .Live, editable = editable, gen = 1, dsc = 1, demand = 1, next_inc = 1, req = true, clean = true, baseline = 1}, true
}

ref_close :: proc(r: ^Ref) {
	if r.phase == .Live {
		r.phase = .Stopping
		r.req, r.deferred, r.susp = false, false, false
	}
}

ref_fail :: proc(r: ^Ref) {
	r.failed = true
	ref_close(r)
}

ref_occupied :: proc(r: ^Ref) -> (n: int) {
	for s in r.slots {
		if s.used {
			n += 1
		}
	}
	return
}

ref_obligations :: proc(r: ^Ref) -> (n: int) {
	for s in r.slots {
		if s.used && s.stage >= 1 && s.sub {
			n += 1
		}
	}
	return
}

ref_free :: proc(r: ^Ref, i: int) {
	if r.slots[i].used && r.slots[i].stage >= 1 && r.slots[i].sub {
		r.retired += 1
	}
	r.slots[i] = {}
}

ref_changed :: proc(r: ^Ref, g: u64, bump: bool, clean: bool) -> bool {
	if r.phase != .Live {
		if g != r.gen {
			r.violation = true
		}
		return false
	}
	moved := false
	if g != r.gen {
		if !r.editable || g < r.gen {
			r.violation = true
		}
		r.gen, r.clean, moved = g, clean, true
	}
	if bump {
		if r.dsc == max(u64) {
			ref_fail(r)
			return false
		}
		r.dsc, moved = r.dsc + 1, true
	}
	if !moved {
		return false
	}
	if r.demand == max(u64) {
		ref_fail(r)
		return false
	}
	r.demand += 1
	if r.deferred || r.susp || r.failed {
		return false
	}
	r.req = true
	return true
}

ref_resize :: proc(r: ^Ref, valid: bool) -> bool {
	if r.phase != .Live || r.failed {
		return false
	}
	if r.dsc == max(u64) {
		ref_fail(r)
		return false
	}
	r.dsc += 1 // the descriptor moves before the damage serial can refuse
	if r.demand == max(u64) {
		ref_fail(r)
		return false
	}
	r.demand += 1
	r.susp = !valid
	if !valid {
		r.req = false
		return false
	}
	if r.deferred {
		return false
	}
	r.req = true
	return true
}

ref_begin :: proc(r: ^Ref, seq: u32, valid: bool) -> (Draw_Decision, int) {
	if r.phase != .Live {
		return .Skip, -1
	}
	if r.failed {
		return .Fail, -1
	}
	r.req = false
	if !valid {
		r.susp = true
		return .Suspend, -1
	}
	r.susp = false
	slot := -1
	for i in 0 ..< 2 {
		if !r.slots[i].used {
			slot = i
			break
		}
	}
	if slot < 0 {
		r.deferred = true
		return .Defer, -1
	}
	if r.next_inc == max(u64) {
		ref_fail(r)
		return .Fail, -1
	}
	r.slots[slot] = Ref_Slot{used = true, stage = 0, inc = r.next_inc, seq = seq, serial = r.demand}
	r.next_inc += 1
	return .Go, slot
}

ref_prepared :: proc(r: ^Ref, ok: bool) {
	if ok {
		r.prep, r.pg, r.pd = true, r.gen, r.dsc
	}
}

ref_cancel :: proc(r: ^Ref, i: int, retry: bool) {
	if i < 0 || i > 1 || !r.slots[i].used || r.slots[i].stage != 0 {
		return
	}
	r.slots[i] = {}
	if retry && r.phase == .Live {
		r.deferred = true
	}
}

ref_encode :: proc(r: ^Ref, i: int, sub: bool) -> bool {
	if i < 0 || i > 1 || !r.slots[i].used || r.slots[i].stage != 0 {
		return false
	}
	if !(r.prep && r.pg == r.gen && r.pd == r.dsc) {
		return false
	}
	r.slots[i].stage = 1
	r.slots[i].sub = sub
	if sub {
		r.created += 1
	}
	return true
}

ref_reconcile :: proc(r: ^Ref, committed: u32) -> (n: int) {
	for i in 0 ..< 2 {
		if !r.slots[i].used || r.slots[i].stage != 1 {
			continue
		}
		if r.slots[i].seq <= committed {
			r.slots[i].stage = 2
		} else {
			ref_free(r, i)
			n += 1
			if r.phase == .Live {
				r.deferred = true
			}
		}
	}
	return
}

ref_complete :: proc(r: ^Ref, i: int, inc: u64, ok: bool) -> Complete_Result {
	if i < 0 || i > 1 {
		return .Ignored
	}
	s := r.slots[i]
	if !s.used || s.stage == 0 || s.inc != inc {
		return .Ignored
	}
	if ok && s.serial > r.ack {
		r.ack = s.serial
	}
	ref_free(r, i)
	if !ok {
		ref_fail(r)
	}
	return .Done
}

ref_tick :: proc(r: ^Ref) -> bool {
	if r.phase != .Live || r.failed || !r.deferred {
		return false
	}
	if r.slots[0].used && r.slots[1].used {
		return false
	}
	r.deferred = false
	r.wakes += 1
	if r.susp {
		return false
	}
	r.req = true
	return true
}

ref_save_begin :: proc(r: ^Ref) -> Save_Auth {
	if r.phase != .Live || r.failed {
		return .Not_Live
	}
	if !r.editable {
		return .Read_Only
	}
	if r.save_off {
		return .Disabled
	}
	if r.saving {
		return .Busy
	}
	r.saving = true
	return .Granted
}

ref_save_end :: proc(r: ^Ref, res: Save_Result, clean: bool) {
	r.saving = false
	switch res {
	case .Verified:
		if r.baseline != max(u64) {
			r.baseline += 1
		}
		r.clean = true
	case .Uncertain:
		r.save_off, r.clean = true, clean
	case .Conflict, .Pre_Rename:
		r.clean = clean
	}
}

ref_drain :: proc(r: ^Ref) -> bool {
	switch r.phase {
	case .Drained:
		return true
	case .Stopping:
		if ref_occupied(r) == 0 && !r.pinned {
			r.phase = .Drained
			return true
		}
	case .Live, .Destroyed:
	}
	return false
}

ref_timeout :: proc(r: ^Ref) {
	if r.phase == .Stopping && ref_occupied(r) > 0 {
		r.pinned, r.failed = true, true
	}
}

ref_teardown :: proc(r: ^Ref) -> bool {
	if r.phase == .Drained && !r.pinned && ref_occupied(r) == 0 && ref_obligations(r) == 0 {
		r.phase = .Destroyed
		return true
	}
	return false
}

// Every observable field. Returns the name of the first difference.
ref_diff :: proc(r: ^Ref, lc: ^Lifecycle) -> string {
	switch {
	case r.phase != lc.phase:
		return "phase"
	case r.editable != lc.editable:
		return "editable"
	case r.gen != lc.gen:
		return "gen"
	case r.dsc != lc.dsc:
		return "dsc"
	case r.demand != lc.demand:
		return "demand"
	case r.ack != lc.ack:
		return "ack"
	case r.prep != lc.has_prep:
		return "has_prep"
	case r.prep && (r.pg != lc.prep_gen || r.pd != lc.prep_dsc):
		return "prepared stamp"
	case r.next_inc != lc.next_inc:
		return "next_inc"
	case r.created != lc.created:
		return "created"
	case r.retired != lc.released:
		return "released"
	case r.deferred != lc.deferred:
		return "deferred"
	case r.req != lc.req:
		return "req"
	case r.susp != lc.susp:
		return "susp"
	case r.wakes != lc.wakes:
		return "wakes"
	case r.failed != lc.failed:
		return "failed"
	case r.pinned != lc.pinned:
		return "pinned"
	case r.violation != lc.violation:
		return "violation"
	case r.clean != lc.clean:
		return "clean"
	case r.baseline != lc.baseline:
		return "baseline"
	case r.save_off != lc.save_off:
		return "save_off"
	case r.saving != lc.saving:
		return "saving"
	}
	for i in 0 ..< 2 {
		rs, ps := r.slots[i], lc.slots[i]
		if rs.used != (ps.state != .Free) {
			return "slot occupancy"
		}
		if !rs.used {
			continue
		}
		if int(ps.state) - 1 != rs.stage {
			return "slot stage"
		}
		if rs.inc != ps.inc || rs.seq != ps.seq || rs.serial != ps.serial {
			return "slot identity"
		}
		if rs.stage >= 1 && rs.sub != ps.has_sub {
			return "slot obligation"
		}
	}
	return ""
}

Diff_Counts :: struct {
	go, defers, suspends, skips, fails:         int,
	complete_done, complete_ignored, completes_err: int,
	abandoned, wakes, pinned, teardowns, reopens: int,
	save_granted, save_busy, save_disabled, save_ro, save_not_live: int,
	prep_fail, encode_refused, cancels, steps:  int,
}

xorshift :: proc(s: ^u64) -> u64 {
	s^ ~= s^ << 13
	s^ ~= s^ >> 7
	s^ ~= s^ << 17
	return s^
}

@(test)
lifecycle_matches_independent_reference_model :: proc(t: ^testing.T) {
	rng := u64(0x9E3779B97F4A7C15) // unrelated to the seed used by the replay and by lifecycle_test
	c: Diff_Counts
	for walk in 0 ..< 1200 {
		editable := walk % 7 != 3
		epoch := u64(walk) * 17 + 1
		lc: Lifecycle
		ok_lc := lc_open(&lc, epoch, editable)
		r, ok_ref := ref_open(epoch, editable)
		testing.expect(t, ok_lc && ok_ref)
		if d := ref_diff(&r, &lc); d != "" {
			testing.expectf(t, false, "walk %d open: %s differs", walk, d)
			return
		}
		committed := u32(0) // sequences Gekko committed (test-owned, independent of both models)
		seq := u32(0)
		pending := -1 // slot index reserved by the last Go decision
		seen: map[u64]bool
		seen.allocator = context.temp_allocator
		last_inc := u64(0)
		gen := u64(1)
		for step in 0 ..< 90 {
			c.steps += 1
			op := xorshift(&rng) % 22
			what := "?"
			switch op {
			case 0, 1: // document edit (only with authority, as the host guarantees)
				what = "edit"
				if r.phase == .Live && r.editable {
					gen += 1
					cl := xorshift(&rng) % 3 == 0
					a := ref_changed(&r, gen, false, cl)
					b := lc_changed(&lc, gen, false, cl)
					if a != b {
						testing.expectf(t, false, "walk %d step %d edit: request %v vs %v", walk, step, a, b)
						return
					}
				}
			case 2: // descriptor change only
				what = "overlay"
				bump := xorshift(&rng) % 4 != 0
				a := ref_changed(&r, r.gen, bump, r.clean)
				b := lc_changed(&lc, lc.gen, bump, lc.clean)
				testing.expectf(t, a == b, "walk %d step %d overlay: %v vs %v", walk, step, a, b)
			case 3:
				what = "resize"
				valid := xorshift(&rng) % 4 != 0
				a := ref_resize(&r, valid)
				b := lc_resize(&lc, valid)
				testing.expectf(t, a == b, "walk %d step %d resize: %v vs %v", walk, step, a, b)
			case 4, 5, 6:
				what = "begin"
				if pending >= 0 { 	// the host never leaves a reservation behind: it encodes or cancels
					ref_cancel(&r, pending, true)
					lc_cancel_draw(&lc, pending, true)
					pending = -1
				}
				_ = ref_reconcile(&r, committed)
				_ = lc_reconcile(&lc, committed)
				seq = committed + 1
				valid := xorshift(&rng) % 9 != 0
				da, ia := ref_begin(&r, seq, valid)
				db, ib := lc_begin_draw(&lc, seq, valid)
				if da != db || ia != ib {
					testing.expectf(t, false, "walk %d step %d begin: %v/%d vs %v/%d", walk, step, da, ia, db, ib)
					return
				}
				switch da {
				case .Go:
					c.go += 1
					pending = ia
					inc := r.slots[ia].inc
					if inc != last_inc + 1 || seen[inc] {
						testing.expectf(t, false, "walk %d step %d: incarnation %d is not fresh and consecutive (previous %d)", walk, step, inc, last_inc)
						return
					}
					seen[inc] = true
					last_inc = inc
				case .Defer:
					c.defers += 1
				case .Suspend:
					c.suspends += 1
				case .Skip:
					c.skips += 1
				case .Fail:
					c.fails += 1
				}
			case 7, 8: // prepare then encode the reserved slot
				what = "encode"
				if pending >= 0 {
					ok := xorshift(&rng) % 6 != 0
					ref_prepared(&r, ok)
					lc_prepared(&lc, ok)
					sub := xorshift(&rng) % 7 != 0
					a := ref_encode(&r, pending, sub)
					b := lc_encoded(&lc, pending, sub)
					if a != b {
						testing.expectf(t, false, "walk %d step %d encode: %v vs %v", walk, step, a, b)
						return
					}
					if a {
						// Gekko commits most encoded attempts; the rest are abandoned.
						if xorshift(&rng) % 4 != 0 {
							committed = r.slots[pending].seq
						}
					} else {
						c.encode_refused += 1
						c.prep_fail += 1
						ref_cancel(&r, pending, false)
						lc_cancel_draw(&lc, pending, false)
						// Non-retry cancellation and failure form one host action.
						// draw.odin closes the window before the next dispatch.
						ref_fail(&r)
						lc_fail(&lc)
					}
					pending = -1
				}
			case 9: // busy: the reserved slot is released and the damage retained
				what = "cancel"
				if pending >= 0 {
					ref_cancel(&r, pending, true)
					lc_cancel_draw(&lc, pending, true)
					c.cancels += 1
					pending = -1
				}
			case 10, 11, 12: // completion of a chosen (possibly wrong) incarnation
				what = "complete"
				i := int(xorshift(&rng) % 2)
				inc := r.slots[i].inc
				switch xorshift(&rng) % 6 {
				case 0:
					inc += 1 // wrong incarnation
				case 1:
					inc = 0 // a free slot's incarnation
				}
				ok := xorshift(&rng) % 8 != 0
				// Completions only arrive for committed frames; others are stale or early reports.
				if r.slots[i].used && r.slots[i].seq > committed {
					inc += 1000
				}
				a := ref_complete(&r, i, inc, ok)
				b := lc_complete(&lc, i, inc, ok)
				if a != b {
					testing.expectf(t, false, "walk %d step %d complete: %v vs %v", walk, step, a, b)
					return
				}
				if a == .Done {
					c.complete_done += 1
					if !ok {
						c.completes_err += 1
					}
				} else {
					c.complete_ignored += 1
				}
			case 13, 14:
				what = "tick"
				a := ref_tick(&r)
				b := lc_tick(&lc)
				testing.expectf(t, a == b, "walk %d step %d tick: %v vs %v", walk, step, a, b)
				if a {
					c.wakes += 1
				}
			case 15:
				what = "reconcile"
				a := ref_reconcile(&r, committed)
				b := lc_reconcile(&lc, committed)
				testing.expectf(t, a == b, "walk %d step %d reconcile: %d vs %d", walk, step, a, b)
				c.abandoned += a
			case 16:
				what = "close"
				if xorshift(&rng) % 3 == 0 {
					ref_close(&r)
					lc_close(&lc)
				}
			case 17:
				what = "timeout"
				before := r.pinned
				ref_timeout(&r)
				lc_timeout(&lc)
				if !before && r.pinned {
					c.pinned += 1
				}
			case 18:
				what = "drain"
				a := ref_drain(&r)
				b := lc_drain(&lc)
				testing.expectf(t, a == b, "walk %d step %d drain: %v vs %v", walk, step, a, b)
			case 19:
				what = "teardown"
				a := ref_teardown(&r)
				b := lc_teardown(&lc)
				testing.expectf(t, a == b, "walk %d step %d teardown: %v vs %v", walk, step, a, b)
				if a {
					c.teardowns += 1
					// A fresh run after teardown: fresh identity, fresh state in both.
					epoch += 1000
					nr, _ := ref_open(epoch, true)
					r = nr
					_ = lc_open(&lc, epoch, true)
					committed, pending, gen, last_inc = 0, -1, 1, 0
					clear(&seen)
					c.reopens += 1
				}
			case 20, 21:
				what = "save"
				a := ref_save_begin(&r)
				b := lc_save_begin(&lc)
				if a != b {
					testing.expectf(t, false, "walk %d step %d save_begin: %v vs %v", walk, step, a, b)
					return
				}
				switch a {
				case .Granted:
					c.save_granted += 1
					if xorshift(&rng) % 3 == 0 {
						// A nested attempt while the save runs is refused by both.
						na := ref_save_begin(&r)
						nb := lc_save_begin(&lc)
						testing.expect_value(t, na, Save_Auth.Busy)
						testing.expect_value(t, nb, Save_Auth.Busy)
						c.save_busy += 1
					}
					res := Save_Result(xorshift(&rng) % 4)
					cl := xorshift(&rng) % 2 == 0
					ref_save_end(&r, res, cl)
					lc_save_end(&lc, res, cl)
				case .Busy:
					c.save_busy += 1
				case .Disabled:
					c.save_disabled += 1
				case .Read_Only:
					c.save_ro += 1
				case .Not_Live:
					c.save_not_live += 1
				}
			}
			if d := ref_diff(&r, &lc); d != "" {
				testing.expectf(t, false, "walk %d step %d after %s: field %s differs\nref=%v\nlc=%v", walk, step, what, d, r, lc)
				return
			}
			// Conservation, from events counted by the reference: created = retired + live.
			if lc.created != lc.released + u64(ref_obligations(&r)) {
				testing.expectf(t, false, "walk %d step %d after %s: obligations %d created, %d released, %d live", walk, step, what, lc.created, lc.released, ref_obligations(&r))
				return
			}
			if ok, why := lc_invariants(&lc); !ok {
				testing.expectf(t, false, "walk %d step %d after %s: %s", walk, step, what, why)
				return
			}
		}
	}
	// Non-vacuity: the walk reached every decision and result.
	testing.expectf(t, c.go > 500 && c.defers > 20 && c.suspends > 20 && c.skips > 20, "decisions %v", c)
	testing.expectf(t, c.complete_done > 100 && c.complete_ignored > 100 && c.completes_err > 5, "completions %v", c)
	testing.expectf(t, c.abandoned > 5 && c.wakes > 20 && c.pinned > 0 && c.teardowns > 0 && c.reopens > 0, "close paths %v", c)
	testing.expectf(t, c.save_granted > 20 && c.save_busy > 5 && c.save_disabled > 0 && c.save_ro > 0 && c.save_not_live > 0, "save paths %v", c)
	testing.expectf(t, c.encode_refused > 0 && c.cancels > 5, "publication refusals %v", c)
}

@(test)
violations_match_the_reference :: proc(t: ^testing.T) {
	// A generation change without authority or a regression is recorded identically.
	cases := [?]struct {
		editable: bool,
		to:       u64,
	}{{false, 2}, {true, 0}, {true, 1}, {true, 2}}
	for tc in cases {
		lc: Lifecycle
		_ = lc_open(&lc, 5, tc.editable)
		r, _ := ref_open(5, tc.editable)
		if tc.to == 0 { // regression below the open generation
			_ = lc_changed(&lc, 5, false, true)
			_ = ref_changed(&r, 5, false, true)
			lc.gen, r.gen = 5, 5
		}
		a := ref_changed(&r, tc.to, false, false)
		b := lc_changed(&lc, tc.to, false, false)
		testing.expectf(t, a == b, "%v: %v vs %v", tc, a, b)
		testing.expectf(t, r.violation == lc.violation, "%v: violation %v vs %v", tc, r.violation, lc.violation)
		testing.expectf(t, ref_diff(&r, &lc) == "", "%v: %s", tc, ref_diff(&r, &lc))
	}
}

@(test)
counters_at_the_limit_match_the_reference :: proc(t: ^testing.T) {
	// Each counter placed one step below, at, and one step above its failure point, in both models.
	Field :: enum {
		Demand,
		Dsc,
		Next_Inc,
	}
	for field in Field {
		for offset in 0 ..< u64(3) {
			lc: Lifecycle
			_ = lc_open(&lc, 3, true)
			r, _ := ref_open(3, true)
			v := max(u64) - 2 + offset
			switch field {
			case .Demand:
				lc.demand, r.demand = v, v
				lc.ack, r.ack = v, v
			case .Dsc:
				lc.dsc, r.dsc = v, v
			case .Next_Inc:
				lc.next_inc, r.next_inc = v, v
			}
			for step in 0 ..< 6 {
				// A fixed script that touches every counter: edit, overlay, resize, then a draw.
				switch step % 3 {
				case 0:
					a := ref_changed(&r, r.gen + 1, false, false)
					b := lc_changed(&lc, lc.gen + 1, false, false)
					testing.expectf(t, a == b, "%v+%d step %d edit", field, offset, step)
				case 1:
					a := ref_resize(&r, true)
					b := lc_resize(&lc, true)
					testing.expectf(t, a == b, "%v+%d step %d resize", field, offset, step)
				case 2:
					da, ia := ref_begin(&r, u32(step), true)
					db, ib := lc_begin_draw(&lc, u32(step), true)
					testing.expectf(t, da == db && ia == ib, "%v+%d step %d begin: %v vs %v", field, offset, step, da, db)
				}
				if d := ref_diff(&r, &lc); d != "" {
					testing.expectf(t, false, "%v+%d step %d: %s differs", field, offset, step, d)
					return
				}
				// A failed lifecycle is never live and never wraps a counter.
				testing.expect(t, !(lc.failed && lc.phase == .Live))
			}
		}
	}
}

// ---- host history model --------------------------------------------------------------------

@(test)
hooks_match_a_linear_history_model :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	rng := u64(0xD1B54A32D192ED03)
	hist := make([dynamic]f64, 1, 16, context.temp_allocator) // position after each committed edit
	hist[0] = 40
	cur := 0
	last_gen := gen_of(h)
	edits, undos, redos, noops := 0, 0, 0, 0
	for step in 0 ..< 480 {
		x := hist[cur]
		op := xorshift(&rng) % 10
		switch op {
		case 0 ..< 5: // drag the box by a signed distance that keeps it inside the 400 point canvas
			steps := [?]f64{-90, -60, -35, 30, 45, 80, 120}
			dx := steps[xorshift(&rng) % len(steps)]
			if x + dx < 20 || x + dx > 280 {
				dx = -dx
			}
			if x + dx < 20 || x + dx > 280 {
				continue
			}
			drag_box(h, x + 50, x + 50 + dx)
			resize(&hist, cur + 1) // a new edit discards redo
			append(&hist, x + dx)
			cur += 1
			edits += 1
		case 5, 6:
			testing.expect(t, press(h, window.KEY_Z, {.Command}))
			if cur > 0 {
				cur -= 1
				undos += 1
			} else {
				noops += 1
			}
		case:
			testing.expect(t, press(h, window.KEY_Z, {.Command, .Shift}))
			if cur < len(hist) - 1 {
				cur += 1
				redos += 1
			} else {
				noops += 1
			}
		}
		want := hist[cur]
		got := x_of(h, "box")
		if got != want {
			testing.expectf(t, false, "step %d: box at %v, model says %v (history %v, cursor %d)", step, got, want, hist, cur)
			return
		}
		if h.lc.clean != (want == 40) {
			testing.expectf(t, false, "step %d: clean=%v for position %v", step, h.lc.clean, want)
			return
		}
		if canon_equal(h) != h.lc.clean {
			testing.expectf(t, false, "step %d: canonical comparison disagrees with the clean flag", step)
			return
		}
		gen_now := gen_of(h)
		if gen_now < last_gen || h.lc.gen != gen_now {
			testing.expectf(t, false, "step %d: generation %d (previous %d, lifecycle %d)", step, gen_now, last_gen, h.lc.gen)
			return
		}
		hi := edit.history_info(&h.sess, false)
		if hi.can_undo != (cur > 0) || hi.can_redo != (cur < len(hist) - 1) {
			testing.expectf(t, false, "step %d: history flags %v/%v for cursor %d of %d", step, hi.can_undo, hi.can_redo, cur, len(hist))
			return
		}
		last_gen = gen_now
		if ok, why := lc_invariants(&h.lc); !ok {
			testing.expectf(t, false, "step %d: %s", step, why)
			return
		}
		if !host_single_authority(h) {
			testing.expectf(t, false, "step %d: authority split", step)
			return
		}
	}
	testing.expectf(t, edits > 40 && undos > 15 && redos > 15 && noops > 3, "coverage: %d edits, %d undos, %d redos, %d no-ops", edits, undos, redos, noops)
}
