#+build darwin
#+test
package video_pass

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import rp "../rich_paint"
import rf "../../vendor/gekko/gputest/frame"

Restore_Double :: struct {
	fail: bool,
	calls: int,
}

restore_media :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	d := (^Restore_Double)(user)
	d.calls += 1
	return !d.fail
}

restore_stage :: proc(user: rawptr, enc: ^gpu.Encoder, stage: Stage, req: rp.Media_Request, p: Placement) -> bool {
	d := (^Restore_Double)(user)
	d.calls += 1
	return !d.fail
}

// An empty parent makes set_clip refuse the restore after a valid initial clip, on a real
// offscreen encoder. A deferred assignment cannot change the status already returned.
@(test)
clip_restore_refusal_reaches_the_paint_status :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	tr: rf.Frame
	if !testing.expect_value(t, rf.begin(&tr, &fixture, {32, 16}), .Ok) {return}
	defer rf.release(&tr)
	enc, opened := gt.open(&tr.work, .Clear)
	if !testing.expect_value(t, opened, .Ok) {return}
	defer testing.expect_value(t, gt.end(&tr.work), .Ok)
	if !testing.expect(t, enc != nil) {return}

	whole := gpu.Pixel_Box{0, 0, 32, 16}
	inner := gpu.Pixel_Box{4, 4, 12, 12}
	Want :: struct {
		clip, parent: gpu.Pixel_Box,
		draw_fails: bool,
		calls: int,
		ok, input: bool,
		painter: rp.Error,
	}
	cases := []Want {
		{inner, whole, false, 1, true, false, .None},
		{inner, {}, false, 1, false, true, .Bad_Input},
		{inner, {}, true, 1, false, false, .Callback},
		{inner, whole, true, 1, false, false, .Callback},
		{{}, whole, false, 0, false, true, .Bad_Input},
		{{}, {}, false, 0, false, true, .Bad_Input},
	}
	for stage in ([]Stage{.Ordinary, .Matte}) {
		for c, i in cases {
			double := Restore_Double{fail = c.draw_fails}
			batch: Batch
			w := Walk{b = &batch, stage = stage, hooks = {user = &double, paint = restore_stage, media = {&double, restore_media}}}
			w.effective.clip_px = c.clip
			status := paint(nil, enc, tr.size, c.parent, &w)
			want: type_of(status) = .Ok
			if !c.ok {want = .Input if c.input else .Encoding}
			testing.expectf(t, status == want, "%v case %d: status %v, want %v", stage, i, status, want)
			testing.expectf(t, batch.painter == c.painter, "%v case %d: painter %v", stage, i, batch.painter)
			testing.expect_value(t, batch.failed, Stage.None if c.ok else stage)
			testing.expect_value(t, double.calls, c.calls)
		}
	}
}
