#+build darwin
package emaki_drawing_window

// Lifecycle and publication state machine of the drawing window host.
//
// Pure data and procedures: no AppKit, no Metal, no allocation. The host calls these
// procedures for every decision about authority, damage, slot occupancy, release
// obligations, dirty-close veto, close and teardown, and the Quint replay (replay/) drives
// the very same procedures, so Window.lean and window.qnt describe this code and not a copy
// of it. Adapted from odin/diagram_window/lifecycle.odin with checked counters, a
// camera-aware dirty rule and the unsaved-close decision.
//
// Vocabulary (kept identical in Window.lean and window.qnt):
//   epoch      identity of the document owner (fresh nonzero per open)
//   gen        edit generation observed from the controller's document
//   dsc        descriptor revision: camera, overlay, viewport, scale and tool changes
//   demand     damage serial: advances by one for every change that needs a new image
//   ack        highest damage serial acknowledged by a successful completion
//   prepared   stamp (gen, dsc) of the last successful frame preparation
//   slots      two completion slots; each occupied slot has a unique incarnation
//   created/released   release obligations of the view (nonzero submissions)
//   limit      ceiling of every checked counter (max(u64) in production; tests and the
//              replay lower it to reach the overflow paths)
//
// Every procedure either performs one atomic transition or refuses and changes nothing.

SLOT_COUNT :: 2

Phase :: enum u8 {
	Destroyed, // zero value: nothing owned, no callback may mutate
	Live,
	Stopping, // close requested: no new edit, save, draw or retry
	Drained, // every slot free: teardown may proceed
}

Slot_State :: enum u8 {
	Free,
	Reserved, // claimed by a draw before encoding; no obligation yet
	Encoded, // encoded in a draw; whether Gekko committed it is not yet known
	Submitted, // reconciled as committed; its completion is outstanding
}

Slot :: struct {
	state:   Slot_State,
	inc:     u64, // unique incarnation while occupied
	seq:     u32, // window submission sequence
	serial:  u64, // damage serial the frame covers
	has_sub: bool, // a nonzero view submission (one release obligation)
}

Lifecycle :: struct {
	phase:     Phase,
	epoch:     u64,
	gen:       u64,
	dsc:       u64,
	editable:  bool,
	demand:    u64,
	ack:       u64,
	has_prep:  bool,
	prep_gen:  u64,
	prep_dsc:  u64,
	slots:     [SLOT_COUNT]Slot,
	next_inc:  u64,
	created:   u64,
	released:  u64,
	deferred:  bool, // damage retained: waiting for capacity (one wake on return)
	req:       bool, // a display request is outstanding (consumed by the next draw)
	susp:      bool, // drawing suspended at zero extent until a valid resize
	wakes:     u64, // wake requests issued by lc_tick
	failed:    bool, // sticky failure
	pinned:    bool, // a bounded wait expired with outstanding callbacks
	violation: bool, // a mutation was observed without authority (never expected)
	clean:     bool, // persistent bytes equal the saved baseline (editable sessions)
	baseline:  u64, // number of verified baselines (1 at open)
	save_off:  bool, // uncertain replacement: saves disabled until reopen
	saving:    bool, // a save is in progress (nested saves are refused)
	limit:     u64, // checked counter ceiling
	discard:   bool, // the user explicitly chose to discard unsaved edits
	vetoes:    u64, // dirty close requests refused
}

Draw_Decision :: enum u8 {
	Skip, // not live: abandon the attempt quietly (defer_frame)
	Fail, // contract violation
	Defer, // no capacity: damage retained, wake later
	Suspend, // zero extent: wait for a valid resize
	Go, // a slot is reserved
}

Complete_Result :: enum u8 {
	Ignored, // stale or duplicate report
	Done,
}

Save_Result :: enum u8 {
	Verified, // replacement verified: new baseline
	Conflict, // disk differs from the baseline
	Pre_Rename, // serialization, write, sync or rename failed before replacement
	Uncertain, // replacement may have happened and could not be verified
}

Close_Verdict :: enum u8 {
	Closed, // the close proceeds
	Vetoed, // unsaved edits: a decision is required
	Not_Live, // already stopping or failed
}

// Initial state after a successful open. `epoch` must be fresh and nonzero. A zero `limit`
// selects the production ceiling.
lc_open :: proc(lc: ^Lifecycle, epoch: u64, editable: bool, limit: u64 = 0) -> bool {
	if epoch == 0 {
		return false
	}
	lim := limit
	if lim == 0 {
		lim = max(u64)
	}
	lc^ = Lifecycle {
		phase    = .Live,
		epoch    = epoch,
		gen      = 1,
		dsc      = 1,
		editable = editable,
		demand   = 1,
		next_inc = 1,
		req      = true, // the first display request
		clean    = true,
		baseline = 1,
		limit    = lim,
	}
	return true
}

lc_live :: proc(lc: ^Lifecycle) -> bool {
	return lc.phase == .Live && !lc.failed
}

lc_slot_occupied :: proc(s: Slot) -> bool {
	return s.state != .Free
}

lc_outstanding :: proc(lc: ^Lifecycle) -> int {
	n := 0
	for s in lc.slots {
		if (s.state == .Encoded || s.state == .Submitted) && s.has_sub {
			n += 1
		}
	}
	return n
}

lc_occupied :: proc(lc: ^Lifecycle) -> int {
	n := 0
	for s in lc.slots {
		if s.state != .Free {
			n += 1
		}
	}
	return n
}

lc_free_slot :: proc(lc: ^Lifecycle) -> int {
	for i in 0 ..< SLOT_COUNT {
		if lc.slots[i].state == .Free {
			return i
		}
	}
	return -1
}

// Advances the damage serial. Exhaustion fails the host without wrapping and publishes
// nothing.
lc_bump_demand :: proc(lc: ^Lifecycle) -> bool {
	n, ok := succ_u64(lc.demand, lc.limit)
	if !ok {
		lc_fail(lc)
		return false
	}
	lc.demand = n
	return true
}

// Asks for a display request unless one is outstanding, the draw is waiting for capacity
// or drawing is suspended. Returns true when the caller must call request_display.
lc_want_display :: proc(lc: ^Lifecycle) -> bool {
	if lc.phase != .Live || lc.failed || lc.deferred || lc.susp {
		return false
	}
	lc.req = true
	return true
}

// Authority for a document mutation: live, editable and not failed. Pure.
lc_may_edit :: proc(lc: ^Lifecycle) -> bool {
	return lc_live(lc) && lc.editable
}

// Records what one hook changed: a new document generation, a descriptor change (camera,
// overlay, viewport, scale, tool) or both. A generation change without authority is a
// violation. `clean_set` says whether `clean_now` is a fresh comparison of the persistent
// bytes against the baseline (always on a generation change, and on a camera change in an
// editable session). Returns true when request_display must be called. Counter exhaustion
// is detected before any field is published.
lc_changed :: proc(lc: ^Lifecycle, gen_now: u64, dsc_bump: bool, clean_now: bool, clean_set: bool = false) -> bool {
	if lc.phase != .Live {
		if gen_now != lc.gen {
			lc.violation = true
		}
		return false
	}
	gen_changed := gen_now != lc.gen
	if !gen_changed && !dsc_bump {
		return false
	}
	next_dsc := lc.dsc
	if dsc_bump {
		n, ok := succ_u64(lc.dsc, lc.limit)
		if !ok {
			lc_fail(lc)
			return false
		}
		next_dsc = n
	}
	next_demand, dok := succ_u64(lc.demand, lc.limit)
	if !dok {
		lc_fail(lc)
		return false
	}
	if gen_changed {
		if !lc.editable || gen_now < lc.gen {
			lc.violation = true
		}
		lc.gen = gen_now
	}
	if (gen_changed || clean_set) && lc.editable {
		lc.clean = clean_now
	}
	lc.dsc = next_dsc
	lc.demand = next_demand
	return lc_want_display(lc)
}

// Resize or scale change. `valid` is false for zero or invalid extent: drawing suspends
// until valid metrics arrive. Scale-only changes also invalidate.
lc_resize :: proc(lc: ^Lifecycle, valid: bool) -> bool {
	if lc.phase != .Live || lc.failed {
		return false
	}
	next_dsc, ok := succ_u64(lc.dsc, lc.limit)
	if !ok {
		lc_fail(lc)
		return false
	}
	if _, dok := succ_u64(lc.demand, lc.limit); !dok {
		lc_fail(lc)
		return false
	}
	lc.dsc = next_dsc
	lc.demand += 1
	lc.susp = !valid
	if !valid {
		lc.req = false
		return false
	}
	return lc_want_display(lc)
}

// ---- draw ---------------------------------------------------------------------------

// Starts a draw attempt for window sequence `seq`. Consumes the display request. `valid`
// is whether the frame metrics are drawable.
lc_begin_draw :: proc(lc: ^Lifecycle, seq: u32, valid: bool) -> (d: Draw_Decision, idx: int) {
	if lc.phase != .Live {
		return .Skip, -1
	}
	if lc.failed {
		return .Fail, -1
	}
	lc.req = false
	if !valid {
		lc.susp = true
		return .Suspend, -1
	}
	lc.susp = false
	i := lc_free_slot(lc)
	if i < 0 {
		lc.deferred = true
		return .Defer, -1
	}
	next, ok := succ_u64(lc.next_inc, lc.limit)
	if !ok {
		lc_fail(lc)
		return .Fail, -1
	}
	lc.slots[i] = Slot {
		state  = .Reserved,
		inc    = lc.next_inc,
		seq    = seq,
		serial = lc.demand,
	}
	lc.next_inc = next
	return .Go, i
}

// A successful frame preparation publishes the stamp the host may encode. A failed or busy
// preparation leaves the previous stamp untouched.
lc_prepared :: proc(lc: ^Lifecycle, ok: bool) {
	if ok {
		lc.has_prep = true
		lc.prep_gen = lc.gen
		lc.prep_dsc = lc.dsc
	}
}

// A draw callback arrived while the host was mutating, preparing, encoding or saving. The
// attempt is abandoned (Gekko waits for a fresh request) so it consumes the display request
// and retains the damage for exactly one wake from lc_tick. Nothing is reserved, encoded or
// acknowledged. Returns false (no change) outside the live, unfailed state.
lc_busy_draw :: proc(lc: ^Lifecycle) -> bool {
	if lc.phase != .Live || lc.failed {
		return false
	}
	lc.req = false
	lc.deferred = true
	return true
}

// Releases a reserved slot without encoding. `retry` retains the damage for a later wake
// (busy, no capacity). Otherwise the attempt is dropped and the host fails in the same
// transition, so the lifecycle never rests in a state whose damage nothing covers.
lc_cancel_draw :: proc(lc: ^Lifecycle, idx: int, retry: bool) {
	if idx < 0 || idx >= SLOT_COUNT || lc.slots[idx].state != .Reserved {
		return
	}
	lc.slots[idx] = Slot{}
	if retry {
		if lc.phase == .Live {
			lc.deferred = true
		}
		return
	}
	lc_fail(lc)
}

// The encoder accepted the prepared descriptor. Only the exact current descriptor may be
// encoded. A nonzero submission creates exactly one release obligation.
lc_encoded :: proc(lc: ^Lifecycle, idx: int, has_sub: bool) -> bool {
	if idx < 0 || idx >= SLOT_COUNT || lc.slots[idx].state != .Reserved {
		return false
	}
	if !lc.has_prep || lc.prep_gen != lc.gen || lc.prep_dsc != lc.dsc {
		return false
	}
	lc.slots[idx].state = .Encoded
	lc.slots[idx].has_sub = has_sub
	if has_sub {
		lc.created += 1
	}
	return true
}

// Reconciles uncommitted attempts once the draw that encoded them has unwound.
// `submitted` is the count of sequences Gekko committed. An Encoded slot whose sequence is
// beyond it never reached the GPU: its obligation is retired and the damage retained.
lc_reconcile :: proc(lc: ^Lifecycle, submitted: u32) -> (abandoned: int) {
	for i in 0 ..< SLOT_COUNT {
		s := &lc.slots[i]
		if s.state != .Encoded {
			continue
		}
		if s.seq <= submitted {
			s.state = .Submitted
			continue
		}
		if s.has_sub {
			lc.released += 1
		}
		s^ = Slot{}
		abandoned += 1
		if lc.phase == .Live {
			lc.deferred = true
		}
	}
	return
}

// A completion callback drained on the main thread. Reports for a free slot or another
// incarnation are ignored. Success acknowledges at most the serial actually encoded and
// never regresses a newer acknowledgement; an error is sticky.
lc_complete :: proc(lc: ^Lifecycle, idx: int, inc: u64, ok: bool) -> Complete_Result {
	if idx < 0 || idx >= SLOT_COUNT {
		return .Ignored
	}
	s := &lc.slots[idx]
	if (s.state != .Encoded && s.state != .Submitted) || s.inc != inc {
		return .Ignored
	}
	if s.has_sub {
		lc.released += 1
	}
	if ok {
		if s.serial > lc.ack {
			lc.ack = s.serial
		}
	}
	s^ = Slot{}
	if !ok {
		lc_fail(lc)
	}
	return .Done
}

// Service tick: when capacity returned, one wake for the retained damage.
lc_tick :: proc(lc: ^Lifecycle) -> bool {
	if lc.phase != .Live || lc.failed || !lc.deferred || lc_free_slot(lc) < 0 {
		return false
	}
	lc.deferred = false
	lc.wakes += 1
	if lc.susp {
		return false
	}
	lc.req = true
	return true
}

// ---- save ---------------------------------------------------------------------------

Save_Auth :: enum u8 {
	Granted,
	Not_Live,
	Read_Only,
	Disabled, // uncertain replacement earlier
	Busy, // a save is already running
}

lc_save_begin :: proc(lc: ^Lifecycle) -> Save_Auth {
	switch {
	case lc.phase != .Live || lc.failed:
		return .Not_Live
	case !lc.editable:
		return .Read_Only
	case lc.save_off:
		return .Disabled
	case lc.saving:
		return .Busy
	}
	lc.saving = true
	return .Granted
}

lc_save_end :: proc(lc: ^Lifecycle, r: Save_Result, clean_now: bool) {
	lc.saving = false
	switch r {
	case .Verified:
		// The baseline counter is checked like every other: at the ceiling the host fails
		// (the replacement already happened and is verified, so the bytes stay valid) instead
		// of saturating silently.
		if n, ok := succ_u64(lc.baseline, lc.limit); ok {
			lc.baseline = n
		} else {
			lc_fail(lc)
		}
		lc.clean = clean_now
	case .Uncertain:
		lc.save_off = true
		lc.clean = clean_now
	case .Conflict, .Pre_Rename:
		lc.clean = clean_now
	}
}

// ---- close and teardown --------------------------------------------------------------

// The unsaved-close decision. An editable, live, dirty session refuses a plain close
// request: the host must present Cancel/Discard/Save. `discard` is the explicit choice.
// A read-only or clean session closes. Nothing is written by any outcome.
lc_request_close :: proc(lc: ^Lifecycle, discard: bool) -> Close_Verdict {
	if lc.phase != .Live || lc.failed {
		return .Not_Live
	}
	if lc.editable && !lc.clean && !discard {
		lc.vetoes += 1
		return .Vetoed
	}
	if discard && lc.editable && !lc.clean {
		lc.discard = true
	}
	lc_close(lc)
	return .Closed
}

// Requested or native close, or failure. Repeated calls change nothing.
lc_close :: proc(lc: ^Lifecycle) {
	if lc.phase != .Live {
		return
	}
	lc.phase = .Stopping
	lc.req = false
	lc.deferred = false
	lc.susp = false
}

lc_fail :: proc(lc: ^Lifecycle) {
	lc.failed = true
	lc_close(lc)
}

// Every slot free: the host may leave Stopping.
lc_drain :: proc(lc: ^Lifecycle) -> bool {
	if lc.phase == .Drained {
		return true
	}
	if lc.phase != .Stopping || lc_occupied(lc) != 0 || lc.pinned {
		return false
	}
	lc.phase = .Drained
	return true
}

// A bounded wait expired with outstanding callbacks: the failure is recorded and the
// storage they reach stays pinned for the rest of the process.
lc_timeout :: proc(lc: ^Lifecycle) {
	if lc.phase == .Stopping && lc_occupied(lc) != 0 {
		lc.pinned = true
		lc.failed = true
	}
}

// Destruction requires zero obligations and no active use.
lc_teardown :: proc(lc: ^Lifecycle) -> bool {
	if lc.phase != .Drained || lc.pinned || lc_occupied(lc) != 0 || lc_outstanding(lc) != 0 {
		return false
	}
	lc.phase = .Destroyed
	return true
}

// ---- invariants ----------------------------------------------------------------------

// Independent checks of the state, used by tests and by the replay after every action.
lc_invariants :: proc(lc: ^Lifecycle) -> (ok: bool, why: string) {
	if lc.next_inc == 0 {
		return false, "zero next slot incarnation"
	}
	if lc.violation {
		return false, "mutation without authority"
	}
	if lc.created != lc.released + u64(lc_outstanding(lc)) {
		return false, "release obligations not conserved"
	}
	if lc.ack > lc.demand {
		return false, "acknowledged beyond demand"
	}
	if lc.demand > lc.limit || lc.dsc > lc.limit || lc.next_inc > lc.limit {
		return false, "checked counter beyond its limit"
	}
	if lc.has_prep && (lc.prep_gen > lc.gen || lc.prep_dsc > lc.dsc) {
		return false, "prepared stamp ahead of the document"
	}
	for i in 0 ..< SLOT_COUNT {
		s := lc.slots[i]
		if s.state == .Free {
			continue
		}
		if s.inc == 0 || s.inc >= lc.next_inc || s.serial > lc.demand {
			return false, "slot identity out of range"
		}
		if s.state == .Reserved && s.has_sub {
			return false, "reserved slot holds an obligation"
		}
		for j in i + 1 ..< SLOT_COUNT {
			if lc.slots[j].state != .Free && lc.slots[j].inc == s.inc {
				return false, "duplicate slot incarnation"
			}
		}
	}
	if (lc.phase == .Drained || lc.phase == .Destroyed) && lc_occupied(lc) != 0 {
		return false, "drained with occupied slots"
	}
	if lc.phase == .Drained && lc.pinned {
		return false, "drained while pinned"
	}
	if lc.phase == .Destroyed && lc.pinned {
		return false, "destroyed while pinned"
	}
	if lc.failed && lc.phase == .Live {
		return false, "failed but still live"
	}
	if lc.phase == .Live && lc.demand > lc.ack {
		covered := lc.req || lc.deferred || lc.susp
		for s in lc.slots {
			if s.state != .Free && s.serial >= lc.demand {
				covered = true
			}
		}
		if !covered {
			return false, "damage not covered by a request, a retry or a frame"
		}
	}
	if lc.phase != .Live && lc.editable && !lc.clean && !lc.discard && !lc.failed {
		return false, "closed with unsaved edits and no discard"
	}
	return true, ""
}
