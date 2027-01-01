#+build darwin
#+test
package rich_editor

import "core:testing"
import rl "../rich_layout"

@(test)
scroll_to_logical_line :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "長い見出しの折り返し位置を確認する\n\n移動先\n後続\n最後", 2, false) {return}
	defer fixture_destroy(t, &f)
	p := &f.p
	r := configure(p, test_viewport(2, false, 80, 40), f.style)
	testing.expect_value(t, r.err, Error.None)
	testing.expect_value(t, scroll_to_line(p, 2), Error.Stale)
	if !testing.expect_value(t, layout(p), Error.None) {return}
	v,ok := view(p)
	if !testing.expect(t, ok && rl.line_count(v) == 5 && rl.line_height(v, 0) > rl.line_height(v, 2)) {return}
	want := rl.line_height(v, 0) + rl.line_height(v, 1)
	before := state(p)
	testing.expect_value(t, scroll_to_line(p, 5), Error.Invalid)
	testing.expect(t, state(p).current && state(p).scroll_y == 0)
	testing.expect_value(t, scroll_to_line(p, 2), Error.None)
	testing.expect(t, !state(p).current && state(p).scroll_y == want)
	if !testing.expect_value(t, layout(p), Error.None) {return}
	v,ok = view(p)
	testing.expect(t, ok && len(v.visible) > 0 && v.visible[0].line == 2)
	testing.expect_value(t, scroll_to_line(p, 2), Error.None)
	testing.expect(t, state(p).current)
	bottom := max_scroll(p, v)
	testing.expect_value(t, scroll_to_line(p, 4), Error.None)
	testing.expect_value(t, state(p).scroll_y, bottom)
	testing.expect_value(t, layout(p), Error.None)
	testing.expect_value(t, scroll_to_line(p, 0), Error.None)
	testing.expect_value(t, scroll_to_offset(p, 8), Error.Stale)
	testing.expect_value(t, layout(p), Error.None)
	testing.expect_value(t, scroll_to_offset(p, 8), Error.None)
	testing.expect_value(t, state(p).scroll_y, f32(8))
	testing.expect_value(t, layout(p), Error.None)
	testing.expect_value(t, scroll_to_offset(p, -1), Error.None)
	after := state(p)
	testing.expect(t, after.scroll_y == 0 && after.content.selection == before.content.selection &&
	               after.content.revision == before.content.revision && !after.focused)
}
