#+build darwin
#+private
package bento_view

// Immutable text sprite cache. Entries are keyed by owned UTF-8 bytes, the text size, the
// baked straight RGBA (alpha included) and the actual raster scale per axis, so a scale or
// theme change can never reuse a stale sprite; equal hashes are confirmed by comparing the
// whole key. The weight is not part of the baked pixels (the faux semibold draws one sprite
// twice), so it is not part of the key. Each frame pins every entry it references until the
// frame is released; only unpinned entries are evicted, so a sprite is never destroyed
// while a submitted frame can still sample it. Entries are individually allocated so a
// gtext.Sprite address stays stable for the draw lists that point at it. Exhaustion by
// pinned entries is reported as Busy and surfaces as an explicit Limit, never by growing
// past the bounds.

import "base:runtime"
import "core:strings"
import gtext "../../vendor/gekko/text"

Sprite_Entry :: struct {
	hash:     u64,
	text:     string, // owned
	size:     f64,
	rgba:     [4]f32,
	scale:    [2]f64,
	sprite:   gtext.Sprite,
	bytes:    int,
	ascent:   f64,
	descent:  f64,
	advance:  f64,
	pins:     u32,
	last_use: u64,
}

Sprite_Cache :: struct {
	alloc:       runtime.Allocator,
	stats:       ^Painter_Stats,
	entries:     [dynamic]^Sprite_Entry,
	bytes:       int,
	max_entries: int,
	max_bytes:   int,
	tick:        u64,
	ready:       bool,
}

sprites_init :: proc(c: ^Sprite_Cache, alloc: runtime.Allocator, stats: ^Painter_Stats, max_entries, max_bytes: int) {
	c^ = {}
	c.alloc = alloc
	c.stats = stats
	c.max_entries = max_entries
	c.max_bytes = max_bytes
	c.entries = make([dynamic]^Sprite_Entry, 0, 0, alloc)
	c.ready = true
}

@(private = "file")
sprite_free_entry :: proc(c: ^Sprite_Cache, e: ^Sprite_Entry) {
	gtext.sprite_destroy(&e.sprite)
	c.bytes -= e.bytes
	if len(e.text) > 0 {
		delete(e.text, c.alloc)
	}
	free(e, c.alloc)
}

// sprites_destroy destroys every entry. The caller drained or released every frame first,
// so no pin remains.
sprites_destroy :: proc(c: ^Sprite_Cache) {
	if !c.ready {
		return
	}
	for e in c.entries {
		sprite_free_entry(c, e)
	}
	delete(c.entries)
	c^ = {}
}

@(private = "file")
sprite_evict_one :: proc(c: ^Sprite_Cache) -> bool {
	best := -1
	for e, i in c.entries {
		if e.pins != 0 {
			continue
		}
		if best < 0 || e.last_use < c.entries[best].last_use {
			best = i
		}
	}
	if best < 0 {
		return false
	}
	victim := c.entries[best]
	ordered_remove(&c.entries, best)
	sprite_free_entry(c, victim)
	c.stats.sprite_evictions += 1
	return true
}

@(private)
sprite_hash :: proc(text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> u64 {
	h := u64(0xcbf29ce484222325)
	for i in 0 ..< len(text) {
		h = (h ~ u64(text[i])) * 0x100000001b3
	}
	h = (h ~ transmute(u64)size) * 0x100000001b3
	for v in rgba {
		h = (h ~ u64(transmute(u32)v)) * 0x100000001b3
	}
	h = (h ~ transmute(u64)scale.x) * 0x100000001b3
	h = (h ~ transmute(u64)scale.y) * 0x100000001b3
	return h
}

// sprite_get returns the entry for the key, pinned once for the caller. A hit creates
// nothing. On a miss the line is shaped, rasterized at `scale` and uploaded.
sprite_get :: proc(p: ^Painter, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (e: ^Sprite_Entry, st: Status) {
	c := &p.sprites
	if !c.ready {
		return nil, .Not_Ready
	}
	c.tick += 1
	h := sprite_hash(text, size, rgba, scale)
	for cand in c.entries {
		if cand.hash == h && cand.size == size && cand.rgba == rgba && cand.scale == scale && cand.text == text {
			cand.pins += 1
			cand.last_use = c.tick
			c.stats.sprite_hits += 1
			return cand, .Ok
		}
	}

	line: gtext.Line
	if err := gtext.line_init(&line, text, "", size, p.alloc); err != .None {
		return nil, .Text_Failed
	}
	defer gtext.line_destroy(&line)
	bm: gtext.Bitmap
	if err := gtext.rasterize(&bm, &line, rgba, scale, p.alloc); err != .None {
		gtext.bitmap_destroy(&bm)
		return nil, .Text_Failed
	}
	defer gtext.bitmap_destroy(&bm)
	bytes := bm.width * bm.height * 4
	m := gtext.line_metrics(&line)
	if bm.width < 0 || bm.height < 0 || bytes < 0 || bytes > c.max_bytes {
		return nil, .Limit
	}
	for len(c.entries) >= c.max_entries || bytes > c.max_bytes - c.bytes {
		if !sprite_evict_one(c) {
			return nil, .Limit // the pinned working set of this frame does not fit
		}
	}
	sp: gtext.Sprite
	if err := gtext.upload(&sp, &p.tp, &bm); err != .None {
		return nil, .Text_Failed
	}
	owned, cerr := strings.clone(text, p.alloc)
	if cerr != nil {
		gtext.sprite_destroy(&sp)
		return nil, .Allocation_Failed
	}
	fresh, aerr := new(Sprite_Entry, p.alloc)
	if aerr != nil {
		gtext.sprite_destroy(&sp)
		if len(owned) > 0 {
			delete(owned, p.alloc)
		}
		return nil, .Allocation_Failed
	}
	fresh^ = Sprite_Entry {
		hash     = h,
		text     = owned,
		size     = size,
		rgba     = rgba,
		scale    = scale,
		sprite   = sp,
		bytes    = bytes,
		ascent   = m.ascent,
		descent  = m.descent,
		advance  = m.advance,
		pins     = 1,
		last_use = c.tick,
	}
	c.bytes += bytes
	if _, perr := append(&c.entries, fresh); perr != nil {
		sprite_free_entry(c, fresh)
		return nil, .Allocation_Failed
	}
	c.stats.sprite_misses += 1
	c.stats.sprite_high_water = max(c.stats.sprite_high_water, len(c.entries))
	return fresh, .Ok
}

sprite_unpin :: proc(e: ^Sprite_Entry) {
	if e != nil && e.pins > 0 {
		e.pins -= 1
	}
}

sprites_pin_count :: proc(p: ^Painter) -> u64 {
	n: u64
	for e in p.sprites.entries {
		n += u64(e.pins)
	}
	return n
}

sprites_len :: proc(p: ^Painter) -> int {
	return len(p.sprites.entries)
}

sprites_bytes :: proc(p: ^Painter) -> int {
	return p.sprites.bytes
}
