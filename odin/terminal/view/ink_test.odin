#+test
#+build darwin
package terminal_view

import "core:testing"
import text "../../../vendor/gekko/text"

@(test)
row_ink_maps_weight_and_slant_over_all_combinations :: proc(t: ^testing.T) {
	custom := Rgba{0.25, 0.5, 0.75, 0.0} // input alpha is ignored
	for bits in 0 ..< 8 {
		s := Pen_Style {
			ink    = custom,
			hidden = bits & 1 != 0,
			bold   = bits & 2 != 0,
			italic = bits & 4 != 0,
		}
		rgba, flags, omit := row_ink(s)
		testing.expect_value(t, rgba.r, custom.r)
		testing.expect_value(t, rgba.g, custom.g)
		testing.expect_value(t, rgba.b, custom.b)
		if s.hidden {
			testing.expect_value(t, rgba.a, f32(0))
			testing.expect(t, flags == {})
		} else {
			testing.expect_value(t, rgba.a, f32(1))
			testing.expect_value(t, .Bold in flags, s.bold)
			testing.expect_value(t, .Oblique in flags, s.italic)
		}
		testing.expect(t, !omit) // non-default color is never omitted
	}
}

@(test)
row_ink_omits_only_plain_default_ink :: proc(t: ^testing.T) {
	plain := Pen_Style{ink = FG}
	_, f0, o0 := row_ink(plain)
	testing.expect(t, f0 == {} && o0)
	for s in ([]Pen_Style{{ink = FG, bold = true}, {ink = FG, italic = true}, {ink = FG, hidden = true}}) {
		_, _, omit := row_ink(s)
		testing.expect(t, !omit)
	}
	zero_alpha := Pen_Style{ink = Rgba{FG.r, FG.g, FG.b, 0}}
	rgba, _, omit := row_ink(zero_alpha)
	testing.expect_value(t, rgba, FG)
	testing.expect(t, omit)
	both := Pen_Style{ink = FG, bold = true, italic = true}
	_, fl, _ := row_ink(both)
	testing.expect(t, fl == text.Emphasis_Flags{.Bold, .Oblique})
}
