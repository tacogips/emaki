#+build darwin
package emaki_strip_window

// Immutable text sprite cache. Entries are keyed by owned UTF-8 bytes, the text size, the
// baked color and the actual raster scale per axis. Every reference from a slot pins its
// entry until that slot's completion; only unpinned entries are evicted, so a sprite is
// never destroyed while a submitted frame can still sample it. Entries are individually
// allocated so a gtext.Sprite address stays stable for the draw lists that point at it.
//
// The creation and destruction of a sprite are injected (Text_Backend): production shapes
// with CoreText through Gekko's text package, the fake used by host tests only counts.

import "base:runtime"
import "core:strings"
import gtext "../../vendor/gekko/text"

TEXT_CACHE_MAX_ENTRIES :: 256
TEXT_CACHE_MAX_BYTES :: 32 << 20

Text_Made :: struct {
	sprite:  gtext.Sprite,
	bytes:   int, // retained texel bytes
	ascent:  f64,
	descent: f64,
	advance: f64,
}

Text_Backend :: struct {
	user:    rawptr,
	make:    proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: Text_Made, ok: bool),
	destroy: proc(user: rawptr, sprite: ^gtext.Sprite),
}

Text_Status :: enum u8 {
	Ok,
	Busy, // referenced entries hold the budget: retry when a slot completes
	Limit, // one item exceeds the hard limit: permanent
	Failed, // the backend refused
	Allocation,
}

Text_Entry :: struct {
	text:     string, // owned
	size:     f64,
	rgba:     [4]f32,
	scale:    [2]f64,
	sprite:   gtext.Sprite,
	bytes:    int,
	ascent:   f64,
	descent:  f64,
	advance:  f64,
	pins:     [SLOT_COUNT]u32,
	last_use: u64,
}

Text_Cache :: struct {
	allocator:   runtime.Allocator,
	backend:     Text_Backend,
	entries:     [dynamic]^Text_Entry,
	bytes:       int,
	max_bytes:   int,
	max_entries: int,
	tick:        u64,
	hits:        u64,
	misses:      u64,
	evictions:   u64,
	ready:       bool,
}

tc_init :: proc(c: ^Text_Cache, backend: Text_Backend, max_entries, max_bytes: int, allocator: runtime.Allocator) -> bool {
	if c.ready || backend.make == nil || backend.destroy == nil || max_entries <= 0 || max_bytes <= 0 {
		return false
	}
	c^ = {}
	c.allocator = allocator
	c.backend = backend
	c.max_entries = max_entries
	c.max_bytes = max_bytes
	c.entries = make([dynamic]^Text_Entry, 0, 0, allocator)
	c.ready = true
	return true
}

tc_pinned :: proc(e: ^Text_Entry) -> bool {
	for p in e.pins {
		if p != 0 {
			return true
		}
	}
	return false
}

@(private = "file")
tc_free_entry :: proc(c: ^Text_Cache, e: ^Text_Entry) {
	c.backend.destroy(c.backend.user, &e.sprite)
	c.bytes -= e.bytes
	if len(e.text) > 0 {
		delete(e.text, c.allocator)
	}
	free(e, c.allocator)
}

// Evicts the least recently used unpinned entry. Returns false when none exists.
@(private = "file")
tc_evict_one :: proc(c: ^Text_Cache) -> bool {
	best := -1
	for e, i in c.entries {
		if tc_pinned(e) {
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
	tc_free_entry(c, victim)
	c.evictions += 1
	return true
}

// Returns the entry for the key, pinned once for `slot`. A hit creates nothing.
tc_get :: proc(c: ^Text_Cache, text: string, size: f64, rgba: [4]f32, scale: [2]f64, slot: int) -> (e: ^Text_Entry, st: Text_Status) {
	if !c.ready || slot < 0 || slot >= SLOT_COUNT {
		return nil, .Failed
	}
	c.tick += 1
	for cand in c.entries {
		if cand.size == size && cand.rgba == rgba && cand.scale == scale && cand.text == text {
			cand.pins[slot] += 1
			cand.last_use = c.tick
			c.hits += 1
			return cand, .Ok
		}
	}
	made, ok := c.backend.make(c.backend.user, text, size, rgba, scale)
	if !ok {
		return nil, .Failed
	}
	if made.bytes < 0 || made.bytes > c.max_bytes {
		c.backend.destroy(c.backend.user, &made.sprite)
		return nil, .Limit
	}
	for len(c.entries) >= c.max_entries || made.bytes > c.max_bytes - c.bytes {
		if !tc_evict_one(c) {
			c.backend.destroy(c.backend.user, &made.sprite)
			return nil, .Busy
		}
	}
	owned, cerr := strings.clone(text, c.allocator)
	if cerr != nil {
		c.backend.destroy(c.backend.user, &made.sprite)
		return nil, .Allocation
	}
	fresh, aerr := new(Text_Entry, c.allocator)
	if aerr != nil {
		c.backend.destroy(c.backend.user, &made.sprite)
		if len(owned) > 0 {
			delete(owned, c.allocator)
		}
		return nil, .Allocation
	}
	fresh^ = Text_Entry {
		text     = owned,
		size     = size,
		rgba     = rgba,
		scale    = scale,
		sprite   = made.sprite,
		bytes    = made.bytes,
		ascent   = made.ascent,
		descent  = made.descent,
		advance  = made.advance,
		last_use = c.tick,
	}
	fresh.pins[slot] = 1
	// tc_free_entry rolls back this charge if publishing the entry fails.
	c.bytes += made.bytes
	if _, perr := append(&c.entries, fresh); perr != nil {
		tc_free_entry(c, fresh)
		return nil, .Allocation
	}
	c.misses += 1
	return fresh, .Ok
}

tc_unpin :: proc(c: ^Text_Cache, e: ^Text_Entry, slot: int) {
	if e == nil || slot < 0 || slot >= SLOT_COUNT || e.pins[slot] == 0 {
		return
	}
	e.pins[slot] -= 1
}

// Total outstanding pins (tests).
tc_pin_count :: proc(c: ^Text_Cache) -> u32 {
	n: u32
	for e in c.entries {
		for p in e.pins {
			n += p
		}
	}
	return n
}

// Destroys every entry. Requires no pins: the caller drained all slots first.
tc_destroy :: proc(c: ^Text_Cache) {
	if !c.ready {
		return
	}
	for e in c.entries {
		tc_free_entry(c, e)
	}
	delete(c.entries)
	c^ = {}
}
