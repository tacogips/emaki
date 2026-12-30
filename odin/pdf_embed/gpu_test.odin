#+test
#+build darwin
package pdf_embed

// Real Metal evidence for the Gekko lifecycle of gpu.odin, through the published gputest
// fixture: offscreen readback at 1x and 2x of decoded Page and Book content and of clipped
// overlays, stale submit, a newer revision of the same element id that must never read back
// the old asset, refusal to destroy while leases remain, drain through poll and rollback of
// a failed upload. Every readback compares pixels with values derived from the
// fixture constants and with a clear-color control. A skipped device fails the test.

import "core:sync"
import "core:testing"
import "core:time"
import eh "../element_host"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"
import gfx "../gekko/gpu"
import gt "../gekko/gputest"
import paths "../gekko/paths"
import text "../gekko/text"

PX_CLEAR :: [4]u8{51, 102, 153, 255} // the pass clear color {0.2, 0.4, 0.6, 1}
TARGET_LOGICAL :: [2]f64{248, 200}
SCALES :: [2]int{1, 2}

// The page slot fits its 4:3 crop exactly. The clip hides everything right of x = 160.
PAGE_SLOT :: Rect{10, 20, 200, 150}
PAGE_CLIP :: Rect{10, 20, 150, 150}
// A book slot ends at the target edge, so a catalog viewport matches the pass target.
BOOK_SLOT :: Rect{10, 8, 238, 192}
BOOK_CLIP :: Rect{10, 8, 120, 100}

// ---------------------------------------------------------------------------
// Rig, environment and pass

GRig :: struct {
	fixture: gt.Fixture,
	pp:      paths.Painter,
	tp:      text.Painter,
	gpu:     rd.Gpu,
}

grig_init :: proc(t: ^testing.T, r: ^GRig) -> bool {
	if !testing.expect_value(t, gt.init(&r.fixture), gt.Status.Ok) {
		return false
	}
	if e := paths.painter_init(&r.pp, gt.renderer(&r.fixture)); !testing.expectf(t, e == .None, "paths.painter_init %v", e) {
		testing.expect_value(t, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	if e := text.painter_init(&r.tp, gt.renderer(&r.fixture)); !testing.expectf(t, e == .None, "text.painter_init %v", e) {
		paths.painter_destroy(&r.pp)
		testing.expect_value(t, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	if e := rd.gpu_init(&r.gpu, gt.renderer(&r.fixture), &r.pp, &r.tp); !testing.expectf(t, e == .None, "gpu_init %v", e) {
		text.painter_destroy(&r.tp)
		paths.painter_destroy(&r.pp)
		testing.expect_value(t, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	return true
}

grig_destroy :: proc(t: ^testing.T, r: ^GRig) {
	rd.gpu_destroy(&r.gpu)
	text.painter_destroy(&r.tp)
	paths.painter_destroy(&r.pp)
	testing.expect_value(t, gt.destroy(&r.fixture), gt.Status.Ok)
}

// genv_init is env_init with the fixture's Metal device behind the cache and the rig's Gpu
// handed to init.
genv_init :: proc(t: ^testing.T, env: ^Env, rig: ^GRig, derive: Derive = {}) -> bool {
	what, ok := env_build(env, device = gfx.borrow_device(gt.renderer(&rig.fixture)), derive = derive, gpu = &rig.gpu)
	return testing.expect(t, ok, what)
}

// Pass is one offscreen render pass. Its address must stay stable from pass_begin on.
Pass :: struct {
	color: gt.Color,
	cmd:   gt.Command,
	enc:   ^gfx.Encoder,
	size:  [2]int,
}

pass_begin :: proc(t: ^testing.T, rig: ^GRig, scale: int, p: ^Pass) -> bool {
	p^ = {}
	p.size = {int(TARGET_LOGICAL[0]) * scale, int(TARGET_LOGICAL[1]) * scale}
	if !testing.expect_value(t, gt.make_color(&rig.fixture, &p.color, p.size, .Private), gt.Status.Ok) {
		return false
	}
	if !testing.expect_value(t, gt.begin(&rig.fixture, &p.cmd, &p.color, p.size), gt.Status.Ok) {
		testing.expect_value(t, gt.release_color(&p.color), gt.Status.Ok)
		return false
	}
	enc, st := gt.open(&p.cmd, .Clear, gfx.Clear_Color{0.2, 0.4, 0.6, 1})
	if !testing.expect_value(t, st, gt.Status.Ok) {
		testing.expect_value(t, gt.discard(&p.cmd), gt.Status.Ok)
		testing.expect_value(t, gt.release_color(&p.color), gt.Status.Ok)
		return false
	}
	p.enc = enc
	return true
}

// pass_discard drops an uncommitted pass, as a host does after a stale or failed frame.
pass_discard :: proc(t: ^testing.T, p: ^Pass) {
	testing.expect_value(t, gt.end(&p.cmd), gt.Status.Ok)
	testing.expect_value(t, gt.discard(&p.cmd), gt.Status.Ok)
	testing.expect_value(t, gt.release_color(&p.color), gt.Status.Ok)
}

Shot :: struct {
	w, h:  int,
	scale: int,
	px:    []u8, // RGBA, temp allocated
}

// pass_read commits the pass, waits for the command buffer and reads the target back.
pass_read :: proc(t: ^testing.T, p: ^Pass) -> (shot: Shot, ok: bool) {
	testing.expect_value(t, gt.end(&p.cmd), gt.Status.Ok)
	staged := gt.stage_bgra(&p.cmd, p.size)
	testing.expect_value(t, gt.commit(&p.cmd), gt.Status.Ok)
	waited := gt.wait(&p.cmd)
	if testing.expect_value(t, waited, gt.Status.Ok) && testing.expect_value(t, staged, gt.Status.Ok) {
		bytes, read := gt.take_bgra(&p.cmd, context.temp_allocator)
		if testing.expect_value(t, read, gt.Status.Ok) && testing.expect_value(t, len(bytes), p.size[0] * p.size[1] * 4) {
			for i := 0; i < len(bytes); i += 4 {
				bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
			}
			shot = Shot{p.size[0], p.size[1], p.size[0] / int(TARGET_LOGICAL[0]), bytes}
			ok = true
		}
	}
	testing.expect_value(t, gt.close(&p.cmd), gt.Status.Ok)
	testing.expect_value(t, gt.release_color(&p.color), gt.Status.Ok)
	return
}

GPU_WAIT_SECONDS :: 120

// Read the owner-thread job count alongside one locked snapshot of the worker state.
// lifetime: c borrows the embed fixture cache for this call.
gpu_wait_failed :: proc(t: ^testing.T, operation: string, c: ^pc.Page_Bitmap_Cache, leases: int) {
	jobs, queued, outstanding: int
	in_flight: bool
	if c != nil {
		jobs = pc.job_count(pc.cache_core(c))
		sync.mutex_lock(&c.mu)
		queued, outstanding, in_flight = len(c.queue), len(c.done), c.running
		sync.mutex_unlock(&c.mu)
	}
	testing.expectf(t, false,
		"%s timed out after %d s: leases=%d jobs=%d queued=%d outstanding=%d in_flight=%v",
		operation, GPU_WAIT_SECONDS, leases, jobs, queued, outstanding, in_flight)
}

// drain polls until nothing is pending. Metal can finish a command before the completion
// handler publishes its status, so the wait is bounded by elapsed time.
drain :: proc(t: ^testing.T, e: ^Embeds) -> bool {
	start := time.tick_now()
	for {
		left, err := poll(e)
		if !testing.expect_value(t, err, Error.None) {
			return false
		}
		if left == 0 {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > GPU_WAIT_SECONDS {
			gpu_wait_failed(t, "drain", e.cache, left)
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

// settle lets the cache workers finish and the registry deliver.
settle :: proc(t: ^testing.T, env: ^Env) -> bool {
	start := time.tick_now()
	for {
		_, res := rd.registry_poll(&env.reg)
		if !testing.expectf(t, res == .None, "registry_poll %v", res) {
			return false
		}
		if pc.job_count(pc.cache_core(&env.cache)) == 0 {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > GPU_WAIT_SECONDS {
			gpu_wait_failed(t, "settle", &env.cache, 0)
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

target_params :: proc(scale: int, clip: Rect) -> rd.Frame_Params {
	return rd.Frame_Params {
		logical = TARGET_LOGICAL,
		pixels = {int(TARGET_LOGICAL[0]) * scale, int(TARGET_LOGICAL[1]) * scale},
		clip = {f64(clip.x), f64(clip.y), f64(clip.w), f64(clip.h)},
	}
}

// shoot draws one frame of a slot through prepare, encode and submit, reads it back and
// drains. Registry leases and tickets must be balanced afterwards.
shoot :: proc(t: ^testing.T, rig: ^GRig, env: ^Env, tok: Token, ctx: eh.Context, scale: int, clip: Rect) -> (shot: Shot, ok: bool) {
	p: Pass
	if !pass_begin(t, rig, scale, &p) {
		return
	}
	h, perr := prepare(&env.e, tok, ctx, target_params(scale, clip))
	if !testing.expect_value(t, perr, Error.None) {
		pass_discard(t, &p)
		return
	}
	eerr, partial := encode(&env.e, h, p.enc, gt.target(&p.color))
	if !testing.expectf(t, eerr == .None && !partial, "encode %v partial %v at scale %d for %v", eerr, partial, scale, ctx.key) {
		pass_discard(t, &p)
		abort(&env.e, h)
		return
	}
	if !testing.expect_value(t, submit(&env.e, h, gt.handle(&p.cmd)), Error.None) {
		pass_discard(t, &p)
		abort(&env.e, h)
		return
	}
	shot, ok = pass_read(t, &p)
	if !drain(t, &env.e) {
		return {}, false
	}
	ok = testing.expect_value(t, env.reg.live_tickets, 0) && ok
	ok = testing.expect_value(t, env.reg.live_leases, 0) && ok
	ok = testing.expect_value(t, env.e.page_live, 0) && ok
	return
}

// ---------------------------------------------------------------------------
// Pixel oracle

shot_px :: proc(s: Shot, lx, ly: f64) -> [4]u8 {
	x, y := int(lx * f64(s.scale)), int(ly * f64(s.scale))
	o := 4 * (y * s.w + x)
	return {s.px[o], s.px[o + 1], s.px[o + 2], s.px[o + 3]}
}

near :: proc(a, b: [4]u8, tol: int) -> bool {
	for i in 0 ..< 4 {
		if abs(int(a[i]) - int(b[i])) > tol {
			return false
		}
	}
	return true
}

// over is an independent straight alpha source-over for an opaque destination pixel.
over :: proc(dst: [4]u8, src: [4]f32) -> [4]u8 {
	out: [4]u8
	for i in 0 ..< 3 {
		v := src[i] * src[3] + (f32(dst[i]) / 255) * (1 - src[3])
		out[i] = u8(clamp(v * 255 + 0.5, 0, 255))
	}
	out[3] = 255
	return out
}

@(test)
gpu_pixel_oracle_controls :: proc(t: ^testing.T) {
	base := [4]u8{0, 0, 0, 255}
	testing.expect_value(t, over(base, {1, 0, 0, 0.5}), [4]u8{128, 0, 0, 255})
	testing.expect(t, !near(over(base, {1, 0, 0, 0.5}), base, 3), "a missing overlay must fail the comparison")
	testing.expect(t, !near([4]u8{95, 95, 110, 255}, PX_CLEAR, 6), "decoded content differs from the clear color")
}

// page_expected is the fixture pixel of page 2 at a logical position of the page slot. The
// crop starts a quarter into the page on both axes and spans half of it.
page_expected :: proc(lx, ly: f64) -> [4]u8 {
	return page_expected_blue(lx, ly, PAGE2_BLUE)
}

// The fixture blue channel is 60 + 50 * page index, so the page of each asset is told apart.
PAGE2_BLUE :: 110
PAGE3_BLUE :: 160

page_expected_blue :: proc(lx, ly: f64, blue: u8) -> [4]u8 {
	u := 0.25 + 0.5 * (lx - f64(PAGE_SLOT.x)) / f64(PAGE_SLOT.w)
	v := 0.25 + 0.5 * (ly - f64(PAGE_SLOT.y)) / f64(PAGE_SLOT.h)
	return {u8(u * 255), u8(v * 255), blue, 255}
}

// ---------------------------------------------------------------------------
// Page

@(test)
gpu_page_readback_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in SCALES {
		run_page_pixels(t, scale)
	}
}

run_page_pixels :: proc(t: ^testing.T, scale: int) {
	rig: GRig
	if !grig_init(t, &rig) {
		return
	}
	defer grig_destroy(t, &rig)
	env: Env
	if !genv_init(t, &env, &rig) {
		return
	}
	defer env_destroy(t, &env)
	key := key_page2(77)
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key)
	if !ok {
		return
	}
	ctx := eh.Context{h, 1, key}
	testing.expect_value(t, layout(&env.e, r.token, PAGE_SLOT, PAGE_CLIP), Error.None)

	base, bok := shoot(t, &rig, &env, r.token, ctx, scale, PAGE_CLIP)
	if !bok {
		return
	}
	// Decoded content, not a label: two visible points of the page 2 gradient.
	left := shot_px(base, 60, 57.5)
	right := shot_px(base, 140, 132.5)
	testing.expectf(t, near(left, page_expected(60, 57.5), 6), "decoded pixel %v want %v", left, page_expected(60, 57.5))
	testing.expectf(t, near(right, page_expected(140, 132.5), 6), "decoded pixel %v want %v", right, page_expected(140, 132.5))
	testing.expectf(t, !near(left, right, 20), "content is not a flat color: %v %v", left, right)
	// Outside the slot and right of the clip nothing is painted.
	testing.expect_value(t, shot_px(base, 3, 3), PX_CLEAR)
	testing.expect_value(t, shot_px(base, 240, 190), PX_CLEAR)
	testing.expectf(t, near(shot_px(base, 190, 57.5), PX_CLEAR, 2), "clipped content: %v", shot_px(base, 190, 57.5))
	testing.expectf(t, !near(shot_px(base, 150, 57.5), PX_CLEAR, 6), "content just inside the clip: %v", shot_px(base, 150, 57.5))

	// A highlight on the shown page spans the whole crop but is clipped like the content.
	hs := []page.Page_Highlight{{id = 1, page = 1, rects = []page.Norm_Rect{{2500, 2500, 7500, 7500}}, rgba = {1, 1, 0, 0.5}}}
	testing.expect_value(t, set_highlights(&env.e, r.token, hs), Error.None)
	lit, lok := shoot(t, &rig, &env, r.token, ctx, scale, PAGE_CLIP)
	if !lok {
		return
	}
	tinted := shot_px(lit, 60, 57.5)
	want := over(left, {1, 1, 0, 0.5})
	testing.expectf(t, near(tinted, want, 5), "highlight blend %v want %v", tinted, want)
	testing.expectf(t, !near(tinted, left, 8), "highlight control: %v equals the untinted %v", tinted, left)
	testing.expectf(t, near(shot_px(lit, 190, 57.5), PX_CLEAR, 2), "the overlay is clipped with the content: %v", shot_px(lit, 190, 57.5))
	testing.expectf(t, near(shot_px(lit, 3, 3), PX_CLEAR, 2), "the overlay stays inside the slot")

	// A highlight of another page paints nothing, and clearing removes the overlay.
	other := []page.Page_Highlight{{id = 2, page = 3, rects = []page.Norm_Rect{{2500, 2500, 7500, 7500}}, rgba = {1, 0, 0, 1}}}
	testing.expect_value(t, set_highlights(&env.e, r.token, other), Error.None)
	other_shot, fok := shoot(t, &rig, &env, r.token, ctx, scale, PAGE_CLIP)
	if !fok {
		return
	}
	testing.expectf(t, near(shot_px(other_shot, 60, 57.5), left, 3), "another page's highlight must not paint")
	testing.expect_value(t, set_highlights(&env.e, r.token, nil), Error.None)
	cleared, cok := shoot(t, &rig, &env, r.token, ctx, scale, PAGE_CLIP)
	if !cok {
		return
	}
	testing.expectf(t, near(shot_px(cleared, 60, 57.5), left, 3), "clearing the highlights removes the overlay")

	st := gpu_stats(&env.e)
	testing.expect_value(t, st.uploads, 4)
	testing.expect_value(t, st.texture_releases, st.uploads)
	testing.expect_value(t, st.retired, 4)
}

@(test)
gpu_page_stale_submit_refused_destroy_and_drain :: proc(t: ^testing.T) {
	rig: GRig
	if !grig_init(t, &rig) {
		return
	}
	defer grig_destroy(t, &rig)
	env: Env
	if !genv_init(t, &env, &rig) {
		return
	}
	defer env_destroy(t, &env)
	key := key_page2(77)
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key)
	if !ok {
		return
	}
	ctx := eh.Context{h, 1, key}
	params := target_params(1, PAGE_CLIP)
	testing.expect_value(t, layout(&env.e, r.token, PAGE_SLOT, PAGE_CLIP), Error.None)

	// A highlight change between encode and submit makes the encoded frame stale. The
	// frame is discarded by submit and its texture is released at once.
	p: Pass
	if !pass_begin(t, &rig, 1, &p) {
		return
	}
	f, perr := prepare(&env.e, r.token, ctx, params)
	if !testing.expect_value(t, perr, Error.None) {
		pass_discard(t, &p)
		return
	}
	testing.expect_value(t, env.e.page_live, 1)
	eerr, partial := encode(&env.e, f, p.enc, gt.target(&p.color))
	testing.expectf(t, eerr == .None && !partial, "encode %v %v", eerr, partial)
	hs := []page.Page_Highlight{{id = 1, page = 1, rects = []page.Norm_Rect{{0, 0, 5000, 5000}}, rgba = {1, 0, 0, 1}}}
	testing.expect_value(t, set_highlights(&env.e, r.token, hs), Error.None)
	testing.expect_value(t, submit(&env.e, f, gt.handle(&p.cmd)), Error.Stale)
	pass_discard(t, &p)
	testing.expect_value(t, env.e.page_live, 0)
	testing.expect_value(t, gpu_stats(&env.e).stale, 1)
	testing.expect_value(t, gpu_stats(&env.e).texture_releases, 1)
	testing.expect(t, !abort(&env.e, f), "a discarded handle is gone")
	testing.expect_value(t, submit(&env.e, f, nil), Error.Stale)
	// The opaque highlight of the stale stage would cover the sampled pixel of the last
	// stage. Clear it so the submitted frame shows the decoded page itself.
	testing.expect_value(t, set_highlights(&env.e, r.token, nil), Error.None)

	// A hidden slot refuses a new frame, and hiding after prepare stales encode.
	if !pass_begin(t, &rig, 1, &p) {
		return
	}
	f2, p2err := prepare(&env.e, r.token, ctx, params)
	if !testing.expect_value(t, p2err, Error.None) {
		pass_discard(t, &p)
		return
	}
	testing.expect_value(t, set_visible(&env.e, r.token, false), Error.None)
	_, herr := prepare(&env.e, r.token, ctx, params)
	testing.expect_value(t, herr, Error.Hidden)
	e2, _ := encode(&env.e, f2, p.enc, gt.target(&p.color))
	testing.expect_value(t, e2, Error.Stale)
	pass_discard(t, &p)
	testing.expect_value(t, set_visible(&env.e, r.token, true), Error.None)
	testing.expect_value(t, env.e.page_live, 0)
	testing.expect_value(t, gpu_stats(&env.e).stale, 2)

	// An unsubmitted frame can be aborted exactly once.
	f3, p3err := prepare(&env.e, r.token, ctx, params)
	if !testing.expect_value(t, p3err, Error.None) {
		return
	}
	testing.expect_value(t, destroy(&env.e), Error.Pending)
	testing.expect(t, abort(&env.e, f3))
	testing.expect(t, !abort(&env.e, f3))
	testing.expect_value(t, env.e.page_live, 0)

	// A submitted frame keeps its texture until poll sees the command buffer finish.
	// destroy refuses with .Pending, changes nothing and the value stays usable.
	if !pass_begin(t, &rig, 1, &p) {
		return
	}
	f4, p4err := prepare(&env.e, r.token, ctx, params)
	if !testing.expect_value(t, p4err, Error.None) {
		pass_discard(t, &p)
		return
	}
	e4, part4 := encode(&env.e, f4, p.enc, gt.target(&p.color))
	testing.expectf(t, e4 == .None && !part4, "encode %v %v", e4, part4)
	testing.expect_value(t, submit(&env.e, f4, gt.handle(&p.cmd)), Error.None)
	testing.expect(t, !abort(&env.e, f4), "a submitted frame is not abortable")
	testing.expect_value(t, destroy(&env.e), Error.Pending)
	testing.expect_value(t, pending(&env.e), 1)
	_, serr := snapshot(&env.e, r.token)
	testing.expect_value(t, serr, Error.None)
	before := gpu_stats(&env.e)
	testing.expect_value(t, before.retired, 0)
	testing.expect_value(t, before.texture_releases, before.uploads - 1)
	shot, sok := pass_read(t, &p)
	if sok {
		testing.expectf(t, near(shot_px(shot, 60, 57.5), page_expected(60, 57.5), 6), "the submitted frame drew the page")
	}
	if drain(t, &env.e) {
		testing.expect_value(t, gpu_stats(&env.e).texture_releases, before.uploads)
		testing.expect_value(t, gpu_stats(&env.e).retired, 1)
		testing.expect_value(t, pending(&env.e), 0)
	}
	st := gpu_stats(&env.e)
	testing.expect_value(t, st.uploads, st.texture_releases)
}

// The same element id, 77, is reported again at a newer revision with another asset.
NEW_REVISION_PAGE :: "doc.pdf#page=3&crop=0.25,0.25,0.75,0.75"
REVISION_PROBE :: [2]f64{60, 57.5} // a logical point inside the clip of the page slot
REVISION_PROBE_FAR :: [2]f64{140, 132.5}

@(test)
gpu_page_new_revision_never_reads_back_old_pixels :: proc(t: ^testing.T) {
	for scale in SCALES {
		run_new_revision_pixels(t, scale)
	}
}

// run_new_revision_pixels prepares and encodes a frame of the old asset, reports a newer
// revision of the same element id and submits. The pixels that reach the host must be the
// clear color: they are measured before any status is asserted, so a guard that lets the
// stale frame through shows as a pixel mismatch. Then the fresh revision is read back.
run_new_revision_pixels :: proc(t: ^testing.T, scale: int) {
	rig: GRig
	if !grig_init(t, &rig) {
		return
	}
	defer grig_destroy(t, &rig)
	env: Env
	if !genv_init(t, &env, &rig) {
		return
	}
	defer env_destroy(t, &env)
	old_key := key_page2(77)
	new_key := eh.Key{77, "pdf-page", NEW_REVISION_PAGE}
	h := host_with(t, &env, 1, []eh.Key{old_key})
	r, ok := resolve_ok(t, &env, h, 1, old_key)
	if !ok {
		return
	}
	old_ctx := eh.Context{h, 1, old_key}
	testing.expect_value(t, layout(&env.e, r.token, PAGE_SLOT, PAGE_CLIP), Error.None)

	// Control: the old asset reads back as its own decoded pixel, which is not the clear color.
	probe, far := REVISION_PROBE, REVISION_PROBE_FAR
	base, bok := shoot(t, &rig, &env, r.token, old_ctx, scale, PAGE_CLIP)
	if !bok {
		return
	}
	old_px := shot_px(base, probe[0], probe[1])
	testing.expectf(t, near(old_px, page_expected_blue(probe[0], probe[1], PAGE2_BLUE), 6), "old asset pixel %v", old_px)
	testing.expectf(t, !near(old_px, PX_CLEAR, 6), "old asset control equals the clear color: %v", old_px)

	// The old frame is prepared and encoded, then the same id gets a newer revision.
	p: Pass
	if !pass_begin(t, &rig, scale, &p) {
		return
	}
	f, perr := prepare(&env.e, r.token, old_ctx, target_params(scale, PAGE_CLIP))
	if !testing.expect_value(t, perr, Error.None) {
		pass_discard(t, &p)
		return
	}
	eerr, partial := encode(&env.e, f, p.enc, gt.target(&p.color))
	if !testing.expectf(t, eerr == .None && !partial, "encode %v partial %v", eerr, partial) {
		pass_discard(t, &p)
		abort(&env.e, f)
		return
	}
	testing.expect_value(t, report(&env.e, h, 2, []eh.Key{new_key}), Error.None)
	serr := submit(&env.e, f, gt.handle(&p.cmd))

	// What the host presents. A refused submit discards the encoded old pass and presents a
	// pass without the frame. An accepted one commits the pass, old pixels included.
	published: Shot
	pub_ok: bool
	if serr == .None {
		published, pub_ok = pass_read(t, &p)
	} else {
		pass_discard(t, &p)
		if !pass_begin(t, &rig, scale, &p) {
			return
		}
		published, pub_ok = pass_read(t, &p)
	}
	if !pub_ok {
		drain(t, &env.e)
		return
	}
	stale_px := shot_px(published, probe[0], probe[1])
	if !testing.expectf(t, near(stale_px, PX_CLEAR, 2), "stale revision readback pixel %v want %v", stale_px, PX_CLEAR) {
		// The frame may be pending on the command buffer, so settle it before the teardown.
		drain(t, &env.e)
		return
	}

	// The refusal itself: the frame is gone, aborted nothing twice, nothing stays leased.
	testing.expect_value(t, serr, Error.Stale)
	testing.expect_value(t, gpu_stats(&env.e).stale, 1)
	testing.expect(t, !abort(&env.e, f), "a discarded handle is gone")
	testing.expect_value(t, submit(&env.e, f, nil), Error.Stale)
	if !drain(t, &env.e) {
		return
	}
	testing.expect_value(t, env.e.page_live, 0)
	testing.expect_value(t, env.reg.live_tickets, 0)
	testing.expect_value(t, env.reg.live_leases, 0)

	// The old binding is gone. The new revision resolves and reads back its own asset.
	_, serr2 := prepare(&env.e, r.token, old_ctx, target_params(scale, PAGE_CLIP))
	testing.expect_value(t, serr2, Error.Stale)
	nr, nok := resolve_ok(t, &env, h, 2, new_key)
	if !nok {
		return
	}
	testing.expect_value(t, layout(&env.e, nr.token, PAGE_SLOT, PAGE_CLIP), Error.None)
	fresh, fok := shoot(t, &rig, &env, nr.token, eh.Context{h, 2, new_key}, scale, PAGE_CLIP)
	if !fok {
		return
	}
	for pt in ([2][2]f64{probe, far}) {
		got := shot_px(fresh, pt[0], pt[1])
		want := page_expected_blue(pt[0], pt[1], PAGE3_BLUE)
		testing.expectf(t, near(got, want, 6), "new revision pixel %v want %v at %v", got, want, pt)
		testing.expectf(t, !near(got, page_expected_blue(pt[0], pt[1], PAGE2_BLUE), 20), "new revision shows the old asset: %v at %v", got, pt)
	}
	st := gpu_stats(&env.e)
	testing.expect_value(t, st.uploads, 3)
	testing.expect_value(t, st.texture_releases, st.uploads)
}

@(test)
gpu_page_upload_failure_rolls_back_and_retries :: proc(t: ^testing.T) {
	rig: GRig
	if !grig_init(t, &rig) {
		return
	}
	defer grig_destroy(t, &rig)
	env: Env
	if !genv_init(t, &env, &rig) {
		return
	}
	defer env_destroy(t, &env)
	key := key_page2(77)
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key)
	if !ok {
		return
	}
	ctx := eh.Context{h, 1, key}
	params := target_params(1, PAGE_CLIP)
	testing.expect_value(t, layout(&env.e, r.token, PAGE_SLOT, PAGE_CLIP), Error.None)
	testing.expect_value(t, gpu_inject(&env.e, Gpu_Inject{fail_upload_at = 1}), Error.None)
	_, perr := prepare(&env.e, r.token, ctx, params)
	testing.expect_value(t, perr, Error.Backend)
	testing.expect_value(t, env.e.page_live, 0)
	testing.expect_value(t, len(env.e.frames), 0)
	testing.expect_value(t, gpu_stats(&env.e).upload_failures, 1)
	// Invalid targets fail before any upload.
	bad := params
	bad.pixels = {0, 0}
	_, berr := prepare(&env.e, r.token, ctx, bad)
	testing.expect_value(t, berr, Error.Invalid)
	testing.expect_value(t, gpu_stats(&env.e).uploads, 1)
	// The next attempt succeeds and draws.
	shot, sok := shoot(t, &rig, &env, r.token, ctx, 1, PAGE_CLIP)
	if sok {
		testing.expectf(t, near(shot_px(shot, 60, 57.5), page_expected(60, 57.5), 6), "retry draws the page")
	}
	testing.expect_value(t, gpu_stats(&env.e).texture_releases, 1)
	// An Embeds value without host GPU resources refuses to prepare.
	var_e: Embeds
	testing.expect_value(t, init(&var_e, env.alloc, eh.Provider{user = &env, acquire = env_acquire, drop = env_drop}), Error.None)
	_, nerr := prepare(&var_e, r.token, ctx, params)
	testing.expect_value(t, nerr, Error.No_Gpu)
	testing.expect_value(t, destroy(&var_e), Error.None)
}

// ---------------------------------------------------------------------------
// Books

// Scan summarizes the readback of a book inside and outside the host clip.
Scan :: struct {
	decoded:       int, // pixels whose blue channel is that of a fixture page
	min_r, max_r:  int, // red range of the decoded pixels
	outside_dirty: int, // pixels outside the clip that differ from the clear color
}

FOCUS_BAND :: [4]u8{0x31, 0x5f, 0xd4, 255}

// The crop 0.25..0.75 maps the page red ramp 0..255 onto about 64..191. The margins allow for
// filtering against the clear color and the focus band at a card edge.
CROP_RED_MIN :: 45
CROP_RED_MAX :: 210

scan_book :: proc(s: Shot, clip: Rect, blues: []int) -> (out: Scan) {
	out.min_r, out.max_r = 255, 0
	for y in 0 ..< s.h {
		for x in 0 ..< s.w {
			o := 4 * (y * s.w + x)
			p := [4]u8{s.px[o], s.px[o + 1], s.px[o + 2], s.px[o + 3]}
			lx, ly := f32(x) / f32(s.scale), f32(y) / f32(s.scale)
			if lx < clip.x || ly < clip.y || lx >= clip.x + clip.w || ly >= clip.y + clip.h {
				if !near(p, PX_CLEAR, 2) {
					out.outside_dirty += 1
				}
				continue
			}
			if near(p, FOCUS_BAND, 2) {
				continue
			}
			for b in blues {
				if abs(int(p[2]) - b) <= 3 {
					out.decoded += 1
					out.min_r = min(out.min_r, int(p[0]))
					out.max_r = max(out.max_r, int(p[0]))
					break
				}
			}
		}
	}
	return
}

// settled_shot draws until the cache delivered decoded images, since the first frames show
// paper while the workers run.
settled_shot :: proc(t: ^testing.T, rig: ^GRig, env: ^Env, tok: Token, ctx: eh.Context, scale: int, blues: []int) -> (shot: Shot, scan: Scan, ok: bool) {
	for _ in 0 ..< 8 {
		shot, ok = shoot(t, rig, env, tok, ctx, scale, BOOK_CLIP)
		if !ok {
			return
		}
		scan = scan_book(shot, BOOK_CLIP, blues)
		if scan.decoded > 100 {
			return
		}
		if !settle(t, env) {
			return shot, scan, false
		}
	}
	testing.expectf(t, false, "no decoded content after settling: %d pixels", scan.decoded)
	return shot, scan, false
}

BOOK_BLUES := []int{110, 160, 210} // pages 2 to 4 of the fixture

@(test)
gpu_reader_book_readback_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in SCALES {
		run_book_pixels(t, scale, BOOK, BOOK_BLUES, false)
	}
}

@(test)
gpu_catalog_book_readback_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in SCALES {
		run_book_pixels(t, scale, CATALOG_BOOK, BOOK_BLUES, false)
	}
}

// run_book_pixels draws a book at one scale, checks the decoded content and the inherited
// clip, then overlays a translucent highlight on its first page and checks the exact blend.
run_book_pixels :: proc(t: ^testing.T, scale: int, spec: string, blues: []int, cropped: bool) {
	rig: GRig
	if !grig_init(t, &rig) {
		return
	}
	defer grig_destroy(t, &rig)
	env: Env
	if !genv_init(t, &env, &rig, Derive{id = crop_derive}) {
		return
	}
	defer env_destroy(t, &env)
	key := eh.Key{91, "pdf-book", spec}
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key)
	if !ok {
		return
	}
	ctx := eh.Context{h, 1, key}
	testing.expect_value(t, layout(&env.e, r.token, BOOK_SLOT, BOOK_CLIP, f64(scale)), Error.None)
	base, scan, sok := settled_shot(t, &rig, &env, r.token, ctx, scale, blues)
	if !sok {
		return
	}
	testing.expect_value(t, scan.outside_dirty, 0)
	testing.expectf(t, scan.decoded > 100, "decoded pixels %d", scan.decoded)
	if cropped {
		testing.expectf(t, scan.min_r >= CROP_RED_MIN && scan.max_r <= CROP_RED_MAX, "the crop limits the red range, got %d..%d", scan.min_r, scan.max_r)
	}

	first := r.lo
	hs := []page.Page_Highlight{{id = 1, page = first, rects = []page.Norm_Rect{{0, 0, 10000, 10000}}, rgba = {1, 0, 0, 0.5}}}
	testing.expect_value(t, set_highlights(&env.e, r.token, hs), Error.None)
	lit, lok := shoot(t, &rig, &env, r.token, ctx, scale, BOOK_CLIP)
	if !lok {
		return
	}
	changed, bad := 0, 0
	for y in 0 ..< base.h {
		for x in 0 ..< base.w {
			lx, ly := f64(x) / f64(scale), f64(y) / f64(scale)
			a := shot_px(base, lx, ly)
			b := shot_px(lit, lx, ly)
			inside := lx >= f64(BOOK_CLIP.x) && ly >= f64(BOOK_CLIP.y) && lx < f64(BOOK_CLIP.x + BOOK_CLIP.w) && ly < f64(BOOK_CLIP.y + BOOK_CLIP.h)
			if !inside {
				if !near(b, PX_CLEAR, 2) {
					bad += 1
				}
				continue
			}
			if !near(a, b, 8) {
				changed += 1
				if !near(b, over(a, {1, 0, 0, 0.5}), 6) {
					bad += 1
				}
			}
		}
	}
	testing.expectf(t, changed > 50, "the highlight tinted %d pixels", changed)
	testing.expectf(t, bad == 0, "%d pixels are not the exact blend or leak outside the clip", bad)

	// Clearing replaces the overlay.
	testing.expect_value(t, set_highlights(&env.e, r.token, nil), Error.None)
	cleared, cok := shoot(t, &rig, &env, r.token, ctx, scale, BOOK_CLIP)
	if !cok {
		return
	}
	drift := 0
	for y in 0 ..< base.h {
		for x in 0 ..< base.w {
			o := 4 * (y * base.w + x)
			if !near({base.px[o], base.px[o + 1], base.px[o + 2], base.px[o + 3]}, {cleared.px[o], cleared.px[o + 1], cleared.px[o + 2], cleared.px[o + 3]}, 3) {
				drift += 1
			}
		}
	}
	testing.expect_value(t, drift, 0)
}

@(test)
gpu_cropped_catalog_book_readback_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in SCALES {
		run_book_pixels(t, scale, "doc.pdf#pages=2-4&view=catalog" + CROP_SPEC, BOOK_BLUES, true)
	}
}

@(test)
gpu_cropped_reader_book_readback_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in SCALES {
		run_book_pixels(t, scale, "doc.pdf#pages=2-4" + CROP_SPEC, BOOK_BLUES, true)
	}
}

// Two slots share one cropped Page_Source adapter with disjoint ranges. Each draws its own
// pages at both scales, and the second keeps drawing after the first retires.
@(test)
gpu_cropped_slots_share_an_adapter_through_the_gpu_path :: proc(t: ^testing.T) {
	rig: GRig
	if !grig_init(t, &rig) {
		return
	}
	defer grig_destroy(t, &rig)
	env: Env
	if !genv_init(t, &env, &rig, Derive{id = crop_derive}) {
		return
	}
	defer env_destroy(t, &env)
	ka := eh.Key{81, "pdf-book", CROP_FIRST_CATALOG}
	kb := eh.Key{82, "pdf-book", CROP_SECOND_CATALOG}
	ha := host_with(t, &env, 1, []eh.Key{ka})
	hb := host_with(t, &env, 1, []eh.Key{kb})
	ra, oka := resolve_ok(t, &env, ha, 1, ka)
	rb, okb := resolve_ok(t, &env, hb, 1, kb)
	if !oka || !okb {
		return
	}
	adapters, refs := crop_adapters(&env.e)
	testing.expect_value(t, adapters, 1)
	testing.expect_value(t, refs, 2)
	ctxa := eh.Context{ha, 1, ka}
	ctxb := eh.Context{hb, 1, kb}
	first := []int{60, 110} // pages 1 and 2
	second := []int{160, 210} // pages 3 and 4
	for scale in SCALES {
		testing.expect_value(t, layout(&env.e, ra.token, BOOK_SLOT, BOOK_CLIP, f64(scale)), Error.None)
		testing.expect_value(t, layout(&env.e, rb.token, BOOK_SLOT, BOOK_CLIP, f64(scale)), Error.None)
		_, sa, aok := settled_shot(t, &rig, &env, ra.token, ctxa, scale, first)
		_, sb, bok := settled_shot(t, &rig, &env, rb.token, ctxb, scale, second)
		if !aok || !bok {
			return
		}
		testing.expectf(t, sa.min_r >= CROP_RED_MIN && sa.max_r <= CROP_RED_MAX, "first slot is cropped: %d..%d", sa.min_r, sa.max_r)
		testing.expectf(t, sb.min_r >= CROP_RED_MIN && sb.max_r <= CROP_RED_MAX, "second slot is cropped: %d..%d", sb.min_r, sb.max_r)
		testing.expect_value(t, sa.outside_dirty + sb.outside_dirty, 0)
	}
	// Retiring the first slot leaves the shared state to the second.
	testing.expect_value(t, release(&env.e, ha), Error.None)
	adapters, refs = crop_adapters(&env.e)
	testing.expect_value(t, adapters, 1)
	testing.expect_value(t, refs, 1)
	// The slot keeps the 2x layout of the loop above, so the pass must match it.
	_, sb2, ok2 := settled_shot(t, &rig, &env, rb.token, ctxb, SCALES[len(SCALES) - 1], second)
	if ok2 {
		testing.expectf(t, sb2.decoded > 100 && sb2.outside_dirty == 0, "the second slot draws after the first retired")
	}
	testing.expect_value(t, release(&env.e, hb), Error.None)
	adapters, refs = crop_adapters(&env.e)
	testing.expect_value(t, adapters, 0)
	testing.expect_value(t, refs, 0)
}

@(test)
gpu_reader_book_stale_submit_abort_and_destroy_refusal :: proc(t: ^testing.T) {
	book_lifecycle(t, BOOK)
}

@(test)
gpu_catalog_book_stale_submit_abort_and_destroy_refusal :: proc(t: ^testing.T) {
	book_lifecycle(t, CATALOG_BOOK)
}

// book_lifecycle checks that an unsubmitted Book frame holds a registry ticket, that stale
// and aborted frames release it at once and that destroy refuses while it is held.
book_lifecycle :: proc(t: ^testing.T, spec: string) {
	rig: GRig
	if !grig_init(t, &rig) {
		return
	}
	defer grig_destroy(t, &rig)
	env: Env
	if !genv_init(t, &env, &rig) {
		return
	}
	defer env_destroy(t, &env)
	key := eh.Key{92, "pdf-book", spec}
	h := host_with(t, &env, 1, []eh.Key{key})
	r, ok := resolve_ok(t, &env, h, 1, key)
	if !ok {
		return
	}
	ctx := eh.Context{h, 1, key}
	params := target_params(1, BOOK_CLIP)
	testing.expect_value(t, layout(&env.e, r.token, BOOK_SLOT, BOOK_CLIP, 1), Error.None)

	// Before any layout or while hidden nothing is prepared.
	testing.expect_value(t, set_visible(&env.e, r.token, false), Error.None)
	_, herr := prepare(&env.e, r.token, ctx, params)
	testing.expect_value(t, herr, Error.Hidden)
	testing.expect_value(t, set_visible(&env.e, r.token, true), Error.None)

	// Stale submit: a highlight change after encode discards the frame and its ticket.
	p: Pass
	if !pass_begin(t, &rig, 1, &p) {
		return
	}
	f, perr := prepare(&env.e, r.token, ctx, params)
	if !testing.expect_value(t, perr, Error.None) {
		pass_discard(t, &p)
		return
	}
	testing.expect_value(t, env.reg.live_tickets, 1)
	eerr, partial := encode(&env.e, f, p.enc, gt.target(&p.color))
	testing.expectf(t, eerr == .None && !partial, "encode %v %v", eerr, partial)
	hs := []page.Page_Highlight{{id = 1, page = r.lo, rects = []page.Norm_Rect{{0, 0, 5000, 5000}}, rgba = {1, 0, 0, 1}}}
	testing.expect_value(t, set_highlights(&env.e, r.token, hs), Error.None)
	testing.expect_value(t, submit(&env.e, f, gt.handle(&p.cmd)), Error.Stale)
	pass_discard(t, &p)
	testing.expect_value(t, env.reg.live_tickets, 0)
	testing.expect_value(t, env.reg.live_leases, 0)
	testing.expect(t, !abort(&env.e, f))

	// An unsubmitted frame refuses destroy. Aborting releases the ticket once.
	f2, p2err := prepare(&env.e, r.token, ctx, params)
	if !testing.expect_value(t, p2err, Error.None) {
		return
	}
	testing.expect_value(t, destroy(&env.e), Error.Pending)
	testing.expect(t, abort(&env.e, f2))
	testing.expect(t, !abort(&env.e, f2))
	testing.expect_value(t, env.reg.live_tickets, 0)
	testing.expect_value(t, env.reg.live_leases, 0)

	// A frame of a retired binding is stale at encode. The caller still aborts nothing.
	if !pass_begin(t, &rig, 1, &p) {
		return
	}
	f3, p3err := prepare(&env.e, r.token, ctx, params)
	if !testing.expect_value(t, p3err, Error.None) {
		pass_discard(t, &p)
		return
	}
	testing.expect_value(t, report(&env.e, h, 2, nil), Error.None)
	e3, _ := encode(&env.e, f3, p.enc, gt.target(&p.color))
	testing.expect_value(t, e3, Error.Stale)
	pass_discard(t, &p)
	testing.expect_value(t, env.reg.live_tickets, 0)
	testing.expect_value(t, env.reg.live_leases, 0)
	testing.expect_value(t, prepare_stale(&env, r.token, ctx, params), Error.Stale)
	testing.expect_value(t, gpu_stats(&env.e).stale, 2)
}

prepare_stale :: proc(env: ^Env, tok: Token, ctx: eh.Context, params: rd.Frame_Params) -> Error {
	_, err := prepare(&env.e, tok, ctx, params)
	return err
}
