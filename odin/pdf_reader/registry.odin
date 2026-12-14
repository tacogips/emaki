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

@(private)
Sub :: struct {
	token:  Token,
	reader: ^Reader,
}

// Stable address required (readers keep a pointer). One per cache.
Registry :: struct {
	self:              ^Registry,
	allocator:         runtime.Allocator,
	cache:             ^pc.Page_Bitmap_Cache,
	sink:              Drop_Sink,
	subs:              [dynamic]Sub,
	snapshot:          [dynamic]Token, // capacity reserved by subscribe
	inflight:          [dynamic]^Ticket, // submitted, not yet retired
	next_id:           u64,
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
	reg^ = {}
	reg.self = reg
	reg.allocator = allocator
	reg.cache = cache
	reg.sink = sink
	reg.subs = make([dynamic]Sub, 0, 0, allocator)
	reg.snapshot = make([dynamic]Token, 0, 0, allocator)
	reg.inflight = make([dynamic]^Ticket, 0, 0, allocator)
	return .None
}

// Frees the registry storage. Every reader must be released and every submitted ticket
// retired first (`registry_pending` is zero); the cache is shut down by its owner afterwards.
registry_destroy :: proc(reg: ^Registry) {
	if reg == nil || reg.self != reg {
		return
	}
	delete(reg.subs)
	delete(reg.snapshot)
	delete(reg.inflight)
	reg^ = {}
}

// Live subscriptions, submitted tickets and unsubmitted tickets.
registry_pending :: proc(reg: ^Registry) -> (subs, inflight, live_tickets: int) {
	return len(reg.subs), len(reg.inflight), reg.live_tickets
}

registry_flush :: proc(reg: ^Registry) {
	pc.cache_flush(reg.cache, reg.sink.state, reg.sink.drop)
}

// Reserve first, publish second: a failure leaves the registry unchanged.
registry_subscribe :: proc(reg: ^Registry, r: ^Reader) -> (tok: Token, err: Error) {
	if reg.next_id == max(u64) {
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

// Idempotent. Suppresses later notifications; it never touches the cache consumer.
registry_unsubscribe :: proc(reg: ^Registry, tok: Token) -> bool {
	for s, i in reg.subs {
		if s.token == tok && tok.id != 0 {
			ordered_remove(&reg.subs, i)
			return true
		}
	}
	return false
}

registry_subscribed :: proc(reg: ^Registry, tok: Token) -> bool {
	for s in reg.subs {
		if s.token == tok && tok.id != 0 {
			return true
		}
	}
	return false
}

// Deliver one progress notification to the subscription. A stale token is dropped.
registry_deliver :: proc(reg: ^Registry, tok: Token) -> bool {
	for s in reg.subs {
		if s.token == tok && tok.id != 0 {
			reader_notify(s.reader)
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
	ensure(!reg.polling, "reentrant registry poll")
	reg.polling = true
	defer reg.polling = false
	clear(&reg.snapshot)
	for s in reg.subs {
		// Capacity was reserved by registry_subscribe.
		append(&reg.snapshot, s.token)
	}
	processed, res = pc.cache_poll(reg.cache)
	reg.polls += 1
	reg.processed_total += processed
	if processed > 0 {
		for tok in reg.snapshot {
			registry_deliver(reg, tok)
		}
	}
	return
}
