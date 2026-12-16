#+build darwin
#+test
package video_source

import "core:sync"
import "core:testing"
import d "decisions"
import pb "../../vendor/gekko/pixel_buffer"
import gt "../../vendor/gekko/gputest"

foreign import region_cv "system:CoreVideo.framework"
@(default_calling_convention = "c")
foreign region_cv {
	CVPixelBufferCreate :: proc(a: rawptr, w, h: uint, format: u32, props: rawptr, out: ^rawptr) -> i32 ---
}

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

// A refused cancellation must leave the exact Ready key and sibling intact.
// This bookkeeping control uses no pool ticket; GPU tests must also exercise
// the seam with a real imported ticket and successful retry.
@(test)
region_cancel_refusal_preserves_receipts :: proc(t: ^testing.T) {
	b: Bridge
	b.self = &b
	b.thread = int(sync.current_thread_id())
	b.owner, b.capacity, b.used = 19, 2, 2
	r: Receipt
	r.ticket = {owner = 19, generation = 7, slot = 0}
	r.stamp.session_id = 11
	r.route = .Native_Direct
	b.slots[0] = d.import_effect(7, stamp_key(r.stamp), u8(r.route), true)
	b.slots[1] = {generation = 8, phase = .Bound, stamp = stamp_key(r.stamp), route = u8(r.route)}
	before := b.slots
	region_faults.cancel = 1
	defer region_faults = {}
	testing.expect_value(t, discarded(&b, r), .Phase)
	testing.expect_value(t, region_faults.cancel, 0)
	testing.expect_value(t, b.slots, before)
	testing.expect_value(t, b.used, 2)
	testing.expect_value(t, b.busy, false)
	testing.expect_value(t, gate(&b, r, .Discard), .Ok)
}

// Exercise refusal and retry against an actual pool-owned ticket. The private
// seam refuses before calling the pool, so retry must retire the same key
// without disturbing a second ticket already bound to a real command.
@(test)
region_real_ticket_cancel_retry :: proc(t: ^testing.T) {
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), gt.Status.Ok) {return}
	defer gt.destroy(&f)
	b: Bridge
	if !testing.expect_value(t, pb.init(&b.pool, gt.renderer(&f), 2), pb.Status.Ok) {return}
	defer pb.destroy(&b.pool)
	source: rawptr
	if !testing.expect_value(t, CVPixelBufferCreate(nil, 2, 2, 0x42475241, nil, &source), i32(0)) {return}
	defer CFRelease(source)
	img, st := pb.acquire(&b.pool, pb.Buffer(source), .Allow_Copy)
	if !testing.expect_value(t, st, pb.Status.Ok) {return}
	sibling, sibling_st := pb.acquire(&b.pool, pb.Buffer(source), .Allow_Copy)
	if !testing.expect_value(t, sibling_st, pb.Status.Ok) {
		pb.cancel(&b.pool, img.ticket)
		return
	}
	b.self = &b
	b.thread = int(sync.current_thread_id())
	b.owner, b.capacity, b.used = img.ticket.owner, 2, 2
	add(&counts.tickets_live)
	add(&counts.tickets_live)
	r := Receipt{ticket = img.ticket, route = .Software_Copy}
	s := Receipt{ticket = sibling.ticket, route = .Software_Copy}
	b.slots[img.ticket.slot] = d.import_effect(img.ticket.generation, stamp_key(r.stamp), u8(r.route), true)
	b.slots[sibling.ticket.slot] = d.import_effect(sibling.ticket.generation, stamp_key(s.stamp), u8(s.route), true)
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&f, &color, {2, 2}, .Shared), gt.Status.Ok) {
		discarded(&b, r)
		discarded(&b, s)
		return
	}
	defer gt.release_color(&color)
	command: gt.Command
	if !testing.expect_value(t, gt.begin(&f, &command, &color, {2, 2}), gt.Status.Ok) {
		discarded(&b, r)
		discarded(&b, s)
		return
	}
	region := pb.Region{{0, 0, 2, 2}, {0, 0, 2, 2}, .Identity}
	draw_status, encoded := pb.draw_region(&b.pool, sibling.ticket, gt.renderer(&f), gt.handle(&command), gt.target(&color), .Straight, region)
	if !testing.expect(t, draw_status == .Ok && encoded) {
		gt.discard(&command)
		discarded(&b, r)
		discarded(&b, s)
		return
	}
	b.slots[sibling.ticket.slot].phase = .Bound
	before := b.slots
	region_faults.cancel = 1
	defer region_faults = {}
	testing.expect_value(t, discarded(&b, r), .Phase)
	testing.expect_value(t, b.slots, before)
	testing.expect_value(t, b.used, 2)
	testing.expect_value(t, b.busy, false)
	testing.expect_value(t, discarded(&b, r), .Ok)
	testing.expect_value(t, b.used, 1)
	testing.expect_value(t, b.slots[sibling.ticket.slot], before[sibling.ticket.slot])
	testing.expect_value(t, discarded(&b, r), .Duplicate)
	testing.expect_value(t, pb.cancel(&b.pool, img.ticket), pb.Status.Duplicate)
	testing.expect_value(t, gate(&b, s, .Discard), .Ok)
	testing.expect_value(t, gt.discard(&command), gt.Status.Ok)
	testing.expect_value(t, discarded(&b, s), .Ok)
	testing.expect_value(t, b.used, 0)
	testing.expect_value(t, b.busy, false)
}
