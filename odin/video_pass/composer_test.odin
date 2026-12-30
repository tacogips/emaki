#+build darwin
#+test
package video_pass

import "core:testing"
import "core:thread"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"
import text "../../vendor/gekko/text"
import vs "../video_source"
import rf "../../vendor/gekko/gputest/frame"
import rl "../rich_layout"
import rp "../rich_paint"

Test_Host :: struct {
	expected_renderer: ^gpu.Renderer,
	expected_target: ^gpu.Texture,
	matched_target: bool,
	c: ^Composer,
	other: ^Composer,
	order: [4]Stage,
	count: int,
	fail: bool,
	fail_matte, fail_ordinary, break_scissor: bool,
	empty_poster, replace_source: bool,
	resolve_calls: int,
}

test_resolve :: proc(user: rawptr, req: rp.Media_Request, ordinal: int, layout, damage: u64) -> (Placement, bool) {
	h := (^Test_Host)(user)
	if req.id == 1 {return {}, ordinal == 1}
	if h != nil && h.empty_poster {
		return {video=true, selected=false, request=req, layout=layout, damage=damage,
		        source="", has_poster=true, poster=""}, ordinal == 0
	}
	source := "video"
	if h != nil && h.replace_source {
		h.resolve_calls += 1
		// Same-ID replacement between scan and emission: the source
		// bytes change and the placement flips to selected, which the
		// walk must reject as Stale against the frozen scan snapshot.
		if h.resolve_calls > 1 {return {video=true, selected=true, request=req, layout=layout, damage=damage, source="video-replaced"}, ordinal == 0}
	}
	return {video=true, request=req, layout=layout, damage=damage, source=source, has_poster=true, poster="poster"}, ordinal == 0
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
	if stage == .Matte && h.fail_matte {return false}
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
	if stage == .Matte && h.break_scissor {
		// Corrupt the scissor and return true: the walk must restore
		// the parent clip before the next sibling paints.
		_ = gpu.set_clip(enc, req.pixels, {0, 0, 1, 1})
	}
	return true
}

test_ordinary :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	h := (^Test_Host)(user)
	if h != nil && h.fail_ordinary {return false}
	h.matched_target = req.renderer != nil && req.target != nil && req.renderer == h.expected_renderer && req.target == h.expected_target
	return test_paint(user, enc, .Ordinary, req.request, {})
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
		counts_before: pb.Counters
		_ = counts_before
		when pb.COUNTERS {counts_before = pb.counters()}
		h.expected_renderer, h.expected_target = r, tr.target
		result := encode_prepared(&c, &h, panel, target, 3, 7, hooks)
		if trial == 0 {testing.expect(t, h.matched_target)}
		when pb.COUNTERS {
			counts_after := pb.counters()
			testing.expect(t, counts_after.encoder_begins == counts_before.encoder_begins+1 &&
			                counts_after.encoder_ends == counts_before.encoder_ends+1)
			testing.expect(t, counts_after.command_retained == counts_before.command_retained &&
			                counts_after.draw_requests == counts_before.draw_requests)
		}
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

ct_begin :: proc(t: ^testing.T, fixture: ^gt.Fixture, p: ^rp.Painter, view: rl.View, params: rp.Panel_Params, tr: ^rf.Frame) -> (f: rp.Frame_Handle, panel: rp.Panel_Handle, ok: bool) {
	if !testing.expect_value(t, rf.begin(tr, fixture, {32, 16}), .Ok) {return}
	fh, err := rp.begin_frame(p, tr.cmd, tr.pass, tr.target, {32, 16}, true)
	if !testing.expect_value(t, err, .None) {rf.release(tr); return}
	pp := params
	ph, pe := rp.prepare_panel(p, fh, view, &pp)
	if !testing.expect_value(t, pe, .None) {rp.abort(p, fh); rf.release(tr); return}
	f, panel, ok = fh, ph, true
	return
}

ct_target :: proc(tr: ^rf.Frame, r: ^gpu.Renderer, parent: gpu.Pixel_Box) -> rp.Scope_Target {
	return {command=tr.cmd, pass=tr.pass, renderer=r, target=tr.target, logical={32, 16},
	        pixels=tr.size, parent=parent, clear=true, color={0, 0, 0, 1}}
}

@(test)
composer_tombstone_counters_and_faults :: proc(t: ^testing.T) {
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
	c, other: Composer
	h := Test_Host{c=&c, other=&other}
	testing.expect_value(t, init(&c, &p, r, &h, 1), .Ok)
	testing.expect_value(t, init(&other, &p, r, &h, 2), .Ok)
	defer testing.expect_value(t, close(&c), .Ok)
	defer testing.expect_value(t, close(&other), .Ok)
	hooks := Hooks{user=&h, resolve=test_resolve, paint=test_paint, media={&h, test_ordinary}}
	auth := Authority{1, 3, 7, &h, &h, test_current, test_resolve}
	slots := []rl.Media{{0, {0, 0, 24, 16}}, {1, {12, 0, 20, 16}}}
	view := rl.View{inputs={viewport={0, 0, 32, 16}}, media=slots, raw_media=slots}
	params := rp.Panel_Params{bounds={0, 0, 32, 16}, clip={0, 0, 32, 16}, media=rp.routing_provider()}

	// A: a normal batch retired by discard becomes the tombstone.
	tr_a: rf.Frame
	f_a, panel_a, ok_a := ct_begin(t, &fixture, &p, view, params, &tr_a)
	if !ok_a {return}
	res_a := encode_prepared(&c, &h, panel_a, ct_target(&tr_a, r, {4, 0, 28, 16}), 3, 7, hooks)
	if !testing.expect_value(t, res_a.status, .Ok) {return}
	key_a, cookie_a := res_a.key, res_a.command
	rf.release(&tr_a)
	testing.expect(t, report_discard(&c, key_a, cookie_a).retired)
	_ = f_a

	// B: a pre-admission refusal preserves the retired tombstone.
	tr_b: rf.Frame
	f_b, panel_b, ok_b := ct_begin(t, &fixture, &p, view, params, &tr_b)
	if !ok_b {return}
	bad_target := ct_target(&tr_b, r, {4, 0, 28, 16})
	bad_target.pixels = {33, 16}
	counts_b: pb.Counters
	_ = counts_b
	when pb.COUNTERS {counts_b = pb.counters()}
	res_b := encode_prepared(&c, &h, panel_b, bad_target, 3, 7, hooks)
	testing.expect(t, !res_b.accepted)
	testing.expect_value(t, res_b.painter, rp.Error.Stale)
	when pb.COUNTERS {
		after_b := pb.counters()
		testing.expect(t, after_b.encoder_begins == counts_b.encoder_begins && after_b.encoder_ends == counts_b.encoder_ends)
	}
	testing.expect_value(t, rp.abort(&p, f_b), rp.Error.None)
	testing.expect_value(t, report_discard(&c, key_a, cookie_a).status, pb.Status.Duplicate)
	wrong_a := key_a
	wrong_a.pass.serial += 1
	testing.expect_value(t, report_discard(&c, wrong_a, cookie_a).status, pb.Status.Stale)
	rf.release(&tr_b)

	// C: an empty parent creates exactly one encoder and paints nothing.
	h = {c=&c, other=&other}
	tr_c: rf.Frame
	_, panel_c, ok_c := ct_begin(t, &fixture, &p, view, params, &tr_c)
	if !ok_c {return}
	counts_c: pb.Counters
	_ = counts_c
	when pb.COUNTERS {counts_c = pb.counters()}
	res_c := encode_prepared(&c, &h, panel_c, ct_target(&tr_c, r, {0, 0, 0, 0}), 3, 7, hooks)
	if !testing.expect_value(t, res_c.status, .Ok) {return}
	testing.expect_value(t, h.count, 0)
	when pb.COUNTERS {
		after_c := pb.counters()
		testing.expect(t, after_c.encoder_begins == counts_c.encoder_begins+1 && after_c.encoder_ends == counts_c.encoder_ends+1)
		testing.expect(t, after_c.draw_requests == counts_c.draw_requests && after_c.command_retained == counts_c.command_retained)
	}
	testing.expect_value(t, gt.stage_bgra(&tr_c.work, tr_c.size), .Ok)
	testing.expect_value(t, authorize_commit(&c, res_c.key, tr_c.cmd, tr_c.target, auth), .Ok)
	testing.expect_value(t, gt.commit(&tr_c.work), .Ok)
	tr_c.submitted = true
	testing.expect_value(t, report_submission(&c, res_c.key, res_c.command), .Ok)
	testing.expect_value(t, gt.wait(&tr_c.work), .Ok)
	done_c := report_terminal(&c, res_c.key, res_c.command, true, auth)
	testing.expect(t, done_c.retired && done_c.publish)
	bytes_c, st_c := gt.take_bgra(&tr_c.work, context.temp_allocator)
	if !testing.expect_value(t, st_c, .Ok) {return}
	bad_c := 0
	for byte, i in bytes_c {
		want := u8(255) if i % 4 == 3 else u8(0)
		if byte != want {bad_c += 1}
	}
	testing.expect_value(t, bad_c, 0)
	rf.release(&tr_c)

	// D: Load preserves the sentinel outside the parent (every byte).
	h = {c=&c, other=&other}
	color_d: gt.Color
	if !testing.expect_value(t, gt.make_color(&fixture, &color_d, {32, 16}, .Shared), .Ok) {return}
	defer testing.expect_value(t, gt.release_color(&color_d), .Ok)
	if !testing.expect_value(t, gt.clear_sync(&fixture, &color_d, {32, 16}, {1, 0, 1, 1}), .Ok) {return}
	k_d: gt.Command
	if !testing.expect_value(t, gt.begin(&fixture, &k_d, &color_d, {32, 16}), .Ok) {return}
	pass_d, st_d := gt.pass(&k_d, .Load)
	if !testing.expect_value(t, st_d, .Ok) {return}
	cmd_d, target_d := gt.handle(&k_d), gt.target(&color_d)
	f_d, err_d := rp.begin_frame(&p, cmd_d, pass_d, target_d, {32, 16})
	if !testing.expect_value(t, err_d, .None) {return}
	panel_d, pe_d := rp.prepare_panel(&p, f_d, view, &params)
	if !testing.expect_value(t, pe_d, .None) {return}
	scope_d := rp.Scope_Target{command=cmd_d, pass=pass_d, renderer=r, target=target_d, logical={32, 16},
	                           pixels={32, 16}, parent={4, 0, 28, 16}, clear=false, color={1, 0, 0, 1}}
	res_d := encode_prepared(&c, &h, panel_d, scope_d, 3, 7, hooks)
	if !testing.expect_value(t, res_d.status, .Ok) {return}
	testing.expect_value(t, gt.stage_bgra(&k_d, {32, 16}), .Ok)
	testing.expect_value(t, authorize_commit(&c, res_d.key, cmd_d, target_d, auth), .Ok)
	testing.expect_value(t, gt.commit(&k_d), .Ok)
	testing.expect_value(t, report_submission(&c, res_d.key, res_d.command), .Ok)
	testing.expect_value(t, gt.wait(&k_d), .Ok)
	done_d := report_terminal(&c, res_d.key, res_d.command, true, auth)
	testing.expect(t, done_d.retired && done_d.publish)
	bytes_d, read_d := gt.take_bgra(&k_d, context.temp_allocator)
	testing.expect_value(t, gt.close(&k_d), .Ok)
	if !testing.expect_value(t, read_d, .Ok) {return}
	bad_d := 0
	for y in 0 ..< 16 {
		for x in 0 ..< 32 {
			i := 4*(32*y+x)
			if x < 4 || x >= 28 {
				if bytes_d[i] != 255 || bytes_d[i+1] != 0 || bytes_d[i+2] != 255 || bytes_d[i+3] != 255 {bad_d += 1}
				continue
			}
			blue := u8(255) if x >= 12 else u8(0)
			green := u8(255) if x < 12 else u8(0)
			red := u8(0)
			if x >= 10 && x < 12 && y >= 8 && y < 10 {red, green = 255, 0}
			if bytes_d[i] != blue || bytes_d[i+1] != green || bytes_d[i+2] != red || bytes_d[i+3] != 255 {bad_d += 1}
		}
	}
	testing.expect_value(t, bad_d, 0)

	// E: a GPU terminal failure retires without publishing.
	h = {c=&c, other=&other}
	tr_e: rf.Frame
	_, panel_e, ok_e := ct_begin(t, &fixture, &p, view, params, &tr_e)
	if !ok_e {return}
	res_e := encode_prepared(&c, &h, panel_e, ct_target(&tr_e, r, {4, 0, 28, 16}), 3, 7, hooks)
	if !testing.expect_value(t, res_e.status, .Ok) {return}
	testing.expect_value(t, gt.stage_bgra(&tr_e.work, tr_e.size), .Ok)
	testing.expect_value(t, authorize_commit(&c, res_e.key, tr_e.cmd, tr_e.target, auth), .Ok)
	testing.expect_value(t, gt.commit(&tr_e.work), .Ok)
	tr_e.submitted = true
	testing.expect_value(t, report_submission(&c, res_e.key, res_e.command), .Ok)
	testing.expect_value(t, gt.wait(&tr_e.work), .Ok)
	done_e := report_terminal(&c, res_e.key, res_e.command, false, auth)
	testing.expect(t, done_e.retired && !done_e.publish)
	testing.expect_value(t, done_e.status, pb.Status.GPU_Error)
	rf.release(&tr_e)

	// F: a present-empty poster on an unselected video is a placeholder,
	// not a fatal scan error, and imports nothing.
	h = {c=&c, other=&other, empty_poster=true}
	tr_f: rf.Frame
	_, panel_f, ok_f := ct_begin(t, &fixture, &p, view, params, &tr_f)
	if !ok_f {return}
	counts_f: pb.Counters
	_ = counts_f
	when pb.COUNTERS {counts_f = pb.counters()}
	res_f := encode_prepared(&c, &h, panel_f, ct_target(&tr_f, r, {4, 0, 28, 16}), 3, 7, hooks)
	if !testing.expect_value(t, res_f.status, .Ok) {return}
	testing.expect_value(t, h.order, [4]Stage{.Matte, .Controls, .Ordinary, .None})
	testing.expect_value(t, res_f.results[0].phase, vs.Phase.Vacant)
	when pb.COUNTERS {
		after_f := pb.counters()
		testing.expect(t, after_f.draw_requests == counts_f.draw_requests && after_f.command_retained == counts_f.command_retained)
	}
	testing.expect_value(t, gt.stage_bgra(&tr_f.work, tr_f.size), .Ok)
	testing.expect_value(t, authorize_commit(&c, res_f.key, tr_f.cmd, tr_f.target, auth), .Ok)
	testing.expect_value(t, gt.commit(&tr_f.work), .Ok)
	tr_f.submitted = true
	testing.expect_value(t, report_submission(&c, res_f.key, res_f.command), .Ok)
	testing.expect_value(t, gt.wait(&tr_f.work), .Ok)
	done_f := report_terminal(&c, res_f.key, res_f.command, true, auth)
	testing.expect(t, done_f.retired && done_f.publish)
	bytes_f, st_f := gt.take_bgra(&tr_f.work, context.temp_allocator)
	if !testing.expect_value(t, st_f, .Ok) {return}
	bad_f := 0
	for y in 0 ..< 16 {
		for x in 0 ..< 32 {
			i := 4*(32*y+x)
			blue: u8 = 255 if x >= 12 && x < 28 else 0
			red: u8 = 255 if x >= 4 && x < 12 else 0
			if bytes_f[i] != blue || bytes_f[i+1] != 0 || bytes_f[i+2] != red || bytes_f[i+3] != 255 {bad_f += 1}
		}
	}
	testing.expect_value(t, bad_f, 0)
	rf.release(&tr_f)

	// G: same-ID source replacement between scan and emission is Stale.
	h = {c=&c, other=&other, replace_source=true}
	tr_g: rf.Frame
	_, panel_g, ok_g := ct_begin(t, &fixture, &p, view, params, &tr_g)
	if !ok_g {return}
	res_g := encode_prepared(&c, &h, panel_g, ct_target(&tr_g, r, {4, 0, 28, 16}), 3, 7, hooks)
	testing.expect(t, res_g.accepted && res_g.status != .Ok)
	testing.expect_value(t, res_g.stage, Stage.Scan)
	testing.expect_value(t, res_g.painter, rp.Error.Stale)
	testing.expect_value(t, authorize_commit(&c, res_g.key, tr_g.cmd, tr_g.target, auth), .Phase)
	rf.release(&tr_g)
	testing.expect(t, report_discard(&c, res_g.key, res_g.command).retired)

	// H: bad-input refusals are side-effect free and keep the frame owned.
	h = {c=&c, other=&other}
	tr_h: rf.Frame
	f_h, panel_h, ok_h := ct_begin(t, &fixture, &p, view, params, &tr_h)
	if !ok_h {return}
	counts_h: pb.Counters
	_ = counts_h
	when pb.COUNTERS {counts_h = pb.counters()}
	wrong_panel := encode_prepared(&c, &other, panel_h, ct_target(&tr_h, r, {4, 0, 28, 16}), 3, 7, hooks)
	testing.expect(t, !wrong_panel.accepted)
	testing.expect_value(t, wrong_panel.status, pb.Status.Stale)
	no_renderer := ct_target(&tr_h, r, {4, 0, 28, 16})
	no_renderer.renderer = nil
	res_nr := encode_prepared(&c, &h, panel_h, no_renderer, 3, 7, hooks)
	testing.expect(t, !res_nr.accepted)
	testing.expect_value(t, res_nr.status, pb.Status.Stale)
	when pb.COUNTERS {
		after_h := pb.counters()
		testing.expect(t, after_h.encoder_begins == counts_h.encoder_begins && after_h.draw_requests == counts_h.draw_requests)
	}
	testing.expect_value(t, rp.abort(&p, f_h), rp.Error.None)
	rf.release(&tr_h)

	// I: bounded full-capacity cycles keep ticket and command balances.
	h = {c=&c, other=&other}
	balance_i, input_balance_i: u64
	_ = balance_i
	_ = input_balance_i
	when pb.COUNTERS {
		base_i := pb.counters()
		balance_i = base_i.command_retained - base_i.command_released
		input_balance_i = base_i.input_retained - base_i.input_released
	}
	for cycle in 0 ..< 4 {
		// test_paint caps its log at four stages; reset the host log
		// every cycle or the second cycle's Matte hook refuses.
		h = {c=&c, other=&other}
		tr_i: rf.Frame
		_, panel_i, ok_i := ct_begin(t, &fixture, &p, view, params, &tr_i)
		if !ok_i {return}
		res_i := encode_prepared(&c, &h, panel_i, ct_target(&tr_i, r, {4, 0, 28, 16}), 3, 7, hooks)
		if !testing.expectf(t, res_i.status == .Ok, "cycle %d status %v stage %v painter %v accepted %v", cycle, res_i.status, res_i.stage, res_i.painter, res_i.accepted) {return}
		rf.release(&tr_i)
		testing.expect(t, report_discard(&c, res_i.key, res_i.command).retired)
		when vs.COUNTERS {testing.expect_value(t, vs.counters().tickets_live, u64(0))}
		when pb.COUNTERS {
			now_i := pb.counters()
			testing.expect_value(t, now_i.command_retained-now_i.command_released, balance_i)
			testing.expect_value(t, now_i.input_retained-now_i.input_released, input_balance_i)
		}
		_ = cycle
	}

	// J: a Matte hook returning false stops the sequence at .Matte.
	h = {c=&c, other=&other, fail_matte=true}
	tr_j: rf.Frame
	_, panel_j, ok_j := ct_begin(t, &fixture, &p, view, params, &tr_j)
	if !ok_j {return}
	res_j := encode_prepared(&c, &h, panel_j, ct_target(&tr_j, r, {4, 0, 28, 16}), 3, 7, hooks)
	testing.expect(t, res_j.accepted && res_j.status != .Ok)
	testing.expect_value(t, res_j.stage, Stage.Matte)
	testing.expect_value(t, res_j.painter, rp.Error.Callback)
	testing.expect_value(t, authorize_commit(&c, res_j.key, tr_j.cmd, tr_j.target, auth), .Phase)
	rf.release(&tr_j)
	testing.expect(t, report_discard(&c, res_j.key, res_j.command).retired)

	// K: an Ordinary fallback returning false stops the sequence at
	// .Ordinary after Matte/Poster/Controls were emitted.
	h = {c=&c, other=&other, fail_ordinary=true}
	tr_k: rf.Frame
	_, panel_k, ok_k := ct_begin(t, &fixture, &p, view, params, &tr_k)
	if !ok_k {return}
	res_k := encode_prepared(&c, &h, panel_k, ct_target(&tr_k, r, {4, 0, 28, 16}), 3, 7, hooks)
	testing.expect(t, res_k.accepted && res_k.status != .Ok)
	testing.expect_value(t, res_k.stage, Stage.Ordinary)
	testing.expect_value(t, res_k.painter, rp.Error.Callback)
	testing.expect_value(t, h.order, [4]Stage{.Matte, .Poster, .Controls, .None})
	rf.release(&tr_k)
	testing.expect(t, report_discard(&c, res_k.key, res_k.command).retired)

	// L: a paint hook that corrupts the scissor and returns true must
	// not clip later siblings: Poster, Controls and Ordinary all land
	// at full width (every byte against the usual pattern).
	h = {c=&c, other=&other, break_scissor=true}
	tr_l: rf.Frame
	_, panel_l, ok_l := ct_begin(t, &fixture, &p, view, params, &tr_l)
	if !ok_l {return}
	res_l := encode_prepared(&c, &h, panel_l, ct_target(&tr_l, r, {4, 0, 28, 16}), 3, 7, hooks)
	if !testing.expect_value(t, res_l.status, .Ok) {return}
	testing.expect_value(t, h.order, [4]Stage{.Matte, .Poster, .Controls, .Ordinary})
	testing.expect_value(t, gt.stage_bgra(&tr_l.work, tr_l.size), .Ok)
	testing.expect_value(t, authorize_commit(&c, res_l.key, tr_l.cmd, tr_l.target, auth), .Ok)
	testing.expect_value(t, gt.commit(&tr_l.work), .Ok)
	tr_l.submitted = true
	testing.expect_value(t, report_submission(&c, res_l.key, res_l.command), .Ok)
	testing.expect_value(t, gt.wait(&tr_l.work), .Ok)
	done_l := report_terminal(&c, res_l.key, res_l.command, true, auth)
	testing.expect(t, done_l.retired && done_l.publish)
	bytes_l, st_l := gt.take_bgra(&tr_l.work, context.temp_allocator)
	if !testing.expect_value(t, st_l, .Ok) {return}
	bad_l := 0
	for y in 0 ..< 16 {
		for x in 0 ..< 32 {
			i := 4*(32*y+x)
			blue := u8(255) if x >= 12 && x < 28 else u8(0)
			green := u8(255) if x >= 4 && x < 12 else u8(0)
			red := u8(0)
			if x >= 10 && x < 12 && y >= 8 && y < 10 {red, green = 255, 0}
			if bytes_l[i] != blue || bytes_l[i+1] != green || bytes_l[i+2] != red || bytes_l[i+3] != 255 {bad_l += 1}
		}
	}
	testing.expect_value(t, bad_l, 0)
	rf.release(&tr_l)

	// M: a nil media draw succeeds silently (the Ordinary sibling
	// paints nothing), with the video layers intact. Without the
	// Ordinary blue quad covering x>=12, the green Poster underlay
	// (slot width 24) stays visible there; x>=24 is clear black.
	h = {c=&c, other=&other}
	nil_hooks := hooks
	nil_hooks.media = {&h, nil}
	tr_m: rf.Frame
	_, panel_m, ok_m := ct_begin(t, &fixture, &p, view, params, &tr_m)
	if !ok_m {return}
	res_m := encode_prepared(&c, &h, panel_m, ct_target(&tr_m, r, {4, 0, 28, 16}), 3, 7, nil_hooks)
	if !testing.expect_value(t, res_m.status, .Ok) {return}
	testing.expect_value(t, gt.stage_bgra(&tr_m.work, tr_m.size), .Ok)
	testing.expect_value(t, authorize_commit(&c, res_m.key, tr_m.cmd, tr_m.target, auth), .Ok)
	testing.expect_value(t, gt.commit(&tr_m.work), .Ok)
	tr_m.submitted = true
	testing.expect_value(t, report_submission(&c, res_m.key, res_m.command), .Ok)
	testing.expect_value(t, gt.wait(&tr_m.work), .Ok)
	done_m := report_terminal(&c, res_m.key, res_m.command, true, auth)
	testing.expect(t, done_m.retired && done_m.publish)
	bytes_m, st_m := gt.take_bgra(&tr_m.work, context.temp_allocator)
	if !testing.expect_value(t, st_m, .Ok) {return}
	bad_m := 0
	for y in 0 ..< 16 {
		for x in 0 ..< 32 {
			i := 4*(32*y+x)
			green := u8(255) if x >= 4 && x < 24 else u8(0)
			red := u8(0)
			// Controls mark is 6 wide (x10..15); with no Ordinary quad
			// covering it, the whole mark stays red.
			if x >= 10 && x < 16 && y >= 8 && y < 10 {red, green = 255, 0}
			if bytes_m[i] != 0 || bytes_m[i+1] != green || bytes_m[i+2] != red || bytes_m[i+3] != 255 {bad_m += 1}
		}
	}
	testing.expect_value(t, bad_m, 0)
	rf.release(&tr_m)

	// N: a same-device different renderer is refused side-effect free
	// through encode_prepared (target renderer is not the composer's).
	h = {c=&c, other=&other}
	fixture_n: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture_n), .Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture_n), .Ok)
	tr_n: rf.Frame
	f_n, panel_n, ok_n := ct_begin(t, &fixture, &p, view, params, &tr_n)
	if !ok_n {return}
	counts_n: pb.Counters
	_ = counts_n
	when pb.COUNTERS {counts_n = pb.counters()}
	wrong_renderer := ct_target(&tr_n, r, {4, 0, 28, 16})
	wrong_renderer.renderer = gt.renderer(&fixture_n)
	res_n := encode_prepared(&c, &h, panel_n, wrong_renderer, 3, 7, hooks)
	testing.expect(t, !res_n.accepted)
	testing.expect_value(t, res_n.status, pb.Status.Stale)
	when pb.COUNTERS {
		after_n := pb.counters()
		testing.expect(t, after_n.encoder_begins == counts_n.encoder_begins &&
			after_n.draw_requests == counts_n.draw_requests &&
			after_n.command_retained == counts_n.command_retained)
	}
	testing.expect_value(t, rp.abort(&p, f_n), rp.Error.None)
	rf.release(&tr_n)
}

Off_Thread_State :: struct {
	painter: ^rp.Painter,
	renderer: ^gpu.Renderer,
	panel: rawptr,
	live: ^Composer,
	init_status, encode_status, frame_status: pb.Status,
	counts_same: bool,
}

@(private)
off_thread_state: Off_Thread_State

@(private)
off_main_probe :: proc(data: rawptr) {
	s := (^Off_Thread_State)(data)
	c: Composer
	before: pb.Counters
	_ = before
	when pb.COUNTERS {before = pb.counters()}
	s.init_status = init(&c, s.painter, s.renderer, s.panel, 99)
	s.encode_status = encode_prepared(s.live, s.panel, {}, {}, 3, 7, {}).status
	s.frame_status = encode_frame(s.live, s.panel, nil, nil, {32, 16}, {}, 3, 7, nil, nil, {}).status
	when pb.COUNTERS {
		after := pb.counters()
		s.counts_same = after.encoder_begins == before.encoder_begins && after.encoder_ends == before.encoder_ends &&
			after.command_retained == before.command_retained && after.draw_requests == before.draw_requests
	} else {s.counts_same = true}
}

@(test)
composer_off_main_refused :: proc(t: ^testing.T) {
	// The main-thread check precedes every other validation, so nil
	// painter/renderer are never dereferenced off-main and no GPU
	// fixture is needed to witness the refusal.
	h := Test_Host{}
	c: Composer
	off_thread_state = {panel=&h, live=&c}
	defer off_thread_state = {}
	worker := thread.create_and_start_with_data(&off_thread_state, off_main_probe)
	thread.join(worker)
	thread.destroy(worker)
	testing.expect_value(t, off_thread_state.init_status, pb.Status.Owner)
	testing.expect_value(t, off_thread_state.encode_status, pb.Status.Owner)
	testing.expect_value(t, off_thread_state.frame_status, pb.Status.Owner)
	testing.expect(t, off_thread_state.counts_same)
	testing.expect(t, c.self == nil && !c.active && !c.busy)
}
