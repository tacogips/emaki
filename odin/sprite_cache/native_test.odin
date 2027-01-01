#+test
#+build darwin
package emaki_sprite_cache

// Real Metal and CoreText through the public Gekko gputest fixture. Rendering, staging,
// submission, waiting and readback go through vendor/gekko/gputest and vendor/gekko/gpu only:
// this file holds no native handle, selector or copy command of its own. A missing device, a failed
// command or a mismatch against the independent CPU model fails the test; there is no skip
// path. Run with MTL_DEBUG_LAYER=1 and MTL_DEBUG_LAYER_ERROR_MODE=assert (check.py does):
// validation errors then abort the run.

import "core:fmt"
import "core:math"
import "core:testing"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import gtext "../../vendor/gekko/text"

// One stable heap address per rig, used on its creating thread, never copied.
Gpu :: struct {
	fixture:  gt.Fixture,
	renderer: ^gpu.Renderer, // borrowed from the fixture
	painter:  gtext.Painter,
	native:   Native,
}

gpu_open :: proc(t: ^testing.T, g: ^Gpu) -> bool {
	if st := gt.init(&g.fixture); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		return false
	}
	g.renderer = gt.renderer(&g.fixture)
	if !testing.expect(t, g.renderer != nil && gpu.ready(g.renderer), "borrowed renderer is ready") {
		testing.expect_value(t, gt.destroy(&g.fixture), gt.Status.Ok)
		return false
	}
	if e := gtext.painter_init(&g.painter, g.renderer); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		testing.expect_value(t, gt.destroy(&g.fixture), gt.Status.Ok)
		return false
	}
	g.native = Native {
		painter   = &g.painter,
		allocator = context.allocator,
	}
	return true
}

// The painter first, the fixture (and with it the renderer) last.
gpu_close :: proc(t: ^testing.T, g: ^Gpu) {
	gtext.painter_destroy(&g.painter)
	testing.expect_value(t, gt.destroy(&g.fixture), gt.Status.Ok)
}

Run :: struct {
	text: string,
	size: f64,
	pen:  [2]f64,
}

RUNS :: [?]Run{{"Latin Run 0123", 14, {8, 20}}, {"編集 日本語 title", 16, {8.5, 41.25}}}
WHITE :: [4]f32{1, 1, 1, 1}
BACKGROUND :: gpu.Clear_Color{0.1, 0.2, 0.3, 1}

Case :: struct {
	name:         string,
	lw, lh:       f64,
	pw, ph:       int,
}

CASES :: [?]Case{{"1x", 160, 48, 160, 48}, {"2x", 160, 48, 320, 96}, {"unequal 2x1", 160, 48, 320, 48}}

Cmd_State :: enum u8 {
	None,
	Recording, // begun and not submitted: discard
	Terminal, // submitted and waited to a terminal status: close
}

// Encodes the background and the draws into a private color, reads it back as tight BGRA and
// reports the commands' completion. With a frame cache, the frame is submitted right after the
// commit and completed only when the GPU finished it. Teardown order on every exit: command
// discard or close, color release, discard of a sealed unsubmitted frame.
render :: proc(
	t: ^testing.T,
	g: ^Gpu,
	c: Case,
	draws: []gtext.Draw,
	cache: ^Cache,
	id: Frame_Id,
) -> (
	pixels: []byte,
	ok: bool,
) {
	committed := false
	defer if cache != nil && !committed {
		_ = discard_frame(cache, id)
	}
	size := [2]int{c.pw, c.ph}
	color: gt.Color
	color_made := false
	defer if color_made {
		testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	}
	k: gt.Command
	cmd_state := Cmd_State.None
	defer {
		switch cmd_state {
		case .None:
		case .Recording:
			testing.expect_value(t, gt.discard(&k), gt.Status.Ok)
		case .Terminal:
			testing.expect_value(t, gt.close(&k), gt.Status.Ok)
		}
	}
	if st := gt.make_color(&g.fixture, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {
		return
	}
	color_made = true
	if st := gt.begin(&g.fixture, &k, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
		return
	}
	cmd_state = .Recording
	// The background clear, then the sprites on the same command. The clear encoder is ended
	// exactly once before the text painter opens its own.
	enc, ost := gt.open(&k, .Clear, BACKGROUND)
	if !testing.expectf(t, ost == .Ok && enc != nil, "gputest.open: %v", ost) {
		return
	}
	if st := gt.end(&k); !testing.expectf(t, st == .Ok, "gputest.end: %v", st) {
		return
	}
	cmd := gt.handle(&k)
	tex := gt.target(&color)
	if !testing.expect(t, cmd != nil && tex != nil, "command handle and target") {
		return
	}
	if e := gtext.encode(&g.painter, cmd, tex, {c.lw, c.lh}, draws); !testing.expectf(t, e == .None, "encode: %v", e) {
		return
	}
	if st := gt.stage_bgra(&k, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {
		return
	}
	if st := gt.commit(&k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		return
	}
	committed = true
	submitted := false
	if cache != nil {
		if testing.expect_value(t, submit_frame(cache, id), Status.Ok) {
			submitted = true
			testing.expect_value(t, phase(cache), Phase.Inflight)
			testing.expect(t, !destroy(cache), "close refuses while the GPU may still sample")
		}
	}
	st := gt.wait(&k)
	for st == .Pending {
		st = gt.wait(&k)
	}
	if st != .Ok && st != .GPU_Error {
		// Ownership or phase violation: pending resources must not be freed.
		testing.fail_now(t, "gputest.wait contract violation")
	}
	cmd_state = .Terminal
	good := st == .Ok
	testing.expectf(t, good, "command status %v", st)
	if cache != nil {
		recoverable := submitted
		if !submitted && active_frame(cache) == id {
			// submit_frame was refused after the GPU work was drained: finish the legal pair
			// only if the frame is still ours, never discard committed work.
			#partial switch phase(cache) {
			case .Pending:
				recoverable = testing.expect_value(t, submit_frame(cache, id), Status.Ok)
			case .Inflight:
				recoverable = true
			}
		}
		if recoverable {
			testing.expect_value(t, complete_frame(cache, id), Status.Ok) // retired either way
		}
	}
	if !good {
		return
	}
	plan := gt.plan_readback(size.x, size.y)
	if !testing.expect_value(t, plan.decision, gt.Readback_Decision.Ok) {
		return
	}
	bytes, tst := gt.take_bgra(&k)
	if !testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) {
		return
	}
	if !testing.expectf(t, len(bytes) == plan.packed, "readback length %d want %d", len(bytes), plan.packed) {
		delete(bytes)
		return
	}
	return bytes, true
}

// Source-over of independently rasterized, premultiplied bitmaps in B, G, R, A.
model :: proc(c: Case, draws: []gtext.Draw, bitmaps: []^gtext.Bitmap) -> [][4]f64 {
	img := make([][4]f64, c.pw * c.ph)
	for &p in img {
		p = {math.round(BACKGROUND.blue * 255), math.round(BACKGROUND.green * 255), math.round(BACKGROUND.red * 255), math.round(BACKGROUND.alpha * 255)}
	}
	sx, sy := f64(c.pw) / c.lw, f64(c.ph) / c.lh
	for d, i in draws {
		bm := bitmaps[i]
		if gtext.bitmap_empty(bm) {
			continue
		}
		ox := int(math.floor(d.baseline.x * sx + 0.5)) + bm.left
		oy := int(math.floor(d.baseline.y * sy + 0.5)) + bm.top
		for y in max(oy, 0) ..< min(oy + bm.height, c.ph) {
			for x in max(ox, 0) ..< min(ox + bm.width, c.pw) {
				o := (y - oy) * bm.stride + (x - ox) * 4
				a := f64(bm.pixels[o + 3]) / 255
				dst := &img[y * c.pw + x]
				for k in 0 ..< 4 {
					dst[k] = f64(bm.pixels[o + k]) + dst[k] * (1 - a)
				}
			}
		}
	}
	return img
}

FULL :: gpu.Rect{-1e6, -1e6, 2e6, 2e6}

expect_image :: proc(t: ^testing.T, name: string, c: Case, pixels: []byte, want: [][4]f64) {
	bad, ink := 0, 0
	bg := [4]u8{u8(math.round(BACKGROUND.blue * 255)), u8(math.round(BACKGROUND.green * 255)), u8(math.round(BACKGROUND.red * 255)), 255}
	for i in 0 ..< c.pw * c.ph {
		differs := false
		for k in 0 ..< 4 {
			if abs(f64(pixels[4 * i + k]) - want[i][k]) > 2 {
				differs = true
			}
		}
		if differs {
			bad += 1
		}
		if pixels[4 * i] != bg[0] || pixels[4 * i + 1] != bg[1] || pixels[4 * i + 2] != bg[2] {
			ink += 1
		}
	}
	testing.expectf(t, bad == 0, "%s: %d pixels differ from the independent CPU model", name, bad)
	testing.expectf(t, ink > 40, "%s: only %d inked pixels", name, ink)
}

// One geometry case over the shared cache and painter: two passes, the second warm. Every
// initialized bitmap is destroyed before its line on every exit.
run_case :: proc(t: ^testing.T, g: ^Gpu, cache: ^Cache, c: Case) {
	runs := RUNS
	scale, sok := gtext.scale_for_target(c.lw, c.lh, c.pw, c.ph)
	if !testing.expectf(t, sok, "%s: scale", c.name) {
		return
	}
	// Independent reference bitmaps (not through the cache).
	lines: [len(runs)]gtext.Line
	bms: [len(runs)]gtext.Bitmap
	refs: [len(runs)]^gtext.Bitmap
	line_ok: [len(runs)]bool
	bm_ok: [len(runs)]bool
	defer for i in 0 ..< len(runs) {
		if bm_ok[i] {
			gtext.bitmap_destroy(&bms[i])
		}
		if line_ok[i] {
			gtext.line_destroy(&lines[i])
		}
	}
	for run, i in runs {
		lst := gtext.line_init(&lines[i], run.text, "", run.size)
		if !testing.expect_value(t, lst, gtext.Error.None) {
			return
		}
		line_ok[i] = true
		rst := gtext.rasterize(&bms[i], &lines[i], WHITE, scale)
		if !testing.expect_value(t, rst, gtext.Error.None) {
			return
		}
		bm_ok[i] = true
		refs[i] = &bms[i]
	}
	var_frames: [2][len(runs)]^Entry
	var_tex: [len(runs)]^gpu.Texture
	for pass in 0 ..< 2 {
		uploads, hits := g.native.uploads, stats(cache).hits
		id, st := begin_frame(cache)
		if !testing.expect_value(t, st, Status.Ok) {
			return
		}
		draws: [len(runs)]gtext.Draw
		for run, i in runs {
			e, est := acquire_frame(cache, id, Key{run.text, run.size, WHITE, scale, {}})
			if !testing.expect_value(t, est, Status.Ok) || !testing.expect(t, e != nil, "acquired entry") {
				_ = abort_frame(cache, id)
				return
			}
			var_frames[pass][i] = e
			testing.expect_value(t, e.bytes, bms[i].stride * bms[i].height)
			testing.expect(t, e.advance > 0)
			draws[i] = gtext.Draw{sprite = &e.sprite, baseline = run.pen, clip = FULL}
			if pass == 0 {
				var_tex[i] = e.sprite.texture
			} else {
				testing.expect(t, e == var_frames[0][i], "warm frame reuses the entry")
				testing.expect(t, e.sprite.texture == var_tex[i], "warm frame reuses the texture")
			}
		}
		if !testing.expect_value(t, seal_frame(cache, id), Status.Ok) {
			_ = abort_frame(cache, id)
			return
		}
		pixels, ok := render(t, g, c, draws[:], cache, id)
		if ok {
			want := model(c, draws[:], refs[:])
			expect_image(t, fmt.tprintf("%s pass %d", c.name, pass), c, pixels, want)
			delete(want)
			delete(pixels)
		}
		if pass == 1 {
			testing.expect_value(t, g.native.uploads, uploads) // a warm frame uploads nothing
			testing.expect_value(t, stats(cache).hits, hits + u64(len(runs)))
		}
	}
}

@(test)
frame_sprites_match_the_independent_model_and_warm_frames_reuse_textures :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	g := new(Gpu)
	defer free(g)
	if !gpu_open(t, g) {
		return
	}
	defer gpu_close(t, g)
	cache: Cache
	if !testing.expect_value(t, init(&cache, native_backend(&g.native), Limits{64, 64 << 20}, FRAME, context.allocator), Status.Ok) {
		return
	}
	destroyed := false
	defer if !destroyed {
		_ = destroy(&cache)
	}
	for c in CASES {
		run_case(t, g, &cache, c)
		free_all(context.temp_allocator)
	}
	ok, why := verify_invariants(&cache)
	testing.expectf(t, ok, "%s", why)
	testing.expect_value(t, g.native.stage, Failure.None)
	destroyed = destroy(&cache)
	testing.expect(t, destroyed)
}

@(test)
eviction_after_completion_releases_real_textures :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	g := new(Gpu)
	defer free(g)
	if !gpu_open(t, g) {
		return
	}
	defer gpu_close(t, g)
	cache: Cache
	if !testing.expect_value(t, init(&cache, native_backend(&g.native), Limits{2, 64 << 20}, FRAME, context.allocator), Status.Ok) {
		return
	}
	destroyed := false
	defer if !destroyed {
		_ = destroy(&cache)
	}
	c := CASES[0]
	for i in 0 ..< 5 {
		id, bst := begin_frame(&cache)
		if !testing.expect_value(t, bst, Status.Ok) {
			return
		}
		e, st := acquire_frame(&cache, id, Key{fmt.tprintf("evict %d", i), 14, WHITE, {1, 1}, {}})
		if !testing.expect_value(t, st, Status.Ok) || !testing.expect(t, e != nil, "acquired entry") {
			_ = abort_frame(&cache, id)
			return
		}
		draws := [1]gtext.Draw{{sprite = &e.sprite, baseline = {8, 24}, clip = FULL}}
		if !testing.expect_value(t, seal_frame(&cache, id), Status.Ok) {
			_ = abort_frame(&cache, id)
			return
		}
		pixels, ok := render(t, g, c, draws[:], &cache, id)
		if ok {
			delete(pixels)
		}
	}
	free_all(context.temp_allocator)
	s := stats(&cache)
	testing.expect_value(t, s.evictions, u64(3))
	testing.expect_value(t, s.live, 2)
	testing.expect_value(t, g.native.uploads, u64(5))
	testing.expect_value(t, phase(&cache), Phase.Idle)
	destroyed = destroy(&cache)
	testing.expect(t, destroyed)
}

@(test)
slot_mode_holds_textures_until_release_with_real_sprites :: proc(t: ^testing.T) {
	g := new(Gpu)
	defer free(g)
	if !gpu_open(t, g) {
		return
	}
	defer gpu_close(t, g)
	cache: Cache
	if !testing.expect_value(t, init(&cache, native_backend(&g.native), Limits{2, 64 << 20}, Policy{mode = .Slots, slots = 2}, context.allocator), Status.Ok) {
		return
	}
	// Pins still held on an early return are released individually, then the cache is closed.
	a, b, c: ^Entry
	a_held, b_held, c_held := false, false, false
	destroyed := false
	defer if !destroyed {
		if a_held {
			_ = release_slot(&cache, a, 0)
		}
		if b_held {
			_ = release_slot(&cache, b, 1)
		}
		if c_held {
			_ = release_slot(&cache, c, 1)
		}
		_ = destroy(&cache)
	}
	sa, sb: Status
	a, sa = acquire_slot(&cache, Key{"slot a", 14, WHITE, {2, 2}, {}}, 0)
	a_held = sa == .Ok
	b, sb = acquire_slot(&cache, Key{"slot b", 14, WHITE, {2, 2}, {}}, 1)
	b_held = sb == .Ok
	if !testing.expect(t, sa == .Ok && sb == .Ok) {
		return
	}
	_, sc := acquire_slot(&cache, Key{"slot c", 14, WHITE, {2, 2}, {}}, 0)
	testing.expect_value(t, sc, Status.Busy)
	testing.expect_value(t, stats(&cache).live, 2)
	b_held = !release_slot(&cache, b, 1)
	testing.expect(t, !b_held) // out of order: only slot 1 completes
	sc2: Status
	c, sc2 = acquire_slot(&cache, Key{"slot c", 14, WHITE, {2, 2}, {}}, 1)
	c_held = sc2 == .Ok
	testing.expect_value(t, sc2, Status.Ok)
	if !c_held {
		return
	}
	testing.expect_value(t, stats(&cache).evictions, u64(1))
	testing.expect(t, a.sprite.texture != nil && c.sprite.texture != nil)
	testing.expect(t, !destroy(&cache))
	a_held = !release_slot(&cache, a, 0)
	c_held = !release_slot(&cache, c, 1)
	testing.expect(t, !a_held && !c_held)
	destroyed = destroy(&cache)
	testing.expect(t, destroyed)
}

@(test)
native_make_needs_a_ready_painter_and_maps_stages :: proc(t: ^testing.T) {
	late: gtext.Painter
	n := Native {
		painter   = &late,
		allocator = context.allocator,
	}
	m, ok := native_make(&n, "x", 12, WHITE, {1, 1})
	testing.expect(t, !ok && m == Made{})
	testing.expect_value(t, n.stage, Failure.Upload)
	testing.expect_value(t, n.failures[.Upload], u64(1))
	n.painter = nil
	_, ok = native_make(&n, "x", 12, WHITE, {1, 1})
	testing.expect(t, !ok)
	testing.expect_value(t, n.stage, Failure.Upload)
	testing.expect_value(t, native_failure(&n), Failure.Upload)

	g := new(Gpu)
	defer free(g)
	if !gpu_open(t, g) {
		return
	}
	defer gpu_close(t, g)
	// Shaping errors that are not allocation failures map to Shape.
	_, ok = native_make(&g.native, "x", 0, WHITE, {1, 1})
	testing.expect(t, !ok)
	testing.expect_value(t, g.native.stage, Failure.Shape)
	_, ok = native_make(&g.native, "x", 12, WHITE, {0, 1})
	testing.expect(t, !ok)
	testing.expect_value(t, g.native.stage, Failure.Raster)
	// A device allocation sweep: every failure inside shape or raster is reported as Allocation
	// and nothing leaks (the tracking allocator checks the rest).
	probe := Probe {
		backing = context.allocator,
		fail_at = -1,
	}
	g.native.allocator = probe_allocator(&probe)
	saw_failure, saw_success := false, false
	for k in 0 ..< 512 {
		probe.attempts = 0
		probe.fail_at = k
		made, mok := native_make(&g.native, "編集 sweep", 14, WHITE, {2, 2})
		if mok {
			saw_success = true
			testing.expect_value(t, g.native.stage, Failure.None)
			gtext.sprite_destroy(&made.sprite)
			break
		}
		saw_failure = true
		testing.expect_value(t, g.native.stage, Failure.Allocation)
	}
	testing.expect(t, saw_failure && saw_success)
	testing.expect(t, g.native.failures[.Allocation] > 0)
	// Zero ink retains advance with zero charge.
	g.native.allocator = {}
	empty, eok := native_make(&g.native, "", 14, WHITE, {2, 2})
	testing.expect(t, eok)
	testing.expect_value(t, empty.bytes, 0)
	gtext.sprite_destroy(&empty.sprite)
	spaces, sok := native_make(&g.native, "   ", 14, {1, 1, 1, 0}, {2, 2})
	testing.expect(t, sok)
	testing.expect_value(t, spaces.bytes >= 0, true)
	testing.expect(t, spaces.advance > 0)
	gtext.sprite_destroy(&spaces.sprite)
}

@(test)
native_label_measurements :: proc(t: ^testing.T) {
	g: Gpu
	if !gpu_open(t, &g) do return
	defer gpu_close(t, &g)
	for scale in ([2][2]f64{{1,1},{2,2}}) {
		cap := 0
		for label in ([2]string{"H","日本語"}) {
			made, ok := native_make(&g.native,label,13,WHITE,scale)
			if !testing.expect(t,ok) do return
			defer gtext.sprite_destroy(&made.sprite)
			line: gtext.Line
			if !testing.expect_value(t,gtext.line_init(&line,label,"",13),gtext.Error.None) do return
			defer gtext.line_destroy(&line)
			bm: gtext.Bitmap
			if !testing.expect_value(t,gtext.rasterize(&bm,&line,WHITE,scale),gtext.Error.None) do return
			defer gtext.bitmap_destroy(&bm)
			box := [2]int{bm.width,0}
			top := bm.height
			for y in 0 ..< bm.height {
				for x in 0 ..< bm.width {
					if bm.pixels[y*bm.stride+4*x+3] >= 64 {
						box = {min(box[0],x),max(box[1],x+1)}
						top = min(top,y)
					}
				}
			}
			if label=="H" do cap = -(bm.top+top)
			testing.expect(t,cap > 0)
			testing.expect_value(t,made.cap,cap)
			testing.expect_value(t,made.ink,box+[2]int{bm.left,bm.left})
		}
	}
}
