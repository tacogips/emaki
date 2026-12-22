package markup_cache

// Public entry points for owners and integration tests: a cache with tighter
// budgets than production, and a read only view of the joined readers.

import "base:runtime"
import "core:sync"

// Initializes like init with budgets no larger than the production ones. The
// same admission plan evicts in FIFO order. Larger or inconsistent limits are
// refused and leave c uninitialized.
init_bounded :: proc(c: ^Cache, a: runtime.Allocator, l: Limits) -> Failure {
	if l.entry > MAX_ENTRY_BYTES || l.total > MAX_TOTAL_BYTES {
		return .Out_Of_Memory
	}
	return init_with(c, a, l)
}

// The number of renders currently joined to the pending flight, zero when
// there is none. The value can be stale as soon as it is returned.
joined_readers :: proc(c: ^Cache) -> int {
	if c == nil || c.state == nil {
		return 0
	}
	st := c.state
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	if st.active == nil || st.active.decision != .Pending {
		return 0
	}
	return st.active.refs - 1
}
