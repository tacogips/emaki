#+build darwin
package emaki_strip_window

// Publication and lifecycle state machine of the carousel window host.
//
// Pure data and procedures: no AppKit, no Metal, no allocation. The host calls these
// procedures for every decision about demand, slot occupancy, release obligations, close and
// teardown, and the Quint replay (replay/) drives the very same procedures through the real
// host, so Window.lean and window.qnt describe this code and not a copy of it.
//
// Vocabulary (kept identical in proofs/Window.lean and window.qnt):
//   epoch      identity of the host lifetime (fresh nonzero per open)
//   gen        content revision: strip events and child damage
//   dsc        descriptor revision: metrics, scale and pixel-only changes
//   demand     damage serial: advances by one for every change that needs a new image
//   ack        highest damage serial acknowledged by a successful completion
//   prepared   stamp (gen, dsc) of the last successful sample and compose
//   slots      two completion slots; each occupied slot has a unique incarnation
//   created/released   release obligations (submissions with GPU-retained payloads)
//
// Every procedure either performs one atomic transition or refuses and changes nothing.

SLOT_COUNT :: 2

Phase :: enum u8 {
	Destroyed, // zero value: nothing owned, no callback may mutate
	Live,
	Stopping, // close requested: no new input, draw or retry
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
	has_sub: bool, // the frame retains payloads: one release obligation
}

Lifecycle :: struct {
	phase:     Phase,
	epoch:     u64,
	gen:       u64,
	dsc:       u64,
	demand:    u64,
	ack:       u64,
	has_prep:  bool,
	prep_gen:  u64,
	prep_dsc:  u64,
	slots:     [SLOT_COUNT]Slot,
	next_inc:  u64,
	created:   u64,
	released:  u64,
	cache_wait: u64, // older incarnation retaining sprites across a retryable rollback
	deferred:  bool, // damage retained: waiting for capacity (one wake on return)
	req:       bool, // a display request is outstanding (consumed by the next draw)
	susp:      bool, // drawing suspended at zero extent until a valid resize
	wakes:     u64, // wake requests issued by lc_tick
	failed:    bool, // sticky failure
	pinned:    bool, // a bounded wait expired with outstanding callbacks
	violation: bool, // an input was accepted outside the live phase (never expected)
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

// Initial state after a successful open. `epoch` must be fresh and nonzero.
lc_open :: proc(lc: ^Lifecycle, epoch: u64) -> bool {
	if epoch == 0 {
		return false
	}
	lc^ = Lifecycle {
		phase    = .Live,
		epoch    = epoch,
		gen      = 1,
		dsc      = 1,
		demand   = 1,
		next_inc = 1,
		req      = true, // the first display request
	}
	return true
}

lc_live :: proc(lc: ^Lifecycle) -> bool {
	return lc.phase == .Live && !lc.failed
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

// Advances the damage serial. Exhaustion fails the host without wrapping.
lc_bump_demand :: proc(lc: ^Lifecycle) -> bool {
	if lc.demand == max(u64) {
		lc_fail(lc)
		return false
	}
	lc.demand += 1
	return true
}

// Asks for a display request unless one is outstanding, the draw is waiting for capacity
// or drawing is suspended. Returns true when the caller must call request_display.
lc_want_display :: proc(lc: ^Lifecycle) -> bool {
	if lc.phase != .Live || lc.failed || lc.deferred || lc.susp {
		return false
	}
	if lc.req {
		return false // coalesced into the outstanding request
	}
	lc.req = true
	return true
}

// Records what one hook changed: a new content revision, a descriptor change or both.
// Returns true when request_display must be called. Outside the live phase nothing changes.
lc_changed :: proc(lc: ^Lifecycle, gen_bump, dsc_bump: bool) -> bool {
	if lc.phase != .Live || lc.failed {
		return false
	}
	if !gen_bump && !dsc_bump {
		return false
	}
	// Every bound is checked before any counter moves: exhaustion fails the host with the
	// counters exactly as they were, never half advanced.
	if (gen_bump && lc.gen == max(u64)) || (dsc_bump && lc.dsc == max(u64)) || lc.demand == max(u64) {
		lc_fail(lc)
		return false
	}
	if gen_bump {
		lc.gen += 1
	}
	if dsc_bump {
		lc.dsc += 1
	}
	lc.demand += 1
	return lc_want_display(lc)
}

// Resize or scale change. `valid` is false for zero or invalid extent: drawing suspends
// until valid metrics arrive. Scale-only changes also invalidate.
lc_resize :: proc(lc: ^Lifecycle, valid: bool) -> bool {
	if lc.phase != .Live || lc.failed {
		return false
	}
	if lc.dsc == max(u64) || lc.demand == max(u64) {
		lc_fail(lc) // before any counter moves
		return false
	}
	lc.dsc += 1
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
	if lc.next_inc == max(u64) {
		lc_fail(lc)
		return .Fail, -1
	}
	lc.slots[i] = Slot {
		state  = .Reserved,
		inc    = lc.next_inc,
		seq    = seq,
		serial = lc.demand,
	}
	lc.next_inc += 1
	return .Go, i
}

// A successful sample and compose publishes the stamp the host may encode. A failed or busy
// preparation leaves the previous stamp untouched.
lc_prepared :: proc(lc: ^Lifecycle, ok: bool) {
	if ok {
		lc.has_prep = true
		lc.prep_gen = lc.gen
		lc.prep_dsc = lc.dsc
	}
}

// A draw callback arrived while the host was dispatching. The attempt is abandoned (Gekko
// waits for a fresh request) so it consumes the display request and retains the damage for
// exactly one wake from lc_tick. Nothing is reserved, encoded or acknowledged.
lc_busy_draw :: proc(lc: ^Lifecycle) -> bool {
	if lc.phase != .Live || lc.failed {
		return false
	}
	lc.req = false
	lc.deferred = true
	return true
}

// Releases a reserved slot without encoding. `retry` retains the damage for a later wake.
// Otherwise the attempt is dropped and the host fails in the same transition, so the
// lifecycle never rests in a state whose damage nothing covers.
lc_cancel_draw :: proc(lc: ^Lifecycle, idx: int, retry: bool) {
	if idx < 0 || idx >= SLOT_COUNT || lc.slots[idx].state != .Reserved {
		return
	}
	lc.slots[idx] = Slot{}
	if retry {
		if lc.phase == .Live {
			// Cancelling the reservation returns a slot, not the older
			// submission's text pins. Reuse of that slot gets a fresh inc.
			#assert(SLOT_COUNT == 2)
			other := lc.slots[1-idx]
			if other.has_sub {lc.cache_wait = other.inc}
			lc.deferred = true
		}
		return
	}
	lc_fail(lc)
}

// The encoder accepted the prepared sample. Only the exact current descriptor may be
// encoded. A submission that retains payloads creates exactly one release obligation.
lc_encoded :: proc(lc: ^Lifecycle, idx: int, has_sub: bool) -> bool {
	if idx < 0 || idx >= SLOT_COUNT || lc.slots[idx].state != .Reserved {
		return false
	}
	if !lc.has_prep || lc.prep_gen != lc.gen || lc.prep_dsc != lc.dsc {
		return false
	}
	if has_sub && lc.created == max(u64) {
		return false // the obligation counter is used up: refuse, change nothing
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
// incarnation are ignored. Success acknowledges at most the serial actually encoded; an
// error is sticky.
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
	if lc.cache_wait != 0 {
		for s in lc.slots {
			if s.inc == lc.cache_wait {return false}
		}
		lc.cache_wait = 0
	}
	if lc.wakes == max(u64) {
		lc_fail(lc) // the wake counter is used up: fail without wrapping, nothing else moves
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

// ---- close and teardown --------------------------------------------------------------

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
		return false, "input accepted outside the live phase"
	}
	if lc.created != lc.released + u64(lc_outstanding(lc)) {
		return false, "release obligations not conserved"
	}
	if lc.ack > lc.demand {
		return false, "acknowledged beyond demand"
	}
	if lc.has_prep && (lc.prep_gen > lc.gen || lc.prep_dsc > lc.dsc) {
		return false, "prepared stamp ahead of the host"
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
	return true, ""
}
