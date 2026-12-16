#+build darwin
#+test
package video_source

import "core:sync"
import "core:testing"
import d "decisions"

// These checks run beside the bridge only in the isolated feature test tree.
@(test)
region_guard_ownership_and_reentry :: proc(t: ^testing.T) {
	testing.expect_value(t, guard(nil), .Owner)
	b: Bridge
	testing.expect_value(t, guard(&b), .Closed)
	b.self = &b
	b.thread = int(sync.current_thread_id())
	testing.expect_value(t, guard(&b), .Ok)
	other := b
	testing.expect_value(t, guard(&other), .Owner)
	b.busy = true
	testing.expect_value(t, guard(&b), .Busy)
	b.busy = false
	b.thread = -1
	testing.expect_value(t, guard(&b), .Owner)
}

// Exercise the bridge's receipt translation and public rejection paths without
// manufacturing a live pixel-buffer ticket. Rejections must leave both debts
// and the bound sibling untouched.
@(test)
region_receipt_rejection_preserves_sibling :: proc(t: ^testing.T) {
	b: Bridge
	b.self = &b
	b.thread = int(sync.current_thread_id())
	b.owner, b.capacity, b.used = 19, 2, 2
	r: Receipt
	r.ticket = {owner = 19, generation = 7, slot = 0}
	r.stamp.session_id = 11
	r.stamp.id.binding_gen = 12
	r.stamp.id.request_gen = 13
	r.stamp.sequence, r.stamp.slot = 14, 15
	r.route = .Native_Direct
	b.slots[0] = d.import_effect(7, stamp_key(r.stamp), u8(r.route), true)
	b.slots[1] = {generation = 8, phase = .Bound, stamp = stamp_key(r.stamp), route = u8(r.route)}
	before := b.slots
	testing.expect_value(t, gate(&b, r, .Discard), .Ok)
	testing.expect_value(t, gate(&b, r, .Poll), .Phase)
	testing.expect_value(t, discarded(&b, Receipt{}), .Owner)
	wrong := r
	wrong.ticket.generation += 1
	testing.expect_value(t, discarded(&b, wrong), .Stale)
	wrong = r
	wrong.stamp.id.request_gen += 1
	testing.expect_value(t, discarded(&b, wrong), .Stale)
	wrong = r
	wrong.route = .Software_Copy
	testing.expect_value(t, discarded(&b, wrong), .Stale)
	status, published := poll(&b, r)
	testing.expect_value(t, status, .Phase)
	testing.expect_value(t, published, false)
	testing.expect_value(t, b.used, 2)
	testing.expect_value(t, b.slots, before)
	testing.expect_value(t, b.busy, false)
}
