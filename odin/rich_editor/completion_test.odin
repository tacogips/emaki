#+build darwin
#+test
package rich_editor

import "base:intrinsics"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import gm "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"

// Two distinct Metal commands invoke the same block. Only the registered
// command may discharge the pending obligation, even when the first callback
// already reports successful execution.
@(test)
test_command_bound_completion :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	colors: [2]gt.Color
	work: [2]gt.Command
	doc: Fixture
	if !fixture_init(t, &doc, "第一章", 1, false) {return}
	defer fixture_destroy(t, &doc)
	doc.p.dirty = true
	doc.p.acked = 0
	h := Host{panel = &doc.p}
	idx, reserved := frames_reserve(&h.frames)
	if !testing.expect(t, reserved && frames_encoded(&h.frames, idx, 1, doc.p.generation)) {return}
	slot := &h.slots[idx]
	slot.gen, slot.inc, slot.seq = doc.p.generation, h.frames.slots[idx].inc, 1
	blk := NS.Block_createLocalWithParam(slot, slot_complete)
	if !testing.expect(t, blk != nil) {return}
	defer blk->release()
	defer {
		for &k, i in work {
			if gt.handle(&k) != nil {gt.discard(&k)}
			testing.expect_value(t, gt.close(&k), gt.Status.Ok)
			testing.expect_value(t, gt.release_color(&colors[i]), gt.Status.Ok)
		}
	}
	for &k, i in work {
		if !testing.expect_value(t, gt.make_color(&f, &colors[i], {4,4}, .Private), gt.Status.Ok) {return}
		if !testing.expect_value(t, gt.begin(&f, &k, &colors[i], {4,4}), gt.Status.Ok) {return}
		_, st := gt.open(&k, .Clear, {0,0,1,1})
		if !testing.expect_value(t, st, gt.Status.Ok) {return}
		testing.expect_value(t, gt.end(&k), gt.Status.Ok)
	}
	expected := gt.handle(&work[1])
	testing.expect(t, expected != nil && expected != gt.handle(&work[0]))
	arm_completion(slot, expected)
	for &k, i in work {
		testing.expect(t, gm.on_complete(gt.handle(&k), blk))
		if !testing.expect_value(t, gt.commit(&k), gt.Status.Ok) {return}
		if !testing.expect_value(t, gt.wait(&k), gt.Status.Ok) {return}
		testing.expect_value(t, intrinsics.atomic_load_explicit(&slot.state, .Acquire), SLOT_PENDING if i == 0 else SLOT_OK)
		drain_slots(&h)
		if i == 0 {
			testing.expect(t, doc.p.dirty && doc.p.acked == 0 && frames_outstanding(&h.frames) == 1)
		} else {
			testing.expect(t, !doc.p.dirty && doc.p.acked == doc.p.generation && frames_drained(&h.frames))
		}
	}
	testing.expect(t, intrinsics.atomic_load_explicit(&slot.pending, .Acquire) == nil)
	// Keep the command alive until close. Redelivery cannot reopen a free slot.
	slot_complete(slot, expected)
	testing.expect_value(t, intrinsics.atomic_load_explicit(&slot.state, .Acquire), SLOT_FREE)
	testing.expect(t, h.frames.released == 1 && !h.failed)
}
