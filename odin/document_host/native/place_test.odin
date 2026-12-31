#+build darwin
#+test
package document_host_native

import "core:testing"
import dh ".."
import dv "../../document_view"
import rl "../../rich_layout"

@(test)
place_round_trip :: proc(t: ^testing.T) {
	h: dh.Host
	if !testing.expect_value(t, dh.host_init(&h), dh.Error.None) {return}
	defer dh.host_destroy(&h)
	body: [500]u8
	for &b, i in body {b = '\n' if i%5 == 4 else '0'}
	if !testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = string(body[:])}).err, dh.Error.None) {return}
	s: Surface
	if !testing.expect_value(t, surface_init(&s, &h), Error.None) {return}
	defer surface_destroy(&s)
	testing.expect_value(t, surface_resize(&s, 600, 120, 1), Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	testing.expect_value(t, dh.scroll_to(&h, f32(s.layout.tops[16]) + 10), dh.Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	p, ok := surface_place(&s)
	testing.expect(t, ok)
	testing.expect_value(t, p, Place{80, 10})

	long: [4000]u8
	for &b in long {b = 'a'}
	testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = string(long[:])}).err, dh.Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	view := rl.view(&s.layout.plans[0])
	if !testing.expect(t, len(view.rows) > 16) {return}
	top := rl.row_top(view, 12) + 7
	testing.expect_value(t, dh.scroll_to(&h, top), dh.Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	original, found := surface_place(&s)
	if !testing.expect(t, found) {return}
	testing.expect_value(t, surface_resize(&s, 250, 120, 1), Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	testing.expect(t, surface_go(&s, original))
	narrow, narrowed := surface_place(&s)
	testing.expect(t, narrowed && narrow.byte <= original.byte)
	for row in rl.view(&s.layout.plans[0]).rows {
		if row.visual.bytes.from == narrow.byte {
			testing.expect(t, original.byte < row.visual.bytes.to)
			break
		}
	}
	testing.expect_value(t, surface_resize(&s, 600, 120, 1), Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	testing.expect(t, surface_go(&s, original))
	back, returned := surface_place(&s)
	testing.expect(t, returned)
	testing.expect_value(t, back, original)
	actual, _ := dh.scroll_top(&h)
	testing.expect_value(t, actual, top)
	testing.expect(t, surface_go(&s, {max(uint), 0}))
	total, _ := dh.total_height(&h)
	end, _ := dh.scroll_top(&h)
	testing.expect_value(t, end, total - 120)
}
