#+test
package document_view

import "core:testing"
import "../decor"
import "../rich"
import "../stream"

@(test)
search_literal_overlap_policy_and_utf8 :: proc(t: ^testing.T) {
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, Text_Source{text = "aXa猫a"})
	testing.expect_value(t, err, Error.None)
	g0 := generation(&v)
	n, serr := search(&v, "a")
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, n, uint(3))
	want := [3][2]uint{{0, 1}, {2, 3}, {6, 7}}
	for w, i in want {
		m, ok := mark_at(&v, .Search, uint(i))
		testing.expect(t, ok)
		testing.expect_value(t, m.from, w[0])
		testing.expect_value(t, m.to, w[1])
		bg, has := m.style.background.?
		testing.expect(t, has)
		testing.expect_value(t, bg, decor.rgba_from_u8(255, 214, 64, 128))
		testing.expect(t, m.style.color == nil)
	}
	testing.expect_value(t, generation(&v), g0 + 1)
	// same query: cached count, no generation change
	n, serr = search(&v, "a")
	testing.expect_value(t, n, uint(3))
	testing.expect_value(t, generation(&v), g0 + 1)
	// a changed query with zero hits still advances the generation
	n, serr = search(&v, "zz")
	testing.expect_value(t, n, uint(0))
	testing.expect_value(t, generation(&v), g0 + 2)
	// empty clears
	n, _ = search(&v, "")
	testing.expect_value(t, n, uint(0))
	c, _ := mark_count(&v, .Search)
	testing.expect_value(t, c, uint(0))
	q, _ := query(&v)
	testing.expect_value(t, q, "")
	// malformed query is rejected before any change
	g := generation(&v)
	_, serr = search(&v, "\xff")
	testing.expect_value(t, serr, Error.Invalid_Utf8)
	testing.expect_value(t, generation(&v), g)
}

@(test)
search_non_overlapping_and_cross_entry :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	n, _ := search(&v, "b\n😀")
	testing.expect_value(t, n, uint(1)) // crosses the entry separator
	m, _ := mark_at(&v, .Search, 0)
	testing.expect_value(t, m.from, uint(1))
	testing.expect_value(t, m.to, uint(7))
	_, _ = set_source(&v, Text_Source{text = "aaaaa"})
	n, _ = search(&v, "aa")
	testing.expect_value(t, n, uint(2))
	// a refresh keeps the query and recomputes the hits on the new text
	feed := [1]stream.Entry_View{{id = 0, content = "猫"}}
	_, _ = set_source(&v, feed[:])
	n, _ = search(&v, "猫")
	testing.expect_value(t, n, uint(1))
	more := [1]stream.Entry_View{{id = 0, content = "猫猫猫"}}
	testing.expect_value(t, refresh_entries(&v, more[:], 1), Error.None)
	c, _ := mark_count(&v, .Search)
	testing.expect_value(t, c, uint(3))
	q, _ := query(&v)
	testing.expect_value(t, q, "猫")
}

@(test)
rich_spans_map_styles_and_utf8_offsets :: proc(t: ^testing.T) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	color := rich.Rgba{120.0 / 255.0, 30.0 / 255.0, 40.0 / 255.0, 1}
	back := rich.Rgba{20.0 / 255.0, 30.0 / 255.0, 40.0 / 255.0, 120.0 / 255.0}
	span := rich.Rich_Span {
		from      = 3,
		to        = 7,
		bold      = {true, true},
		italic    = {true, true},
		underline = {true, true},
		strike    = {true, true},
		color     = {true, color},
		highlight = {true, back},
	}
	added, aerr := rich.add_span(&store, span, 7)
	testing.expect(t, added)
	testing.expect_value(t, aerr, rich.Error.None)
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, Rich_Source{text = "abc😀", store = &store, foreground = decor.rgba_from_u8(1, 2, 3, 255)})
	testing.expect_value(t, err, Error.None)
	c, _ := mark_count(&v, .Rich)
	testing.expect_value(t, c, uint(1))
	m, _ := mark_at(&v, .Rich, 0)
	testing.expect_value(t, m.from, uint(3))
	testing.expect_value(t, m.to, uint(7))
	got_color, _ := m.style.color.?
	testing.expect_value(t, got_color, color)
	got_back, _ := m.style.background.?
	testing.expect_value(t, got_back, back)
	got_weight, _ := m.style.weight.?
	testing.expect_value(t, got_weight, decor.Font_Weight.Bold)
	got_style, _ := m.style.font_style.?
	testing.expect_value(t, got_style, decor.Font_Style.Italic)
	u, _ := m.style.underline.?
	testing.expect_value(t, u.color, color)
	testing.expect_value(t, u.thickness, u8(1))
	got_strike, _ := m.style.strike.?
	testing.expect_value(t, got_strike, color)
	// switching to plain text clears the rich layer
	_, err = set_source(&v, Text_Source{text = "abc"})
	testing.expect_value(t, err, Error.None)
	c, _ = mark_count(&v, .Rich)
	testing.expect_value(t, c, uint(0))
}

@(test)
false_fonts_default_ink_and_absent_stay_absent :: proc(t: ^testing.T) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	span := rich.Rich_Span {
		from      = 0,
		to        = 1,
		bold      = {true, false},
		italic    = {true, false},
		underline = {true, true},
		strike    = {true, false},
	}
	_, _ = rich.add_span(&store, span, 1)
	v := open(t)
	defer destroy(&v)
	_, _ = set_source(&v, Rich_Source{text = "x", store = &store}) // foreground absent
	m, ok := mark_at(&v, .Rich, 0)
	testing.expect(t, ok)
	w, wok := m.style.weight.?
	testing.expect(t, wok) // explicit Normal, not absent
	testing.expect_value(t, w, decor.Font_Weight.Normal)
	f, fok := m.style.font_style.?
	testing.expect(t, fok)
	testing.expect_value(t, f, decor.Font_Style.Normal)
	u, uok := m.style.underline.?
	testing.expect(t, uok)
	testing.expect_value(t, u.color, decor.rgba_from_u8(216, 222, 233, 255)) // palette text
	testing.expect(t, m.style.strike == nil)
	testing.expect(t, m.style.color == nil)
	testing.expect(t, m.style.background == nil)
	// transparent foreground is a value, not absence
	clear := decor.Rgba{0, 0, 0, 0}
	_, _ = set_source(&v, Rich_Source{text = "x", store = &store, foreground = clear})
	m, _ = mark_at(&v, .Rich, 0)
	u, _ = m.style.underline.?
	testing.expect_value(t, u.color, clear)
}

@(test)
rich_rejects_bad_spans_and_nonfinite_colors :: proc(t: ^testing.T) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	_, _ = rich.add_span(&store, rich.Rich_Span{from = 0, to = 4}, 4)
	v := open(t)
	defer destroy(&v)
	// span [0,4) is not a scalar boundary of "猫猫"? 猫 is 3 bytes: 4 is inside the second scalar
	_, err := set_source(&v, Rich_Source{text = "猫猫", store = &store})
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect_value(t, source_kind(&v), Kind.None)
	// text shorter than the span
	_, err = set_source(&v, Rich_Source{text = "ab", store = &store})
	testing.expect_value(t, err, Error.Invalid_Data)
	// nonfinite foreground
	inf := decor.Rgba{transmute(f32)u32(0x7f800000), 0, 0, 1}
	_, err = set_source(&v, Rich_Source{text = "abcd", store = &store, foreground = inf})
	testing.expect_value(t, err, Error.Invalid_Data)
	// nil and unready stores
	_, err = set_source(&v, Rich_Source{text = "abcd"})
	testing.expect_value(t, err, Error.Invalid_Data)
	dead: rich.Rich_Store
	_, err = set_source(&v, Rich_Source{text = "abcd", store = &dead})
	testing.expect_value(t, err, Error.Invalid_Data)
}
