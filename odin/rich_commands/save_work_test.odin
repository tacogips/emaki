#+test
package rich_commands

// Saving visits every element, pool row and canvas a bounded number of times, however many of
// them are unrelated to each other.

import codec "../rich_codec"
import drawing "../drawing"
import rich "../rich"
import "core:strings"
import "core:testing"

// n unreferenced drawings, n elements without a drawing, and a referenced drawing whose id
// appears twice in the pool.
@(private = "file")
measure :: proc(t: ^testing.T, n: int) -> (work, total: int, out: string) {
	c: Rich_Commands
	if !testing.expect_value(t, init(&c, ""), Error.None) {return}
	defer destroy(&c)
	for i in 0 ..< n {
		cv: drawing.Canvas_Doc
		testing.expect(t, drawing.canvas_init(&cv, u64(100 + i), "unused") == .None)
		testing.expect(t, append_canvas(&c, &cv) == .None)
		drawing.canvas_destroy(&cv)
		applied, err := insert_element(&c, rich.Custom{"k", "p"})
		testing.expect(t, applied && err == .None)
	}
	applied, err := insert_element(&c, rich.Canvas{canvas_id = 7, title = "kept"})
	testing.expect(t, applied && err == .None)
	for title in ([2]string{"first", "second"}) {
		cv: drawing.Canvas_Doc
		testing.expect(t, drawing.canvas_init(&cv, 7, title) == .None)
		testing.expect(t, append_canvas(&c, &cv) == .None)
		drawing.canvas_destroy(&cv)
	}
	enc: codec.Encoded
	defer codec.encoded_destroy(&enc)
	save_work = 0
	testing.expect_value(t, to_json(&c, &enc).code, codec.Error.None)
	// pool, elements and no interactive canvases
	return save_work, (n + 2) + (n + 1), strings.clone(string(enc.bytes), context.temp_allocator)
}

@(test)
test_save_work_is_linear_in_pool_and_elements :: proc(t: ^testing.T) {
	for n in ([2]int{64, 128}) {
		work, total, out := measure(t, n)
		testing.expectf(t, work <= 3 * total, "n %d: %d visits for %d pool rows and elements", n, work, total)
		// Both rows of the duplicated id, in pool order, and nothing unreferenced.
		first, second := strings.index(out, `"title":"first"`), strings.index(out, `"title":"second"`)
		testing.expect(t, first >= 0 && second > first && !strings.contains(out, "unused"))
	}
}
