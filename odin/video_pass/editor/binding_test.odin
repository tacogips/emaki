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
	glyph_load_exterior(t, &fixture, &p, &panel, &c)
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

// Use an ordinary rich_paint frame as the glyph oracle. The composited frame
// must preserve the exact sentinel bytes outside the clipped load operation.
glyph_load_exterior :: proc(t: ^testing.T, fixture: ^gt.Fixture, p: ^rp.Painter, panel: ^re.Panel, c: ^vp.Composer) {
	g := re.state(panel).generation
	size := [2]int{320,80}
	parent := [4]int{24, 6, 112, 31}
	images: [2][]u8
	for trial in 0 ..< 2 {
		color: gt.Color
		if !testing.expect_value(t, gt.make_color(fixture, &color, size, .Shared), .Ok) {return}
		defer testing.expect_value(t, gt.release_color(&color), .Ok)
		if !testing.expect_value(t, gt.clear_sync(fixture, &color, size, {1,0,1,1}), .Ok) {return}
		k: gt.Command
		if !testing.expect_value(t, gt.begin(fixture, &k, &color, size), .Ok) {return}
		pass, st := gt.pass(&k, .Load)
		if !testing.expect_value(t, st, .Ok) {return}
		cmd, target := gt.handle(&k), gt.target(&color)
		if trial == 0 {
			frame, e := rp.begin_frame(p, cmd, pass, target, {160,40})
			if !testing.expect_value(t, e, .None) {return}
			handle, err := re.prepare(panel, p, frame, {})
			if !testing.expect_value(t, err, .None) {return}
			enc, opened := gt.open(&k, .Load)
			if !testing.expect_value(t, opened, .Ok) {return}
			testing.expect_value(t, rp.encode_panel(p, handle, enc), .None)
			testing.expect_value(t, gt.end(&k), .Ok)
			testing.expect_value(t, gt.stage_bgra(&k, size), .Ok)
			testing.expect_value(t, gt.commit(&k), .Ok)
			token, transferred := rp.submit(p, frame)
			testing.expect_value(t, transferred, .None)
			testing.expect_value(t, gt.wait(&k), .Ok)
			testing.expect_value(t, rp.complete(p, token), .None)
		} else {
			opt := pb.Pass_Options{pixels=size, parent={parent[0],parent[1],parent[2],parent[3]}, load=.Load}
			res := encode(c, panel, cmd, pass, {160,40}, opt, g, {})
			if !testing.expect_value(t, res.status, .Ok) {return}
			auth := binding(panel, 42, g, {})
			testing.expect_value(t, gt.stage_bgra(&k, size), .Ok)
			testing.expect_value(t, vp.authorize_commit(c, res.key, cmd, target, auth), .Ok)
			testing.expect_value(t, gt.commit(&k), .Ok)
			testing.expect_value(t, vp.report_submission(c, res.key, res.command), .Ok)
			testing.expect_value(t, gt.wait(&k), .Ok)
			done := vp.report_terminal(c, res.key, res.command, true, auth)
			testing.expect(t, done.publish && done.retired)
		}
		bytes, read := gt.take_bgra(&k, context.temp_allocator)
		testing.expect_value(t, gt.close(&k), .Ok)
		if !testing.expect_value(t, read, .Ok) || !testing.expect_value(t, len(bytes), 320*80*4) {return}
		images[trial] = bytes
	}
	sentinel := [4]u8{255,0,255,255}
	inside, outside, mismatches := 0, 0, 0
	for byte, i in images[0] {
		x, y := (i/4)%320, i/(4*320)
		visible := x >= parent[0] && y >= parent[1] && x < parent[2] && y < parent[3]
		want := byte if visible else sentinel[i%4]
		if images[1][i] != want {mismatches += 1}
		if byte != sentinel[i%4] {
			if visible {inside += 1} else {outside += 1}
		}
	}
	testing.expect(t, inside > 0 && outside > 0)
	testing.expectf(t, mismatches == 0, "glyph_load_exterior mismatched bytes %d", mismatches)
}
