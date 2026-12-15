#+test
#+build darwin
package emaki_sprite_cache

// Deterministic fakes shared by the same-package tests: a counting sprite backend whose
// handles live in the sprite's integer `left` field, and an allocator probe that can fail the
// n-th allocation or refuse everything while counting attempts.

import "base:runtime"
import "core:testing"
import gtext "../../vendor/gekko/text"

HANDLES :: 8192

Fake :: struct {
	next:          int,
	makes:         int, // calls of make, refused ones included
	made:          int, // sprites handed over
	destroyed:     int,
	bad:           int, // double, foreign or zero-handle destroys
	alive:         [HANDLES]bool,
	order:         [512]int, // handles in destroy order
	refuse:        bool,
	stage:         Failure,
	charge:        int,
	per_byte:      int,
	override:      bool,
	override_size: int,
	last_text:     string,
}

fake_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: Made, ok: bool) {
	f := (^Fake)(user)
	f.makes += 1
	if f.refuse {
		return {}, false
	}
	f.next += 1
	handle := f.next
	if handle < HANDLES {
		f.alive[handle] = true
	} else {
		f.bad += 1
	}
	f.made += 1
	bytes := f.charge + f.per_byte * len(text)
	if f.override {
		bytes = f.override_size
	}
	return Made{sprite = gtext.Sprite{ready = true, left = handle}, bytes = bytes, ascent = 10, descent = 3, advance = f64(len(text)) * 7}, true
}

fake_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	f := (^Fake)(user)
	h := sprite.left
	if h <= 0 || h >= HANDLES || !f.alive[h] {
		f.bad += 1
		return
	}
	f.alive[h] = false
	if f.destroyed < len(f.order) {
		f.order[f.destroyed] = h
	}
	f.destroyed += 1
	sprite^ = {}
}

fake_failure :: proc(user: rawptr) -> Failure {
	return (^Fake)(user).stage
}

fake_backend :: proc(f: ^Fake) -> Backend {
	return Backend{user = f, make = fake_make, destroy = fake_destroy, failure = fake_failure}
}

Probe :: struct {
	backing:  runtime.Allocator,
	attempts: int, // allocation attempts, failed ones included
	failed:   int,
	fail_at:  int, // absolute attempt number to fail, -1 for none
	refuse:   bool,
}

probe_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	p := (^Probe)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		n := p.attempts
		p.attempts += 1
		if p.refuse || n == p.fail_at {
			p.failed += 1
			return nil, .Out_Of_Memory
		}
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

probe_allocator :: proc(p: ^Probe) -> runtime.Allocator {
	return runtime.Allocator{procedure = probe_proc, data = p}
}

SLOTS :: Policy {
	mode  = .Slots,
	slots = 2,
}
FRAME :: Policy {
	mode = .Frame,
}

Rig :: struct {
	f: Fake,
	p: Probe,
	c: Cache,
}

rig_open :: proc(r: ^Rig, capacity, max_bytes: int, policy: Policy, charge := 100) -> Status {
	r.p = Probe {
		backing = context.allocator,
		fail_at = -1,
	}
	r.f.charge = charge
	return init(&r.c, fake_backend(&r.f), Limits{capacity, max_bytes}, policy, probe_allocator(&r.p))
}

// Audits, closes and requires a balanced ledger.
rig_close :: proc(t: ^testing.T, r: ^Rig) {
	ok, why := verify_invariants(&r.c)
	testing.expectf(t, ok, "invariants before close: %s", why)
	testing.expect(t, destroy(&r.c), "close")
	testing.expect_value(t, r.f.made, r.f.destroyed)
	testing.expect_value(t, r.f.bad, 0)
	testing.expect(t, !r.c.ready)
}

audit :: proc(t: ^testing.T, c: ^Cache, loc := #caller_location) {
	ok, why := verify_invariants(c)
	testing.expectf(t, ok, "invariants: %s", why, loc = loc)
}

K :: proc(text: string, size: f64 = 10, x: f64 = 1, y: f64 = 1) -> Key {
	return Key{text = text, size = size, rgba = {1, 1, 1, 1}, scale = {x, y}}
}

// Complete observable state, for exact before/after comparison of failed operations.
Snapshot :: struct {
	stats:  Stats,
	order:  [64]^Entry,
	n:      int,
	phase:  Phase,
	active: Frame_Id,
	last:   Frame_Id,
	pins:   [64]u32,
}

take :: proc(c: ^Cache) -> (s: Snapshot) {
	s.stats = stats(c)
	s.n, _ = ordered_entries(c, s.order[:])
	s.phase = phase(c)
	s.active = active_frame(c)
	s.last = c.last_id
	for i in 0 ..< s.n {
		for p in s.order[i].pins {
			s.pins[i] += p
		}
	}
	return
}

expect_state :: proc(t: ^testing.T, got: ..Status, loc := #caller_location) {
	for g in got {
		testing.expect_value(t, g, Status.State, loc = loc)
	}
}

expect_same :: proc(t: ^testing.T, a, b: Snapshot, loc := #caller_location) {
	testing.expect(t, a == b, "failed work changed the observable state", loc = loc)
}
