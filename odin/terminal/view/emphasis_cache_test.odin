#+test
#+build darwin
package terminal_view

// Device-free cache invariants for the single-sprite row ink: refused retirement never
// leaves a scale-matched or reusable image, release invalidates before destroying, the
// admission bound is exact, and an image is retired exactly once. Sprites are synthetic
// (`ready` with a nil texture), as in retire_test.odin.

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
