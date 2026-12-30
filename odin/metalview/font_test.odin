#+build darwin
#+test
package metalview

// The view resolves its font once, at init and at set_font; every row and line number is
// shaped with that reference.

import "core:strings"
import "core:testing"

@(private = "file")
expect_one_font :: proc(t: ^testing.T, v: ^View, rows: uint) {
	testing.expect_value(t, window_count(resident_rows(v)), rows)
	for r in resident_rows(v).first ..< resident_rows(v).to {
		e := row_entry(v, r)
		if !testing.expect(t, e != nil && e.label.ready) {
			return
		}
		testing.expectf(t, e.line.font == v.font.ref, "row %v has its own font", r)
		testing.expectf(t, e.label.line.font == v.font.ref, "label %v has its own font", r)
	}
}

@(test)
test_rows_and_labels_share_the_view_font :: proc(t: ^testing.T) {
	h: Harness
	src := strings.repeat("plain row\n", 60, context.temp_allocator)
	if !harness_init(t, &h, src[:len(src) - 1]) {return}
	defer harness_destroy(&h)
	v := &h.view
	p := params_for(320, 3000, 1)
	if !testing.expect_value(t, prepare(v, p), Error.None) {return}
	expect_one_font(t, v, 60)

	old, gen := v.font.ref, v.font_gen
	if !testing.expect_value(t, set_font(v, "Menlo", v.size), Error.None) {return}
	testing.expect_value(t, v.font_gen, gen + 1)
	testing.expect(t, v.font.ref != old, "a family change resolves a new font")
	if !testing.expect_value(t, prepare(v, p), Error.None) {return}
	expect_one_font(t, v, 60)
	testing.expect_value(t, row_line(v, 0).family, "Menlo")

	// the same family and size change nothing
	kept, kept_gen := v.font.ref, v.font_gen
	testing.expect_value(t, set_font(v, "Menlo", v.size), Error.None)
	testing.expect(t, v.font.ref == kept && v.font_gen == kept_gen)

	testing.expect_value(t, set_font(v, "Menlo", v.size + 3), Error.None)
	testing.expect_value(t, v.font.size, v.size)
	if !testing.expect_value(t, prepare(v, p), Error.None) {return}
	testing.expect_value(t, row_line(v, 0).size, v.size)

	// a refused family leaves the old font drawing
	kept, kept_gen = v.font.ref, v.font_gen
	testing.expect_value(t, set_font(v, "bad\xc0\x80", 14), Error.Bad_Input)
	testing.expect(t, v.font.ref == kept && v.font_gen == kept_gen && view_family(v) == "Menlo")
	testing.expect_value(t, prepare(v, p), Error.None)
}
