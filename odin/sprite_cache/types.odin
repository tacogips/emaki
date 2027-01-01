#+build darwin
package emaki_sprite_cache

// Rasterized line sprite cache shared by application windows.
//
// The cache owns immutable text sprites keyed by exact text bytes, size, color and both raster
// scales. It supports two protection contracts over the same storage and admission rules:
//
//   * Slots: every successful acquisition pins its entry for one of N delayed GPU completion
//     slots until the matching release_slot (strip_window).
//   * Frame: one active frame protects the set of all its acquisitions until the host
//     reports retirement (library_window).
//
// Gekko owns CoreText and Metal; this package only decides which sprite lives, which is
// evicted and who may still draw it. All transitions run on one serialized owner thread.
// design.md is the reviewed contract.

import "base:runtime"
import gtext "../../vendor/gekko/text"

Status :: enum u8 {
	Ok,
	Invalid, // bad configuration, nil or unready cache, bad slot or key
	State, // wrong mode, phase or frame id
	Exhausted, // a pin or frame id increment would wrap
	Busy, // protected residents prevent admission
	Limit, // negative or over-budget individual charge
	Allocation, // cache allocation or a reported native allocation error
	Failed, // the backend refused
}

Mode :: enum u8 {
	Slots,
	Frame,
}

Phase :: enum u8 {
	Idle,
	Preparing,
	Pending,
	Inflight,
}

Frame_Id :: u64

// Where a refusing backend failed. Allocation changes Failed to Allocation.
Failure :: enum u8 {
	None,
	Shape,
	Raster,
	Upload,
	Allocation,
}

Made :: struct {
	sprite:  gtext.Sprite,
	bytes:   int, // retained texel bytes
	ascent:  f64,
	descent: f64,
	advance: f64,
	cap:     int,
	ink:     [2]int,
}

// `make` runs once per miss and transfers exactly one sprite on success, even a textureless
// one. `destroy` is called once for every sprite that make returned. `failure` is optional and
// reports the stage of the last refusal.
Backend :: struct {
	user:    rawptr,
	make:    proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: Made, ok: bool),
	destroy: proc(user: rawptr, sprite: ^gtext.Sprite),
	failure: proc(user: rawptr) -> Failure,
	// Used instead of make for a key with flags. Without it such a key fails.
	emphasize: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64, flags: gtext.Emphasis_Flags) -> (m: Made, ok: bool),
}

Limits :: struct {
	capacity:  int, // live entries
	max_bytes: int, // retained pixel bytes
}

// Slots mode needs slots in 1..; Frame mode needs zero.
Policy :: struct {
	mode:  Mode,
	slots: int,
}

Key :: struct {
	text:  string, // borrowed for the call, cloned on admission
	size:  f64,
	rgba:  [4]f32,
	scale: [2]f64,
	flags: gtext.Emphasis_Flags, // bold and oblique ink over the same advances
}

// Read-only to callers; borrow only while protected. `pins` views the cell's row in slot
// mode (nil in frame mode).
Entry :: struct {
	text:    string, // owned
	size:    f64,
	rgba:    [4]f32,
	scale:   [2]f64,
	flags:   gtext.Emphasis_Flags,
	sprite:  gtext.Sprite,
	bytes:   int,
	ascent:  f64,
	descent: f64,
	advance: f64,
	cap:     int,
	ink:     [2]int,
	pins:    []u32,
}

Stats :: struct {
	ready:          bool,
	live:           int,
	bytes:          int,
	total_pins:     u32,
	hits:           u64,
	admissions:     u64,
	evictions:      u64,
	make_attempts:  u64,
	make_successes: u64,
}

// Visit counters, compiled into the loops only under -define:SPRITE_CACHE_INSTRUMENT=true.
INSTRUMENT :: #config(SPRITE_CACHE_INSTRUMENT, false)

Counts :: struct {
	candidates:    u64, // bucket candidates visited by lookups
	lookups:       u64,
	resident_scans: u64, // residents visited outside victim walks (must stay zero)
	slot_scans:    u64,
	plan_visits:   u64,
	commit_visits: u64,
	release_scans: u64,
	frame_links:   u64,
}

when INSTRUMENT {
	Instr :: Counts
} else {
	Instr :: struct {}
}

when ODIN_TEST {
	Test_Hooks :: struct {
		force_hash: bool,
		hash:       u64,
	}
} else {
	Test_Hooks :: struct {}
}

@(private)
Cell :: struct {
	using entry: Entry, // offset zero: release_slot validates this address
	hash:        u64,
	stamp:       Frame_Id,
	total:       u32,
	live:        bool,
	live_index:  int,
	bnext:       int,
	bprev:       int,
	lprev:       int,
	lnext:       int,
	next_free:   int,
}

// Zero before init. Callers may move a live Cache by value once: no pointer in it points
// back into the Cache itself.
Cache :: struct {
	// Read-only views. entries is the dense live prefix in unspecified order.
	entries:        []^Entry,
	bytes:          int,
	hits:           u64,
	misses:         u64, // admissions
	evictions:      u64,
	ready:          bool,

	allocator:      runtime.Allocator,
	backend:        Backend,
	limits:         Limits,
	policy:         Policy,
	cells:          []Cell, // capacity + 1; the last is the frame marker
	buckets:        []int,
	dense:          []^Entry,
	rows:           []u32,
	lhead:          int, // least recent
	ltail:          int, // most recent
	marker:         int,
	free_head:      int,
	phase:          Phase,
	last_id:        Frame_Id,
	active:         Frame_Id,
	total_pins:     u32,
	make_attempts:  u64,
	make_successes: u64,
	hooks:          Test_Hooks,
	instr:          Instr,
}
