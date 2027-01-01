#+build darwin
package emaki_strip_window

// The strip's text sprite cache is the shared odin/sprite_cache in slot mode: SLOT_COUNT
// delayed GPU completion slots, one pin per draw occurrence, released when that slot retires.
// Entries are keyed by owned UTF-8 bytes, the text size, the baked color and the actual
// raster scale per axis. Only unprotected entries are evicted, so a sprite is never destroyed
// while a submitted frame can still sample it, and a gtext.Sprite address stays stable for the
// draw lists that point at it.
//
// The creation and destruction of a sprite are injected (Text_Backend): production shapes
// with CoreText through sprite_cache.native_backend; host tests inject counting fakes.

import "base:runtime"
import sc "../sprite_cache"
import gtext "../../vendor/gekko/text"

TEXT_CACHE_MAX_ENTRIES :: 4096
TEXT_CACHE_MAX_BYTES :: 32 << 20

Text_Made :: sc.Made
Text_Backend :: sc.Backend
Text_Entry :: sc.Entry
Text_Cache :: sc.Cache

Text_Status :: enum u8 {
	Ok,
	Busy, // referenced entries hold the budget: retry when a slot completes
	Limit, // one item exceeds the hard limit: permanent
	Failed, // the backend refused
	Allocation,
}

text_status_of :: proc(st: sc.Status) -> Text_Status {
	switch st {
	case .Ok:
		return .Ok
	case .Busy:
		return .Busy
	case .Limit, .Exhausted:
		return .Limit
	case .Allocation:
		return .Allocation
	case .Invalid, .State, .Failed:
		return .Failed
	}
	return .Failed
}

tc_init_status :: proc(c: ^Text_Cache, backend: Text_Backend, max_entries, max_bytes: int, allocator: runtime.Allocator) -> sc.Status {
	return sc.init(c, backend, sc.Limits{capacity = max_entries, max_bytes = max_bytes}, sc.Policy{mode = .Slots, slots = SLOT_COUNT}, allocator)
}

tc_init :: proc(c: ^Text_Cache, backend: Text_Backend, max_entries, max_bytes: int, allocator: runtime.Allocator) -> bool {
	return tc_init_status(c, backend, max_entries, max_bytes, allocator) == .Ok
}

// Returns the entry for the key, pinned once for `slot`. A hit creates nothing.
tc_get :: proc(c: ^Text_Cache, text: string, size: f64, rgba: [4]f32, scale: [2]f64, slot: int, emphasis: gtext.Emphasis_Flags = {}) -> (e: ^Text_Entry, st: Text_Status) {
	entry, status := sc.acquire_slot(c, sc.Key{text = text, size = size, rgba = rgba, scale = scale, flags = emphasis}, slot)
	return entry, text_status_of(status)
}

// Releases one pin of `slot`; a repeat, a bad slot or a foreign pointer is a no-op.
tc_unpin :: proc(c: ^Text_Cache, e: ^Text_Entry, slot: int) {
	_ = sc.release_slot(c, e, slot)
}

// Total outstanding pins (tests).
tc_pin_count :: proc(c: ^Text_Cache) -> u32 {
	return sc.stats(c).total_pins
}

// Production teardown: refuses, unchanged, while any pin is outstanding. The host drained
// every slot first, so a false result means a pin leaked and ownership stays with the host.
tc_destroy_strict :: proc(c: ^Text_Cache) -> bool {
	return sc.destroy(c)
}

// Legacy standalone tests abandon unsubmitted borrows: release every recorded occurrence, then
// require the strict destroy to succeed. No production caller uses it (see host_unwind).
@(private)
tc_destroy :: proc(c: ^Text_Cache) {
	if c == nil || !c.ready {
		return
	}
	for e in c.entries {
		for count, slot in e.pins {
			for _ in 0 ..< count {
				_ = sc.release_slot(c, e, slot)
			}
		}
	}
	ok := sc.destroy(c)
	assert(ok, "text cache refused to close after every pin was released")
}
