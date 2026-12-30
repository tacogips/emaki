#+build darwin
#+test
package main

import "base:runtime"
import "core:os"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import codec "../../odin/rich_codec"
import rich "../../odin/rich"
import editor "../../odin/rich_editor"
import wv "../../odin/workspace_host/video"
import gt "../../vendor/gekko/gputest"
import rf "../../vendor/gekko/gputest/frame"
import gtext "../../vendor/gekko/text"

@(test)
example_paints_movie_without_editing :: proc(t: ^testing.T) {
	path := os.get_env("EMAKI_REST_MEDIA_MKV", context.temp_allocator)
	if path == "" {return} // Fixture supplied by verify:emaki-rest-media.
	NS.scoped_autoreleasepool()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	renderer := gt.renderer(&fixture)
	tp: gtext.Painter
	if !testing.expect_value(t, gtext.painter_init(&tp, renderer), .None) {return}
	defer gtext.painter_destroy(&tp)
	bar, alloc := new(Toolbar)
	if !testing.expect(t, alloc == nil && bar != nil) {return}
	defer free(bar)
	app := App{toolbar = bar}
	if !testing.expect(t, start(&app)) {return}
	p := &app.panel
	defer testing.expect_value(t, editor.destroy(p), .None)
	if !testing.expect_value(t, editor.edit(p, {kind = .Insert_Element, media = rich.Video{src = path}}).err, .None) {return}
	before, after: codec.Encoded
	defer codec.encoded_destroy(&before)
	defer codec.encoded_destroy(&after)
	if !testing.expect_value(t, editor.save_document(p, &before), .None) {return}
	vp := editor.Viewport{bounds = {10,20,600,440}, clip = {10,20,600,440}, focused = true,
		metrics = {width = 640, height = 480, pixel_w = 640, pixel_h = 480, scale = 1, revision = 1}}
	if !testing.expect_value(t, editor.configure(p, vp, p.style).err, .None) {return}
	if !testing.expect(t, wv.attach(&bar.movies, p, runtime.heap_allocator())) {return}
	defer testing.expect(t, wv.close_wait(&bar.movies))
	if !testing.expect_value(t, editor.layout(p), .None) {return}
	hook := chrome(bar).movies
	bar.movies.element = editor.state(p).content.elements[0].id
	box, found := wv.control_slot(&bar.movies)
	if !testing.expect(t, found && example_wait(t, &bar.movies)) {return}
	if !testing.expect(t, editor.dispatch(p, {kind = .Down, x = box.x+24, y = box.y+box.height-10}).redraw) {return}
	if !example_wait(t, &bar.movies) {return}
	if !testing.expect(t, hook.gate(hook.user, p, renderer, &tp)) {return}
	if !example_wait(t, &bar.movies) || !testing.expect(t, !hook.gate(hook.user, p, renderer, &tp)) {return}
	area, visible := wv.candidate(&bar.movies)
	if !testing.expect(t, visible) {return}
	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, &fixture, {640,480}), .Ok) {return}
	_, opened := gt.open(&frame.work, .Clear)
	if !testing.expect(t, opened == .Ok && gt.end(&frame.work) == .Ok) {rf.release(&frame); return}
	if !testing.expect(t, !hook.append(hook.user, renderer, frame.cmd, frame.target)) {
		rf.release(&frame)
		hook.retired(hook.user, false, false)
		return
	}
	done := rf.finish(&frame, true)
	if !frame.submitted {
		rf.release(&frame)
		hook.retired(hook.user, false, false)
		testing.expect_value(t, done, .Ok)
		return
	}
	defer rf.release(&frame)
	hook.retired(hook.user, true, done == .Ok)
	if !testing.expect(t, done == .Ok && bar.movies.counts.published == 1) {return}
	bytes, read := rf.take_rgba(&frame.work, context.temp_allocator)
	if !testing.expect_value(t, read, .Ok) {return}
	at := 4*(int((area.top+area.bottom)/2)*640 + int((area.left+area.right)/2))
	for value in bytes[at:at+3] {testing.expect(t, abs(int(value)-20) <= 16)}
	play := editor.dispatch(p, {kind = .Down, x = box.x+12, y = box.y+box.height-10})
	if !testing.expect(t, play.redraw && wv.working(&bar.movies)) {return}
	testing.expect_value(t, editor.save_document(p, &after), .None)
	testing.expect_value(t, codec.json(&after), codec.json(&before))
}

@(private)
example_wait :: proc(t: ^testing.T, m: ^wv.Mount) -> bool {
	start := time.tick_now()
	for time.tick_since(start) < 10*time.Second {
		_ = wv.service(m)
		if wv.failed(m) {return testing.expect(t, false, "movie failed")}
		if wv.idle(m) && !wv.working(m) {return true}
		time.sleep(time.Millisecond)
	}
	return testing.expect(t, false, "example video did not settle")
}
