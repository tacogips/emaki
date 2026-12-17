#+build darwin
#+test
package paint

import "core:testing"
import atlas "../../gekko/atlas"

@(test)
shelf_reservations_wrap_and_fail_transactionally :: proc(t: ^testing.T) {
	s: Shelf
	a, ok := shelf_reserve(&s, 3000, 5)
	testing.expect(t, ok)
	testing.expect_value(t, a, atlas.Region{0, 0, 3000, 5})
	b, ok2 := shelf_reserve(&s, 1000, 12)
	testing.expect(t, ok2)
	testing.expect_value(t, b, atlas.Region{3000, 0, 1000, 12})
	c, ok3 := shelf_reserve(&s, 4096, 4084)
	testing.expect(t, ok3)
	testing.expect_value(t, c, atlas.Region{0, 12, 4096, 4084})
	before := s
	_, fits := shelf_reserve(&s, 1, 1)
	testing.expect(t, !fits)
	testing.expect_value(t, s, before)
	_, valid := shelf_reserve(&s, 0, 1)
	testing.expect(t, !valid)
	testing.expect_value(t, s, before)
}

@(test)
shelf_rejected_sizes_do_not_consume_remaining_space :: proc(t: ^testing.T) {
	s: Shelf
	_, ok := shelf_reserve(&s, 4095, 4095)
	testing.expect(t, ok)
	before := s
	sizes := [7][2]int{{-1, 1}, {1, -1}, {0, 1}, {1, 0}, {4097, 1}, {1, 4097}, {2, 2}}
	for size in sizes {
		_, accepted := shelf_reserve(&s, size[0], size[1])
		testing.expect(t, !accepted)
		testing.expect_value(t, s, before)
	}
	last, fits := shelf_reserve(&s, 1, 4096)
	testing.expect(t, fits)
	testing.expect_value(t, last, atlas.Region{4095, 0, 1, 4096})
	_, fits = shelf_reserve(&s, 1, 1)
	testing.expect(t, !fits)
}

@(test)
shelf_wrap_uses_tallest_item_and_rejection_preserves_position :: proc(t: ^testing.T) {
	s: Shelf
	a, a_ok := shelf_reserve(&s, 2000, 40)
	b, b_ok := shelf_reserve(&s, 2000, 3)
	testing.expect(t, a_ok && b_ok)
	testing.expect_value(t, a, atlas.Region{0, 0, 2000, 40})
	testing.expect_value(t, b, atlas.Region{2000, 0, 2000, 3})
	before := s
	_, fits := shelf_reserve(&s, 100, 4057)
	testing.expect(t, !fits)
	testing.expect_value(t, s, before)
	c, c_ok := shelf_reserve(&s, 100, 4056)
	testing.expect(t, c_ok)
	testing.expect_value(t, c, atlas.Region{0, 40, 100, 4056})
}
