#+build darwin
#+test
package main

// GPU-uploaded status-bar pixels through the public Gekko gputest fixture and the
// production presenter path (prepare_bar -> emit -> register -> retire) used by
// frames.odin in the shipping editor. No native handle is touched here: encoding,
// staging, submission, waiting and BGRA readback are all gputest operations. A
// missing Metal device fails the fixture init explicitly; there is no skip path.

import "core:math"
import "core:testing"
import gm "../../vendor/gekko/gpu"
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

// Count pixels in a scissor cell close to rgba (background fills) and pixels whose
// red channel is bright ink over the dark bar background.
vspx_cell_counts :: proc(img: []u8, w: int, scissor: [4]u32, rgba: [4]f32) -> (fill, ink: int) {
	for y in int(scissor[1])..<int(scissor[3]) {
		for x in int(scissor[0])..<int(scissor[2]) {
			px := vspx_pixel(img, w, x, y)
			if vspx_near(px, rgba) {fill += 1}
			if px[2] > 150 {ink += 1}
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
	bfill, bink := vspx_cell_counts(img, 800, badge.scissor, theme.badge_bg)
	testing.expect(t, bfill > 0 && bink > 0, "badge cell has background fill and ink")
	// Failed-search message and pending keys render as their own runs with ink.
	found_msg, found_pending := false, false
	for i in 0..<stats.count {
		run := stats.runs[i]
		if run.role == .Badge {continue}
		_, ink := vspx_cell_counts(img, 800, run.scissor, theme.background)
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
