#+test
#+build darwin
package terminal_view

// Device-free cache invariants for the single-sprite row ink: refused retirement never
// leaves a scale-matched or reusable image, release invalidates before destroying, the
// admission bound is exact, and an image is retired exactly once. Sprites are synthetic
// (`ready` with a nil texture), as in retire_test.odin.

import "core:fmt"
import "core:testing"
import text "../../../vendor/gekko/text"
import window "../../../vendor/gekko/window"
import term ".."

@(private = "file")
open_view :: proc(t: ^testing.T, v: ^View, s: ^term.Session) {
	if term.session_init(s, term.Config{cwd = "/", home = "/", generation = 1}) != .None {
		testing.fail_now(t, "session_init failed")
	}
	if !view_init(v, s) {
		term.session_destroy(s)
		testing.fail_now(t, "view_init failed")
	}
}

@(private = "file")
shut_view :: proc(v: ^View, s: ^term.Session) {
	view_destroy(v)
	term.session_destroy(s)
}

@(private = "file")
live_entry :: proc(v: ^View, row: uint, width: int) -> ^Row_Entry {
	e := new(Row_Entry, v.allocator)
	e.row = row
	e.mark_from, e.mark_to = -1, -1
	e.sprite = text.Sprite{ready = true, width = width}
	e.sprite_ok = true
	e.scale = v.scale
	v.cache[row] = e
	return e
}

@(test)
scale_change_with_refused_retirement_never_looks_current :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open_view(t, &v, &s)
	defer shut_view(&v, &s)
	v.retire_cap = 1
	a := live_entry(&v, 1, 4)
	b := live_entry(&v, 2, 8)

	view_retire_sprites(&v, 1)
	// Exactly one of the two images fit in the one retire slot; the other stays owned.
	testing.expect_value(t, len(v.retired), 1)
	testing.expect_value(t, v.stats.retire_refused, u64(1))
	kept := 0
	for e in ([]^Row_Entry{a, b}) {
		testing.expect(t, !e.sprite_ok) // never usable as current ink
		testing.expect_value(t, e.scale, [2]f64{}) // and never scale-matched
		if e.sprite.ready {
			kept += 1
		}
	}
	testing.expect_value(t, kept, 1)

	// A settled GPU frees the pinned one; the refused one is retired exactly once later.
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
	view_retire_sprites(&v, 2)
	testing.expect_value(t, len(v.retired), 1)
	testing.expect_value(t, v.stats.sprites_retired, u64(2))
	testing.expect(t, !a.sprite.ready && !b.sprite.ready)
	view_retire_sprites(&v, 3) // nothing left to pin: no double retirement
	testing.expect_value(t, v.stats.sprites_retired, u64(2))
	testing.expect_value(t, len(v.retired), 1)
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
}

@(test)
release_invalidates_before_pinning_and_keeps_refused_owners :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open_view(t, &v, &s)
	defer shut_view(&v, &s)
	v.retire_cap = 1
	a := live_entry(&v, 1, 4)
	b := live_entry(&v, 2, 8)

	view_release_rows(&v)
	// Ascending order: row 1 is pinned and freed, row 2 is refused, kept and invalid.
	testing.expect_value(t, len(v.cache), 1)
	kept, ok := v.cache[2]
	testing.expect(t, ok && kept == b)
	testing.expect(t, b.invalid) // never a hit again
	testing.expect(t, b.sprite.ready && b.sprite.width == 8) // image untouched, still owned
	testing.expect_value(t, v.stats.sprites_retired, u64(1))
	_ = a

	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
	view_release_rows(&v) // room again: the refused owner is pinned once
	testing.expect_value(t, len(v.cache), 0)
	testing.expect_value(t, v.stats.sprites_retired, u64(2))
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
}

@(test)
admission_bound_is_visible_rows_plus_margins_and_one :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open_view(t, &v, &s)
	defer shut_view(&v, &s)
	v.first, v.end = 10, 40
	limit, ok := view_limit(&v)
	testing.expect(t, ok)
	testing.expect_value(t, limit, 30 + 2 * EVICT_MARGIN + 1)

	v.end = v.first - 1 // inverted interval is rejected, never wrapped
	_, ok = view_limit(&v)
	testing.expect(t, !ok)
	v.first, v.end = 0, max(uint) // absurd span is rejected before any arithmetic
	_, ok = view_limit(&v)
	testing.expect(t, !ok)
}

@(test)
admission_refuses_when_every_owner_is_pinned_by_refusal :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open_view(t, &v, &s)
	defer shut_view(&v, &s)
	v.first, v.end = 0, 1
	limit, _ := view_limit(&v)
	v.retire_cap = 1
	filler := text.Sprite{ready = true, width = 1}
	testing.expect(t, retire_sprite(&v, &filler)) // the only retire slot is now taken
	// Fill the cache with owners that all hold live images and sit inside the interval.
	for i in 0 ..< limit {
		live_entry(&v, uint(i), 1)
	}
	for _, e in v.cache {
		e.invalid = true // stale, but no image can be pinned: the retire list is full
	}
	testing.expect(t, !view_admit(&v)) // cannot exceed the bound, nothing was released
	testing.expect_value(t, len(v.cache), limit)
	for _, e in v.cache {
		testing.expect(t, e.sprite.ready) // refused owners keep their images
	}
	testing.expect_value(t, v.stats.sprites_retired, u64(1)) // only the filler
	// After the GPU settles the stale owners can be pinned one at a time.
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
	testing.expect(t, view_admit(&v)) // one owner released, room for one more
	testing.expect_value(t, len(v.cache), limit - 1)
	for _, e in v.cache {
		e.sprite = {}
		e.sprite_ok = false
	}
}

@(test)
retire_of_empty_or_already_moved_sprite_is_not_counted :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open_view(t, &v, &s)
	defer shut_view(&v, &s)
	e := live_entry(&v, 0, 4)
	testing.expect(t, entry_retire_sprites(&v, e))
	testing.expect(t, entry_retire_sprites(&v, e)) // second call: nothing to pin
	testing.expect_value(t, v.stats.sprites_retired, u64(1))
	testing.expect_value(t, len(v.retired), 1)
	testing.expect(t, !e.sprite_ok)
}

@(test)
invalid_warm_entry_is_never_reused :: proc(t: ^testing.T) {
	// A current-looking sprite must not bypass the validity guard. No renderer or
	// native resources are needed: both paths under test return before rasterizing.
	v: View
	v.scale = {1, 1}
	v.up += {.Painter}
	e := Row_Entry{line_ok = true, invalid = true, sprite_ok = true, scale = {1, 1}}
	e.sprite = text.Sprite{ready = true, width = 7}
	testing.expect(t, !entry_ensure_sprites(&v, &e), "invalid warm entry was reused")
	testing.expect(t, e.sprite.ready && e.sprite.width == 7)
	testing.expect_value(t, len(v.retired), 0)
	testing.expect_value(t, v.stats.sprites_made, u64(0))
	// The same warm entry is eligible once valid, demonstrating the guard is what
	// distinguished the first call from an ordinary cache hit.
	e.invalid = false
	testing.expect(t, entry_ensure_sprites(&v, &e), "valid warm entry was not reused")
	testing.expect_value(t, v.stats.sprites_made, u64(0))
}

// E8: the pre-resize bound is exactly 17 slots (zero visible rows + 2*8 + 1),
// and a shrink retains excess owners only while eviction is pin-refused;
// growth stays forbidden until the cache is below the new bound.
@(test)
admission_bound_pre_resize_and_shrink_at_17 :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open_view(t, &v, &s)
	defer shut_view(&v, &s)
	v.first, v.end = 0, 0
	limit, ok := view_limit(&v)
	testing.expect(t, ok)
	testing.expect_value(t, limit, 17)
	v.end = 1
	limit, _ = view_limit(&v)
	testing.expect_value(t, limit, 18)
	v.retire_cap = 1
	filler := text.Sprite{ready = true, width = 1}
	testing.expect(t, retire_sprite(&v, &filler))
	for i in 0 ..< 18 {
		live_entry(&v, uint(i), 1)
	}
	// Shrink to the 17-slot bound while every owner is pin-refused.
	v.end = 0
	limit, _ = view_limit(&v)
	testing.expect_value(t, limit, 17)
	testing.expect(t, !view_admit(&v), "growth forbidden over shrunk bound")
	testing.expect_value(t, len(v.cache), 18)
	for _, e in v.cache {
		testing.expect(t, e.sprite.ready)
	}
	// One settled collection frees exactly one eviction; the next is refused.
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
	view_evict(&v)
	testing.expect_value(t, len(v.cache), 17)
	testing.expect(t, !view_admit(&v), "still at bound with pin refused")
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
	testing.expect(t, view_admit(&v))
	testing.expect_value(t, len(v.cache), 16)
	for _, e in v.cache {
		e.sprite = {}
		e.sprite_ok = false
	}
}

// E8: a long-to-short clear under pin refusal retains the blinking owners
// (invalid, never a hit, no blink scheduled), a failed snapshot collects
// nothing, and a later settled pass releases them without any lookup.
@(test)
blinking_clear_refusal_collects_only_on_settled_snapshot :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open_view(t, &v, &s)
	defer shut_view(&v, &s)
	v.first, v.end = 0, 2
	v.retire_cap = 1
	filler := text.Sprite{ready = true, width = 1}
	testing.expect(t, retire_sprite(&v, &filler))
	a := live_entry(&v, 0, 4)
	b := live_entry(&v, 1, 8)
	a.has_blink, b.has_blink = true, true
	testing.expect(t, view_has_blink(&v))
	view_release_rows(&v) // the clear: pin refused, owners retained but invalid
	testing.expect_value(t, len(v.cache), 2)
	testing.expect(t, a.invalid && b.invalid && a.sprite.ready && b.sprite.ready)
	testing.expect(t, !view_has_blink(&v), "invalidated blink rows schedule nothing")
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = false}), 0)
	testing.expect_value(t, len(v.cache), 2)
	view_release_rows(&v) // still refused, still no lookup required
	testing.expect_value(t, len(v.cache), 2)
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
	view_release_rows(&v) // exactly one owner pins into the freed slot
	testing.expect_value(t, len(v.cache), 1)
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
	view_release_rows(&v)
	testing.expect_value(t, len(v.cache), 0)
	testing.expect_value(t, v.stats.sprites_retired, u64(3))
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true}), 1)
}

// E8 (GPU): pixel_w and pixel_h resize independently at stable logical
// metrics; each asymmetric target encodes and rebuilds at its own scale.
@(test)
emphasis_independent_pixel_dimension_resize :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {return}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	encoded := g.v.stats.frames_encoded
	// Width-only device change: scale becomes {2,1}, every textured sprite
	// retires and rebuilds at the new scale, rows are not reshaped, and
	// cache occupancy stays within the admission bound.
	before := g.v.stats
	g.rev += 1
	m := window.Metrics{width = LW, height = LH, scale = 1, pixel_w = int(LW * 2), pixel_h = int(LH), revision = g.rev}
	if !testing.expect(t, view_resize(&g.v, m)) {return}
	testing.expect_value(t, g.v.m.width, f64(LW))
	testing.expect_value(t, g.v.m.pixel_w, int(LW * 2))
	testing.expect_value(t, g.v.m.pixel_h, int(LH))
	testing.expectf(t, g.v.scale == [2]f64{2, 1}, "width-only scale %v tol={2,1}", g.v.scale)
	testing.expect(t, encode_unsubmitted(t, &g), "width-only pixel target encodes")
	testing.expect_value(t, g.v.stats.frames_encoded, encoded + 1)
	testing.expectf(t, g.v.stats.sprites_retired > before.sprites_retired, "width-only retired %d > %d", g.v.stats.sprites_retired, before.sprites_retired)
	testing.expectf(t, g.v.stats.sprites_made > before.sprites_made, "width-only made %d > %d", g.v.stats.sprites_made, before.sprites_made)
	testing.expect_value(t, g.v.stats.rows_shaped, before.rows_shaped)
	if limit, lok := view_limit(&g.v); testing.expect(t, lok) {
		testing.expectf(t, len(g.v.cache) > 0 && len(g.v.cache) <= limit, "width-only occupancy %d bound %d", len(g.v.cache), limit)
	}
	fmt.printf("emphasis_resize width_only scale=%v retired_delta=%d made_delta=%d shaped_delta=0 occupancy=%d\n", g.v.scale, g.v.stats.sprites_retired - before.sprites_retired, g.v.stats.sprites_made - before.sprites_made, len(g.v.cache))
	// Height-only device change on top of it: scale becomes {2,2} with the
	// same retirement/rebuild/occupancy contract.
	before = g.v.stats
	g.rev += 1
	m.pixel_h = int(LH * 2)
	m.revision = g.rev
	if !testing.expect(t, view_resize(&g.v, m)) {return}
	testing.expectf(t, g.v.scale == [2]f64{2, 2}, "height-only scale %v tol={2,2}", g.v.scale)
	testing.expect(t, encode_unsubmitted(t, &g), "height-only pixel target encodes")
	testing.expect_value(t, g.v.stats.frames_encoded, encoded + 2)
	testing.expectf(t, g.v.stats.sprites_retired > before.sprites_retired, "height-only retired %d > %d", g.v.stats.sprites_retired, before.sprites_retired)
	testing.expectf(t, g.v.stats.sprites_made > before.sprites_made, "height-only made %d > %d", g.v.stats.sprites_made, before.sprites_made)
	testing.expect_value(t, g.v.stats.rows_shaped, before.rows_shaped)
	if limit, lok := view_limit(&g.v); testing.expect(t, lok) {
		testing.expectf(t, len(g.v.cache) > 0 && len(g.v.cache) <= limit, "height-only occupancy %d bound %d", len(g.v.cache), limit)
	}
	fmt.printf("emphasis_resize height_only scale=%v retired_delta=%d made_delta=%d shaped_delta=0 occupancy=%d\n", g.v.scale, g.v.stats.sprites_retired - before.sprites_retired, g.v.stats.sprites_made - before.sprites_made, len(g.v.cache))
	// Recovery at the ordinary square target.
	img, ok := render(t, &g, LW, LH, 1)
	if testing.expect(t, ok) {
		testing.expect_value(t, outside_content(img, 1), 0)
		testing.expectf(t, g.v.scale == [2]f64{1, 1}, "recovered scale %v tol={1,1}", g.v.scale)
		jp, jok := locate(&g, "xx MMMMMM tail p")
		testing.expect(t, jok && jp.e.sprite_ok)
	}
}

// E8 (GPU): appending unrelated prompt text keeps transcript rows warm:
// same entries, at most the prompt row reshaped/rasterized once.
@(test)
emphasis_unrelated_append_keeps_rows_warm :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = emphasis_output()) {return}
	defer rig_close(t, &g)
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	before_entries: [4]^Row_Entry
	for needle, i in ROW_NEEDLES {
		r, found := locate(&g, needle)
		if !testing.expect(t, found) {return}
		before_entries[i] = r.e
	}
	before := g.v.stats
	term.session_insert_text(&g.s, "z")
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	for needle, i in ROW_NEEDLES {
		r, found := locate(&g, needle)
		if !testing.expect(t, found) {return}
		testing.expectf(t, r.e == before_entries[i], "row %d entry replaced by unrelated append", i)
		testing.expect(t, r.e.sprite_ok)
	}
	testing.expectf(t, g.v.stats.sprites_made - before.sprites_made <= 1, "append rasterized %d sprites, want <=1 (prompt row)", g.v.stats.sprites_made - before.sprites_made)
	testing.expectf(t, g.v.stats.rows_shaped - before.rows_shaped <= 1, "append reshaped %d rows, want <=1", g.v.stats.rows_shaped - before.rows_shaped)
}
