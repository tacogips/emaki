package media_playback

// Job-local cancellation token. Registration, cancellation and removal are
// serialized under one lock. Cancellation latches first. A retained interrupt is
// transferred to a claim slot exactly once; whoever services the claim signals
// outside the lock and then releases the handle. A registration that finds the
// token already latched is moved straight to the claim slot and rejected with
// Cancelled, so the handle is still signalled and released exactly once.

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import "core:thread"

Cancel_State :: struct {
	mu:        sync.Mutex,
	latched:   bool,
	reg:       Interrupt,
	has_reg:   bool,
	claim:     Interrupt,
	has_claim: bool,
	inflight:  bool,
	// Counters for tests: handles registered, signalled and released.
	signals:   int,
	releases:  int,
	// atomic, counted by test builds only: times unregister found a signal in flight and waited.
	drain_waits: int,
	allocator: runtime.Allocator,
}

cancel_new :: proc(a: runtime.Allocator) -> (^Cancel, Error) {
	c, e1 := new(Cancel, a)
	if e1 != nil {
		return nil, .Allocation
	}
	st, e2 := new(Cancel_State, a)
	if e2 != nil {
		free(c, a)
		return nil, .Allocation
	}
	st.allocator = a
	c.impl = st
	return c, .None
}

// cancel_free must only run after the token is unregistered and drained.
cancel_free :: proc(c: ^Cancel) {
	if c == nil {
		return
	}
	st := cast(^Cancel_State)c.impl
	a := runtime.nil_allocator()
	if st != nil {
		a = st.allocator
		free(st, a)
	}
	free(c, a)
}

@(private)
state_of :: proc(c: ^Cancel) -> ^Cancel_State {
	if c == nil || c.impl == nil {
		return nil
	}
	return cast(^Cancel_State)c.impl
}

cancelled :: proc(c: ^Cancel) -> bool {
	st := state_of(c)
	if st == nil {
		return false
	}
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.latched
}

// cancel_latch latches the token. If an interrupt is registered it moves to the
// claim slot; the return value says whether a claim is waiting to be serviced.
cancel_latch :: proc(c: ^Cancel) -> bool {
	st := state_of(c)
	if st == nil {
		return false
	}
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	st.latched = true
	if st.has_reg && !st.has_claim {
		st.claim = st.reg
		st.has_claim = true
		st.reg = {}
		st.has_reg = false
	}
	return st.has_claim
}

// service_claim signals and releases one claimed interrupt outside the lock.
service_claim :: proc(c: ^Cancel) -> bool {
	st := state_of(c)
	if st == nil {
		return false
	}
	sync.mutex_lock(&st.mu)
	if !st.has_claim {
		sync.mutex_unlock(&st.mu)
		return false
	}
	h := st.claim
	st.claim = {}
	st.has_claim = false
	st.inflight = true
	sync.mutex_unlock(&st.mu)

	if h.signal != nil {
		h.signal(h.ctx)
	}
	if h.release != nil {
		h.release(h.ctx)
	}

	sync.mutex_lock(&st.mu)
	st.signals += 1
	st.releases += 1
	st.inflight = false
	sync.mutex_unlock(&st.mu)
	return true
}

// register_interrupt consumes the retained handle in every case.
register_interrupt :: proc(c: ^Cancel, h: Interrupt) -> Error {
	st := state_of(c)
	if st == nil {
		if h.release != nil {
			h.release(h.ctx)
		}
		return .Protocol
	}
	sync.mutex_lock(&st.mu)
	if st.has_reg || st.has_claim || st.inflight {
		sync.mutex_unlock(&st.mu)
		if h.release != nil {
			h.release(h.ctx)
		}
		return .Protocol
	}
	if st.latched {
		st.claim = h
		st.has_claim = true
		sync.mutex_unlock(&st.mu)
		return .Cancelled
	}
	st.reg = h
	st.has_reg = true
	sync.mutex_unlock(&st.mu)
	return .None
}

// unregister_interrupt removes the registration, drains any claim and waits for
// an in-flight signal on another thread. Afterwards no callback can touch the
// underlying object, so the caller may close it.
unregister_interrupt :: proc(c: ^Cancel, h: Interrupt) {
	st := state_of(c)
	if st == nil {
		return
	}
	sync.mutex_lock(&st.mu)
	owned := st.has_reg && st.reg.ctx == h.ctx
	if owned {
		st.reg = {}
		st.has_reg = false
	}
	sync.mutex_unlock(&st.mu)
	if owned && h.release != nil {
		h.release(h.ctx)
		sync.mutex_lock(&st.mu)
		st.releases += 1
		sync.mutex_unlock(&st.mu)
	}
	for service_claim(c) {}
	for {
		sync.mutex_lock(&st.mu)
		busy := st.inflight
		sync.mutex_unlock(&st.mu)
		if !busy {
			break
		}
		when ODIN_TEST {intrinsics.atomic_add(&st.drain_waits, 1)} // observed outside the lock
		thread.yield()
	}
}

when ODIN_TEST {
	// cancel_drain_waits reports, for tests, how often unregister waited for an in-flight signal.
	cancel_drain_waits :: proc(c: ^Cancel) -> int {
		st := state_of(c)
		if st == nil {
			return 0
		}
		return intrinsics.atomic_load(&st.drain_waits)
	}
}

// cancel_counts reports signalled and released handles for tests.
cancel_counts :: proc(c: ^Cancel) -> (signals, releases: int) {
	st := state_of(c)
	if st == nil {
		return 0, 0
	}
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	return st.signals, st.releases
}
