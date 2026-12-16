#+build darwin
#+test
package video_pass_editor

import "core:testing"
import NS "core:sys/darwin/Foundation"
import vp "../"
import re "../../rich_editor"
import rp "../../rich_paint"
import ty "../../typography"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import pb "../../../vendor/gekko/pixel_buffer"
import rf "../../../tests/render_frame"

@(test)
editor_generation_and_damage :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	r := gt.renderer(&fixture)
	tp: text.Painter
	if !testing.expect_value(t, text.painter_init(&tp, r), .None) {return}
	defer text.painter_destroy(&tp)
	p: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&p, r, &tp, context.allocator), .None) {return}
	defer testing.expect_value(t, rp.painter_destroy(&p), .None)
	font, status := ty.named_font("Helvetica")
	if !testing.expect_value(t, status, .Ok) {return}
	style := re.Style{font={size=16, weight=400, line_height=20, family=font},
	                  font_key=1, wrap=true, cursor=.Bar, foreground={0,0,0,1},
	                  caret={0,0,0,1}, composition={0.2,0.2,0.9,1}}
	panel: re.Panel
	if !testing.expect_value(t, re.init(&panel, "日本語と video", nil, style), .None) {return}
	defer testing.expect_value(t, re.destroy(&panel), .None)
	view := re.Viewport{bounds={0,0,160,40}, clip={0,0,160,40},
	                    metrics={width=160,height=40,scale=2,pixel_w=320,pixel_h=80,revision=1}}
	if !testing.expect_value(t, re.configure(&panel, view, style).err, .None) {return}
	if !testing.expect_value(t, re.layout(&panel), .None) {return}
	g := re.state(&panel).generation
	c: vp.Composer
	testing.expect_value(t, vp.init(&c, &p, r, &panel, 42), .Ok)
	defer testing.expect_value(t, vp.close(&c), .Ok)
	tr: rf.Frame
	if !testing.expect_value(t, rf.begin(&tr, &fixture, {320,80}), .Ok) {return}
	defer rf.release(&tr)
	opt := pb.Pass_Options{pixels=tr.size, parent={4,0,250,80}, load=.Clear, clear={1,1,1,1}}
	stale := encode(&c, &panel, tr.cmd, tr.pass, {160,40}, opt, g+1, {})
	testing.expect(t, !stale.accepted && stale.painter == .Stale)
	testing.expect(t, panel.busy == 0)
	res := encode(&c, &panel, tr.cmd, tr.pass, {160,40}, opt, g, {})
	if !testing.expect_value(t, res.status, .Ok) {return}
	testing.expect(t, panel.busy == 0 && res.damage == g && re.state(&panel).dirty)
	auth := binding(&panel, 42, g, {})
	testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
	testing.expect_value(t, vp.authorize_commit(&c, res.key, tr.cmd, tr.target, auth), .Ok)
	testing.expect_value(t, rf.finish(&tr), .Ok)
	done := vp.report_terminal(&c, res.key, res.command, true, auth)
	testing.expect(t, done.publish && done.retired)
	testing.expect_value(t, re.frame_finished(&panel, done.damage, done.publish), .None)
	testing.expect(t, !re.state(&panel).dirty)
	bytes, read := gt.take_bgra(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, read, .Ok) {return}
	inside, outside := 0, 0
	for i := 0; i < len(bytes); i += 4 {
		if bytes[i] == 255 {continue}
		x := i/4 % 320
		if x >= 4 && x < 250 {inside += 1} else {outside += 1}
	}
	testing.expect(t, inside > 0 && outside == 0)
}
