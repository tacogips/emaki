#+test
#+build darwin
package main

// An offscreen workspace that stays up across frames for interaction tests.

import "core:testing"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import sc "emaki:sprite_cache"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

STAGE_WIDTH :: 980
STAGE_HEIGHT :: 640
STAGE_FRAMES :: 90

Stage :: struct {
	ws:  host.Workspace,
	f:   gt.Fixture,
	app: ^sw.App,
	m:   win.Metrics,
	now: u64,
	seq: u32,
}

// The caller owns the autorelease pool. A failed open fails the test.
stage_open :: proc(t: ^testing.T, specs: []host.Pane_Spec, scale: int, cfg: host.Config = {}, min_pane_width: u64 = 0) -> (s: ^Stage, ok: bool) {
	s = new(Stage)
	if !testing.expect(t, host.init(&s.ws, cfg, specs) == .None) {return}
	if !testing.expect(t, gt.init(&s.f) == .Ok) {return}
	s.app = new(sw.App)
	s.app.renderer = gt.renderer(&s.f)
	if !testing.expect(t, text.painter_init(&s.app.tp, s.app.renderer) == .None) {return}
	s.app.sprites = sc.Native{painter = &s.app.tp, allocator = context.allocator}
	h := &s.app.host
	host_cfg := host.strip_config()
	if min_pane_width > 0 do host_cfg.controller.min_width = min_pane_width
	if !testing.expect(t, sw.host_init(h, {text = sc.native_backend(&s.app.sprites)}, host_cfg) == .Ok) {return}
	s.now = 1
	if !testing.expect(t, host.attach(&s.ws, s.app, s.now) == .None) {return}
	sw.host_focus(h, true, s.now)
	s.m = {width = STAGE_WIDTH, height = STAGE_HEIGHT, pixel_w = STAGE_WIDTH * scale, pixel_h = STAGE_HEIGHT * scale, scale = f64(scale), revision = u64(scale)}
	sw.host_resize(h, sw.metrics_in(s.m), s.now)
	return s, true
}

stage_close :: proc(t: ^testing.T, s: ^Stage) {
	h := &s.app.host
	sw.host_close(h)
	testing.expect(t, host.video_shutdown(&s.ws), "the movie is released")
	testing.expect(t, sw.host_destroy(h) && s.ws.destroys == s.ws.nboxes)
	testing.expect(t, host.book_close(&s.ws.book))
	testing.expect(t, host.book_close(&s.ws.scans))
	s.ws.attached, s.ws.app = false, nil
	text.painter_destroy(&s.app.tp)
	free(s.app)
	testing.expect(t, gt.destroy(&s.f) == .Ok)
	testing.expect(t, host.destroy(&s.ws) == .None)
	free(s)
}

// Draw until the strip settles. The caller deletes the pixels.
stage_frame :: proc(t: ^testing.T, s: ^Stage) -> []u8 {
	sw.host_damage(&s.app.host)
	for _ in 0 ..< STAGE_FRAMES {
		s.now += 100
		s.seq += 1
		px, ok := capture(&s.ws, &s.f, s.m, s.seq, s.now)
		if !testing.expect(t, ok) {return nil}
		if px != nil {
			testing.expect(t, !s.ws.failed && len(px) == s.m.pixel_w * s.m.pixel_h * 4)
			return px
		}
	}
	testing.expect(t, false, "no settled frame")
	return nil
}

stage_refresh :: proc(t: ^testing.T, s: ^Stage) {
	delete(stage_frame(t, s))
}

stage_focus :: proc(t: ^testing.T, s: ^Stage, index: int) -> ^host.Pane_Box {
	s.now += 100
	testing.expect(t, host.focus(&s.ws, s.ws.dec_keys[index], s.now) == .None)
	stage_refresh(t, s)
	return s.ws.boxes[index]
}
