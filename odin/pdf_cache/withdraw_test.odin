#+test
package pdf_cache

// Focused ownership and transition tests for withdraw_demand (see withdraw_design.md).
// Withdrawal empties only the target's stored demand, keeps its registration, visibility
// and source, preserves surviving job order/generations and peer deferrals, cancels
// exactly the jobs outside the new visible union, and allocates nothing.

import "base:intrinsics"
import "core:mem"
import "core:slice"
import "core:testing"
import page "../page"

@(private = "file")
new_core :: proc(t: ^testing.T, c: ^Cache_Core, config: Cache_Config, a: mem.Allocator) {
	testing.expect_value(t, core_init(c, config, a), page.Resource_Error.None)
}

@(private = "file")
find_in :: proc(jobs: []Job, key: Cache_Key) -> (Job, bool) {
	for j in jobs {
		if j.key == key {
			return j, true
		}
	}
	return {}, false
}

@(test)
test_withdraw_cancels_only_exclusive_pending_job_preserving_order :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k1, k2, k3 := key_of(1), key_of(2), key_of(3)
	set_demand(&c, ca, []Cache_Key{k1, k2, k3})
	set_demand(&c, cb, []Cache_Key{k1, k3})
	jobs, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(jobs), 3)
	exclusive, found_k2 := find_in(jobs, k2)
	shared1, found_k1 := find_in(jobs, k1)
	shared3, found_k3 := find_in(jobs, k3)
	testing.expect(t, found_k1 && found_k2 && found_k3)
	retained_exclusive := page.cancel_token_retain(exclusive.cancel)
	clock_before := c.clock

	withdraw_demand(&c, ca)

	// Registration order, source and visibility are intact; only ca's demand is empty.
	testing.expect_value(t, consumer_count(&c), 2)
	testing.expect_value(t, c.consumers[0].id, ca)
	testing.expect_value(t, c.consumers[1].id, cb)
	testing.expect_value(t, c.consumers[0].source_id, u64(1))
	testing.expect(t, c.consumers[0].visible)
	testing.expect_value(t, len(c.consumers[0].demand), 0)
	testing.expect_value(t, len(c.consumers[1].demand), 2)
	testing.expect_value(t, c.clock, clock_before)
	// Interior removal: survivors keep their relative order and generations.
	testing.expect_value(t, job_count(&c), 2)
	testing.expect_value(t, c.jobs[0].key, k1)
	testing.expect_value(t, c.jobs[0].generation, shared1.generation)
	testing.expect_value(t, c.jobs[1].key, k3)
	testing.expect_value(t, c.jobs[1].generation, shared3.generation)
	// Exactly the exclusive job is cancelled; the caller's retained token observes it.
	testing.expect(t, page.cancel_token_is_cancelled(retained_exclusive))
	testing.expect(t, page.cancel_token_is_cancelled(exclusive.cancel))
	testing.expect(t, !page.cancel_token_is_cancelled(shared1.cancel))
	testing.expect(t, !page.cancel_token_is_cancelled(shared3.cancel))
	page.cancel_token_release(&retained_exclusive)
	// Late completion/failure of the cancelled job are inert.
	adm, _ := complete(&c, k2, exclusive.generation, 4)
	testing.expect_value(t, adm, Admission.Stale)
	fail(&c, k2, exclusive.generation)
	testing.expect_value(t, inspect(&c, k2).lookup, Lookup.Missing)
	testing.expect_value(t, deferred_count(&c), 0)
	// a surviving shared job still completes.
	adm, _ = complete(&c, k1, shared1.generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_keeps_shared_deferral_drops_exclusive_and_is_idempotent :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k1, k2 := key_of(1), key_of(2)
	set_demand(&c, ca, []Cache_Key{k1, k2})
	set_demand(&c, cb, []Cache_Key{k1})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 2)
	g1, g2 := jobs[0].generation, jobs[1].generation
	fail(&c, k1, g1)
	fail(&c, k2, g2)
	testing.expect_value(t, deferred_count(&c), 2)
	clock_before := c.clock

	withdraw_demand(&c, ca)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Deferred)
	testing.expect_value(t, inspect(&c, k2).lookup, Lookup.Missing)
	testing.expect_value(t, deferred_count(&c), 1)
	testing.expect_value(t, c.clock, clock_before)
	testing.expect_value(t, len(c.consumers[find_consumer(&c, cb)].demand), 1)

	// Repetition has no further effects: the peer deferral is not retried by start.
	withdraw_demand(&c, ca)
	testing.expect_value(t, deferred_count(&c), 1)
	testing.expect_value(t, c.clock, clock_before)
	restarted, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(restarted), 0)
	jobs_destroy(&c, &restarted)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_hidden_empties_stored_demand_and_show_does_not_restore_it :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k1, k2, k3 := key_of(1), key_of(2), key_of(3)
	set_demand(&c, ca, []Cache_Key{k1, k2, k3})
	set_demand(&c, cb, []Cache_Key{k1, k2})
	set_visible(&c, ca, false)
	// Hidden demand is stored verbatim; only the visible peer contributes jobs.
	testing.expect_value(t, len(c.consumers[find_consumer(&c, ca)].demand), 3)
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 2)
	fail(&c, k1, jobs[0].generation)
	clock_before := c.clock

	withdraw_demand(&c, ca)
	idx := find_consumer(&c, ca)
	testing.expect_value(t, len(c.consumers[idx].demand), 0)
	testing.expect(t, !c.consumers[idx].visible) // visibility untouched
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Deferred)
	testing.expect_value(t, inspect(&c, k2).lookup, Lookup.Pending)
	testing.expect_value(t, inspect(&c, k3).lookup, Lookup.Missing)
	testing.expect_value(t, c.clock, clock_before)

	set_visible(&c, ca, true)
	idx = find_consumer(&c, ca)
	testing.expect(t, c.consumers[idx].visible)
	testing.expect_value(t, len(c.consumers[idx].demand), 0) // show restores nothing
	testing.expect_value(t, inspect(&c, k3).lookup, Lookup.Missing)
	started, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(started), 0)
	testing.expect_value(t, c.clock, clock_before)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Deferred)
	jobs_destroy(&c, &started)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_resident_loss_preserves_peer_deferral_drop_and_bytes :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, Cache_Config{max_entries = 2, max_bytes = 4}, a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	ka := key_of(0, 1, .Thumbnail, 1)
	kb := key_of(0, 1, .Page, 1)
	kc := key_of(1, 1, .Thumbnail, 2)
	set_demand(&c, ca, []Cache_Key{ka, kb, kc})
	set_demand(&c, cb, []Cache_Key{ka, kb})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 3)
	adm, _ := complete(&c, ka, jobs[0].generation, 1)
	testing.expect_value(t, adm, Admission.Inserted)
	adm, _ = complete(&c, kb, jobs[1].generation, 2)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, kb)
	// Pressure evicts the demanded Page image kb; it is deferred with one drop queued.
	adm, _ = complete(&c, kc, jobs[2].generation, 2)
	testing.expect_value(t, adm, Admission.Inserted)
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Deferred)
	testing.expect_value(t, pending_drop_count(&c), 1)
	testing.expect_value(t, live_bytes(&c), u64(3))
	clock_before := c.clock

	withdraw_demand(&c, ca)

	// kc stays resident though it left the union; the peer deferral, queued drop,
	// live bytes and clock are exactly preserved (no global retry reset).
	testing.expect_value(t, inspect(&c, ka).lookup, Lookup.Ready)
	testing.expect_value(t, inspect(&c, kc).lookup, Lookup.Ready)
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Deferred)
	testing.expect_value(t, deferred_count(&c), 1)
	testing.expect_value(t, pending_drop_count(&c), 1)
	testing.expect_value(t, live_entries(&c), 2)
	testing.expect_value(t, live_bytes(&c), u64(3))
	testing.expect_value(t, c.clock, clock_before)
	testing.expect_value(t, job_count(&c), 0)
	withdraw_demand(&c, ca)
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Deferred)
	testing.expect_value(t, pending_drop_count(&c), 1)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_missing_empty_and_released_consumers_are_noops :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k1 := key_of(1)
	set_demand(&c, cb, []Cache_Key{k1})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 1)
	clock_before := c.clock

	withdraw_demand(&c, Consumer_Id(99)) // missing id
	withdraw_demand(&c, ca) // registered but empty
	testing.expect_value(t, consumer_count(&c), 2)
	testing.expect_value(t, c.clock, clock_before)
	testing.expect_value(t, job_count(&c), 1)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Pending)
	testing.expect(t, c.consumers[find_consumer(&c, ca)].visible)

	// Withdrawing a released id afterwards is likewise a no-op.
	release_consumer(&c, ca)
	testing.expect_value(t, consumer_count(&c), 1)
	withdraw_demand(&c, ca)
	testing.expect_value(t, consumer_count(&c), 1)
	testing.expect_value(t, c.consumers[0].id, cb)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Pending)
	adm, _ := complete(&c, k1, jobs[0].generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_late_delivery_before_and_after_restart_is_stale :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k1, k2 := key_of(1), key_of(2)
	set_demand(&c, ca, []Cache_Key{k1, k2})
	set_demand(&c, cb, []Cache_Key{k1})
	jobs, _ := jobs_to_start(&c)
	old_k2, _ := find_in(jobs, k2)
	old_k1, _ := find_in(jobs, k1)

	withdraw_demand(&c, ca)
	// Late failure and completion for the cancelled generation do nothing.
	fail(&c, k2, old_k2.generation)
	testing.expect_value(t, deferred_count(&c), 0)
	adm, _ := complete(&c, k2, old_k2.generation, 4)
	testing.expect_value(t, adm, Admission.Stale)
	testing.expect_value(t, inspect(&c, k2).lookup, Lookup.Missing)

	// A fresh demand starts a fresh generation for the same key.
	set_demand(&c, ca, []Cache_Key{k2})
	fresh, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(fresh), 1)
	new_k2 := fresh[0]
	testing.expect(t, new_k2.generation != old_k2.generation)
	testing.expect_value(t, inspect(&c, k2).generation, new_k2.generation)
	// The old ticket still cannot disturb the replacement job.
	adm, _ = complete(&c, k2, old_k2.generation, 4)
	testing.expect_value(t, adm, Admission.Stale)
	testing.expect_value(t, inspect(&c, k2).lookup, Lookup.Pending)
	testing.expect_value(t, inspect(&c, k2).generation, new_k2.generation)
	fail(&c, k2, old_k2.generation)
	testing.expect_value(t, deferred_count(&c), 0)
	adm, _ = complete(&c, k2, new_k2.generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	adm, _ = complete(&c, k1, old_k1.generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	jobs_destroy(&c, &fresh)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_is_allocation_free_under_refusing_allocator :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	alloc := fail_alloc_make(&fa, base)
	c: Cache_Core
	new_core(t, &c, default_config(), alloc)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k1, k2 := key_of(1), key_of(2)
	set_demand(&c, ca, []Cache_Key{k1, k2})
	set_demand(&c, cb, []Cache_Key{k1})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 2)
	fail(&c, k1, jobs[0].generation) // shared deferral must survive
	arm(&fa, 1)
	intrinsics.atomic_store(&fa.deny, true)

	withdraw_demand(&c, ca)

	intrinsics.atomic_store(&fa.deny, false)
	testing.expect(t, !did_fail(&fa)) // no allocation was even attempted
	testing.expect_value(t, len(c.consumers[find_consumer(&c, ca)].demand), 0)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Deferred)
	testing.expect_value(t, inspect(&c, k2).lookup, Lookup.Missing)
	testing.expect_value(t, job_count(&c), 0)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_then_redemand_uses_ordinary_retry_path :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	k1 := key_of(1)
	set_demand(&c, ca, []Cache_Key{k1})
	jobs, _ := jobs_to_start(&c)
	fail(&c, k1, jobs[0].generation)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Deferred)
	jobs_destroy(&c, &jobs)

	// Exclusive deferral is removed by withdrawal; ordinary set_demand retries it.
	withdraw_demand(&c, ca)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Missing)
	testing.expect_value(t, deferred_count(&c), 0)
	set_demand(&c, ca, []Cache_Key{k1})
	res: page.Resource_Error
	jobs, res = jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(jobs), 1)
	adm, _ := complete(&c, k1, jobs[0].generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	jobs_destroy(&c, &jobs)
	// Ordinary visibility withdrawal still clears the owner's deferrals as before:
	// hiding the sole demander drops the deferred key with no retry on re-show alone.
	kb := key_of(2)
	set_demand(&c, ca, []Cache_Key{k1, kb})
	jobs, _ = jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 1)
	fail(&c, kb, jobs[0].generation)
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Deferred)
	set_visible(&c, ca, false)
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Missing)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_hidden_peer_does_not_retain_target_jobs :: proc(t: ^testing.T) {
	// P(k) requires a *visible* peer: a key the target shares only with a hidden
	// consumer is exclusive to the target as far as withdrawal is concerned. The
	// hidden peer keeps its stored demand, and showing it later starts fresh jobs.
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	cc, _ := register_consumer(&c, 1)
	k1, k2, k3, k4, k5, k7 := key_of(1), key_of(2), key_of(2, 1, .Page, 120), key_of(3), key_of(4), key_of(7)
	set_demand(&c, ca, []Cache_Key{k1, k2, k3, k4, k5})
	set_demand(&c, cb, []Cache_Key{k1})
	set_demand(&c, cc, []Cache_Key{k5, k7})
	set_visible(&c, cc, false)
	jobs, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(jobs), 5)
	retained_shared := page.cancel_token_retain(jobs[0].cancel)
	retained_hidden_shared := page.cancel_token_retain(jobs[4].cancel)
	next_before := c.next_id
	clock_before := c.clock

	withdraw_demand(&c, ca)

	// Only the visibly shared job survives; the hidden-shared job cancels with
	// the truly exclusive ones, despite cc still storing k5.
	testing.expect_value(t, job_count(&c), 1)
	testing.expect_value(t, c.jobs[0].key, k1)
	testing.expect_value(t, c.jobs[0].generation, jobs[0].generation)
	testing.expect(t, !page.cancel_token_is_cancelled(retained_shared))
	testing.expect(t, page.cancel_token_is_cancelled(retained_hidden_shared))
	for j in jobs[1:] {
		testing.expect(t, page.cancel_token_is_cancelled(j.cancel))
	}
	testing.expect(t, demanded(&c, k1))
	testing.expect(t, !demanded(&c, k5))
	// Registrations, sources, visibility, peer stored demand and ids are intact.
	testing.expect_value(t, consumer_count(&c), 3)
	testing.expect_value(t, c.consumers[0].id, ca)
	testing.expect_value(t, c.consumers[1].id, cb)
	testing.expect_value(t, c.consumers[2].id, cc)
	testing.expect_value(t, c.clock, clock_before)
	testing.expect_value(t, c.next_id, next_before)
	testing.expect(t, c.consumers[find_consumer(&c, ca)].visible)
	testing.expect(t, !c.consumers[find_consumer(&c, cc)].visible)
	testing.expect(t, slice.equal(c.consumers[find_consumer(&c, cc)].demand, []Cache_Key{k5, k7}))
	testing.expect(t, slice.equal(c.consumers[find_consumer(&c, cb)].demand, []Cache_Key{k1}))
	// Repetition cancels nothing else and starts nothing.
	withdraw_demand(&c, ca)
	testing.expect_value(t, job_count(&c), 1)
	testing.expect_value(t, c.clock, clock_before)
	page.cancel_token_release(&retained_shared)
	page.cancel_token_release(&retained_hidden_shared)

	// Showing the hidden peer does not resurrect the cancelled generation; it
	// starts fresh generations for its intact stored demand.
	set_visible(&c, cc, true)
	fresh, res2 := jobs_to_start(&c)
	testing.expect_value(t, res2, page.Resource_Error.None)
	testing.expect_value(t, len(fresh), 2)
	testing.expect_value(t, fresh[0].key, k5)
	testing.expect(t, fresh[0].generation != jobs[4].generation)
	adm, _ := complete(&c, k5, jobs[4].generation, 4)
	testing.expect_value(t, adm, Admission.Stale)
	adm, _ = complete(&c, k5, fresh[0].generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	jobs_destroy(&c, &fresh)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_disjoint_peer_preserves_pressure_deferral_and_drop :: proc(t: ^testing.T) {
	// Mirror of resident_loss with the disjoint peer as target: withdrawing it
	// cancels its pending job, keeps its resident (now outside the union), and
	// preserves the other slot's peer-only deferral and queued drop exactly.
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, Cache_Config{max_entries = 2, max_bytes = 4}, a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	ka := key_of(0, 1, .Thumbnail, 1)
	kb := key_of(0, 1, .Page, 1)
	kc := key_of(1, 1, .Thumbnail, 2)
	ke := key_of(1, 1, .Page, 2)
	set_demand(&c, ca, []Cache_Key{ka, kb})
	set_demand(&c, cb, []Cache_Key{kc, ke})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 4)
	retained_ke := page.cancel_token_retain(jobs[3].cancel)
	adm, _ := complete(&c, ka, jobs[0].generation, 1)
	testing.expect_value(t, adm, Admission.Inserted)
	adm, _ = complete(&c, kb, jobs[1].generation, 2)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, kb)
	adm, _ = complete(&c, kc, jobs[2].generation, 2)
	testing.expect_value(t, adm, Admission.Inserted)
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Deferred)
	testing.expect_value(t, pending_drop_count(&c), 1)
	obs_ka := inspect(&c, ka)
	obs_kc := inspect(&c, kc)
	drop_before := c.drops[0]
	clock_before := c.clock

	withdraw_demand(&c, cb)

	testing.expect(t, page.cancel_token_is_cancelled(retained_ke))
	page.cancel_token_release(&retained_ke)
	testing.expect_value(t, inspect(&c, ka), obs_ka)
	testing.expect_value(t, inspect(&c, kc), obs_kc) // resident kept, age/bytes untouched
	testing.expect_value(t, inspect(&c, kb).lookup, Lookup.Deferred)
	testing.expect_value(t, inspect(&c, ke).lookup, Lookup.Missing)
	testing.expect_value(t, deferred_count(&c), 1)
	testing.expect_value(t, pending_drop_count(&c), 1)
	testing.expect_value(t, c.drops[0].key, drop_before.key)
	testing.expect_value(t, c.drops[0].generation, drop_before.generation)
	testing.expect_value(t, c.drops[0].reason, drop_before.reason)
	testing.expect_value(t, live_entries(&c), 2)
	testing.expect_value(t, live_bytes(&c), u64(3))
	testing.expect_value(t, c.clock, clock_before)
	testing.expect_value(t, job_count(&c), 0)
	testing.expect_value(t, len(c.consumers[find_consumer(&c, cb)].demand), 0)
	testing.expect(t, c.consumers[find_consumer(&c, cb)].visible)
	testing.expect(t, slice.equal(c.consumers[find_consumer(&c, ca)].demand, []Cache_Key{ka, kb}))
	// No retry opportunity is synthesized for the surviving peer deferral.
	started, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(started), 0)
	testing.expect_value(t, c.clock, clock_before)
	// Repetition changes nothing; the queued drop still pops with its contents.
	withdraw_demand(&c, cb)
	d, ok := pop_drop(&c)
	testing.expect(t, ok)
	testing.expect_value(t, d.key, kb)
	testing.expect_value(t, d.generation, drop_before.generation)
	testing.expect_value(t, d.reason, Evict_Reason.Demand_Pressure)
	jobs_destroy(&c, &started)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_preserves_multiple_deferrals_drops_and_entry_frame :: proc(t: ^testing.T) {
	// Under eviction pressure two shared deferrals and two queued drops exist
	// when the target (whose exclusive residents leave the union) withdraws.
	// Withdrawal must keep the whole frame: deferral order/content, drop
	// order/content, entry ages and painted bits, clock, next id and config.
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	cfg := Cache_Config{max_entries = 2, max_bytes = 1000}
	new_core(t, &c, cfg, a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k1, k2, k3, k4 := key_of(1), key_of(2), key_of(3), key_of(4)
	set_demand(&c, ca, []Cache_Key{k1, k2, k3, k4})
	set_demand(&c, cb, []Cache_Key{k1, k2})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 4)
	adm, _ := complete(&c, k1, jobs[0].generation, 1)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, k1)
	adm, _ = complete(&c, k2, jobs[1].generation, 1)
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, k2)
	adm, _ = complete(&c, k3, jobs[2].generation, 1) // evicts painted k1 under pressure
	testing.expect_value(t, adm, Admission.Inserted)
	adm, _ = complete(&c, k4, jobs[3].generation, 1) // evicts painted k2 under pressure
	testing.expect_value(t, adm, Admission.Inserted)
	mark_painted(&c, k4)
	testing.expect_value(t, live_entries(&c), 2)
	testing.expect_value(t, deferred_count(&c), 2)
	testing.expect_value(t, pending_drop_count(&c), 2)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Deferred)
	testing.expect_value(t, inspect(&c, k2).lookup, Lookup.Deferred)
	obs_k3 := inspect(&c, k3)
	obs_k4 := inspect(&c, k4)
	testing.expect(t, !obs_k3.painted && obs_k4.painted)
	drop0, drop1 := c.drops[0], c.drops[1]
	testing.expect_value(t, drop0.key, k1)
	testing.expect_value(t, drop1.key, k2)
	clock_before := c.clock
	next_before := c.next_id

	withdraw_demand(&c, ca)

	// Both shared deferrals and both queued drops survive, in order, even
	// though the target's residents k3/k4 left the union.
	testing.expect_value(t, deferred_count(&c), 2)
	testing.expect_value(t, inspect(&c, k1).lookup, Lookup.Deferred)
	testing.expect_value(t, inspect(&c, k2).lookup, Lookup.Deferred)
	testing.expect_value(t, pending_drop_count(&c), 2)
	testing.expect_value(t, c.drops[0].key, drop0.key)
	testing.expect_value(t, c.drops[0].generation, drop0.generation)
	testing.expect_value(t, c.drops[0].reason, drop0.reason)
	testing.expect_value(t, c.drops[1].key, drop1.key)
	testing.expect_value(t, c.drops[1].generation, drop1.generation)
	testing.expect_value(t, c.drops[1].reason, drop1.reason)
	testing.expect_value(t, inspect(&c, k3), obs_k3)
	testing.expect_value(t, inspect(&c, k4), obs_k4)
	testing.expect_value(t, live_entries(&c), 2)
	testing.expect_value(t, live_bytes(&c), u64(2))
	testing.expect_value(t, retired_count(&c), 0)
	testing.expect_value(t, c.clock, clock_before)
	testing.expect_value(t, c.next_id, next_before)
	testing.expect_value(t, c.config, cfg)
	// A resident leaving the union must not reset retry: start stays empty.
	started, res := jobs_to_start(&c)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(started), 0)
	testing.expect_value(t, c.clock, clock_before)
	jobs_destroy(&c, &started)
	// Repetition is inert, and the drops still pop in their original order.
	withdraw_demand(&c, ca)
	popped, ok := pop_drop(&c)
	testing.expect(t, ok)
	testing.expect_value(t, popped.key, k1)
	popped, ok = pop_drop(&c)
	testing.expect(t, ok)
	testing.expect_value(t, popped.key, k2)
	_, ok = pop_drop(&c)
	testing.expect(t, !ok)
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

@(test)
test_withdraw_uses_exact_key_identity_across_width_lod_and_source :: proc(t: ^testing.T) {
	// Sharing is by complete key: same page with a different width or LOD is
	// exclusive, and a same-shaped key of another source neither shares the
	// target's job nor is affected by the target's withdrawal.
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	c: Cache_Core
	new_core(t, &c, default_config(), a)
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	cd, _ := register_consumer(&c, 2)
	knarrow := key_of(1, 1, .Thumbnail, 60)
	kshared := key_of(1, 1, .Thumbnail, 120)
	kpage := key_of(1, 1, .Page, 120)
	kother_src := key_of(1, 2, .Thumbnail, 120)
	set_demand(&c, ca, []Cache_Key{knarrow, kshared, kpage})
	set_demand(&c, cb, []Cache_Key{kshared})
	set_demand(&c, cd, []Cache_Key{kother_src})
	jobs, _ := jobs_to_start(&c)
	testing.expect_value(t, len(jobs), 4)
	retained_narrow := page.cancel_token_retain(jobs[0].cancel)
	retained_page := page.cancel_token_retain(jobs[2].cancel)
	retained_other := page.cancel_token_retain(jobs[3].cancel)

	withdraw_demand(&c, ca)

	testing.expect(t, page.cancel_token_is_cancelled(retained_narrow))
	testing.expect(t, page.cancel_token_is_cancelled(retained_page))
	testing.expect(t, !page.cancel_token_is_cancelled(jobs[1].cancel))
	testing.expect(t, !page.cancel_token_is_cancelled(retained_other))
	page.cancel_token_release(&retained_narrow)
	page.cancel_token_release(&retained_page)
	page.cancel_token_release(&retained_other)
	// Survivors keep job order and generations: shared key, then other source.
	testing.expect_value(t, job_count(&c), 2)
	testing.expect_value(t, c.jobs[0].key, kshared)
	testing.expect_value(t, c.jobs[0].generation, jobs[1].generation)
	testing.expect_value(t, c.jobs[1].key, kother_src)
	testing.expect_value(t, c.jobs[1].generation, jobs[3].generation)
	testing.expect_value(t, inspect(&c, knarrow).lookup, Lookup.Missing)
	testing.expect_value(t, inspect(&c, kpage).lookup, Lookup.Missing)
	testing.expect_value(t, inspect(&c, kother_src).lookup, Lookup.Pending)
	testing.expect(t, slice.equal(c.consumers[find_consumer(&c, cd)].demand, []Cache_Key{kother_src}))
	jobs_destroy(&c, &jobs)
	check_invariants(t, &c)
}

// replace_demand accepts only replacements that keep every deferral, whoever owns it.
@(test)
test_replace_demand_blocks_when_a_deferral_would_be_lost :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	f: Fail_Alloc
	c: Cache_Core
	new_core(t, &c, default_config(), fail_alloc_make(&f, a))
	defer core_destroy(&c)
	ca, _ := register_consumer(&c, 1)
	cb, _ := register_consumer(&c, 1)
	k1, k2, k3, k4 := key_of(1), key_of(2), key_of(3), key_of(4)
	set_demand(&c, ca, []Cache_Key{k1, k2})
	set_demand(&c, cb, []Cache_Key{k3})
	jobs, _ := jobs_to_start(&c)
	defer jobs_destroy(&c, &jobs)
	testing.expect_value(t, len(jobs), 3)
	// k1 is resident, k2 pending and the peer's k3 refused.
	adm, _ := complete(&c, k1, jobs[0].generation, 4)
	testing.expect_value(t, adm, Admission.Inserted)
	fail(&c, k3, jobs[2].generation)
	testing.expect_value(t, deferred_count(&c), 1)

	// Dropping the resident would reset the peer's deferral.
	blocked, res := replace_demand(&c, ca, []Cache_Key{k2})
	testing.expect(t, blocked)
	testing.expect_value(t, res, page.Resource_Error.None)
	// Asking for a deferred key would clear its deferral.
	blocked, _ = replace_demand(&c, ca, []Cache_Key{k1, k2, k3})
	testing.expect(t, blocked)
	blocked, _ = replace_demand(&c, cb, nil)
	testing.expect(t, blocked)
	testing.expect_value(t, len(c.consumers[0].demand), 2)
	testing.expect_value(t, len(c.consumers[1].demand), 1)
	testing.expect_value(t, deferred_count(&c), 1)
	testing.expect_value(t, job_count(&c), 1)

	// The same set in another order is accepted without allocating.
	arm(&f, 1)
	blocked, res = replace_demand(&c, ca, []Cache_Key{k2, k1})
	testing.expect(t, !blocked && !did_fail(&f))
	testing.expect_value(t, res, page.Resource_Error.None)

	// A refused allocation changes nothing and the retry replaces, keeping the pending
	// generation and the peer's deferral.
	generation := inspect(&c, k2).generation
	arm(&f, 1)
	blocked, res = replace_demand(&c, ca, []Cache_Key{k1, k2, k4})
	testing.expect(t, !blocked && did_fail(&f))
	testing.expect_value(t, res, page.Resource_Error.Out_Of_Memory)
	testing.expect_value(t, len(c.consumers[0].demand), 2)
	blocked, res = replace_demand(&c, ca, []Cache_Key{k1, k2, k4})
	testing.expect(t, !blocked)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(c.consumers[0].demand), 3)
	testing.expect_value(t, inspect(&c, k2).generation, generation)
	testing.expect_value(t, deferred_count(&c), 1)
	// Nothing was dispatched.
	testing.expect_value(t, job_count(&c), 1)
	testing.expect_value(t, inspect(&c, k4).lookup, Lookup.Missing)

	blocked, res = replace_demand(&c, Consumer_Id(99), []Cache_Key{k4})
	testing.expect(t, !blocked && res == .None)
	check_invariants(t, &c)
}
