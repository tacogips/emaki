#+test
package markup_cache

// Real-thread tests. Every rendezvous is a semaphore or a predicate on the
// production state under its own mutex, with a monotonic deadline; none of the
// positive claims depends on elapsed time. All threads share one synchronized
// allocator so that the test runner's tracker is never entered concurrently.

import "core:sync"
import "core:testing"
import "core:thread"
import "core:time"
import m "../markup"

prov :: proc(h: ^Host, identity: u64 = 1) -> Provider {
	return Provider{identity = identity, generation = 1, data = h, typeset = host_invoke}
}

@(test)
duplicate_cold_misses_coalesce_into_one_host_call :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	follower := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	defer {
		release(&h)
		join(&leader)
		join(&follower)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&h), "leader entered the host") {return}
	start(&follower)
	// Deterministic: the follower is attached to the pending flight, so it cannot lead.
	if !testing.expect(t, await(&c, pred_two_attached), "follower attached") {return}
	release(&h)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect(t, finished(&follower), "follower done")
	testing.expect_value(t, h.calls, 1)
	testing.expect_value(t, leader.marker, u8(2))
	testing.expect_value(t, follower.marker, u8(2))
	testing.expect_value(t, leader.failure, Failure.None)
	testing.expect_value(t, follower.failure, Failure.None)
}

@(test)
warm_hit_completes_while_unrelated_cold_job_is_parked :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	dw, okw := parse1(t, "warm")
	dc, okc := parse1(t, "cold")
	if !(okw && okc) {return}
	defer m.destroy(&dw)
	defer m.destroy(&dc)
	warm := Host {
		marker = 1,
		status = .Pages,
	}
	r, f := render(&c, &dw, 0, prov(&warm))
	testing.expect_value(t, f, Failure.None)
	m.result_destroy(&r)

	cold := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	other := Host { 	// a duplicate caller whose own closure must never run
		marker = 3,
		status = .Pages,
	}
	leader := Job {
		c = &c,
		d = &dc,
		p = prov(&cold),
	}
	dup := Job {
		c = &c,
		d = &dc,
		p = prov(&other),
	}
	hit := Job {
		c = &c,
		d = &dw,
		p = prov(&warm),
	}
	defer {
		release(&cold)
		join(&leader)
		join(&dup)
		join(&hit)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&cold), "cold entered") {return}
	start(&dup)
	if !testing.expect(t, await(&c, pred_two_attached), "duplicate attached and pending") {return}
	start(&hit)
	// Only a deadlock guard (the Rust five seconds): completion is ordered by the semaphore.
	testing.expect(t, sync.sema_wait_with_timeout(&hit.done, 5 * time.Second), "warm hit finishes while cold is parked")
	testing.expect_value(t, hit.marker, u8(1))
	testing.expect_value(t, warm.calls, 1)
	release(&cold)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect(t, finished(&dup), "duplicate done")
	testing.expect_value(t, leader.marker, u8(2))
	testing.expect_value(t, dup.marker, u8(2)) // never 3
	testing.expect_value(t, other.calls, 0)
	testing.expect_value(t, cold.calls, 1)
}

@(test)
oversized_result_is_shared_by_joined_readers_without_indexing :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t, Limits{count = 2, entry = 8, total = 16})
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	} // 9 bytes: over the entry limit of 8
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	follower := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	defer {
		release(&h)
		join(&leader)
		join(&follower)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&h), "entered") {return}
	start(&follower)
	if !testing.expect(t, await(&c, pred_two_attached), "attached") {return}
	release(&h)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect(t, finished(&follower), "follower done")
	testing.expect_value(t, h.calls, 1) // joined, not retried
	testing.expect_value(t, leader.npages, 1)
	testing.expect_value(t, follower.npages, 1)
	testing.expect_value(t, leader.marker, u8(2))
	testing.expect_value(t, follower.marker, u8(2))
	testing.expect_value(t, c.state.count, 0)
	testing.expect_value(t, c.state.pins, 0)
	h.park = false
	r, f := render(&c, &d, 0, prov(&h))
	testing.expect_value(t, f, Failure.None)
	m.result_destroy(&r)
	testing.expect_value(t, h.calls, 2) // not cached: recomputed
}

@(test)
invalidate_cancels_parked_leader_and_attached_follower :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	follower := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	defer {
		release(&h)
		join(&leader)
		join(&follower)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&h), "entered") {return}
	start(&follower)
	if !testing.expect(t, await(&c, pred_two_attached), "attached") {return}
	testing.expect_value(t, invalidate(&c), Failure.None)
	// The follower is released by the cancellation while the provider is still parked.
	testing.expect(t, finished(&follower), "follower cancelled before the provider returns")
	testing.expect_value(t, follower.failure, Failure.Cancelled)
	release(&h)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect_value(t, leader.failure, Failure.Cancelled)
	testing.expect_value(t, c.state.count, 0) // the stale success was discarded
	testing.expect(t, c.state.active == nil)
	h.park = false
	r, f := render(&c, &d, 0, prov(&h))
	testing.expect_value(t, f, Failure.None)
	m.result_destroy(&r)
	testing.expect_value(t, h.calls, 2)
}

@(test)
worker_failure_reaches_attached_waiter_and_is_cached :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		outcome = .Worker_Failed,
		park    = true,
	}
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	follower := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	defer {
		release(&h)
		join(&leader)
		join(&follower)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&h), "entered") {return}
	start(&follower)
	if !testing.expect(t, await(&c, pred_two_attached), "attached") {return}
	release(&h)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect(t, finished(&follower), "follower done")
	testing.expect_value(t, leader.status, m.Status.Rejected)
	testing.expect_value(t, follower.status, m.Status.Rejected)
	testing.expect(t, c.state.active == nil, "the failed worker released the active slot")
	h.park = false
	r, f := render(&c, &d, 0, prov(&h)) // repeats from the negative entry
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Rejected)
	m.result_destroy(&r)
	testing.expect_value(t, h.calls, 1)
	good := Host {
		marker = 2,
		status = .Pages,
	}
	r, f = render(&c, &d, 0, prov(&good, 2)) // another key still works
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, m.view(&r).status, m.Status.Pages)
	m.result_destroy(&r)
}

@(test)
different_key_waiter_retries_after_leader_finishes_with_one_host_at_a_time :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	da, oka := parse1(t, "a")
	db, okb := parse1(t, "b")
	if !(oka && okb) {return}
	defer m.destroy(&da)
	defer m.destroy(&db)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	ja := Job {
		c = &c,
		d = &da,
		p = prov(&h),
	}
	jb := Job {
		c = &c,
		d = &db,
		p = prov(&h),
	}
	defer {
		release(&h)
		release(&h)
		join(&ja)
		join(&jb)
	}
	start(&ja)
	if !testing.expect(t, host_entered(&h), "a entered") {return}
	start(&jb)
	if !testing.expect(t, await(&c, pred_ops_two), "b registered") {return}
	testing.expect_value(t, h.calls, 1) // b cannot overlap a
	release(&h)
	if !testing.expect(t, host_entered(&h), "b retried and entered after a finished") {return}
	testing.expect_value(t, h.calls, 2)
	release(&h)
	testing.expect(t, finished(&ja), "a done")
	testing.expect(t, finished(&jb), "b done")
	testing.expect_value(t, ja.marker, u8(2))
	testing.expect_value(t, jb.marker, u8(2))
	testing.expect_value(t, h.peak, 1) // never two providers at once
}

@(test)
injected_broadcasts_do_not_complete_a_joined_reader :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	follower := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	defer {
		release(&h)
		join(&leader)
		join(&follower)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&h), "entered") {return}
	start(&follower)
	if !testing.expect(t, await(&c, pred_two_attached), "attached") {return}
	for _ in 0 ..< 8 { 	// spurious wakeups while the decision is pending
		sync.mutex_lock(&c.state.mu)
		sync.cond_broadcast(&c.state.cond)
		sync.mutex_unlock(&c.state.mu)
	}
	release(&h)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect(t, finished(&follower), "follower done")
	// A reader that returned early would carry a zero reply, not the published pages.
	testing.expect_value(t, follower.status, m.Status.Pages)
	testing.expect_value(t, follower.marker, u8(2))
	testing.expect_value(t, h.calls, 1)
}

@(test)
close_wakes_joined_readers_and_destroy_is_busy_until_they_leave :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	d, dok := parse1(t, "a")
	if !dok {
		destroy(&c)
		return
	}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	follower := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	defer {
		release(&h)
		join(&leader)
		join(&follower)
		destroy(&c)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&h), "entered") {return}
	start(&follower)
	if !testing.expect(t, await(&c, pred_two_attached), "attached") {return}
	testing.expect_value(t, destroy(&c), Failure.Busy) // a registered operation is live
	testing.expect(t, c.state != nil)
	close(&c)
	testing.expect(t, finished(&follower), "follower released by close")
	testing.expect_value(t, follower.failure, Failure.Closed)
	release(&h)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect_value(t, leader.failure, Failure.Closed)
	testing.expect(t, await(&c, pred_idle), "drained")
	join(&leader)
	join(&follower)
	testing.expect_value(t, destroy(&c), Failure.None)
	testing.expect(t, c.state == nil)
}

@(test)
capacity_of_128_registered_renders_then_busy :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
	}
	jobs := make([]Job, MAX_OPERATIONS)
	defer delete(jobs)
	defer {
		release(&h)
		for &j in jobs {
			join(&j)
		}
	}
	for &j in jobs {
		j.c = &c
		j.d = &d
		j.p = prov(&h)
		start(&j)
	}
	if !testing.expect(t, await(&c, pred_ops_full), "all 128 registered") {return}
	_, f := render(&c, &d, 0, prov(&h))
	testing.expect_value(t, f, Failure.Busy) // the 129th, before any provider work
	release(&h)
	for &j in jobs {
		testing.expect(t, finished(&j), "job done")
		testing.expect_value(t, j.failure, Failure.None)
		testing.expect_value(t, j.marker, u8(2))
	}
	testing.expect_value(t, h.calls, 1)
	testing.expect(t, await(&c, pred_idle), "drained")
	// Progress after the recoverable failure.
	r, f2 := render(&c, &d, 0, prov(&h))
	testing.expect_value(t, f2, Failure.None)
	m.result_destroy(&r)
}

@(test)
stale_large_reply_after_invalidate_is_not_copied :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	buf := make_png(context.allocator, m.MAX_RENDER_PNG_BYTES, 7)
	defer delete(buf)
	h := Host {
		marker = 2,
		status = .Pages,
		park   = true,
		big    = buf,
	}
	ta.watch = m.MAX_RENDER_PNG_BYTES
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	defer {
		release(&h)
		join(&leader)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&h), "entered") {return}
	testing.expect_value(t, invalidate(&c), Failure.None)
	release(&h)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect_value(t, leader.failure, Failure.Cancelled)
	testing.expect_value(t, ta.watched, 0) // zero full-size copies for the stale reply
	h.park = false
	r, f := render(&c, &d, 0, prov(&h)) // a lone oversized leader: exactly one provider-to-owner copy
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, ta.watched, 1)
	testing.expect_value(t, c.state.count, 0)
	m.result_destroy(&r)
}

Freer :: struct {
	r:      m.Result,
	marker: u8,
	th:     ^thread.Thread,
}

freer_main :: proc(th: ^thread.Thread) {
	f := (^Freer)(th.data)
	f.marker, _ = marker_of(&f.r)
	m.result_destroy(&f.r)
}

@(test)
results_outlive_eviction_invalidation_and_destruction_and_free_on_another_thread :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t, Limits{count = 1, entry = 64, total = 64})
	if !ok {return}
	da, oka := parse1(t, "a")
	db, okb := parse1(t, "b")
	if !(oka && okb) {
		destroy(&c)
		return
	}
	defer m.destroy(&da)
	defer m.destroy(&db)
	h := Host {
		marker = 4,
		status = .Pages,
	}
	r1, f1 := render(&c, &da, 0, prov(&h)) // cached
	testing.expect_value(t, f1, Failure.None)
	r2, f2 := render(&c, &da, 0, prov(&h)) // a hit
	testing.expect_value(t, f2, Failure.None)
	h.marker = 5
	r3, f3 := render(&c, &db, 0, prov(&h)) // evicts a (count 1)
	testing.expect_value(t, f3, Failure.None)
	testing.expect_value(t, invalidate(&c), Failure.None)
	testing.expect_value(t, destroy(&c), Failure.None)
	fr := [3]Freer{{r = r1}, {r = r2}, {r = r3}}
	for &x in fr {
		x.th = thread.create(freer_main)
		x.th.data = &x
		x.th.init_context = context
		thread.start(x.th)
	}
	for &x in fr {
		thread.join(x.th)
		thread.destroy(x.th)
	}
	testing.expect_value(t, fr[0].marker, u8(4))
	testing.expect_value(t, fr[1].marker, u8(4))
	testing.expect_value(t, fr[2].marker, u8(5))
}

@(test)
parallel_readers_of_one_entry_see_the_same_bytes :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		marker = 2,
		status = .Pages,
	}
	r, f := render(&c, &d, 0, prov(&h))
	testing.expect_value(t, f, Failure.None)
	m.result_destroy(&r)
	jobs: [8]Job
	defer for &j in jobs {
		join(&j)
	}
	for &j in jobs {
		j.c = &c
		j.d = &d
		j.p = prov(&h)
		start(&j)
	}
	for &j in jobs {
		testing.expect(t, finished(&j), "reader done")
		testing.expect_value(t, j.marker, u8(2))
		testing.expect_value(t, j.failure, Failure.None)
	}
	testing.expect_value(t, h.calls, 1)
	testing.expect(t, await(&c, pred_idle), "all pins released")
}

// Direct spurious-wake observation: after eight injected broadcasts the
// leader is parked inside its pre-resolve fallback allocation (allocator
// gate on the 1-byte fallback of "a"), which proves the flight is still
// Pending with both readers attached; only then is the gate opened.
@(test)
spurious_broadcasts_leave_joined_reader_pending_until_resolve :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	h := Host {
		outcome = .Worker_Failed,
		park    = true,
	}
	leader := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	follower := Job {
		c = &c,
		d = &d,
		p = prov(&h),
	}
	defer {
		release_gate(&ta)
		release(&h)
		join(&leader)
		join(&follower)
	}
	start(&leader)
	if !testing.expect(t, host_entered(&h), "entered") {return}
	start(&follower)
	if !testing.expect(t, await(&c, pred_two_attached), "follower attached") {return}
	for _ in 0 ..< 8 {
		sync.mutex_lock(&c.state.mu)
		sync.cond_broadcast(&c.state.cond)
		sync.mutex_unlock(&c.state.mu)
	}
	arm_gate(&ta, 1)
	release(&h)
	if !testing.expect(t, await_gate(&ta), "leader parked pre-resolve in its fallback allocation") {return}
	sync.mutex_lock(&c.state.mu)
	pending := c.state.active != nil && c.state.active.decision == .Pending && c.state.active.refs == 2
	sync.mutex_unlock(&c.state.mu)
	testing.expect(t, pending, "spurious wakes left the joined reader pending on the leader")
	release_gate(&ta)
	testing.expect(t, finished(&leader), "leader done")
	testing.expect(t, finished(&follower), "follower done")
	testing.expect_value(t, leader.status, m.Status.Rejected)
	testing.expect_value(t, follower.status, m.Status.Rejected)
	testing.expect_value(t, h.calls, 1)
}

// A cross-thread cycle (leader host waits for a spawned joiner of its own
// flight) is not same-thread recursion: the joiner blocks on the flight and
// only invalidation breaks the cycle, cancelling both operations.
Cycle_Host :: struct {
	entered:      sync.Sema,
	release_sema: sync.Sema,
	calls:        int,
	png:          [9]u8,
	pages:        [1]m.Page,
}

cycle_invoke :: proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, Outcome) {
	h := (^Cycle_Host)(data)
	if sync.atomic_add(&h.calls, 1) == 0 {
		sync.sema_post(&h.entered)
		sync.sema_wait(&h.release_sema)
	}
	h.png = PNG
	h.pages[0] = m.Page{png = h.png[:], width = 4, height = 3}
	return m.Reply{status = .Pages, pages = h.pages[:]}, .Reply
}

@(test)
cross_thread_cycle_is_broken_only_by_invalidation :: proc(t: ^testing.T) {
	ta: Test_Alloc
	context.allocator = test_alloc(&ta, context.allocator)
	c, ok := new_cache(t)
	if !ok {return}
	defer destroy(&c)
	d, dok := parse1(t, "a")
	if !dok {return}
	defer m.destroy(&d)
	hand := Host {
		marker = 9,
		status = .Pages,
	}
	cycle := Job {
		c = &c,
		d = &d,
		p = prov(&hand),
	}
	ch := Cycle_Host{}
	leader := Job {
		c = &c,
		d = &d,
		p = Provider{identity = 1, generation = 1, data = &ch, typeset = cycle_invoke},
	}
	defer {
		_ = invalidate(&c)
		sync.sema_post(&ch.release_sema)
		join(&leader)
		join(&cycle)
	}
	start(&leader)
	if !testing.expect(t, sync.sema_wait_with_timeout(&ch.entered, BOUND), "leader host entered") {return}
	start(&cycle)
	if !testing.expect(t, await(&c, pred_two_attached), "cycle thread joined the pending flight") {return}
	// The state predicates above prove the cycle cannot complete on its own:
	// the leader waits for the joiner, the joiner waits for the leader.
	testing.expect(t, !sync.sema_wait_with_timeout(&cycle.done, 0), "cycle thread is blocked on the flight")
	testing.expect_value(t, invalidate(&c), Failure.None)
	testing.expect(t, finished(&cycle), "cycle thread released by invalidation")
	sync.sema_post(&ch.release_sema)
	testing.expect(t, finished(&leader), "leader released after the cycle thread left")
	join(&leader)
	join(&cycle)
	testing.expect_value(t, cycle.failure, Failure.Cancelled)
	testing.expect_value(t, leader.failure, Failure.Cancelled)
	testing.expect_value(t, hand.calls, 0)
	testing.expect_value(t, ch.calls, 1)
	h2 := Host {
		marker = 4,
		status = .Pages,
	}
	r, f := render(&c, &d, 0, prov(&h2, 2))
	testing.expect_value(t, f, Failure.None)
	m.result_destroy(&r)
}

// The thread-local frame chain spans caches: A -> B -> A on one thread is
// Recursive at the innermost call, while both outer renders succeed.
Nest :: struct {
	ca, cb:   ^Cache,
	da, db:   ^m.Document,
	ia, ib:   Failure,
	png:      [9]u8,
	pages:    [1]m.Page,
}

nest_pages :: proc(h: ^Nest, marker: u8) -> m.Reply {
	h.png = PNG
	h.png[8] = marker
	h.pages[0] = m.Page{png = h.png[:], width = 4, height = 3}
	return m.Reply{status = .Pages, pages = h.pages[:]}
}

nest_a_invoke :: proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, Outcome) {
	h := (^Nest)(data)
	rb, fb := render(h.cb, h.db, 0, Provider{identity = 1, generation = 1, data = h, typeset = nest_b_invoke})
	h.ib = fb
	m.result_destroy(&rb)
	return nest_pages(h, 7), .Reply
}

nest_b_invoke :: proc(data: rawptr, req: m.Request, body: string) -> (m.Reply, Outcome) {
	h := (^Nest)(data)
	r, f := render(h.ca, h.da, 0, Provider{identity = 9, generation = 1})
	h.ia = f
	m.result_destroy(&r)
	return nest_pages(h, 8), .Reply
}

@(test)
same_thread_two_cache_cycle_is_recursive :: proc(t: ^testing.T) {
	ca, oka := new_cache(t)
	if !oka {return}
	defer destroy(&ca)
	cb, okb := new_cache(t)
	if !okb {return}
	defer destroy(&cb)
	da, okda := parse1(t, "a")
	if !okda {return}
	defer m.destroy(&da)
	db, okdb := parse1(t, "b")
	if !okdb {return}
	defer m.destroy(&db)
	n := Nest{ca = &ca, cb = &cb, da = &da, db = &db}
	r, f := render(&ca, &da, 0, Provider{identity = 1, generation = 1, data = &n, typeset = nest_a_invoke})
	testing.expect_value(t, f, Failure.None)
	testing.expect_value(t, n.ib, Failure.None)
	testing.expect_value(t, n.ia, Failure.Recursive)
	m.result_destroy(&r)
}
