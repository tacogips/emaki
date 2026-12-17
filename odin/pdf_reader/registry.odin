#+build darwin
// registry.odin: shared owner-thread subscription registry of one Page_Bitmap_Cache.
//
// The cache has no observer API. The host drives `registry_poll` whenever work may complete,
// also while no reader paints. One call polls the cache once and fans the processed progress
// out to every subscribed reader (also when the batch reports an error). Readers only receive
// a dirty flag: no callback runs while mutable storage is iterated or inside cache_flush.
// Tokens are never reused, so a delayed delivery to an unsubscribed or released reader finds
// no entry and is dropped.
//
// Everything runs on the owner thread; only the GPU completion handler of a ticket (frame.odin)
// writes an atomic from another thread. The registry also counts tickets and leases so the host
// and the replay can observe conservation.
package pdf_reader

import "base:runtime"
import page "../page"
import pc "../pdf_cache"

// Identity of one subscription. Zero is never issued.
Token :: struct {
	id: u64,
}

// Receives the drop events produced by cache_flush. May be zero (events are discarded).
Drop_Sink :: struct {
	state: rawptr,
	drop:  pc.Drop_Proc,
}

// Stable notification target for a non-reader subscriber (the catalog view). The registry only
// sets the flag and counts. No callback runs.
Mailbox :: struct {
	waiting_for_readers: bool,
	dirty:         bool,
	notifications: int,
	// Borrowed from the subscriber until it withdraws or unsubscribes. Registry
	// and subscriber operations are serialized on the owner thread.
	protected_keys: []pc.Cache_Key,
	// One flag per possible page slot in this bounded contiguous span.
	refused: []bool,
	has_refusals: bool,
}

@(private)
Sub :: struct {
	token:   Token,
	reader:  ^Reader,
	mailbox: ^Mailbox, // exactly one of reader and mailbox is non-nil
}

// Registry-scoped identity of one prepared frame. Zero id is never issued.
Frame_Id :: struct {
	reg: ^Registry,
	id:  u64,
}

@(private)
Frame_Rec :: struct {
	id:     u64,
	ticket: ^Ticket,
}

@(private)
Binding :: struct {
	id:    u64,
	state: rawptr,
	table: ^page.Page_Source_Table,
	refs:  int,
}

// Stable address required (readers keep a pointer). One per cache.
Registry :: struct {
	readers:           ^Reader, // stable live owners, independent of notification tokens
	self:              ^Registry,
	allocator:         runtime.Allocator,
	cache:             ^pc.Page_Bitmap_Cache,
	sink:              Drop_Sink,
	subs:              [dynamic]Sub,
	catalog_waiters:   [dynamic]^Mailbox, // FIFO, reserved by mailbox subscription
	snapshot:          [dynamic]Token, // capacity reserved by subscribe
	inflight:          [dynamic]^Ticket, // submitted, not yet retired
	frames:            [dynamic]Frame_Rec, // live frame-id table: an index, owns nothing
	bindings:          [dynamic]Binding, // live source bindings of consumers made through the registry
	next_frame:        u64,
	next_id:           u64,
	// One physical catalog dispatch remains charged even after demand is withdrawn.
	catalog_credit_busy: bool,
	catalog_credit_owner: Token,
	catalog_credit_source: u64,
	// Retained independently of the launching mailbox until the next launch.
	// A peer may keep this generation alive after the catalog unsubscribes.
	catalog_launch_key: pc.Cache_Key,
	catalog_launch_generation: u64,
	polling:           bool,
	// counters
	polls:             int,
	processed_total:   int,
	deliveries:        int,
	stale_deliveries:  int,
	consumer_releases: int,
	tickets_prepared:  int,
	tickets_submitted: int,
	tickets_retired:   int,
	tickets_aborted:   int,
	live_tickets:      int, // prepared and not yet freed
	live_leases:       int, // leases held by live tickets
}

registry_init :: proc(reg: ^Registry, cache: ^pc.Page_Bitmap_Cache, sink: Drop_Sink, allocator := context.allocator) -> Error {
	if reg == nil || cache == nil {
		return .Bad_Input
	}
	// Reinitializing live storage would orphan its subscriptions and frames.
	// A copied registry also aliases that storage and must not become an owner.
	// Destroyed and zero-initialized registries have a nil self pointer.
	if reg.self != nil {
		return .Bad_Input
	}
	// Identity counters survive destroy/init in the same storage: ids are never reused.
	nf, ni := reg.next_frame, reg.next_id
	reg^ = {}
	reg.next_frame, reg.next_id = nf, ni
	reg.self = reg
	reg.allocator = allocator
	reg.cache = cache
	reg.sink = sink
	reg.subs = make([dynamic]Sub, 0, 0, allocator)
	reg.catalog_waiters = make([dynamic]^Mailbox, 0, 0, allocator)
	reg.snapshot = make([dynamic]Token, 0, 0, allocator)
	reg.inflight = make([dynamic]^Ticket, 0, 0, allocator)
	reg.frames = make([dynamic]Frame_Rec, 0, 0, allocator)
	reg.bindings = make([dynamic]Binding, 0, 0, allocator)
	return .None
}

// Frees the registry storage only after its consumers, subscriptions and tickets are gone.
// A premature destroy is a no-op: tickets and owners retain pointers into this registry.
// The cache is shut down by its owner afterwards.
registry_destroy :: proc(reg: ^Registry) {
	if reg == nil || reg.self != reg {
		return
	}
	if reg.catalog_credit_busy || reg.polling || reg.readers != nil || len(reg.bindings) != 0 || len(reg.subs) != 0 ||
		reg.live_tickets != 0 || len(reg.inflight) != 0 || len(reg.frames) != 0 {
		return
	}
	delete(reg.subs)
	delete(reg.catalog_waiters)
	delete(reg.snapshot)
	delete(reg.inflight)
	delete(reg.frames)
	delete(reg.bindings)
	nf, ni := reg.next_frame, reg.next_id
	reg^ = {}
	reg.next_frame, reg.next_id = nf, ni
}

// A source id live in the cache must always be presented with the same state and table
// (cache_register traps otherwise). The registry tracks its own bindings through the public
// API: every consumer creator (reader_init, the catalog view) calls registry_bind before
// cache_register and registry_unbind after releasing the consumer. Consumers registered
// behind the registry's back are not tracked. Fails closed on a nil or foreign registry.
registry_source_compatible :: proc(reg: ^Registry, source: page.Page_Source) -> bool {
	if reg == nil || reg.self != reg || source.table == nil || source.table.source_id == nil {
		return false
	}
	sid := page.page_source_id(source)
	for b in reg.bindings {
		if b.id == sid {
			return b.state == source.state && b.table == source.table
		}
	}
	return true
}

// True when the registry can hold one more catalog frame. Lets a consumer refuse before it
// publishes cache demand that a rejected prepare_pages would leave behind.
registry_frame_room :: proc(reg: ^Registry) -> bool {
	if reg == nil || reg.self != reg {
		return false
	}
	return len(reg.frames) < MAX_REGISTRY_FRAMES && reg.next_frame != max(u64)
}

// True when every frame id has been used, so prepare_pages reports Overflow.
registry_frame_ids_exhausted :: proc(reg: ^Registry) -> bool {
	return reg != nil && reg.self == reg && reg.next_frame == max(u64)
}

// True when the source id is bound by a live consumer created through this registry.
registry_source_live :: proc(reg: ^Registry, source_id: u64) -> bool {
	if reg == nil || reg.self != reg {
		return false
	}
	for b in reg.bindings {
		if b.id == source_id {
			return true
		}
	}
	return false
}

// Records one more live consumer of the source. Bad_Input on a conflicting binding,
// Allocation when storage cannot grow. A failure leaves the registry unchanged.
registry_bind :: proc(reg: ^Registry, source: page.Page_Source) -> Error {
	if reg == nil || reg.self != reg || source.table == nil || source.table.source_id == nil {
		return .Bad_Input
	}
	sid := page.page_source_id(source)
	for &b in reg.bindings {
		if b.id == sid {
			if b.state != source.state || b.table != source.table {
				return .Bad_Input
			}
			// Never wrap a live binding count: an overflow could make a later
			// unbind discard the identity while other consumers still own it.
			if b.refs == max(int) {
				return .Overflow
			}
			b.refs += 1
			return .None
		}
	}
	if reserve(&reg.bindings, len(reg.bindings) + 1) != .None {
		return .Allocation
	}
	append(&reg.bindings, Binding{id = sid, state = source.state, table = source.table, refs = 1})
	return .None
}

// Drops one consumer reference. The binding disappears with its last consumer.
registry_unbind :: proc(reg: ^Registry, source_id: u64, consumer_released := false) {
	if reg == nil || reg.self != reg {
		return
	}
	for &b, i in reg.bindings {
		if b.id == source_id {
			// Only an actual last-consumer release executes the cache source barrier.
			// A failed registration also unbinds, but has no such barrier.
			if consumer_released && b.refs == 1 && reg.catalog_credit_busy && reg.catalog_credit_source == source_id {
				reg.catalog_credit_busy = false
				reg.catalog_credit_source = 0
			}
			b.refs -= 1
			if b.refs <= 0 {
				unordered_remove(&reg.bindings, i)
			}
			// A release can remove missing reader demand or relieve resident
			// pressure even when it did not repay the physical dispatch credit.
			// Wake after updating the binding count so a retry observes the new
			// consumer set. No poll is guaranteed to follow a release.
			if consumer_released {wake_reconciled(reg)}
			return
		}
	}
}

// Live subscriptions, submitted tickets and unsubmitted tickets.
registry_pending :: proc(reg: ^Registry) -> (subs, inflight, live_tickets: int) {
	if reg == nil || reg.self != reg {
		return 0, 0, 0
	}
	return len(reg.subs), len(reg.inflight), reg.live_tickets
}

registry_flush :: proc(reg: ^Registry) {
	if reg == nil || reg.self != reg {
		return
	}
	pc.cache_flush(reg.cache, reg.sink.state, reg.sink.drop)
}

// Reserve first, publish second: a failure leaves the registry unchanged.
registry_subscribe :: proc(reg: ^Registry, r: ^Reader) -> (tok: Token, err: Error) {
	if reg == nil || reg.self != reg || r == nil {
		return {}, .Bad_Input
	}
	if reg.next_id == max(u64) {
		return {}, .Overflow
	}
	// Reserve sizes are signed ints. Do not wrap the requested capacity before
	// either allocation, even if a corrupted or exhausted registry reaches it.
	if len(reg.subs) == max(int) {
		return {}, .Overflow
	}
	want := len(reg.subs) + 1
	if reserve(&reg.subs, want) != .None || reserve(&reg.snapshot, want) != .None {
		return {}, .Allocation
	}
	reg.next_id += 1
	tok = Token {
		id = reg.next_id,
	}
	append(&reg.subs, Sub{token = tok, reader = r})
	return tok, .None
}

// Same reservation discipline as registry_subscribe, for a mailbox subscriber. The mailbox
// must keep a stable address until it is unsubscribed.
registry_subscribe_mailbox :: proc(reg: ^Registry, m: ^Mailbox) -> (tok: Token, err: Error) {
	if reg == nil || reg.self != reg || m == nil {
		return {}, .Bad_Input
	}
	if reg.next_id == max(u64) {
		return {}, .Overflow
	}
	if len(reg.subs) == max(int) {
		return {}, .Overflow
	}
	want := len(reg.subs) + 1
	if reserve(&reg.subs, want) != .None || reserve(&reg.snapshot, want) != .None ||
		reserve(&reg.catalog_waiters, want) != .None {
		return {}, .Allocation
	}
	reg.next_id += 1
	tok = Token {
		id = reg.next_id,
	}
	append(&reg.subs, Sub{token = tok, mailbox = m})
	return tok, .None
}

// The release path for a consumer that no Reader owns: releases only that consumer, counts it
// once without draining the shared drop queue. It never touches any other consumer.
registry_release_consumer :: proc(reg: ^Registry, id: pc.Consumer_Id) {
	if reg == nil || reg.self != reg {
		return
	}
	// This entry point is for non-reader owners. A live reader retains its
	// consumer even when its notification subscription has been removed.
	for r := reg.readers; r != nil; r = r.live_next {
		if r.has_consumer && r.consumer == id {
			return
		}
	}
	// The cache treats an unknown or already released ID as a no-op. Keep
	// registry accounting consistent with that idempotent release contract.
	before := pc.consumer_count(pc.cache_core(reg.cache))
	pc.cache_release_consumer(reg.cache, id)
	if pc.consumer_count(pc.cache_core(reg.cache)) >= before {
		// An unknown ID is a no-op, including for the shared drop queue.
		// Flushing here could retire resources produced by a different consumer.
		return
	}
	reg.consumer_releases += 1
	// Releasing one consumer must not drain the registry's shared drop queue.
	// The host can flush it independently or dispose it at cache shutdown.
}

// Idempotent. Suppresses later notifications; it never touches the cache consumer.
registry_unsubscribe :: proc(reg: ^Registry, tok: Token) -> bool {
	if reg == nil || reg.self != reg {
		return false
	}
	for s, i in reg.subs {
		if s.token == tok && tok.id != 0 {
			registry_catalog_withdraw(reg, s.mailbox)
			if s.mailbox != nil && len(s.mailbox.protected_keys) > 0 {
				registry_pressure_reduced(reg)
			}
			ordered_remove(&reg.subs, i)
			return true
		}
	}
	return false
}

registry_subscribed :: proc(reg: ^Registry, tok: Token) -> bool {
	if reg == nil || reg.self != reg {
		return false
	}
	for s in reg.subs {
		if s.token == tok && tok.id != 0 {
			return true
		}
	}
	return false
}

// Deliver one progress notification to the subscription. A stale token is dropped.
registry_deliver :: proc(reg: ^Registry, tok: Token) -> bool {
	if reg == nil || reg.self != reg {
		return false
	}
	for s in reg.subs {
		if s.token == tok && tok.id != 0 {
			if s.reader != nil {
				reader_notify(s.reader)
			} else if s.mailbox != nil {
				s.mailbox.notifications += 1
				s.mailbox.dirty = true
			}
			reg.deliveries += 1
			return true
		}
	}
	reg.stale_deliveries += 1
	return false
}

// Poll the cache once and notify every subscriber that was live before the poll, also when
// the poll reports an error. Notification is skipped only when nothing was processed.
registry_poll :: proc(reg: ^Registry) -> (processed: int, res: page.Resource_Error) {
	// A copy shares the cache and backing slices but does not own their
	// completion queue. Reject it before touching either one.
	if reg == nil || reg.self != reg {
		return 0, .Overflow
	}
	ensure(!reg.polling, "reentrant registry poll")
	reg.polling = true
	defer reg.polling = false
	clear(&reg.snapshot)
	for s in reg.subs {
		// Capacity was reserved by registry_subscribe.
		append(&reg.snapshot, s.token)
	}
	core := pc.cache_core(reg.cache)
	key := reg.catalog_launch_key
	pending := false
	if reg.catalog_launch_generation != 0 {
		before := pc.inspect(core, key)
		pending = before.lookup == .Pending && before.generation == reg.catalog_launch_generation
		if !pending {reg.catalog_launch_generation = 0}
	}
	processed, res = pc.cache_poll(reg.cache)
	reg.polls += 1
	reg.processed_total += processed
	if processed > 0 {
		// Record the outcome before any release can erase the global deferral.
		// A processed slot alone says nothing about this specific generation.
		if pending {
			state := pc.inspect(core, key).lookup
			if state != .Pending {reg.catalog_launch_generation = 0}
			if state == .Deferred || (state == .Missing && pc.demanded(core, key)) {
				for sub in reg.subs {
					m := sub.mailbox
					if m == nil || len(m.refused) == 0 {continue}
					for wanted in m.protected_keys {
						if wanted == key {
							m.refused[int(key.page) % len(m.refused)] = true
							m.has_refusals = true
							break
						}
					}
				}
			}
		}
		// Processing any one completion frees one physical queue slot. It does
		// not imply that the catalog generation itself completed successfully.
		reg.catalog_credit_busy = false
		reg.catalog_credit_source = 0
		for tok in reg.snapshot {
			registry_deliver(reg, tok)
		}
	}
	return
}

// Cache-pressure protection (design.md "Protecting residents under pressure", step 3).
// A catalog can protect only demand owned by this registry. Refuse a
// foreign consumer even when it shares an already bound source.
registry_owns_consumers :: proc(reg: ^Registry) -> bool {
	if reg == nil || reg.self != reg {
		return false
	}
	consumers := pc.consumer_count(pc.cache_core(reg.cache))
	count := 0
	for binding in reg.bindings {
		// Fail closed if the binding count is corrupt or cannot match the
		// cache. Checking before addition also avoids signed overflow.
		if binding.refs <= 0 || binding.refs > consumers - count {
			return false
		}
		count += binding.refs
	}
	return count == consumers
}

// Dropping the last deferred catalog key may make the cache schedulable
// without a further completion. Preserve deferrals still owned by peers.
registry_catalog_drop_demand :: proc(reg: ^Registry, consumer: pc.Consumer_Id) {
	core := pc.cache_core(reg.cache)
	blocked := pc.deferred_count(core) > 0
	pc.withdraw_demand(core, consumer)
	if blocked && pc.deferred_count(core) == 0 {wake_reconciled(reg)}
}

// An unsubscribed mailbox cannot remain in the queue. Layout changes and
// hiding also relinquish the old window's turn, without counting a poll.
registry_catalog_withdraw :: proc(reg: ^Registry, m: ^Mailbox) {
	if reg == nil || reg.self != reg || m == nil {return}
	for waiter, i in reg.catalog_waiters {
		if waiter != m {continue}
		ordered_remove(&reg.catalog_waiters, i)
		if i == 0 && len(reg.catalog_waiters) > 0 {
			reg.catalog_waiters[0].dirty = true
		}
		return
	}
}

// Each catalog spans at most len(refused) successive page IDs. Their
// remainders are unique, independent of visible-first scheduling order.
catalog_refused :: proc(m: ^Mailbox, key: pc.Cache_Key) -> bool {
	return m.has_refusals && len(m.refused) != 0 && m.refused[int(key.page) % len(m.refused)]
}

// Progress and redraw never reset a refusal. Only removal of protected
// demand can free space for a previously rejected image.
registry_pressure_reduced :: proc(reg: ^Registry) {
	for sub in reg.subs {
		m := sub.mailbox
		if m == nil || !m.has_refusals {continue}
		for &flag in m.refused {flag = false}
		m.has_refusals = false
		m.dirty = true
	}
}

registry_window_change :: proc(reg: ^Registry, old, fresh: []pc.Cache_Key) -> bool {
	if len(old) > len(fresh) {
		registry_pressure_reduced(reg)
		return true
	}
	// The common path has no failed pages. Avoid a set comparison for a
	// reordered viewport unless a retry is actually being suppressed.
	checked := false
	for key, i in old {
		if fresh[i] == key {continue}
		if !checked {
			for sub in reg.subs {
				if sub.mailbox != nil && sub.mailbox.has_refusals {checked = true; break}
			}
			if !checked {return true}
		}
		found := false
		for next in fresh {
			if next == key {found = true; break}
		}
		if !found {
			registry_pressure_reduced(reg)
			return true
		}
	}
	return len(old) != len(fresh)
}

@(private)
catalog_missing :: proc(reg: ^Registry, m: ^Mailbox) -> bool {
	core := pc.cache_core(reg.cache)
	for key in m.protected_keys {
		if !catalog_refused(m, key) && pc.inspect(core, key).lookup == .Missing {return true}
	}
	return false
}

// Called after frame acquisition. A busy registry only records interest.
// At quiescence, drop obsolete requests (a peer may have filled the window)
// and grant exactly the head. Repeated prepares never move a waiter forward.
registry_catalog_turn :: proc(reg: ^Registry, tok: Token, available: bool) -> bool {
	if reg == nil || reg.self != reg || tok.id == 0 {return false}
	// Repeated redraws by the current owner must not reserve the next
	// dispatch before peers have had a chance to publish their windows.
	if reg.catalog_credit_busy && reg.catalog_credit_owner == tok {return false}
	m: ^Mailbox
	for sub in reg.subs {
		if sub.token == tok {m = sub.mailbox; break}
	}
	if m == nil {return false}
	if !catalog_missing(reg, m) {
		registry_catalog_withdraw(reg, m)
		return false
	}
	queued := false
	for waiter in reg.catalog_waiters {
		if waiter == m {queued = true; break}
	}
	if !queued {append(&reg.catalog_waiters, m)}
	if !available {return false}
	for len(reg.catalog_waiters) > 0 {
		head := reg.catalog_waiters[0]
		if head == m {return true}
		if catalog_missing(reg, head) {
			head.dirty = true
			return false
		}
		ordered_remove(&reg.catalog_waiters, 0)
	}
	return false
}

// The caller must have passed registry_catalog_quiescent on the owner thread.
registry_catalog_charge :: proc(reg: ^Registry, source_id: u64, tok: Token = {}) -> bool {
	if !registry_catalog_quiescent(reg) {return false}
	// Keep the turn through fallible demand staging. An allocation failure
	// relinquishes it via withdrawal and wakes the next eligible window.
	if len(reg.catalog_waiters) > 0 {
		owner := false
		for sub in reg.subs {
			if sub.token == tok && sub.mailbox == reg.catalog_waiters[0] {owner = true; break}
		}
		if !owner {return false}
		ordered_remove(&reg.catalog_waiters, 0)
	} else if tok.id != 0 {return false}
	reg.catalog_credit_owner = tok
	reg.catalog_credit_busy = true
	reg.catalog_credit_source = source_id
	return true
}

// cache_request returns an error only before publishing tasks to the worker;
// it fails any jobs it created on those paths. The owner may repay the
// reservation after that specific failure, while still on the owner thread.
registry_catalog_request_failed :: proc(reg: ^Registry, source_id: u64) {
	if reg == nil || reg.self != reg {return}
	if reg.catalog_credit_busy && reg.catalog_credit_source == source_id {
		reg.catalog_credit_busy = false
		reg.catalog_credit_source = 0
		// No worker result will arrive to wake catalogs blocked on this credit.
		// Notify them now that the failed reservation has been repaid.
		wake_reconciled(reg)
	}
}

// Record the physical generation in registry-owned storage: the initiating
// catalog can close while another consumer still demands the same work.
registry_catalog_launched :: proc(reg: ^Registry, key: pc.Cache_Key, generation: u64) {
	if reg == nil || reg.self != reg || !reg.catalog_credit_busy ||
		reg.catalog_credit_source != key.source_id || generation == 0 {return}
	reg.catalog_launch_key = key
	reg.catalog_launch_generation = generation
}

// Cache requests can fail after changing the published demand. Wait for
// every owner to publish successfully or release before dispatching again.
registry_demands_known :: proc(reg: ^Registry) -> bool {
	// A copied or uninitialized registry cannot establish that all live
	// consumer demands are known. Fail closed before traversing its readers.
	if reg == nil || reg.self != reg {
		return false
	}
	for r := reg.readers; r != nil; r = r.live_next {
		if r.demand_uncertain { return false }
	}
	return true
}

// A catalog request schedules the entire cache union. Do not issue one while
// a reader has unsatisfied demand: only that reader may retry its missing work.
// Reader lifetime tracking is independent of subscription lifetime.
registry_catalog_quiescent :: proc(reg: ^Registry) -> bool {
	// A quiet queue is not sufficient if an untracked consumer can own
	// demand that the registry cannot inspect or protect.
	if !registry_owns_consumers(reg) || !registry_demands_known(reg) || reg.catalog_credit_busy {
		return false
	}
	core := pc.cache_core(reg.cache)
	if pc.job_count(core) != 0 || pc.deferred_count(core) != 0 {
		return false
	}
	for r := reg.readers; r != nil; r = r.live_next {
		if !r.visible {continue}
		for key in r.demand {
			if pc.inspect(core, key).lookup == .Missing {return false}
		}
	}
	return true
}

@(private)
wake_reconciled :: proc(reg: ^Registry) {
	if !registry_demands_known(reg) { return }
	for sub in reg.subs {
		if sub.mailbox != nil && sub.mailbox.waiting_for_readers {
			sub.mailbox.waiting_for_readers = false
			sub.mailbox.dirty = true
		}
	}
}

// Protect staged reader or catalog residents against currently pending catalog jobs.
// Quiescence before dispatch guarantees at most one pending catalog generation.
// Its lifetime is independent of the mailbox and the physical credit. Owner thread only.
registry_protect_incoming :: proc(reg: ^Registry, keys: []pc.Cache_Key) -> page.Resource_Error {
	if reg == nil || reg.self != reg {return .Overflow}
	if len(keys) == 0 {return .None}
	core := pc.cache_core(reg.cache)
	through := reg.catalog_launch_generation
	if through == 0 {return .None}
	launch := pc.inspect(core, reg.catalog_launch_key)
	if launch.lookup != .Pending || launch.generation != through {return .None}
	for key in keys {
		ob := pc.inspect(core, key)
		if ob.lookup != .Ready || ob.age > through {continue}
		look, lease, res := pc.cache_get(reg.cache, key)
		pc.image_release(&lease)
		if res != .None {return res}
		// Do not publish unprotected demand if the resident disappeared.
		if look != .Ready {return .Overflow}
	}
	return .None
}

// Refreshes the recency of every Ready key a live, visible reader currently demands,
// using only the public cache API (cache_get plus an immediate lease release). Called by a
// catalog right after it published demand: the refreshed ages exceed the generation of every
// job already in flight, so pick_victim(before=generation) skips those pages and a catalog
// job cannot evict a live reader's resident page. Non-Ready keys are untouched. Returns the
// number of keys refreshed; stops at the first lookup error and returns it (the caller must
// then withdraw its demand).
registry_protect_readers :: proc(reg: ^Registry) -> (touched: int, res: page.Resource_Error) {
	return registry_protect_readers_through(reg, max(u64))
}

// Protect only reader residents old enough to be victims of a job at generation
// `through`. Newer residents already survive that job and must retain their LRU age.
registry_protect_readers_through :: proc(reg: ^Registry, through: u64) -> (touched: int, res: page.Resource_Error) {
	if reg == nil || reg.self != reg {
		// A foreign registry cannot establish protection. Report failure so a
		// caller cannot mistake an untouched cache for protected demand.
		return 0, .Overflow
	}
	core := pc.cache_core(reg.cache)
	for r := reg.readers; r != nil; r = r.live_next {
		if !r.visible {
			continue
		}
		for key in r.demand {
			ob := pc.inspect(core, key)
			if ob.lookup != .Ready || ob.age > through {
				continue
			}
			look, lease, gres := pc.cache_get(reg.cache, key)
			pc.image_release(&lease)
			if gres != .None {
				return touched, gres
			}
			if look != .Ready {return touched, .Overflow}
			touched += 1
		}
	}
	// Catalogs retain their logical windows separately from physical demand.
	// Protect resident keys in those windows as well as reader demand, so a
	// new catalog completion cannot evict a peer's displayed thumbnail.
	for sub in reg.subs {
		if sub.mailbox == nil {continue}
		for key in sub.mailbox.protected_keys {
			ob := pc.inspect(core, key)
			if ob.lookup != .Ready || ob.age > through {continue}
			look, lease, gres := pc.cache_get(reg.cache, key)
			pc.image_release(&lease)
			if gres != .None {return touched, gres}
			if look != .Ready {return touched, .Overflow}
			touched += 1
		}
	}
	return touched, .None
}
