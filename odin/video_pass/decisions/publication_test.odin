#+test
package video_pass_decisions

import "core:testing"

@(test)
publication_requires_all_obligations :: proc(t: ^testing.T) {
	good := Publication_State{
		encoded = true, terminal_success = true, painter_retired = true,
		debt_free = true, authority_current = true,
		damage_generation = 7, current_damage_generation = 7,
		entries = {
			{issued = true, retired = true, publishable = true, current = true},
			{issued = true, retired = true, publishable = true, current = true},
		},
	}
	testing.expect(t, publication_allowed(good))
	bad := good
	bad.current_damage_generation += 1
	testing.expect(t, !publication_allowed(bad))
	bad = good
	bad.debt_free = false
	testing.expect(t, !publication_allowed(bad))
	bad = good
	bad.terminal_success = false
	testing.expect(t, !publication_allowed(bad))
	bad = good
	bad.painter_retired = false
	testing.expect(t, !publication_allowed(bad))
	bad = good
	bad.authority_current = false
	testing.expect(t, !publication_allowed(bad))
	bad = good
	bad.encoded = false
	testing.expect(t, !publication_allowed(bad))
	for i in 0..<2 {
		bad = good
		bad.entries[i].retired = false
		testing.expect(t, !publication_allowed(bad))
		bad = good
		bad.entries[i].publishable = false
		testing.expect(t, !publication_allowed(bad))
		bad = good
		bad.entries[i].current = false
		testing.expect(t, !publication_allowed(bad))
	}
	good.entries[1] = {}
	testing.expect(t, publication_allowed(good))
}
