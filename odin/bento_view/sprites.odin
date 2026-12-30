#+build darwin
#+private
package bento_view

// Text sprites live in the shared sprite_cache: exact keys (text, size, baked straight RGBA
// and both raster scales), one pin per draw occurrence until the frame is released, and
// entry and byte bounds. The weight is not part of the baked pixels (the faux semibold draws
// one sprite twice), so it is not part of the key. Exhaustion by pinned entries surfaces as
// an explicit Limit, never by growing past the bounds.

import sc "../sprite_cache"

// sprites_init binds the shared cache to the painter's text painter, with one slot for its
// one in-flight frame. The Painter must keep its address while the cache is ready.
sprites_init :: proc(p: ^Painter, max_entries, max_bytes: int) -> Status {
	// lifetime: the Painter owns tp, native and sprites; painter_release destroys the cache
	// before tp, and the Painter is never copied while ready.
	p.native = sc.Native{painter = &p.tp, allocator = p.alloc}
	limits := sc.Limits{capacity = max_entries, max_bytes = max_bytes}
	switch sc.init(&p.sprites, sc.native_backend(&p.native), limits, sc.Policy{mode = .Slots, slots = 1}, p.alloc) {
	case .Ok:
		return .Ok
	case .Allocation:
		return .Allocation_Failed
	case .Invalid, .State, .Exhausted, .Busy, .Limit, .Failed:
	}
	return .Bad_Argument
}

// Destroys every entry. The caller drained or released every frame first, so no pin remains.
sprites_destroy :: proc(p: ^Painter) {
	released := sc.destroy(&p.sprites)
	assert(released, "a sprite is still pinned at painter release")
}

// sprite_get returns the entry for the key, pinned once for the caller. A hit creates
// nothing. On a miss the line is shaped, rasterized at `scale` and uploaded before the cache
// decides what to evict. The entry is borrowed until the matching sprite_unpin.
sprite_get :: proc(p: ^Painter, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (^sc.Entry, Status) {
	if !p.sprites.ready {
		return nil, .Not_Ready
	}
	e, st := sc.acquire_slot(&p.sprites, sc.Key{text = text, size = size, rgba = rgba, scale = scale}, 0)
	p.stats.sprite_hits = p.sprites.hits
	p.stats.sprite_misses = p.sprites.misses
	p.stats.sprite_evictions = p.sprites.evictions
	p.stats.sprite_high_water = max(p.stats.sprite_high_water, len(p.sprites.entries))
	switch st {
	case .Ok:
		return e, .Ok
	case .Busy:
		return nil, .Limit
	case .Limit, .Exhausted:
		return nil, .Limit
	case .Allocation:
		return nil, .Allocation_Failed
	case .Invalid, .State, .Failed:
	}
	return nil, .Text_Failed
}

// sprite_unpin releases one occurrence of an entry that sprite_get returned.
sprite_unpin :: proc(p: ^Painter, e: ^sc.Entry) {
	_ = sc.release_slot(&p.sprites, e, 0)
}

// Total outstanding pins (tests and the lifetime audit).
sprites_pin_count :: proc(p: ^Painter) -> u64 {
	return u64(sc.stats(&p.sprites).total_pins)
}

sprites_len :: proc(p: ^Painter) -> int {
	return len(p.sprites.entries)
}

sprites_bytes :: proc(p: ^Painter) -> int {
	return p.sprites.bytes
}
