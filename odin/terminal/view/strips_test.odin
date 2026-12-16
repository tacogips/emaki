#+test
#+build darwin
package terminal_view

import "core:testing"
import term ".."

@(test)
partial_strip_retirement :: proc(t: ^testing.T) {
	for close_early in ([2]bool{true, false}) {
		s: term.Session
		v: View
		if !testing.expect(t, term.session_init(&s, {cwd="/", home="/", generation=1}) == .None) {return}
		defer term.session_destroy(&s)
		if !testing.expect(t, view_init(&v, &s)) {return}
		defer view_destroy(&v)
		v.retire_cap = 1
		e := new(Row_Entry, v.allocator)
		v.cache[0] = e
		e.strips = make([]Strip, 3, v.allocator)
		e.sprite_ok = true
		e.scale = {2, 2}
		key := Strip_Coverage{20, {12, 46, 400, 200}, {424, 258}, {848,516}}
		e.coverage = key
		for &slot in e.strips {slot.sprite.ready = true}
		e.strips[0].empty_upload = true

		filler := e.strips[1].sprite
		testing.expect(t, retire_sprite(&v, &filler))
		testing.expect(t, !entry_retire_sprites(&v, e))
		testing.expect(t, e.sprite_ok && e.scale == [2]f64{2,2} && e.coverage == key)
		for slot in e.strips {testing.expect(t, slot.sprite.ready)}
		testing.expect(t, view_collect(&v, {settled = true}) == 1)
		testing.expect(t, !entry_destroy(&v, e, true))
		testing.expect(t, !e.sprite_ok && e.coverage == Strip_Coverage{} && e.scale == [2]f64{})
		testing.expect(t, e.strips[0].sprite.ready && !e.strips[1].sprite.ready && e.strips[2].sprite.ready)
		if close_early {continue}
		testing.expect(t, view_collect(&v, {settled = true}) == 1)
		testing.expect(t, entry_retire_sprites(&v, e))
		testing.expect(t, e.strips == nil && v.stats.sprites_retired == 3)
		testing.expect(t, view_collect(&v, {settled = true}) == 1)
	}
}
