#+test
#+build darwin
package terminal_view

// Sprite retirement safety (review F2). No device: sprites are synthetic (`ready` with a
// nil texture), which is exactly what the retire list accounts for. A refused retirement
// must leave the image where the GPU can still find it.

import "core:strings"
import "core:testing"
import text "../../../vendor/gekko/text"
import window "../../../vendor/gekko/window"
import term ".."

@(private = "file")
open :: proc(t: ^testing.T, v: ^View, s: ^term.Session) {
	if term.session_init(s, term.Config{cwd = "/", home = "/", generation = 1}) != .None {
		testing.fail_now(t, "session_init failed")
	}
	if !view_init(v, s) {
		term.session_destroy(s)
		testing.fail_now(t, "view_init failed")
	}
}

@(private = "file")
shut :: proc(v: ^View, s: ^term.Session) {
	view_destroy(v)
	term.session_destroy(s)
}

@(private = "file")
settled :: proc() -> window.Gpu_Snapshot {
	return window.Gpu_Snapshot{settled = true}
}

@(test)
refused_retirement_leaves_the_sprite_untouched :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open(t, &v, &s)
	defer shut(&v, &s)
	v.retire_cap = 1
	a := text.Sprite{ready = true, width = 4, height = 4}
	b := text.Sprite{ready = true, width = 8, height = 8}
	testing.expect(t, retire_sprite(&v, &a))
	testing.expect(t, !a.ready && a.width == 0) // moved to the retire list
	testing.expect(t, !retire_sprite(&v, &b)) // saturated: refused
	testing.expect(t, b.ready && b.width == 8) // still owned by the caller, intact
	testing.expect_value(t, len(v.retired), 1)
	testing.expect_value(t, v.stats.retire_refused, u64(1))
	empty: text.Sprite
	testing.expect(t, retire_sprite(&v, &empty)) // nothing to pin is always fine
}

@(test)
settled_gpu_drains_the_retire_list :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open(t, &v, &s)
	defer shut(&v, &s)
	a := text.Sprite{ready = true}
	testing.expect(t, retire_sprite(&v, &a))
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = false}), 0) // in flight
	testing.expect_value(t, len(v.retired), 1)
	testing.expect_value(t, view_collect(&v, window.Gpu_Snapshot{settled = true, failed = 1}), 0)
	testing.expect_value(t, view_collect(&v, settled()), 1)
	testing.expect_value(t, len(v.retired), 0)
}

@(test)
entry_keeps_an_image_it_could_not_pin :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open(t, &v, &s)
	defer shut(&v, &s)
	v.retire_cap = 1
	// Two distinct single-sprite entries compete for the one retire slot.
	e: Row_Entry
	f: Row_Entry
	e.sprite = text.Sprite{ready = true, width = 4}
	f.sprite = text.Sprite{ready = true, width = 8}
	e.sprite_ok, f.sprite_ok = true, true
	testing.expect(t, entry_retire_sprites(&v, &e))
	testing.expect(t, !e.sprite_ok && e.sprite.width == 0) // pinned, flag cleared
	testing.expect(t, !entry_retire_sprites(&v, &f))
	testing.expect(t, f.sprite_ok && f.sprite.ready && f.sprite.width == 8) // refused: untouched
	testing.expect_value(t, view_collect(&v, settled()), 1)
	testing.expect(t, entry_retire_sprites(&v, &f)) // the list has room again
	testing.expect(t, !f.sprite_ok && !f.sprite.ready)
	testing.expect_value(t, view_collect(&v, settled()), 1)

	// Fill the single slot again: destroying an entry whose image cannot be pinned is
	// refused, and the entry stays alive and owns the image.
	filler: Row_Entry
	filler.sprite = text.Sprite{ready = true, width = 1}
	testing.expect(t, entry_retire_sprites(&v, &filler))
	heap := new(Row_Entry, v.allocator)
	heap.sprite = text.Sprite{ready = true, width = 2}
	testing.expect(t, !entry_destroy(&v, heap, true))
	testing.expect(t, heap.sprite.ready && heap.sprite.width == 2)
	testing.expect_value(t, view_collect(&v, settled()), 1)
	testing.expect(t, entry_destroy(&v, heap, true)) // now it is pinned and freed
	testing.expect_value(t, len(v.retired), 1)
}

@(test)
labels_with_a_live_image_are_not_dropped :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	open(t, &v, &s)
	defer shut(&v, &s)
	key, _ := strings.clone("k", v.allocator)
	l := new(Label, v.allocator)
	l.sprite = text.Sprite{ready = true}
	v.labels[key] = l
	view_drop_labels(&v, false)
	testing.expect_value(t, len(v.labels), 1) // image still live: kept
	view_drop_labels(&v, true) // closing, GPU drained: destroyed with the label
	testing.expect_value(t, len(v.labels), 0)
}
