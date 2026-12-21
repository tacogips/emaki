#+test
package markup_cache

// Shared helpers for the independent tests: a synchronized, fault-injecting
// allocator, a scriptable host, bounded rendezvous and thread jobs. Expected
// values in the test files are written by hand, never derived from the cache.

import "base:runtime"
import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import m "../markup"

BOUND :: 20 * time.Second

PNG := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00}

// ---- allocator -----------------------------------------------------------------

// Serializes every call to the wrapped allocator (the test runner's tracking
// allocator is not thread safe), counts allocation ordinals while armed and
// can fail one ordinal. watch counts requests of exactly that many bytes.
Test_Alloc :: struct {
	inner:        runtime.Allocator,
	mu:           sync.Mutex,
	armed:        bool,
	count:        int,
	fail_at:      int, // 1-based ordinal among armed allocating calls; 0 never
	failed:       bool,
	watch:        int, // request size to count; 0 off
	watched:      int,
	gate_size:    int, // allocation size that parks once when gate_armed
	gate_armed:   bool,
	gate_taken:   bool,
	gate_entered: sync.Sema,
	gate_open:    sync.Sema,
}

test_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	s := (^Test_Alloc)(data)
	sync.mutex_lock(&s.mu)
	defer sync.mutex_unlock(&s.mu)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if s.watch > 0 && size == s.watch {
			s.watched += 1
		}
		if s.armed {
			s.count += 1
			if s.fail_at > 0 && s.count == s.fail_at {
				s.failed = true
				return nil, .Out_Of_Memory
			}
		}
	}
	if s.gate_armed && !s.gate_taken && s.gate_size > 0 && size == s.gate_size {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed:
			s.gate_taken = true
			sync.sema_post(&s.gate_entered)
			// Park without holding the allocator mutex: unrelated threads
			// must keep allocating through this same allocator.
			sync.mutex_unlock(&s.mu)
			sync.sema_wait(&s.gate_open)
			sync.mutex_lock(&s.mu)
		}
	}
	return s.inner.procedure(s.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

test_alloc :: proc(s: ^Test_Alloc, inner: runtime.Allocator) -> runtime.Allocator {
	s.inner = inner
	return runtime.Allocator{procedure = test_alloc_proc, data = s}
}

arm :: proc(s: ^Test_Alloc, fail_at: int) {
	sync.mutex_lock(&s.mu)
	s.armed = true
	s.count = 0
	s.fail_at = fail_at
	s.failed = false
	sync.mutex_unlock(&s.mu)
}

// Parks the first later allocation of exactly size bytes until release_gate.
arm_gate :: proc(s: ^Test_Alloc, size: int) {
	sync.mutex_lock(&s.mu)
	s.gate_size = size
	s.gate_armed = true
	s.gate_taken = false
	sync.mutex_unlock(&s.mu)
}

await_gate :: proc(s: ^Test_Alloc) -> bool {
	return sync.sema_wait_with_timeout(&s.gate_entered, BOUND)
}

release_gate :: proc(s: ^Test_Alloc) {
	sync.sema_post(&s.gate_open)
}

disarm :: proc(s: ^Test_Alloc) -> (count: int, failed: bool) {
	sync.mutex_lock(&s.mu)
	s.armed = false
	count, failed = s.count, s.failed
	sync.mutex_unlock(&s.mu)
	return
}

// ---- host ----------------------------------------------------------------------

Host :: struct {
	calls:     int, // atomic
	live:      int, // atomic: host invocations in flight
	peak:      int, // atomic: maximum simultaneous invocations
	outcome:   Outcome,
	marker:    u8,
	status:    m.Status,
	text:      string,
	big:       []u8, // optional PNG bytes (signature and marker already in place)
	use_reply: bool,
	reply:     m.Reply,
	park:      bool,
	entered:   sync.Sema,
	gate:      sync.Sema,
	png:       [9]u8,
	pages:     [1]m.Page,
	last_body: string,
}

host_invoke :: proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, Outcome) {
	h := (^Host)(data)
	sync.atomic_add(&h.calls, 1)
	live := sync.atomic_add(&h.live, 1) + 1
	defer sync.atomic_sub(&h.live, 1)
	for {
		old := sync.atomic_load(&h.peak)
		if live <= old {
			break
		}
		if _, swapped := sync.atomic_compare_exchange_strong(&h.peak, old, live); swapped {
			break
		}
	}
	if h.park {
		sync.sema_post(&h.entered)
		sync.sema_wait(&h.gate)
	}
	if h.outcome != .Reply {
		return {}, h.outcome
	}
	if h.use_reply {
		return h.reply, .Reply
	}
	#partial switch h.status {
	case .Pages:
		h.png = PNG
		h.png[8] = h.marker
		png := h.png[:]
		if h.big != nil {
			png = h.big
		}
		h.pages[0] = m.Page {
			png    = png,
			width  = 4,
			height = 3,
		}
		return m.Reply{status = .Pages, pages = h.pages[:]}, .Reply
	case .Text:
		return m.Reply{status = .Text, text = h.text}, .Reply
	}
	return m.Reply{status = h.status}, .Reply
}

// The plain markup provider with the same observable mapping, for direct
// comparison with the cached path.
plain_reply :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	r, o := host_invoke(data, req, body)
	switch o {
	case .Reply:
		return r
	case .Worker_Failed:
		return m.Reply{status = .Rejected}
	case .Temporary, .Cancelled:
		return m.Reply{status = .Unsupported}
	}
	return m.Reply{status = .Unsupported}
}

same_reply :: proc(a, b: m.Reply) -> bool {
	if a.status != b.status || a.text != b.text || len(a.pages) != len(b.pages) {
		return false
	}
	for i in 0 ..< len(a.pages) {
		if a.pages[i].width != b.pages[i].width ||
		   a.pages[i].height != b.pages[i].height ||
		   string(a.pages[i].png) != string(b.pages[i].png) {
			return false
		}
	}
	return true
}

// A PNG of n bytes (n >= 9) with the marker at offset 8, from allocator a.
make_png :: proc(a: runtime.Allocator, n: int, marker: u8) -> []u8 {
	b := make([]u8, n, a)
	copy(b, PNG[:])
	b[8] = marker
	return b
}

marker_of :: proc(r: ^m.Result) -> (marker: u8, ok: bool) {
	v := m.view(r)
	if len(v.pages) >= 1 && len(v.pages[0].png) > 8 {
		return v.pages[0].png[8], true
	}
	return 0, false
}

// ---- bounded rendezvous on production state -----------------------------------

// Waits on the cache's own condition variable until pred holds, or the deadline.
await :: proc(c: ^Cache, pred: proc(st: ^State) -> bool, limit := BOUND) -> bool {
	st := c.state
	deadline := time.time_add(time.now(), limit)
	sync.mutex_lock(&st.mu)
	defer sync.mutex_unlock(&st.mu)
	for !pred(st) {
		remaining := time.diff(time.now(), deadline)
		if remaining <= 0 {
			return false
		}
		sync.cond_wait_with_timeout(&st.cond, &st.mu, remaining)
	}
	return true
}

pred_two_attached :: proc(st: ^State) -> bool {
	return st.active != nil && st.active.refs >= 2
}

pred_ops_two :: proc(st: ^State) -> bool {
	return st.ops >= 2
}

pred_ops_full :: proc(st: ^State) -> bool {
	return st.ops >= MAX_OPERATIONS
}

pred_idle :: proc(st: ^State) -> bool {
	return st.ops == 0 && st.active == nil && st.pins == 0
}

// ---- thread jobs ---------------------------------------------------------------

Job :: struct {
	c:       ^Cache,
	d:       ^m.Document,
	index:   int,
	p:       Provider,
	th:      ^thread.Thread,
	done:    sync.Sema,
	marker:  u8,
	npages:  int,
	status:  m.Status,
	failure: Failure,
}

job_main :: proc(th: ^thread.Thread) {
	j := (^Job)(th.data)
	r, f := render(j.c, j.d, j.index, j.p)
	j.failure = f
	v := m.view(&r)
	j.status = v.status
	j.npages = len(v.pages)
	j.marker, _ = marker_of(&r)
	m.result_destroy(&r)
	sync.sema_post(&j.done)
}

start :: proc(j: ^Job) {
	j.th = thread.create(job_main)
	j.th.data = j
	j.th.init_context = context
	thread.start(j.th)
}

join :: proc(j: ^Job) {
	if j.th != nil {
		thread.join(j.th)
		thread.destroy(j.th)
		j.th = nil
	}
}

finished :: proc(j: ^Job) -> bool {
	return sync.sema_wait_with_timeout(&j.done, BOUND)
}

// Opens the gate for every host invocation that may still park (a failed test must never
// leave a parked provider behind: the deferred cleanup joins every worker).
release :: proc(h: ^Host) {
	for _ in 0 ..< 4 {
		sync.sema_post(&h.gate)
	}
}

host_entered :: proc(h: ^Host) -> bool {
	return sync.sema_wait_with_timeout(&h.entered, BOUND)
}

parse1 :: proc(t: ^testing.T, src: string, format := m.Format.Typst) -> (d: m.Document, ok: bool) {
	err: m.Error
	d, err = m.parse(src, context.allocator, format)
	ok = testing.expect_value(t, err, m.Error.None)
	return
}

new_cache :: proc(t: ^testing.T, l := PRODUCTION_LIMITS) -> (c: Cache, ok: bool) {
	ok = testing.expect_value(t, init_with(&c, context.allocator, l), Failure.None)
	return
}
