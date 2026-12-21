package markup_cache

// Deterministic transitions of the cache index. Every procedure here is called
// with the index mutex held (the caller locks and unlocks), never blocks,
// never allocates and never calls host code. Releases go into a Garbage batch
// that the caller disposes of after unlocking. See design.md.

import "base:runtime"
import "core:sync"
import m "../markup"

MAX_OPERATIONS :: 128

// One index reference plus one pin per registered operation.
@(private)
MAX_REFS :: MAX_OPERATIONS + 1

@(private)
Key :: struct {
	identity, generation: u64,
	syntax:               m.Syntax,
	placement:            m.Placement,
	inline_route:         bool,
	text:                 string, // borrowed while a flight is being prepared, owned afterwards
}

@(private)
Entry :: struct {
	key:     Key,
	status:  m.Status,
	res:     m.Result, // owned payload for Text/Pages entries
	charge:  int,
	refs:    int, // index reference plus pins
	indexed: bool,
}

@(private)
Decision :: enum {
	Pending,
	Done,
	Failed,
}

@(private)
Flight :: struct {
	used:     bool,
	refs:     int, // leader plus attached followers
	decision: Decision,
	failure:  Failure,
	status:   m.Status, // negative outcome when entry == nil
	entry:    ^Entry, // positive outcome; followers hold a preloaded pin
	key:      Key,
	epoch:    u64,
}

@(private)
State :: struct {
	allocator: runtime.Allocator,
	mu:        sync.Mutex,
	cond:      sync.Cond,
	closed:    bool,
	epoch:     u64,
	ops:       int, // registered renders
	pins:      int, // outstanding non-index references to entries
	active:    ^Flight,
	fifo:      [MAX_ENTRIES]^Entry,
	head:      int,
	count:     int,
	bytes:     int,
	limits:    Limits,
	flights:   [MAX_OPERATIONS]Flight,
}

// A batch of garbage collected under the lock and freed after unlocking. One
// batch never holds more than the ready entries plus the completion candidate
// and the superseded owner.
@(private)
Garbage :: struct {
	items: [MAX_ENTRIES + 2]^Entry,
	n:     int,
}

@(private)
garbage_add :: proc(g: ^Garbage, e: ^Entry) {
	if e == nil {
		return
	}
	// The fixed batch is bounded by the ready FIFO plus completion owners.
	// Silently dropping an owner here would leak it and hide an invariant bug.
	assert(g.n < len(g.items))
	g.items[g.n] = e
	g.n += 1
}

@(private)
dispose :: proc(a: runtime.Allocator, g: ^Garbage) {
	for i in 0 ..< g.n {
		entry_free(a, g.items[i])
	}
	g.n = 0
}

@(private)
entry_free :: proc(a: runtime.Allocator, e: ^Entry) {
	m.result_destroy(&e.res)
	if len(e.key.text) > 0 {
		delete(e.key.text, a)
	}
	free(e, a)
}

// Drops one reference; a final reference of an unindexed entry joins the garbage.
@(private)
unref :: proc(g: ^Garbage, e: ^Entry) {
	if e == nil {
		return
	}
	assert(e.refs > 0)
	e.refs -= 1
	if e.refs == 0 && !e.indexed {
		garbage_add(g, e)
	}
}

// Takes one pin on a ready entry. False (nothing changed) at reference saturation.
@(private)
pin :: proc(st: ^State, e: ^Entry) -> bool {
	if e.refs >= MAX_REFS {
		return false
	}
	e.refs += 1
	st.pins += 1
	return true
}

@(private)
unpin :: proc(st: ^State, g: ^Garbage, e: ^Entry) {
	if e == nil {
		return
	}
	assert(st.pins > 0)
	assert(e.refs > (e.indexed ? 1 : 0))
	st.pins -= 1
	unref(g, e)
}

@(private)
key_equal :: proc(a, b: Key) -> bool {
	return(
		a.identity == b.identity &&
		a.generation == b.generation &&
		a.syntax == b.syntax &&
		a.placement == b.placement &&
		a.inline_route == b.inline_route &&
		a.text == b.text \
	)
}

// Registration: closed first, then same-cache recursion, then capacity.
@(private)
register :: proc(st: ^State, recursive: bool) -> (epoch: u64, f: Failure) {
	if st.closed {
		return 0, .Closed
	}
	if recursive {
		return 0, .Recursive
	}
	if st.ops >= MAX_OPERATIONS {
		return 0, .Busy
	}
	st.ops += 1
	return st.epoch, .None
}

@(private)
deregister :: proc(st: ^State) {
	if st.ops > 0 {
		st.ops -= 1
	}
}

// Destruction may release the state only after every registered operation,
// physical provider flight and outstanding reader pin has drained. This is
// a transition predicate rather than a wait: the owner retries destruction.
@(private)
drained :: proc(st: ^State) -> bool {
	return st.ops == 0 && st.active == nil && st.pins == 0
}

// Reserve the sole provider slot. The caller has already checked for a ready
// entry and an active flight while holding the mutex. A key is borrowed until
// preparation replaces it with the candidate's owned copy.
@(private)
elect :: proc(st: ^State, key: Key) -> ^Flight {
	if st.active != nil {
		return nil
	}
	for i in 0 ..< MAX_OPERATIONS {
		f := &st.flights[i]
		if !f.used {
			f^ = Flight{used = true, refs = 1, key = key, epoch = st.epoch}
			st.active = f
			return f
		}
	}
	return nil
}

// Complete key preparation under the index mutex. Cancellation takes
// precedence over allocation failure, and the flight never retains the
// candidate's key when preparation has already been cancelled.
@(private)
prepare_flight :: proc(f: ^Flight, cand: ^Entry) -> Failure {
	if f.decision != .Pending {
		return f.failure
	}
	if cand == nil {
		return .Out_Of_Memory
	}
	f.key = cand.key
	return .None
}

// A flight remains allocated until its leader and every attached reader have
// consumed its immutable decision. Both transitions run under the mutex.
@(private)
attach :: proc(f: ^Flight) {
	f.refs += 1
}

@(private)
leave_flight :: proc(f: ^Flight) {
	f.refs -= 1
	if f.refs == 0 {
		f.used = false
	}
}

// Consume one follower's already-published decision. A positive result has a
// pin reserved at publication; ownership of that pin passes to the caller.
// The caller must wait until the decision is terminal before invoking this.
@(private)
deliver_flight :: proc(f: ^Flight) -> (entry: ^Entry, status: m.Status, failure: Failure) {
	switch f.decision {
	case .Done:
		entry = f.entry
		status = f.status
	case .Failed:
		failure = f.failure
	case .Pending:
		return nil, {}, .Busy
	}
	leave_flight(f)
	return
}

// Detaches every ready entry.
@(private)
detach_all :: proc(st: ^State, g: ^Garbage) {
	for i in 0 ..< st.count {
		idx := (st.head + i) % MAX_ENTRIES
		e := st.fifo[idx]
		e.indexed = false
		unref(g, e)
		st.fifo[idx] = nil
	}
	st.head = 0
	st.count = 0
	st.bytes = 0
}

// Sets the pending flight's terminal decision. A terminal decision is immutable.
@(private)
cancel_pending :: proc(st: ^State, f: Failure) {
	if st.active != nil && st.active.decision == .Pending {
		st.active.decision = .Failed
		st.active.failure = f
	}
}

// Bumps the epoch, clears the ready entries and cancels the pending flight. At
// the maximum epoch it closes instead of wrapping and reports Exhausted.
@(private)
invalidate_locked :: proc(st: ^State, g: ^Garbage) -> Failure {
	if st.closed {
		return .Closed
	}
	result := Failure.None
	if st.epoch == max(u64) {
		cancel_pending(st, .Closed)
		st.closed = true
		result = .Exhausted
	} else {
		cancel_pending(st, .Cancelled)
		st.epoch += 1
	}
	detach_all(st, g)
	return result
}

// Seals admission and clears the ready entries. Idempotent.
@(private)
close_locked :: proc(st: ^State, g: ^Garbage) {
	st.closed = true
	cancel_pending(st, .Closed)
	detach_all(st, g)
}

// Admits a candidate into the FIFO. Returns true when indexed.
@(private)
admit :: proc(st: ^State, g: ^Garbage, e: ^Entry) -> bool {
	charges: [MAX_ENTRIES]int
	for i in 0 ..< st.count {
		charges[i] = st.fifo[(st.head + i) % MAX_ENTRIES].charge
	}
	plan := plan_admit(st.limits, charges[:st.count], st.bytes, e.charge)
	if !plan.ok {
		return false
	}
	for _ in 0 ..< plan.drops {
		old := st.fifo[st.head]
		st.fifo[st.head] = nil
		st.head = (st.head + 1) % MAX_ENTRIES
		st.count -= 1
		st.bytes -= old.charge
		old.indexed = false
		unref(g, old)
	}
	st.fifo[(st.head + st.count) % MAX_ENTRIES] = e
	st.count += 1
	st.bytes += e.charge
	e.indexed = true
	e.refs += 1
	return true
}

@(private)
find_ready :: proc(st: ^State, k: Key) -> ^Entry {
	for i in 0 ..< st.count {
		e := st.fifo[(st.head + i) % MAX_ENTRIES]
		if key_equal(e.key, k) {
			return e
		}
	}
	return nil
}

// One nonblocking lookup step. Waiters call this again after every wakeup.
// A hit acquires its pin, a join takes a flight reference, and election
// reserves the sole provider slot atomically with the decision.
@(private)
Probe_Kind :: enum { Error, Hit, Join, Wait, Leader }

@(private)
probe :: proc(st: ^State, epoch: u64, key: Key) -> (kind: Probe_Kind, entry: ^Entry, flight: ^Flight, failure: Failure) {
	if st.closed {return .Error, nil, nil, .Closed}
	if epoch != st.epoch {return .Error, nil, nil, .Cancelled}
	if e := find_ready(st, key); e != nil {
		if !pin(st, e) {return .Error, nil, nil, .Busy}
		return .Hit, e, nil, .None
	}
	if f := st.active; f != nil {
		if f.decision == .Pending && f.epoch == st.epoch && key_equal(f.key, key) {
			attach(f)
			return .Join, nil, f, .None
		}
		return .Wait, nil, nil, .None
	}
	f := elect(st, key)
	if f == nil {return .Error, nil, nil, .Busy}
	return .Leader, nil, f, .None
}

// Resolves a prepared provider result while the caller holds the index mutex.
// No allocation, copying, provider work, or waiting occurs in this transition.
@(private)
resolve_leader :: proc(st: ^State, f: ^Flight, cand: ^Entry, g: ^Garbage, r_in: m.Result, failure_in: Failure, use_cand, positive, transient: bool, status: m.Status) -> (r: m.Result, failure: Failure, leader_pin: ^Entry) {
	r = r_in
	failure = failure_in
	can_commit := !st.closed && f.epoch == st.epoch && f.decision == .Pending
	if !can_commit {
		if f.decision == .Pending {
			f.decision = .Failed
			f.failure = st.closed ? .Closed : .Cancelled
		}
		failure = f.failure
		garbage_add(g, cand)
	} else if failure != .None {
		f.decision = .Failed
		f.failure = failure
		garbage_add(g, cand)
	} else if !use_cand {
		f.decision = .Done
		f.status = status
		if status == .Limited || transient {
			f.status = .Unsupported
		}
		garbage_add(g, cand)
	} else if !positive {
		f.decision = .Done
		f.status = status
		if !admit(st, g, cand) {
			garbage_add(g, cand)
		}
	} else {
		cand.res = r
		r = {}
		followers := f.refs - 1
		admitted := admit(st, g, cand)
		cand.refs += followers // pins preloaded for the joined readers
		st.pins += followers
		if admitted || followers > 0 {
			cand.refs += 1 // the leader's pin for its own copy
			st.pins += 1
			leader_pin = cand
			if followers > 0 {
				f.entry = cand
			}
		} else {
			r = cand.res // lone oversized leader: no copy at all
			cand.res = {}
			garbage_add(g, cand)
		}
		f.decision = .Done
		f.status = status
	}
	f.key = {} // never leave a borrowed or soon-freed key in a retired flight
	if st.active == f {
		st.active = nil
	}
	leave_flight(f)
	return
}
