#+test
#+build darwin
package main

// The external single-frame pattern with a real Gekko painter and offscreen Metal, through the
// public API only: rendering, staging, submission, waiting and readback go through
// vendor/gekko/gputest and vendor/gekko/gpu. A missing device, a failed command or an empty
// image fails the test.

import "core:testing"
import cache ".."
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import gtext "../../../vendor/gekko/text"

@(test)
the_consumer_scenario_balances_its_fake_ledger :: proc(t: ^testing.T) {
	// main() exits the process, so the pattern is asserted again here through the same helpers.
	w := new(Window)
	defer free(w)
	be := cache.Backend {
		user    = &w.fake,
		make    = fake_make,
		destroy = fake_destroy,
	}
	testing.expect_value(t, cache.init(&w.c, be, cache.Limits{capacity = 4, max_bytes = 250}, cache.Policy{mode = .Frame}, context.allocator), cache.Status.Ok)
	testing.expect_value(t, begin(w), cache.Status.Ok)
	testing.expect_value(t, label(w, "A"), cache.Status.Ok)
	testing.expect_value(t, label(w, "B"), cache.Status.Ok)
	testing.expect_value(t, label(w, "C"), cache.Status.Busy) // two of 100 bytes fit; both are held by the frame
	testing.expect_value(t, cache.abort_frame(&w.c, w.frame), cache.Status.Ok)
	testing.expect_value(t, begin(w), cache.Status.Ok)
	testing.expect_value(t, label(w, "C"), cache.Status.Ok)
	testing.expect_value(t, cache.seal_frame(&w.c, w.frame), cache.Status.Ok)
	testing.expect_value(t, cache.discard_frame(&w.c, w.frame), cache.Status.Ok)
	testing.expect(t, cache.destroy(&w.c))
	testing.expect_value(t, w.fake.made, w.fake.destroyed)
	testing.expect_value(t, w.fake.bad, 0)
}

@(test)
a_real_painter_serves_the_single_frame_pattern :: proc(t: ^testing.T) {
	fixture: gt.Fixture
	if st := gt.init(&fixture); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		return
	}
	defer testing.expect_value(t, gt.destroy(&fixture), gt.Status.Ok)
	renderer := gt.renderer(&fixture)
	if !testing.expect(t, renderer != nil && gpu.ready(renderer), "borrowed renderer is ready") {
		return
	}
	painter := new(gtext.Painter)
	defer free(painter)
	if e := gtext.painter_init(painter, renderer); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		return
	}
	defer gtext.painter_destroy(painter)
	native := new(cache.Native)
	defer free(native)
	native^ = cache.Native {
		painter   = painter,
		allocator = context.allocator,
	}
	c: cache.Cache
	// 4096 entries and 64 MiB, the limits of the library window.
	if !testing.expect_value(t, cache.init(&c, cache.native_backend(native), cache.Limits{capacity = 4096, max_bytes = 64 << 20}, cache.Policy{mode = .Frame}, context.allocator), cache.Status.Ok) {
		return
	}
	destroyed := false
	defer if !destroyed {
		_ = cache.destroy(&c)
	}
	scale := [2]f64{2, 1} // unequal axes
	W, H :: 320, 48
	first: [W * H * 4]u8
	for pass in 0 ..< 3 {
		uploads := native.uploads
		id, st := cache.begin_frame(&c)
		if !testing.expect_value(t, st, cache.Status.Ok) {
			return
		}
		texts := [?]string{"Library 0123", "編集 日本語 ラベル", ""}
		draws: [3]gtext.Draw
		n := 0
		for text, i in texts {
			e, est := cache.acquire_frame(&c, id, cache.Key{text = text, size = 14, rgba = {1, 1, 1, 1}, scale = scale})
			if !testing.expect_value(t, est, cache.Status.Ok) {
				_ = cache.abort_frame(&c, id)
				return
			}
			if e == nil || e.sprite.texture == nil {
				testing.expect_value(t, text, "") // only the empty run is textureless
				continue
			}
			draws[n] = gtext.Draw {
				sprite   = &e.sprite,
				baseline = {8 + f64(i), 18 + f64(i) * 14},
				clip     = gpu.Rect{-1e6, -1e6, 2e6, 2e6},
			}
			n += 1
		}
		testing.expect_value(t, n, 2)
		if !testing.expect_value(t, cache.seal_frame(&c, id), cache.Status.Ok) {
			_ = cache.abort_frame(&c, id)
			return
		}
		pixels, ok := render(t, &fixture, painter, &c, id, draws[:n], W, H)
		if ok {
			// The corner is background: any other pixel is ink.
			ink := 0
			for i in 0 ..< W * H {
				if pixels[4 * i] != pixels[0] || pixels[4 * i + 1] != pixels[1] || pixels[4 * i + 2] != pixels[2] {
					ink += 1
				}
			}
			testing.expectf(t, ink > 60, "pass %d inked pixels %d", pass, ink)
			if pass == 0 {
				copy(first[:], pixels)
			} else {
				same := true
				for i in 0 ..< len(pixels) {
					if pixels[i] != first[i] {
						same = false
						break
					}
				}
				testing.expect(t, same, "warm frames paint identical pixels")
				testing.expect_value(t, native.uploads, uploads) // textures were reused, not rasterized again
			}
			delete(pixels)
		}
	}
	s := cache.stats(&c)
	testing.expect_value(t, s.admissions, u64(3))
	testing.expect_value(t, s.hits, u64(6))
	testing.expect_value(t, s.evictions, u64(0))
	testing.expect_value(t, cache.phase(&c), cache.Phase.Idle)
	ok, why := cache.verify_invariants(&c)
	testing.expectf(t, ok, "%s", why)
	destroyed = cache.destroy(&c)
	testing.expect(t, destroyed)
}

Cmd_State :: enum u8 {
	None,
	Recording, // begun and not submitted: discard
	Terminal, // submitted and waited to a terminal status: close
}

// Encodes the background clear and the draws into a private color on the fixture, reads it back
// as tight BGRA (freed by the caller) and completes the frame once the GPU finished it. Teardown
// order on every exit: command discard or close, color release, discard of a sealed unsubmitted
// frame.
render :: proc(
	t: ^testing.T,
	fixture: ^gt.Fixture,
	painter: ^gtext.Painter,
	c: ^cache.Cache,
	id: cache.Frame_Id,
	draws: []gtext.Draw,
	w, h: int,
) -> (
	pixels: []byte,
	ok: bool,
) {
	committed := false
	defer if !committed {
		_ = cache.discard_frame(c, id)
	}
	size := [2]int{w, h}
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
	if st := gt.make_color(fixture, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {
		return
	}
	color_made = true
	if st := gt.begin(fixture, &k, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
		return
	}
	cmd_state = .Recording
	enc, ost := gt.open(&k, .Clear, gpu.Clear_Color{0.1, 0.2, 0.3, 1})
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
	lw, lh := f64(w) / 2, f64(h) // scale {2, 1}
	if e := gtext.encode(painter, cmd, tex, {lw, lh}, draws); !testing.expectf(t, e == .None, "encode: %v", e) {
		return
	}
	if st := gt.stage_bgra(&k, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {
		return
	}
	if st := gt.commit(&k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		return
	}
	committed = true
	submitted := testing.expect_value(t, cache.submit_frame(c, id), cache.Status.Ok)
	if submitted {
		testing.expect_value(t, cache.phase(c), cache.Phase.Inflight)
		testing.expect(t, !cache.destroy(c), "close refuses while the frame is in flight")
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
	recoverable := submitted
	if !submitted && cache.active_frame(c) == id {
		// submit_frame was refused after the GPU work was drained: finish the legal pair only
		// if the frame is still ours, never discard committed work.
		#partial switch cache.phase(c) {
		case .Pending:
			recoverable = testing.expect_value(t, cache.submit_frame(c, id), cache.Status.Ok)
		case .Inflight:
			recoverable = true
		}
	}
	if recoverable {
		testing.expect_value(t, cache.complete_frame(c, id), cache.Status.Ok) // retired either way
	}
	if !good {
		return
	}
	plan := gt.plan_readback(w, h)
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
