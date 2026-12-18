#+build darwin
#+test
package main

// GPU-uploaded status-bar pixels through the public Gekko gputest fixture and the
// production presenter path (prepare_bar -> emit -> register -> retire) used by
// frames.odin in the shipping editor. No native handle is touched here: encoding,
// staging, submission, waiting and BGRA readback are all gputest operations. A
// missing Metal device fails the fixture init explicitly; there is no skip path.

import "core:math"
import "core:fmt"
import "core:testing"
import gm "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import gt "../../vendor/gekko/gputest"
import "../vim"
import vs "../vim_status"

vspx_byte :: proc(c: f32) -> int {
	return int(math.round(f64(c) * 255))
}

// BGRA premultiplied byte order in the packed readback.
vspx_pixel :: proc(img: []u8, w, x, y: int) -> [4]u8 {
	i := (y * w + x) * 4
	return {img[i], img[i + 1], img[i + 2], img[i + 3]}
}

vspx_near :: proc(got: [4]u8, rgba: [4]f32) -> bool {
	want := [4]u8{u8(vspx_byte(rgba[2])), u8(vspx_byte(rgba[1])), u8(vspx_byte(rgba[0])), u8(vspx_byte(rgba[3]))}
	for c in 0..<4 {
		d := int(got[c]) - int(want[c])
		if d < -2 || d > 2 {return false}
	}
	return true
}

// Count pixels in a scissor cell close to fill (background fills) and ink
// pixels: those nearer the foreground color than the fill color. Measuring
// against fg (not a raw channel threshold) keeps a bright fill such as a
// red badge background from counting as its own glyph ink.
vspx_dist2 :: proc(px: [4]u8, rgba: [4]f32) -> int {
	// Readback is BGRA; rgba is straight RGBA. Swap R/B before measuring.
	d := 0
	d += sq(int(px[0]) - vspx_byte(rgba[2]))
	d += sq(int(px[1]) - vspx_byte(rgba[1]))
	d += sq(int(px[2]) - vspx_byte(rgba[0]))
	return d
}

sq :: proc(v: int) -> int { return v * v }

vspx_cell_counts :: proc(img: []u8, w: int, scissor: [4]u32, fill, fg: [4]f32) -> (fill_n, ink: int) {
	for y in int(scissor[1])..<int(scissor[3]) {
		for x in int(scissor[0])..<int(scissor[2]) {
			px := vspx_pixel(img, w, x, y)
			if vspx_near(px, fill) {fill_n += 1}
			if vspx_dist2(px, fg) < vspx_dist2(px, fill) {ink += 1}
		}
	}
	return
}

vspx_render :: proc(t: ^testing.T, f: ^gt.Fixture, p: ^vs.Presenter, ticket: vs.Ticket, size: [2]int) -> ([]u8, vs.Emit_Stats, bool) {
	color: gt.Color
	if st := gt.make_color(f, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {return nil, {}, false}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	k: gt.Command
	cmd_done := false
	defer if !cmd_done {testing.expect_value(t, gt.discard(&k), gt.Status.Ok)}
	if st := gt.begin(f, &k, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {return nil, {}, false}
	enc, ost := gt.open(&k, .Clear, gm.Clear_Color{0, 0, 0, 1})
	if !testing.expectf(t, ost == .Ok && enc != nil, "gputest.open: %v", ost) {return nil, {}, false}
	target := gt.target(&color)
	stats, eerr := vs.emit(p, ticket, enc, target)
	if !testing.expectf(t, eerr == .None && target != nil, "status emit: %v", eerr) {return nil, {}, false}
	testing.expect_value(t, vs.register(p, ticket), vs.Error.None)
	if st := gt.end(&k); !testing.expectf(t, st == .Ok, "gputest.end: %v", st) {return nil, {}, false}
	if st := gt.stage_bgra(&k, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {return nil, {}, false}
	if st := gt.commit(&k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {return nil, {}, false}
	st := gt.wait(&k)
	for st == .Pending {st = gt.wait(&k)}
	if !testing.expectf(t, st == .Ok, "gputest.wait: %v", st) {return nil, {}, false}
	testing.expect_value(t, vs.retire(p, ticket), vs.Error.None)
	img, tst := gt.take_bgra(&k)
	if !testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) {return nil, {}, false}
	testing.expect_value(t, gt.close(&k), gt.Status.Ok)
	cmd_done = true
	return img, stats, true
}

@(test)
test_vim_status_bar_pixels :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	layout, lerr := vs.split({400, 200}, {800, 400}, true)
	testing.expect_value(t, lerr, vs.Split_Error.None)
	snap := vim.Snapshot{label = "NORMAL", has_message = true, message = "Pattern not found: z", pending = "2g"}
	ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
	if !testing.expectf(t, perr == .None, "prepare_bar: %v", perr) {return}
	img, stats, ok := vspx_render(t, &f, &p, ticket, {800, 400})
	if !ok {return}
	defer delete(img)
	testing.expect_value(t, len(img), 800 * 400 * 4)
	testing.expect_value(t, stats.seam, layout.seam)
	testing.expect(t, stats.badge && stats.count >= 3 && stats.draws == u64(stats.count))
	// Clear above the seam, border on the first bar rows, background below the text band.
	testing.expect(t, vspx_near(vspx_pixel(img, 800, 400, 100), {0, 0, 0, 1}), "editor area keeps the clear color")
	testing.expect(t, vspx_near(vspx_pixel(img, 800, 400, stats.seam + 1), theme.border), "border row carries the theme border")
	testing.expect(t, vspx_near(vspx_pixel(img, 800, 400, 399), theme.background), "bottom row carries the theme background")
	// Badge cell: badge background fill plus bright glyph ink.
	badge := stats.runs[0]
	testing.expect_value(t, badge.role, vs.Run_Role.Badge)
	bfill, bink := vspx_cell_counts(img, 800, badge.scissor, theme.badge_bg, theme.badge_text)
	testing.expect(t, bfill > 0 && bink > 0, "badge cell has background fill and ink")
	// Failed-search message and pending keys render as their own runs with ink.
	found_msg, found_pending := false, false
	for i in 0..<stats.count {
		run := stats.runs[i]
		if run.role == .Badge {continue}
		run_fg := theme.message_text if run.role == .Message else theme.pending_text if run.role == .Pending else theme.text
		_, ink := vspx_cell_counts(img, 800, run.scissor, theme.background, run_fg)
		if run.role == .Message {found_msg = true; testing.expect(t, ink > 0, "message cell has ink")}
		if run.role == .Pending {found_pending = true; testing.expect(t, ink > 0, "pending cell has ink")}
	}
	testing.expect(t, found_msg && found_pending, "message and pending runs were emitted")
	after := vs.cache_stats(&p)
	testing.expect(t, after.occupied_leases == 0 && after.reader_bits == 0, "retirement released every lease and reader")
	testing.expect(t, after.live_textures > 0 && after.valid_cells > 0 && after.uploads > 0, "pages were uploaded and remain cached")
	// Unchanged snapshot: second frame hits the cache without new rasterizations.
	ticket2, perr2 := vs.prepare_bar(&p, 1, snap, theme, layout)
	if !testing.expectf(t, perr2 == .None, "prepare_bar again: %v", perr2) {return}
	img2, _, ok2 := vspx_render(t, &f, &p, ticket2, {800, 400})
	if !ok2 {return}
	delete(img2)
	again := vs.cache_stats(&p)
	testing.expect_value(t, again.rasterizations, after.rasterizations)
	testing.expect(t, again.hits > after.hits, "unchanged frame reuses cached pages")
	n := gt.native_counts(&f)
	testing.expect_value(t, n.commands_made, n.commands_released)
	testing.expect_value(t, n.encoders_opened, n.encoders_ended)
	testing.expect_value(t, n.textures_made, n.textures_released)
}

@(test)
test_vim_status_bar_pixels_narrow :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	layout, lerr := vs.split({60, 30}, {120, 60}, true)
	testing.expect_value(t, lerr, vs.Split_Error.None)
	snap := vim.Snapshot{label = "NORMAL"}
	ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
	if !testing.expectf(t, perr == .None, "prepare_bar narrow: %v", perr) {return}
	img, stats, ok := vspx_render(t, &f, &p, ticket, {120, 60})
	if !ok {return}
	defer delete(img)
	testing.expect_value(t, stats.seam, layout.seam)
	testing.expect(t, vspx_near(vspx_pixel(img, 120, 60, stats.seam + 1), theme.border), "narrow border row carries the theme border")
	testing.expect(t, vspx_near(vspx_pixel(img, 120, 60, 59), theme.background), "narrow bottom row carries the theme background")
	testing.expect(t, vspx_near(vspx_pixel(img, 120, 60, 2), {0, 0, 0, 1}), "narrow editor area keeps the clear color")
}

// A cleared target with no status emission: the absent-bar baseline.
vspx_blank_render :: proc(t: ^testing.T, f: ^gt.Fixture, size: [2]int) -> ([]u8, bool) {
	color: gt.Color
	if st := gt.make_color(f, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {return nil, false}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	k: gt.Command
	cmd_done := false
	defer if !cmd_done {testing.expect_value(t, gt.discard(&k), gt.Status.Ok)}
	if st := gt.begin(f, &k, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {return nil, false}
	enc, ost := gt.open(&k, .Clear, gm.Clear_Color{0, 0, 0, 1})
	if !testing.expectf(t, ost == .Ok && enc != nil, "gputest.open: %v", ost) {return nil, false}
	_ = enc
	if st := gt.end(&k); !testing.expectf(t, st == .Ok, "gputest.end: %v", st) {return nil, false}
	if st := gt.stage_bgra(&k, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {return nil, false}
	if st := gt.commit(&k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {return nil, false}
	st := gt.wait(&k)
	for st == .Pending {st = gt.wait(&k)}
	if !testing.expectf(t, st == .Ok, "gputest.wait: %v", st) {return nil, false}
	img, tst := gt.take_bgra(&k)
	if !testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) {return nil, false}
	testing.expect_value(t, gt.close(&k), gt.Status.Ok)
	cmd_done = true
	return img, true
}

vspx_find_run :: proc(stats: vs.Emit_Stats, role: vs.Run_Role) -> (run: vs.Emitted_Run, found: bool) {
	for i in 0..<stats.count {
		if stats.runs[i].role == role {return stats.runs[i], true}
	}
	return {}, false
}

// Unboxed prompt modes, a custom theme, clipping/no-bleed oracles and the
// absent-bar baseline at 2x.
@(test)
test_vim_status_bar_pixels_prompt_custom_and_baseline :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	theme.background = {0.05, 0.05, 0.10, 1}
	theme.border = {0.10, 0.80, 0.10, 1}
	theme.badge_bg = {0.90, 0.10, 0.10, 1}
	layout, lerr := vs.split({400, 200}, {800, 400}, true)
	testing.expect_value(t, lerr, vs.Split_Error.None)

	ab_snap, ab_err := vs.split({400, 200}, {800, 400}, false)
	testing.expect_value(t, ab_err, vs.Split_Error.None)
	testing.expect_value(t, ab_snap.seam, 400)
	testing.expect_value(t, ab_snap.bar.height, f64(0))
	blank, bok := vspx_blank_render(t, &f, {800, 400})
	if !bok {return}
	defer delete(blank)
	// Baseline: the would-be bar rows carry only the clear color.
	for y in ([3]int{layout.seam, layout.seam + 5, 399}) {
		testing.expect(t, vspx_near(vspx_pixel(blank, 800, 400, y), {0, 0, 0, 1}), "absent baseline keeps the clear color in the bar rows")
	}

	// Ex prompt: unboxed prefix+body, no badge fill anywhere in the bar.
	snap := vim.Snapshot{has_prompt = true, prompt_kind = .Ex, prompt_text = "wq"}
	ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
	if !testing.expectf(t, perr == .None, "prepare_bar prompt: %v", perr) {return}
	img, stats, ok := vspx_render(t, &f, &p, ticket, {800, 400})
	if !ok {return}
	defer delete(img)
	testing.expect(t, !stats.badge, "prompt mode is unboxed")
	_, badge_found := vspx_find_run(stats, .Badge)
	testing.expect(t, !badge_found, "prompt mode emits no badge run")
	prefix, pok := vspx_find_run(stats, .Prefix)
	body, bok2 := vspx_find_run(stats, .Body)
	testing.expect(t, pok && bok2, "prompt emits prefix and body runs")
	testing.expect_value(t, string(prefix.bytes[:prefix.length]), ":")
	testing.expect_value(t, string(body.bytes[:body.length]), "wq")
	testing.expect(t, vspx_near(vspx_pixel(img, 800, 400, 399), theme.background), "custom background at the bottom row")
	testing.expect(t, vspx_near(vspx_pixel(img, 800, 400, stats.seam + 1), theme.border), "custom border row")
	testing.expect(t, vspx_near(vspx_pixel(img, 800, 400, stats.seam - 1), {0, 0, 0, 1}), "no bleed above the seam")
	_, body_ink := vspx_cell_counts(img, 800, body.scissor, theme.background, theme.text)
	testing.expect(t, body_ink > 0, "prompt body has ink inside its scissor")
	badge_fill, _ := vspx_cell_counts(img, 800, {0, u32(stats.seam), 800, 400}, theme.badge_bg, theme.badge_text)
	testing.expect_value(t, badge_fill, 0)
	// No bleed right of the body cell: background, not ink or clear.
	if int(body.scissor[2]) + 2 < 800 {
		mid_y := int((body.scissor[1] + body.scissor[3]) / 2)
		testing.expect(t, vspx_near(vspx_pixel(img, 800, int(body.scissor[2]) + 2, mid_y), theme.background), "no ink bleeds past the body scissor")
	}
	// The present bar differs from the absent baseline in its rows.
	testing.expect(t, !vspx_near(vspx_pixel(img, 800, 400, 399), {0, 0, 0, 1}), "present bar rows differ from the absent baseline")

	// Search prompts in both directions stay unboxed with their prefix.
	for case_i in 0..<2 {
		kind := vim.Prompt_Kind.Search_Forward if case_i == 0 else .Search_Backward
		want_prefix := "/" if case_i == 0 else "?"
		ssnap := vim.Snapshot{has_prompt = true, prompt_kind = kind, prompt_text = "foo"}
		sticket, serr := vs.prepare_bar(&p, 1, ssnap, theme, layout)
		if !testing.expectf(t, serr == .None, "prepare_bar search prompt: %v", serr) {return}
		simg, sstats, sok := vspx_render(t, &f, &p, sticket, {800, 400})
		if !sok {return}
		defer delete(simg)
		sbody, sfound := vspx_find_run(sstats, .Body)
		testing.expect(t, !sstats.badge && sfound, "search prompt is unboxed")
		testing.expect_value(t, string(sbody.bytes[:sbody.length]), "foo")
		sprefix, _ := vspx_find_run(sstats, .Prefix)
		testing.expect_value(t, string(sprefix.bytes[:sprefix.length]), want_prefix)
	}

	// Overlong prompt: bounded to 512 bytes, truncated, tail-anchored ink.
	long_text: [600]u8
	for &b in long_text { b = 'x' }
	lsnap := vim.Snapshot{has_prompt = true, prompt_kind = .Search_Forward, prompt_text = string(long_text[:])}
	lticket, lerr2 := vs.prepare_bar(&p, 2, lsnap, theme, layout)
	if !testing.expectf(t, lerr2 == .None, "prepare_bar overlong prompt: %v", lerr2) {return}
	limg, lstats, lok := vspx_render(t, &f, &p, lticket, {800, 400})
	if !lok {return}
	defer delete(limg)
	lbody, lfound := vspx_find_run(lstats, .Body)
	testing.expect(t, lfound && lbody.truncated && lbody.length <= 512, "overlong prompt body is bounded and truncated")
	_, link := vspx_cell_counts(limg, 800, lbody.scissor, theme.background, theme.text)
	testing.expect(t, link > 0, "overlong prompt tail has ink inside its scissor")
}

// 1x, fractional and tiny geometries, plus a custom-theme badge fill oracle.
@(test)
test_vim_status_bar_pixels_scales :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	theme.badge_bg = {0.90, 0.10, 0.10, 1}
	cases := []struct { logical: [2]f64, pixels: [2]int } {
		{{400, 200}, {400, 200}},
		{{400, 200}, {600, 300}},
		{{60, 30}, {60, 30}},
		{{400, 200}, {800, 200}},
		{{400, 200}, {400, 400}},
	}
	snap := vim.Snapshot{label = "NORMAL", pending = "2g"}
	for c in cases {
		layout, lerr := vs.split(c.logical, c.pixels, true)
		testing.expect_value(t, lerr, vs.Split_Error.None)
		ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
		if !testing.expectf(t, perr == .None, "prepare_bar at %v: %v", c.pixels, perr) {return}
		img, stats, ok := vspx_render(t, &f, &p, ticket, c.pixels)
		if !ok {return}
		defer delete(img)
		w := c.pixels.x
		testing.expect_value(t, stats.seam, layout.seam)
		testing.expect(t, stats.badge && stats.draws == u64(stats.count), "scale case emits badge runs")
		testing.expect(t, vspx_near(vspx_pixel(img, w, w / 2, stats.seam), theme.border), "border row at this scale")
		testing.expect(t, vspx_near(vspx_pixel(img, w, w / 2, c.pixels.y - 1), theme.background), "bottom row at this scale")
		testing.expect(t, vspx_near(vspx_pixel(img, w, w / 2, 2), {0, 0, 0, 1}), "editor area keeps the clear color at this scale")
		badge, bfound := vspx_find_run(stats, .Badge)
		testing.expect(t, bfound, "badge run present at this scale")
		bfill, bink := vspx_cell_counts(img, w, badge.scissor, theme.badge_bg, theme.badge_text)
		testing.expect(t, bfill > 0 && bink > 0, "custom badge fill and ink at this scale")
		if stats.seam > 0 {
			testing.expect(t, vspx_near(vspx_pixel(img, w, w / 2, stats.seam - 1), {0, 0, 0, 1}), "no bleed above the seam at this scale")
		}
	}
}

// One hundred unchanged emissions across rotating slots perform no line
// builds, rasterizations, uploads or page allocations after the first frame.
@(test)
test_vim_status_bar_pixels_unchanged_zero_churn :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	layout, lerr := vs.split({400, 200}, {800, 400}, true)
	testing.expect_value(t, lerr, vs.Split_Error.None)
	snap := vim.Snapshot{label = "NORMAL", has_message = true, message = "Pattern not found: z", pending = "2g"}
	ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
	if !testing.expectf(t, perr == .None, "prepare_bar first: %v", perr) {return}
	img, _, ok := vspx_render(t, &f, &p, ticket, {800, 400})
	if !ok {return}
	defer delete(img)
	base := vs.cache_stats(&p)
	testing.expect(t, base.rasterizations > 0 && base.uploads > 0, "first frame rasterized and uploaded")
	for i in 0..<100 {
		// Two overlapping in-flight slots per iteration: the second lease is
		// acquired while the first is still Ready, so readers overlap.
		utickets: [2]vs.Ticket
		for k in 0..<2 {
			uticket, uerr := vs.prepare_bar(&p, (i + k) % 4, snap, theme, layout)
			if !testing.expectf(t, uerr == .None, "prepare_bar unchanged %d/%d: %v", i, k, uerr) {return}
			utickets[k] = uticket
		}
		held := vs.cache_stats(&p)
		testing.expectf(t, held.occupied_leases == 2, "overlapping unchanged leases held at frame %d", i)
		for k in 0..<2 {
			uimg, ustats, uok := vspx_render(t, &f, &p, utickets[k], {800, 400})
			if !uok {return}
			delete(uimg)
			testing.expect(t, ustats.draws == u64(ustats.count) && ustats.count > 0, "unchanged frame still emits every run")
			now := vs.cache_stats(&p)
			testing.expect_value(t, now.rasterizations, base.rasterizations)
			testing.expect_value(t, now.line_builds, base.line_builds)
			testing.expect_value(t, now.uploads, base.uploads)
			testing.expect_value(t, now.allocations, base.allocations)
			testing.expect(t, now.hits > base.hits, "unchanged frames hit the cache")
		}
		now := vs.cache_stats(&p)
		testing.expect(t, now.occupied_leases == 0 && now.reader_bits == 0, "unchanged frames retire cleanly")
		if !testing.expectf(t, now.rasterizations == base.rasterizations, "unchanged frame %d churned", i) {return}
	}
}

// A thousand distinct edits across two scales keep the cache inside its
// physical bounds: at most sixteen live textures and 32 MiB of texels.
@(test)
test_vim_status_bar_pixels_bounded_cache_stress :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	layout_a, _ := vs.split({400, 200}, {800, 400}, true)
	layout_b, _ := vs.split({400, 200}, {600, 300}, true)
	layouts := [2]vs.Split_Result{layout_a, layout_b}
	pending_buf: [16]u8
	theme_alt := theme
	theme_alt.text = {0.10, 0.90, 0.10, 1}
	// A delayed reader holds slot 0 (and pins its pages) across the whole
	// stress: every edit must still admit by evicting only unpinned pages.
	held_snap := vim.Snapshot{label = "NORMAL", pending = "held99"}
	held_ticket, herr := vs.prepare_bar(&p, 0, held_snap, theme, layout_a)
	if !testing.expectf(t, herr == .None, "prepare_bar held reader: %v", herr) {return}
	held_pages := vs.cache_stats(&p)
	testing.expect(t, held_pages.occupied_leases == 1 && held_pages.reader_bits != 0, "held reader pins its pages")
	for i in 0..<1000 {
		snap := vim.Snapshot{label = "NORMAL", pending = fmt.bprintf(pending_buf[:], "%dg", i)}
		use_theme := theme if i % 250 < 125 else theme_alt
		ticket, perr := vs.prepare_bar(&p, 1 + i % 3, snap, use_theme, layouts[i%2])
		if !testing.expectf(t, perr == .None, "prepare_bar edit %d: %v", i, perr) {return}
		testing.expect_value(t, vs.cancel(&p, ticket), vs.Error.None)
		// Bounds are asserted after every operation, with the reader held.
		cs := vs.cache_stats(&p)
		testing.expectf(t, cs.live_textures <= 16 && cs.valid_cells <= 16, "cache stays within sixteen pages at edit %d", i)
		testing.expectf(t, cs.texel_bytes <= 32 * 1024 * 1024, "texel bytes stay bounded at edit %d", i)
		testing.expectf(t, cs.occupied_leases == 1, "only the held reader remains at edit %d", i)
		if !testing.expectf(t, cs.live_textures <= 16 && cs.texel_bytes <= 32 * 1024 * 1024, "bounds held at edit %d", i) {return}
	}
	testing.expect_value(t, vs.cancel(&p, held_ticket), vs.Error.None)
	cs := vs.cache_stats(&p)
	testing.expect(t, cs.occupied_leases == 0 && cs.reader_bits == 0, "held reader released at the end")
	testing.expect(t, cs.evictions > 0, "stress actually evicted pages")
	testing.expect(t, cs.uploads >= 1000, "stress actually uploaded distinct pages")
}

// Too_Large raster shrinking: an overlong badge label atomically replaces
// with "?", and an overlong prompt body halves (suffix) until it fits.
@(test)
test_vim_status_bar_pixels_too_large_fallbacks :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	layout, lerr := vs.split({200, 100}, {1600, 800}, true)
	testing.expect_value(t, lerr, vs.Split_Error.None)

	long_label: [400]u8
	for &b in long_label { b = 'a' }
	snap := vim.Snapshot{label = string(long_label[:])}
	ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
	if !testing.expectf(t, perr == .None, "prepare_bar long badge: %v", perr) {return}
	img, stats, ok := vspx_render(t, &f, &p, ticket, {1600, 800})
	if !ok {return}
	defer delete(img)
	badge, bfound := vspx_find_run(stats, .Badge)
	testing.expect(t, bfound && badge.replaced, "oversized badge atoms to the ? fallback")
	testing.expect_value(t, string(badge.bytes[:badge.length]), "?")

	long_body: [500]u8
	for &b in long_body { b = 'a' }
	copy(long_body[496:], transmute([]u8)string("TAIL"))
	psnap := vim.Snapshot{has_prompt = true, prompt_kind = .Search_Forward, prompt_text = string(long_body[:])}
	pticket, perr_p := vs.prepare_bar(&p, 1, psnap, theme, layout)
	if !testing.expectf(t, perr_p == .None, "prepare_bar long prompt body: %v", perr_p) {return}
	pimg, pstats, pok := vspx_render(t, &f, &p, pticket, {1600, 800})
	if !pok {return}
	defer delete(pimg)
	body, body_found := vspx_find_run(pstats, .Body)
	testing.expect(t, body_found && body.truncated && body.length < 500, "oversized prompt body shrinks with truncation")
	// Suffix halving preserves the tail from index 0 (distinct prefix/tail
	// markers make prefix-vs-suffix truncation distinguishable).
	testing.expect_value(t, string(body.bytes[body.length - 4:body.length]), "TAIL")
	for c in body.bytes[0:body.length - 4] {
		testing.expect_value(t, c, u8('a'))
	}
}

// Equal candidates share a page only within the same retry policy. A ticket
// from before destroy+init stays stale afterwards.
@(test)
test_vim_status_bar_pixels_duplicate_sharing_and_stale :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	theme := vs.default_theme()
	shared := [4]f32{0.42, 0.42, 0.42, 1}
	theme.text = shared
	theme.message_text = shared
	theme.pending_text = shared
	layout, lerr := vs.split({400, 200}, {800, 400}, true)
	testing.expect_value(t, lerr, vs.Split_Error.None)
	// All four glyph runs use the same bytes, scale and color. Prefix and
	// message shorten from the right. Body and pending shorten from the left.
	// One upload would incorrectly combine policies. Four would miss both hits.
	snap := vim.Snapshot{has_prompt = true, prompt_kind = .Ex, prompt_text = ":",
	                     has_message = true, message = ":", pending = ":"}
	ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
	if !testing.expectf(t, perr == .None, "prepare_bar duplicate: %v", perr) {return}
	img, stats, ok := vspx_render(t, &f, &p, ticket, {800, 400})
	if !ok {return}
	defer delete(img)
	msg, mfound := vspx_find_run(stats, .Message)
	pend, pfound := vspx_find_run(stats, .Pending)
	testing.expect(t, mfound && pfound, "message and pending runs emitted")
	prefix, pre_ok := vspx_find_run(stats, .Prefix)
	body, body_ok := vspx_find_run(stats, .Body)
	testing.expect(t, pre_ok && body_ok, "prompt prefix and body emitted")
	testing.expect_value(t, stats.count, 4)
	testing.expect_value(t, msg.size, prefix.size)
	testing.expect_value(t, pend.size, body.size)
	after := vs.cache_stats(&p)
	testing.expect_value(t, after.uploads, u64(2))
	testing.expect_value(t, after.valid_cells, 2)
	testing.expect_value(t, after.hits, u64(2))
	testing.expect_value(t, after.misses, u64(2))
	testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "re-init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	_, emit_err := vs.emit(&p, ticket, nil, nil)
	testing.expect(t, emit_err != .None && vs.register(&p, ticket) != .None &&
		vs.cancel(&p, ticket) != .None && vs.retire(&p, ticket) != .None,
		"pre-destroy ticket stays stale after re-init")
	fresh, ferr := vs.prepare_bar(&p, 0, snap, theme, layout)
	testing.expect_value(t, ferr, vs.Error.None)
	testing.expect_value(t, vs.cancel(&p, fresh), vs.Error.None)
}

// Independent ink-mask oracle: rasterize the expected badge text directly
// through the public text API (no presenter), count its opaque-ish mask
// pixels, and require the rendered badge ink to track that independent
// mask — in ordering across strings and within a factor of two in count.
vspx_mask_count :: proc(t: ^testing.T, s: string, scale: [2]f64) -> int {
	line: text.Line
	if err := text.line_init(&line, s, "", 14, context.allocator); !testing.expect_value(t, err, text.Error.None) {return 0}
	defer text.line_destroy(&line)
	bm: text.Bitmap
	if err := text.rasterize(&bm, &line, {1, 1, 1, 1}, scale, context.allocator, 2 * 1024 * 1024); !testing.expect_value(t, err, text.Error.None) {return 0}
	defer text.bitmap_destroy(&bm)
	n := 0
	for y in 0..<bm.height {
		for x in 0..<bm.width {
			if bm.pixels[y * bm.stride + x * 4 + 3] >= 128 {n += 1}
		}
	}
	return n
}

@(test)
test_vim_status_bar_pixels_independent_ink_mask :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	layout, lerr := vs.split({400, 200}, {800, 400}, true)
	testing.expect_value(t, lerr, vs.Split_Error.None)
	cases := []struct { label: string, badge: string }{{"NORMAL", "-- NORMAL --"}, {"i", "-- i --"}}
	ink_counts: [2]int
	mask_counts: [2]int
	for c, ci in cases {
		mask_counts[ci] = vspx_mask_count(t, c.badge, {2, 2})
		testing.expectf(t, mask_counts[ci] > 0, "independent mask for %q is nonempty", c.badge)
		snap := vim.Snapshot{label = c.label}
		ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
		if !testing.expectf(t, perr == .None, "prepare_bar mask case %q: %v", c.label, perr) {return}
		img, stats, ok := vspx_render(t, &f, &p, ticket, {800, 400})
		if !ok {return}
		defer delete(img)
		badge, bfound := vspx_find_run(stats, .Badge)
		testing.expect(t, bfound, "badge run present for mask case")
		_, ink_counts[ci] = vspx_cell_counts(img, 800, badge.scissor, theme.badge_bg, theme.badge_text)
		testing.expectf(t, ink_counts[ci] > 0, "rendered badge ink for %q", c.label)
		// Rendered ink tracks the independent mask within a factor of two:
		// blended pixels nearer fg than bg are the alpha>=~0.5 mask pixels.
		testing.expectf(t, ink_counts[ci] * 2 >= mask_counts[ci] && ink_counts[ci] <= mask_counts[ci] * 2 + 64,
			"rendered ink %d tracks independent mask %d for %q", ink_counts[ci], mask_counts[ci], c.badge)
	}
	testing.expect(t, mask_counts[0] > mask_counts[1], "NORMAL mask outweighs i mask")
	testing.expect(t, ink_counts[0] > ink_counts[1], "rendered NORMAL ink outweighs rendered i ink")
}

vspx_role_fg :: proc(role: vs.Run_Role, theme: vs.Theme) -> [4]f32 {
	#partial switch role {
	case .Badge: return theme.badge_text
	case .Message: return theme.message_text
	case .Pending: return theme.pending_text
	}
	return theme.text
}

// Edge geometries: 1x1 (below = 0, text skipped), the below = 1..7 band
// sweep at fractional vertical scales, and ~25pt-tall windows at 1x/2x.
// Border/background expectations follow the design band formulas
// (b = min(B, round(sy)), below = B - b) computed from the split itself.
@(test)
test_vim_status_bar_pixels_edges :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	snap := vim.Snapshot{label = "NORMAL", pending = "2g"}
	cases := []struct { logical: [2]f64, pixels: [2]int } {
		{{1, 1}, {1, 1}},
		{{400, 1000}, {400, 40}},
		{{400, 1000}, {400, 80}},
		{{400, 1000}, {400, 100}},
		{{400, 1000}, {400, 160}},
		{{400, 1000}, {400, 200}},
		{{400, 1000}, {400, 240}},
		{{400, 1000}, {400, 280}},
		{{200, 25}, {200, 25}},
		{{200, 25}, {400, 50}},
		{{60, 30}, {60, 30}},
	}
	below_seen: [8]bool
	for c in cases {
		layout, lerr := vs.split(c.logical, c.pixels, true)
		testing.expect_value(t, lerr, vs.Split_Error.None)
		testing.expectf(t, layout.seam >= 0 && layout.seam <= c.pixels.y, "seam in range for %v", c.pixels)
		b_total := c.pixels.y - layout.seam
		border_h := min(b_total, int(math.round(layout.scale.y)))
		below := b_total - border_h
		if below >= 0 && below < len(below_seen) {below_seen[below] = true}
		ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
		if !testing.expectf(t, perr == .None, "prepare_bar edge %v: %v", c.pixels, perr) {return}
		img, stats, ok := vspx_render(t, &f, &p, ticket, c.pixels)
		if !ok {return}
		defer delete(img)
		testing.expect_value(t, stats.seam, layout.seam)
		w := c.pixels.x
		if below == 0 {
			testing.expect_value(t, stats.count, 0)
			testing.expect_value(t, stats.draws, u64(0))
		}
		if b_total > 0 {
			bottom := vspx_pixel(img, w, w / 2, c.pixels.y - 1)
			if below == 0 && border_h > 0 {
				testing.expect(t, vspx_near(bottom, theme.border), "below=0 bottom row is border")
			} else {
				testing.expect(t, vspx_near(bottom, theme.background), "bottom row is background")
			}
		}
		if layout.seam > 0 && layout.seam < c.pixels.y {
			testing.expect(t, vspx_near(vspx_pixel(img, w, w / 2, layout.seam - 1), {0, 0, 0, 1}), "no bleed above seam")
		}
		for i in 0..<stats.count {
			sc := stats.runs[i].scissor
			testing.expectf(t, int(sc[1]) >= layout.seam && int(sc[3]) <= c.pixels.y, "run scissor inside bar for %v", c.pixels)
		}
	}
	for b in 0..<8 {
		testing.expectf(t, below_seen[b], "sweep covered below=%d", b)
	}
}

// Distinct high-contrast foreground per role, blank gaps between cells,
// and an empty message residue: prompt text, message and pending each
// render in their own role color, and the gap pixels between runs carry
// only the bar background.
@(test)
test_vim_status_bar_pixels_roles_and_gaps :: proc(t: ^testing.T) {
	f: gt.Fixture
	if st := gt.init(&f); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {return}
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	renderer := gt.renderer(&f)
	if !testing.expect(t, renderer != nil && gm.ready(renderer), "borrowed renderer is ready") {return}
	p: vs.Presenter
	if e := vs.init(&p, renderer, context.allocator); !testing.expectf(t, e == .None, "status init: %v", e) {return}
	defer testing.expect_value(t, vs.destroy(&p), vs.Error.None)
	theme := vs.default_theme()
	theme.text = {1, 0, 0, 1}
	theme.message_text = {0, 1, 0, 1}
	theme.pending_text = {0, 0, 1, 1}
	theme.badge_text = {1, 1, 0, 1}
	layout, lerr := vs.split({400, 200}, {800, 400}, true)
	testing.expect_value(t, lerr, vs.Split_Error.None)

	// Prompt + message + pending: three role colors, gaps are background.
	snap := vim.Snapshot{has_prompt = true, prompt_kind = .Ex, prompt_text = "wq", has_message = true, message = "hello", pending = "2g"}
	ticket, perr := vs.prepare_bar(&p, 0, snap, theme, layout)
	if !testing.expectf(t, perr == .None, "prepare_bar roles: %v", perr) {return}
	img, stats, ok := vspx_render(t, &f, &p, ticket, {800, 400})
	if !ok {return}
	defer delete(img)
	for i in 0..<stats.count {
		run := stats.runs[i]
		_, ink := vspx_cell_counts(img, 800, run.scissor, theme.background, vspx_role_fg(run.role, theme))
		testing.expectf(t, ink > 0, "run %v renders in its role color", run.role)
	}
	// Blank gaps: between consecutive run scissors, mid-band pixels are
	// the bar background (no ink, no overlap).
	for i in 0..<(stats.count - 1) {
		a := stats.runs[i]
		b := stats.runs[i + 1]
		if int(b.scissor[0]) > int(a.scissor[2]) + 2 {
			gx := (int(a.scissor[2]) + int(b.scissor[0])) / 2
			gy := (int(a.scissor[1]) + int(a.scissor[3])) / 2
			testing.expectf(t, vspx_near(vspx_pixel(img, 800, gx, gy), theme.background), "blank gap between %v and %v", a.role, b.role)
		}
	}

	// Badge mode with no message: the residue between badge and pending
	// is blank background, and badge ink uses badge_text.
	bsnap := vim.Snapshot{label = "NORMAL", pending = "d"}
	bticket, berr := vs.prepare_bar(&p, 1, bsnap, theme, layout)
	if !testing.expectf(t, berr == .None, "prepare_bar badge gaps: %v", berr) {return}
	bimg, bstats, bok := vspx_render(t, &f, &p, bticket, {800, 400})
	if !bok {return}
	defer delete(bimg)
	badge, bfound := vspx_find_run(bstats, .Badge)
	pend, pfound := vspx_find_run(bstats, .Pending)
	testing.expect(t, bfound && pfound, "badge and pending runs present")
	if bfound && pfound && int(pend.scissor[0]) > int(badge.scissor[2]) + 4 {
		gx := (int(badge.scissor[2]) + int(pend.scissor[0])) / 2
		gy := (int(badge.scissor[1]) + int(badge.scissor[3])) / 2
		testing.expect(t, vspx_near(vspx_pixel(bimg, 800, gx, gy), theme.background), "empty message residue is blank background")
	}
	_, blink := vspx_cell_counts(bimg, 800, pend.scissor, theme.background, theme.pending_text)
	testing.expect(t, blink > 0, "pending renders in pending color")
	if bfound {
		bfill, bink := vspx_cell_counts(bimg, 800, badge.scissor, theme.badge_bg, theme.badge_text)
		testing.expect(t, bfill > 0 && bink > 0, "badge renders in badge_text color on badge_bg")
	}
}
