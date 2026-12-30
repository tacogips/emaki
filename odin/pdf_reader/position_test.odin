#+build darwin
#+test
package pdf_reader

import "core:testing"

@(test)
reader_point_jump :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {return}
	r: Reader
	if !new_reader(t, &e, &r, 500) {return}
	defer reader_release(&r)
	testing.expect_value(t, reader_go_to_point(&r, 1, 5000), Error.None)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, f32(966)) // 816 + half of 300
	testing.expect_value(t, reader_go_to_point(&r, 4, 5000), Error.None)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, f32(2880)) // 3380 - view height
	testing.expect_value(t, reader_go_to_point(&r, 4, 10001), Error.Bad_Input)
	testing.expect_value(t, reader_go_to_point(&r, 5, 0), Error.Bad_Input)
	testing.expect_value(t, reader_snapshot(&r).scroll_y, f32(2880))
}
