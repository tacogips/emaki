#+build darwin
#+test
package workspace_diagram

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import paths "../../../vendor/gekko/paths"
import text "../../../vendor/gekko/text"
import view "../../diagram_view"

render :: proc(t: ^testing.T, p: ^Pane, f: ^gt.Fixture, clip: gpu.Rect, scale: int) -> []u8 {
	size := [2]int{780*scale, 500*scale}
	target := paths.Target{logical={780,500}, pixels=size}
	if !testing.expect(t, prepare(p, {120,40,600,420}, clip, target)) {return nil}
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(f,&color,size,.Private), gt.Status.Ok) {return nil}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	k: gt.Command
	if !testing.expect_value(t, gt.begin(f,&k,&color,size), gt.Status.Ok) {return nil}
	sub: view.Submission
	defer view.view_submission_done(&p.view, sub)
	committed := false
	defer {
		if committed {
			testing.expect_value(t, gt.close(&k), gt.Status.Ok)
		} else {
			testing.expect_value(t, gt.discard(&k), gt.Status.Ok)
		}
	}
	enc, st := gt.open(&k,.Clear,{1,0,1,1})
	if !testing.expect_value(t, st, gt.Status.Ok) {return nil}
	err: view.Error
	sub, err = view.view_encode(&p.view, enc, target)
	if !testing.expect_value(t, err, view.Error.None) {return nil}
	if !testing.expect_value(t, gt.end(&k), gt.Status.Ok) {return nil}
	if !testing.expect_value(t, gt.stage_bgra(&k,size), gt.Status.Ok) {return nil}
	if !testing.expect_value(t, gt.commit(&k), gt.Status.Ok) {return nil}
	committed = true
	if !testing.expect_value(t, gt.wait(&k), gt.Status.Ok) {return nil}
	bytes, result := gt.take_bgra(&k)
	testing.expect_value(t, result, gt.Status.Ok)
	return bytes
}

@(test)
clip_preserves_neighbors :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	tp: text.Painter
	if !testing.expect(t, text.painter_init(&tp, gt.renderer(&f)) == .None) {return}
	defer text.painter_destroy(&tp)
	p: Pane
	defer destroy(&p)
	if !testing.expect(t, init(&p, BATCH, 5) && attach(&p,gt.renderer(&f),&tp)) {return}
	for scale in 1 ..= 2 {
		full := render(t,&p,&f,{120,40,600,420},scale)
		defer delete(full)
		part := render(t,&p,&f,{400,40,320,420},scale)
		defer delete(part)
		if !testing.expect(t, len(full) == 780*500*4*scale*scale && len(full) == len(part)) {return}
		left, right, wrong := 0,0,0
		for i in 0 ..< len(full)/4 {
			x,y := i % (780*scale) / scale, i / (780*scale) / scale
			inside := x >= 400 && x < 720 && y >= 40 && y < 460
			clear := [4]u8{255,0,255,255}
			ink := false
			for k in 0 ..< 4 {
				ink = ink || full[4*i+k] != clear[k]
				want := full[4*i+k] if inside else clear[k]
				if part[4*i+k] != want {wrong += 1}
			}
			if ink && inside {right += 1}
			if ink && x >= 120 && x < 400 {left += 1}
		}
		testing.expectf(t, left > 100 && right > 100 && wrong == 0, "scale=%d left=%d right=%d wrong=%d", scale,left,right,wrong)
	}
}
