#+build darwin
// publish.odin: how a prepared catalog window reaches the shared cache. The cache owns the
// rule for replacing demand without discarding deferrals (pc.replace_demand), the registry
// owns turns and wakeups and view.odin owns the wanted window, geometry and input.
package catalog_view

import pc "../pdf_cache"
import rd "../pdf_reader"

// Remove obsolete nonresident work without resetting another consumer's deferrals.
// A changed demand clears deferrals for every old key, so a deferred key in
// this consumer prevents even a partial change. Retaining every ready key also
// prevents the cache's resident-left reset. Mutations are owner-thread serialized.
// Remove obsolete nonresident work without resetting another consumer's deferrals. The cache
// decides whether a replacement is safe (pc.replace_demand). Retaining every ready key also
// prevents the cache's resident-left reset. Mutations are owner-thread serialized.
@(private)
withdraw_nonresident :: proc(v: ^View) -> bool {
	if len(v.demand) == 0 {return false}
	core := pc.cache_core(v.cache)
	// This scratch buffer is reserved to max_cells at initialization and is
	// distinct from both the published demand and the staged wanted window.
	// A rejected cache update therefore leaves both snapshots intact. A dormant
	// consumer contributes no residents to the union and retains nothing.
	clear(&v.join_scratch)
	if !v.consumer_off {
		for key in v.demand {
			if pc.inspect(core, key).lookup == .Ready {
				append(&v.join_scratch, key)
			}
		}
		if len(v.join_scratch) == len(v.demand) {return false}
	}
	blocked, res := pc.replace_demand(core, v.consumer, v.join_scratch[:])
	if blocked || res != .None {return false}
	// With nothing retained, become dormant too: a later show must not
	// resurrect obsolete jobs.
	if !v.consumer_off && len(v.join_scratch) == 0 {
		pc.cache_set_visible(v.cache, v.consumer, false)
		v.consumer_off = true
	}
	clear(&v.demand)
	append(&v.demand, ..v.join_scratch[:])
	return true
}

@(private)
publish :: proc(v: ^View, keys: []pc.Cache_Key) -> Error {
	if len(keys) == 0 {
		withdraw_changed_layout(v)
		v.mailbox.waiting_for_readers = false
		return .None
	}
	// A fully resident, already published window needs no cache mutation even
	// while another consumer has work or uncertain demand. In particular,
	// withdrawing it in that case can discard useful ownership and later force
	// a fresh shared-cache transition. The view's demand mirror preserves the
	// order it published, so the common unchanged case is linear.
	if !v.consumer_off && len(keys) == len(v.demand) {
		core := pc.cache_core(v.cache)
		resident := true
		for key, i in keys {
			if key != v.demand[i] || pc.inspect(core, key).lookup != .Ready {
				resident = false
				break
			}
		}
		if resident {
			rd.registry_catalog_withdraw(v.registry, &v.mailbox)
			v.mailbox.waiting_for_readers = false
			return .None
		}
	}
	// An unchanged resident window performs no cache transition. It remains
	// safe to draw even if an independently registered consumer has appeared;
	// only paths that might alter shared demand require exclusive accounting.
	if !rd.registry_owns_consumers(v.registry) {
		return .Cache
	}
	// A failed catalog job must not block other thumbnails. Drop the
	// catalog contribution only, leaving shared reader deferrals intact.
	if len(v.demand) > 0 && pc.deferred_count(pc.cache_core(v.cache)) > 0 {
		cache := pc.cache_core(v.cache)
		refused, pending := false, false
		for key in v.demand {
			lookup := pc.inspect(cache, key).lookup
			if lookup == .Deferred {refused = true}
			if lookup == .Pending {pending = true}
		}
		if refused && !pending {
			rd.registry_catalog_drop_demand(v.registry, v.consumer)
			clear(&v.demand)
		}
	}
	if !rd.registry_demands_known(v.registry) {
		// keys aliases wanted during prepare. Preserve that logical window while
		// withdrawing whatever nonresident demand is safe to remove; the layout
		// withdrawal helper clears wanted and would erase the pending window.
		_ = withdraw_nonresident(v)
		_ = rd.registry_catalog_turn(v.registry, v.token, false)
		v.mailbox.waiting_for_readers = v.visible
		return .None
	}
	// A cache request can dispatch work for every consumer. Wait for existing
	// jobs and reader demand to settle; leave an already published window alone
	// so another prepare does not cancel its own in-flight work.
	if !rd.registry_catalog_quiescent(v.registry) {
		// Join already running generations without starting new work. Otherwise
		// the consumer that started a shared job can cancel it on withdrawal,
		// even though this view still wants the same thumbnail. Do not change
		// demand only when the transition cannot remove a deferred key or a
		// resident from the union. Unrelated peer deferrals do not prevent a
		// pending generation from gaining another owner.
		core := pc.cache_core(v.cache)
		clear(&v.join_scratch)
		// Dormant keys belong to the previous geometry. They must not be
		// reactivated when joining a peer's in-flight generation.
		if !v.consumer_off {
			// A previous withdrawal can have been deferred while the cache
			// contained deferrals. Retain only keys in this window when that
			// guard later clears; otherwise an unrelated pending job can keep
			// obsolete geometry demanded indefinitely.
			for old in v.demand {
				for key in keys {
					if old == key {
						append(&v.join_scratch, old)
						break
					}
				}
			}
		}
		for key in keys {
			if pc.inspect(core, key).lookup != .Pending {continue}
			found := false
			for old in v.join_scratch {
				if old == key {found = true; break}
			}
			if !found && len(v.join_scratch) < v.limits.max_cells {
				append(&v.join_scratch, key)
			}
		}
		// A blocked join keeps the published demand. An unchanged one does not
		// allocate, so a redraw while a worker is pending cannot fail on it.
		blocked, res := pc.replace_demand(core, v.consumer, v.join_scratch[:])
		if res != .None {
			return map_res(res)
		}
		if !blocked {
			clear(&v.demand)
			append(&v.demand, ..v.join_scratch[:])
			if v.consumer_off && len(v.demand) > 0 {
				// The replacement above drops the dormant set before enabling it.
				// The new set contains pending keys only; enabling it neither
				// clears a deferred key nor starts jobs.
				pc.cache_set_visible(v.cache, v.consumer, true)
				v.consumer_off = false
			}
		}
		_ = rd.registry_catalog_turn(v.registry, v.token, false)
		v.mailbox.waiting_for_readers = v.visible
		return .None
	}
	v.mailbox.waiting_for_readers = false
	if v.consumer_off {
		// Re-enabling a dormant consumer causes the cache to remove deferrals
		// for its old keys. Wait until no shared deferrals remain instead of
		// changing another consumer's retry state during recovery.
		if pc.deferred_count(pc.cache_core(v.cache)) > 0 {
			v.mailbox.waiting_for_readers = true
			return .None
		}
		// Clear dormant keys without starting jobs for other consumers. cache_request
		// also schedules the entire cache union, even for an invisible consumer.
		// No deferral exists here, so the replacement cannot be blocked.
		if _, res := pc.replace_demand(pc.cache_core(v.cache), v.consumer, nil); res != .None {
			return map_res(res)
		}
		clear(&v.demand)
		pc.cache_set_visible(v.cache, v.consumer, true)
		v.consumer_off = false
	}
	// cache_request replaces demand and schedules the entire cache union. In
	// particular it can clear another consumer's deferred keys and immediately
	// dispatch that consumer's work. Until the single-key isolation protocol is
	// implemented, do neither while any shared deferral exists. Retain the old
	// published demand and ask the registry to wake this view when it can retry.
	if pc.deferred_count(pc.cache_core(v.cache)) > 0 {
		v.mailbox.waiting_for_readers = true
		return .None
	}
	// The logical window can contain many pages, but a quiescent catalog
	// publication must launch at most one missing thumbnail. The staged window
	// is ordered visible-first by commit_window; keep it intact for State.wanted.
	core := pc.cache_core(v.cache)
	launch: [1]pc.Cache_Key
	has_launch := false
	for key in keys {
		if !rd.catalog_refused(&v.mailbox, key) && pc.inspect(core, key).lookup == .Missing {
			launch[0] = key
			has_launch = true
			break
		}
	}
	if !has_launch {
		rd.registry_catalog_withdraw(v.registry, &v.mailbox)
		return .None
	}
	if !rd.registry_catalog_turn(v.registry, v.token, true) {
		v.mailbox.waiting_for_readers = true
		return .None
	}
	physical := launch[:]
	// Publish the demand separately so bookkeeping remains exact even when
	// cache_request fails after installing it but before dispatch completes.
	// replace_demand is transactional and does not start another consumer's jobs.
	// No deferral exists here, so it cannot be blocked.
	if _, res := pc.replace_demand(core, v.consumer, physical); res != .None {
		return map_res(res)
	}
	clear(&v.demand)
	append(&v.demand, ..physical) // capacity max_cells reserved at init
	if !rd.registry_catalog_charge(v.registry, v.source_id, v.token) {
		rd.registry_catalog_withdraw(v.registry, &v.mailbox)
		pc.withdraw_demand(core, v.consumer)
		clear(&v.demand)
		return .None
	}
	if res := pc.cache_request(v.cache, v.consumer, physical); res != .None {
		// The request may have installed demand before failing. Withdraw just
		// this consumer's demand; unlike disabling it, this does not clear
		// deferrals belonging to other live consumers.
		pc.withdraw_demand(core, v.consumer)
		clear(&v.demand)
		// The cache wrapper enqueues tasks only after all fallible setup; an
		// error leaves no physical task to repay this reservation by polling.
		rd.registry_catalog_request_failed(v.registry, v.source_id)
		return map_res(res)
	}
	// The registry visits all readers and catalog mailboxes, including this
	// window. A single launch needs a single generation threshold.
	job := pc.inspect(core, launch[0])
	if job.lookup == .Pending {
		rd.registry_catalog_launched(v.registry, launch[0], job.generation)
		if _, pres := rd.registry_protect_readers_through(v.registry, job.generation); pres != .None {
			// Cancel our demand without altering a peer's deferral or demand.
			// A shared pending generation remains owned by its other consumers.
			pc.withdraw_demand(core, v.consumer)
			clear(&v.demand)
			return map_res(pres)
		}
	}
	return .None
}
