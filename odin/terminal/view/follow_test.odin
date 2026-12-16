#+test
#+build darwin
package terminal_view

import "core:testing"
import term ".."

@(test)
suspended_follow :: proc(t: ^testing.T) {
	s: term.Session
	v: View
	if !testing.expect(t, term.session_init(&s, term.Config{cwd = "/"}) == .None) {return}
	defer term.session_destroy(&s)
	term.session_set_focus(&s, true)
	if !testing.expect(t, view_init(&v, &s)) {return}
	defer view_destroy(&v)
	if !testing.expect(t, view_measure(&v)) {return}
	h := v.row_h
	base :: HEADER_H + 2 * PAD
	view_sync(&v) // no content yet
	testing.expect(t, view_resize(&v, {width = 400, height = base+h, scale = 1}))
	view_sync(&v)
	testing.expect_value(t, v.scroll_y, f64(view_rows(&v)-1)*h)
	testing.expect(t, view_resize(&v, {width = 400, height = base+2*h, scale = 1}))
	testing.expect_value(t, v.scroll_y, f64(view_rows(&v)-2)*h)
	testing.expect(t, view_resize(&v, {width = 400, height = base+h, scale = 1}))
	testing.expect_value(t, v.scroll_y, f64(view_rows(&v)-1)*h)
	for follow, i in ([2]bool{true, false}) {
		v.scroll_y = max_scroll_y(view_rows(&v), h, h) - 0.5 if follow else h/2
		testing.expect(t, view_resize(&v, {scale = 1}))
		testing.expect(t, view_resize(&v, {scale = 2}))
		term.session_insert_text(&s, "ls")
		req, _, _ := term.session_submit(&s, u64(i+1))
		defer term.request_destroy(&req)
		status, _ := term.session_complete(&s, term.Completion{generation = req.generation, serial = req.serial, kind = req.kind, stdout = "a\nb\nc\n"})
		testing.expect_value(t, status, term.Complete_Status.Applied)
		view_sync(&v)
		testing.expect(t, view_resize(&v, {width = 400, height = base+3*h, scale = 2}))
		view_sync(&v)
		want := max_scroll_y(view_rows(&v), h, 3*h) if follow else h/2
		testing.expect_value(t, v.scroll_y, want)
		first, end := visible_range(want, 3*h, h, view_rows(&v))
		testing.expect(t, v.first == first && v.end == end)
		testing.expect(t, view_resize(&v, {width = 400, height = base+h, scale = 1}))
	}
	testing.expect(t, view_resize(&v, {scale = 1}))
	testing.expect(t, v.first == 0 && v.end == 0)
	term.session_insert_text(&s, "cle")
	view_sync(&v)
	testing.expect(t, view_resize(&v, {width = 400, height = base+h, scale = 1}))
	testing.expect(t, v.reveal_x && v.end == view_rows(&v))
	testing.expect_value(t, v.scroll_y, max_scroll_y(view_rows(&v), h, h))
	testing.expect(t, view_resize(&v, {scale = 1}))
	term.session_insert_text(&s, "ar")
	v.scroll_x = 100
	term.session_submit(&s, 3)
	view_sync(&v)
	testing.expect_value(t, v.scroll_x, f64(0))
	testing.expect(t, view_resize(&v, {width = 400, height = base+h, scale = 1}))
	testing.expect_value(t, v.scroll_y, max_scroll_y(view_rows(&v), h, h))
}
