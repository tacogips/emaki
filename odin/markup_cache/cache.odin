package markup_cache

// A bounded cache of validated provider outcomes for markup renders. It owns
// at most one unfinished host invocation, coalesces identical misses, keeps a
// fixed FIFO of ready entries and never runs host code, allocation, copying or
// disposal while the index mutex is held. See design.md.

import "base:runtime"
import "core:sync"
import m "../markup"

Failure :: enum {
	None,
	Bad_Index,
	Out_Of_Memory,
	Recursive,
	Busy,
	Cancelled,
	Closed,
	Exhausted,
}

Outcome :: enum {
	Reply, // forward the reply to markup
	Worker_Failed, // definitive failure, cached as Rejected
	Temporary, // transient resource failure, visible as Unsupported, never cached
	Cancelled, // abandon the flight
}

Invoke :: #type proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, Outcome)

Provider :: struct {
	identity, generation: u64,
	data:                 rawptr,
	inline_math, typeset: Invoke,
}

Cache :: struct {
	state: ^State,
}

@(private)
init_with :: proc(c: ^Cache, a: runtime.Allocator, l: Limits) -> Failure {
	if c == nil {
		return .Closed
	}
	if c.state != nil {
		return .Busy
	}
	if a.procedure == nil || !limits_ok(l) {
		return .Out_Of_Memory
	}
	st, err := new(State, a)
	if err != nil || st == nil {
		return .Out_Of_Memory
	}
	st.allocator = a
	st.limits = l
	c.state = st
	return .None
}

// Initializes a zero Cache at a stable address. a must be thread-safe, support
// frees from any thread and outlive every result returned by render.
init :: proc(c: ^Cache, a: runtime.Allocator) -> Failure {
	return init_with(c, a, PRODUCTION_LIMITS)
}

// Clears every ready entry and cancels a pending flight. Joined and
// unfinished renders see Cancelled; pinned hits finish normally. At the
// maximum epoch the cache closes and reports Exhausted.
invalidate :: proc(c: ^Cache) -> Failure {
	if c == nil || c.state == nil {
		return .Closed
	}
	st := c.state
	a := st.allocator
	g: Garbage
	sync.mutex_lock(&st.mu)
	result := invalidate_locked(st, &g)
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mu)
	dispose(a, &g)
	return result
}

// Seals admission, clears ready entries and wakes every waiter. Idempotent.
// It does not wait for a running provider.
close :: proc(c: ^Cache) {
	if c == nil || c.state == nil {
		return
	}
	st := c.state
	a := st.allocator
	g: Garbage
	sync.mutex_lock(&st.mu)
	close_locked(st, &g)
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mu)
	dispose(a, &g)
}

// Frees the cache. Returns Busy, changing nothing, while any render is
// registered, a flight is active or an entry is pinned. Results already
// returned stay valid. Never race with other use of the handle.
destroy :: proc(c: ^Cache) -> Failure {
	if c == nil || c.state == nil {
		return .None
	}
	st := c.state
	a := st.allocator
	g: Garbage
	sync.mutex_lock(&st.mu)
	if st.ops > 0 || st.active != nil || st.pins > 0 {
		sync.mutex_unlock(&st.mu)
		return .Busy
	}
	close_locked(st, &g)
	sync.mutex_unlock(&st.mu)
	dispose(a, &g)
	free(st, a)
	c.state = nil
	return .None
}
