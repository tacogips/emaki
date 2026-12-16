#+build darwin
#+test
package video_pass

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import rf "../../tests/render_frame"
import rl "../rich_layout"
import rp "../rich_paint"

Test_Host :: struct {
	c: ^Composer,
	other: ^Composer,
	order: [4]Stage,
	count: int,
	fail: bool,
}

test_resolve :: proc(user: rawptr, req: rp.Media_Request, ordinal: int) -> (Placement, bool) {
	if req.id == 1 {return {}, ordinal == 1}
	return {video=true, request=req, layout=3, damage=7, source="video", has_poster=true, poster="poster"}, ordinal == 0
}

test_current :: proc(user: rawptr, panel: rawptr, host, layout, damage: u64) -> bool {
	return user == panel && host == 1 && layout == 3 && damage == 7
}

test_paint :: proc(user: rawptr, enc: ^gpu.Encoder, stage: Stage, req: rp.Media_Request, p: Placement) -> bool {
	h := (^Test_Host)(user)
	if close(h.c) != .Busy || close(h.other) != .Busy || h.count >= 4 {return false}
	h.order[h.count] = stage
	h.count += 1
	if stage == .Poster && h.fail {return false}
	rect := req.slot
	color := rp.Color{0, 1, 0, 1}
	if stage == .Matte {color = {1, 0, 0, 1}}
	if stage == .Controls {
		rect = {10, 8, 6, 2}
		color = {1, 0, 0, 1}
	}
	if stage == .Ordinary {color = {0, 0, 1, 1}}
	stats: gpu.Encode_Stats
	gpu.emit_quads(h.c.renderer, enc, req.logical, req.pixels, []gpu.Quad{{rect, req.clip, color}}, &stats)
	return true
}

test_ordinary :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Request) -> bool {
	return test_paint(user, enc, .Ordinary, req^, {})
}

@(test)
ordered_fallback_and_command_disposition :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), .Ok)
	r := gt.renderer(&fixture)
	tp: text.Painter
	if !testing.expect_value(t, text.painter_init(&tp, r), .None) {return}
	defer text.painter_destroy(&tp)
	p: rp.Painter
	if !testing.expect_value(t, rp.painter_init(&p, r, &tp, context.allocator, rp.DEFAULT_LIMITS), .None) {return}
	defer testing.expect_value(t, rp.painter_destroy(&p), .None)
	c: Composer
	other: Composer
	h := Test_Host{c=&c, other=&other}
	testing.expect_value(t, init(&c, &p, r, &h, 1), .Ok)
	defer testing.expect_value(t, close(&c), .Ok)
	testing.expect_value(t, init(&other, &p, r, &h, 2), .Ok)
	defer testing.expect_value(t, close(&other), .Ok)
	hooks := Hooks{user=&h, resolve=test_resolve, paint=test_paint, media={&h, test_ordinary}}
	auth := Authority{1, 3, 7, &h, &h, test_current, test_resolve}
	slots := []rl.Media{{0, {0, 0, 24, 16}}, {1, {12, 0, 20, 16}}}
	view := rl.View{inputs={viewport={0, 0, 32, 16}}, media=slots, raw_media=slots}
	params := rp.Panel_Params{bounds={0, 0, 32, 16}, clip={0, 0, 32, 16}, media=rp.routing_provider()}
	for trial in 0 ..< 6 {
		h = {c=&c, other=&other, fail=trial==1}
		tr: rf.Frame
		if !testing.expect_value(t, rf.begin(&tr, &fixture, {32, 16}), .Ok) {return}
		defer if tr.cmd != nil {rf.release(&tr)}
		f, err := rp.begin_frame(&p, tr.cmd, tr.pass, tr.target, {32, 16}, true)
		if !testing.expect_value(t, err, .None) {return}
		panel, pe := rp.prepare_panel(&p, f, view, &params)
		if !testing.expect_value(t, pe, .None) {return}
		target := rp.Scope_Target{command=tr.cmd, pass=tr.pass, renderer=r, target=tr.target, logical={32, 16},
		                          pixels=tr.size, parent={4, 0, 28, 16}, clear=true, color={0, 0, 0, 1}}
		result := encode_prepared(&c, &h, panel, target, 3, 7, hooks)
		if !testing.expect(t, result.accepted) {rp.abort(&p, f); return}
		key, cookie := result.key, result.command
		testing.expect_value(t, report_discard(&c, key, cookie+1).status, .Stale)
		for field in 0 ..< 7 {
			other := key
			switch field {
			case 0: other.host += 1
			case 1: other.command += 1
			case 2: other.target += 1
			case 3: other.panel.index += 1
			case 4: other.panel.frame.gen += 1
			case 5: other.pass.serial += 1
			case 6: other.pass.owner += 1
			}
			testing.expect_value(t, report_discard(&c, other, cookie).status, .Stale)
		}
		if h.fail {
			testing.expect_value(t, result.stage, .Poster)
			testing.expect_value(t, result.painter, .Callback)
			testing.expect_value(t, h.count, 2)
			testing.expect_value(t, authorize_commit(&c, key, tr.cmd, tr.target, auth), .Phase)
			rf.release(&tr)
			testing.expect(t, report_discard(&c, key, cookie).retired)
			continue
		}
		testing.expect_value(t, result.status, .Ok)
		testing.expect_value(t, h.order, [4]Stage{.Matte, .Poster, .Controls, .Ordinary})
		testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), .Ok)
		testing.expect_value(t, authorize_commit(&c, key, tr.cmd, tr.target, auth), .Ok)
		testing.expect_value(t, drain(&c, key, cookie, auth).status, .Phase)
		if trial == 2 {
			rf.release(&tr)
			testing.expect(t, report_discard(&c, key, cookie).retired)
			continue
		}
		testing.expect_value(t, gt.commit(&tr.work), .Ok)
		tr.submitted = true
		if trial != 3 {testing.expect_value(t, report_submission(&c, key, cookie), .Ok)}
		testing.expect_value(t, gt.wait(&tr.work), .Ok)
		if trial == 5 {
			testing.expect_value(t, close(&c), .Busy)
			testing.expect_value(t, encode_prepared(&c, &h, panel, target, 3, 7, hooks).status, .Closed)
		}
		current := auth
		if trial == 4 {current.damage += 1}
		done := report_terminal(&c, key, cookie, true, current)
		testing.expect(t, done.retired)
		testing.expect_value(t, done.publish, trial < 4)
		testing.expect_value(t, report_terminal(&c, key, cookie, true, auth).status, .Duplicate)
		bytes, st := gt.take_bgra(&tr.work, context.temp_allocator)
		if !testing.expect_value(t, st, .Ok) {return}
		bad := 0
		for y in 0 ..< 16 {
			for x in 0 ..< 32 {
				i := 4*(32*y+x)
				blue := u8(255) if x >= 12 && x < 28 else u8(0)
				green := u8(255) if x >= 4 && x < 12 else u8(0)
				red := u8(0)
				if x >= 10 && x < 12 && y >= 8 && y < 10 {red, green = 255, 0}
				if bytes[i] != blue || bytes[i+1] != green || bytes[i+2] != red || bytes[i+3] != 255 {bad += 1}
			}
		}
		mark := (8*32+13)*4
		testing.expectf(t, bytes[mark] == 255 && bytes[mark+2] == 0, "controls_occluded wrong foreground")
		testing.expect_value(t, bad, 0)
	}
}
