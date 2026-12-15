#+build darwin
package main

// An external consumer of odin/sprite_cache that uses only its public API, in the single
// active frame pattern of a library window: prepare input runs and labels together, center a
// run with the entry advance, skip draws without a texture, refuse to begin while a frame is
// outstanding, reconcile submission before retirement and release everything on abort or close.
// A deterministic fake backend stands in for CoreText and Metal; consumer_test.odin repeats the
// pattern with a real painter.
//
// `consumer` prints the final statistics and exits nonzero on any broken expectation.

import "core:fmt"
import "core:os"
import cache ".."
import gtext "../../../vendor/gekko/text"

HANDLES :: 64

Fake :: struct {
	next:      int,
	made:      int,
	destroyed: int,
	bad:       int,
	alive:     [HANDLES]bool,
}

fake_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: cache.Made, ok: bool) {
	f := (^Fake)(user)
	f.next += 1
	if f.next >= HANDLES {
		f.bad += 1
		return {}, false
	}
	f.alive[f.next] = true
	f.made += 1
	w := 8 if len(text) > 0 else 0
	bytes := 100 if len(text) > 0 else 0
	return cache.Made{sprite = gtext.Sprite{ready = true, width = w, height = w, left = f.next}, bytes = bytes, ascent = 10, descent = 3, advance = f64(len(text)) * 7},
		true
}

fake_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	f := (^Fake)(user)
	h := sprite.left
	if h <= 0 || h >= HANDLES || !f.alive[h] {
		f.bad += 1
		return
	}
	f.alive[h] = false
	f.destroyed += 1
	sprite^ = {}
}

Draw :: struct {
	sprite: ^gtext.Sprite,
	x:      f64,
}

Window :: struct {
	c:        cache.Cache,
	fake:     Fake,
	frame:    cache.Frame_Id,
	failures: int,
	skipped:  int,
	draws:    [16]Draw,
	ndraws:   int,
}

check :: proc(w: ^Window, ok: bool, what: string, args: ..any) {
	if !ok {
		w.failures += 1
		fmt.eprintf("consumer: FAILED: ")
		fmt.eprintfln(what, ..args)
	}
}

key :: proc(text: string, size: f64 = 14) -> cache.Key {
	return cache.Key{text = text, size = size, rgba = {1, 1, 1, 1}, scale = {2, 2}}
}

// One run or label: acquire, center when asked, skip textureless entries.
label :: proc(w: ^Window, text: string, center: f64 = -1) -> cache.Status {
	e, st := cache.acquire_frame(&w.c, w.frame, key(text))
	if st != .Ok {
		return st
	}
	if e.sprite.width == 0 {
		w.skipped += 1
		return .Ok
	}
	x := 4.0
	if center >= 0 {
		x = center - e.advance / 2
	}
	w.draws[w.ndraws] = Draw{&e.sprite, x}
	w.ndraws += 1
	return .Ok
}

begin :: proc(w: ^Window) -> cache.Status {
	w.ndraws = 0
	id, st := cache.begin_frame(&w.c)
	if st == .Ok {
		w.frame = id
	}
	return st
}

main :: proc() {
	w := new(Window)
	defer free(w)
	be := cache.Backend {
		user    = &w.fake,
		make    = fake_make,
		destroy = fake_destroy,
	}
	// Tiny budget: three nonempty sprites of 100 bytes fit.
	st := cache.init(&w.c, be, cache.Limits{capacity = 8, max_bytes = 350}, cache.Policy{mode = .Frame}, context.allocator)
	check(w, st == .Ok, "init %v", st)
	if st != .Ok {
		os.exit(1)
	}

	// Frame 1: repeated label, centered input run, an empty label without a texture.
	check(w, begin(w) == .Ok, "begin 1")
	check(w, label(w, "Library") == .Ok, "label")
	check(w, label(w, "Books 日本語") == .Ok, "second label")
	check(w, label(w, "Library") == .Ok, "repeated label")
	check(w, label(w, "入力 abc", 100) == .Ok, "centered input run")
	check(w, label(w, "") == .Ok, "empty label")
	check(w, w.ndraws == 4 && w.skipped == 1, "draws %d skipped %d", w.ndraws, w.skipped)
	check(w, w.draws[3].x == 100 - f64(len("入力 abc")) * 7 / 2, "centering by advance")
	check(w, w.draws[0].sprite == w.draws[2].sprite, "a repeated label shares one sprite")
	check(w, cache.seal_frame(&w.c, w.frame) == .Ok, "seal 1")
	// The host has not seen the frame submitted yet, then submitted but unfinished: no new frame.
	_, busy := cache.begin_frame(&w.c)
	check(w, busy == .State, "begin while pending: %v", busy)
	check(w, cache.submit_frame(&w.c, w.frame) == .Ok, "submit 1")
	_, busy = cache.begin_frame(&w.c)
	check(w, busy == .State, "begin while inflight: %v", busy)
	check(w, !cache.destroy(&w.c), "close while inflight")
	check(w, cache.complete_frame(&w.c, w.frame) == .Ok, "complete 1")

	// Frame 2: everything held by the frame, so the next label cannot be admitted: abort.
	check(w, begin(w) == .Ok, "begin 2")
	for t in ([?]string{"Library", "Books 日本語", "入力 abc", ""}) {
		check(w, label(w, t) == .Ok, "warm %s", t)
	}
	check(w, label(w, "New A") == .Busy, "protected residents prevent admission")
	check(w, cache.abort_frame(&w.c, w.frame) == .Ok, "abort 2")
	check(w, cache.phase(&w.c) == .Idle, "idle after abort")

	// Frame 3: retried after the abort; the oldest unprotected residents make room. The encode
	// of this frame is abandoned, which discards it.
	check(w, begin(w) == .Ok, "begin 3")
	check(w, label(w, "New A") == .Ok, "retry A")
	check(w, label(w, "New B") == .Ok, "retry B")
	check(w, cache.seal_frame(&w.c, w.frame) == .Ok, "seal 3")
	check(w, cache.discard_frame(&w.c, w.frame) == .Ok, "discard 3")

	// Frame 4: the first label was evicted and is shaped again.
	check(w, begin(w) == .Ok, "begin 4")
	check(w, label(w, "Library") == .Ok, "relabel")
	check(w, cache.seal_frame(&w.c, w.frame) == .Ok, "seal 4")
	check(w, cache.submit_frame(&w.c, w.frame) == .Ok, "submit 4")
	check(w, cache.complete_frame(&w.c, w.frame) == .Ok, "complete 4")

	s := cache.stats(&w.c)
	check(w, s.hits == 5, "hits %d", s.hits)
	check(w, s.admissions == 7, "admissions %d", s.admissions)
	check(w, s.evictions == 3, "evictions %d", s.evictions)
	check(w, s.make_attempts == 8 && s.make_successes == 8, "makes %d/%d", s.make_attempts, s.make_successes)
	check(w, s.live == 4 && s.bytes == 300, "live %d bytes %d", s.live, s.bytes)
	ok, why := cache.verify_invariants(&w.c)
	check(w, ok, "invariants: %s", why)
	fmt.printfln("consumer: hits=%d admissions=%d evictions=%d live=%d bytes=%d", s.hits, s.admissions, s.evictions, s.live, s.bytes)

	check(w, cache.destroy(&w.c), "close")
	check(w, w.fake.made == 8 && w.fake.destroyed == 8 && w.fake.bad == 0, "ledger made %d destroyed %d bad %d", w.fake.made, w.fake.destroyed, w.fake.bad)
	if w.failures != 0 {
		fmt.eprintfln("consumer: %d failures", w.failures)
		os.exit(1)
	}
	fmt.println("consumer: ok")
}
