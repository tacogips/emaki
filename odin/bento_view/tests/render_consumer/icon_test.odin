#+build darwin
package render_consumer

import "core:testing"
import bv "../.."
import bi "../../interaction"

// Coordinates are logical offsets from a button's center. Sample two features
// and a hole in each silhouette without asking the painter for its paths.
Landmark :: struct {
	icon: bi.Icon,
	a, b, gap: [2]f64,
}

LANDMARKS := [bi.ICON_ALL_COUNT]Landmark {
	{.Open_Pdf, {-5, 0}, {2, -4}, {0, -3}},
	{.Open_Images, {-2.5, -1.5}, {5.5, 1}, {2, -2}},
	// The chevron tip is at -2.34. Sampling at -2.4 uses the pixel center (-2.5, 0.5) at 1x,
	// well inside the stroke, instead of the marginal pixel center (-1.5, 0.5).
	{.Back, {-2.4, 0}, {2, -4}, {2, 0}},
	{.Forward, {2, 0}, {-2, -4}, {-2, 0}},
	{.Pdf_View, {0, -2.5}, {-4.5, 1}, {2.5, 3.5}},
	{.Canvas_View, {0, -4}, {1.5, 4}, {0, 0}},
	{.Run_Ocr, {0, 0}, {5, -5}, {0, -5}},
	{.Menu, {-3, -4}, {-3, 0}, {0, 2}},
	{.Settings, {-2, 0}, {0, 5}, {0, 0}},
	{.Toc, {-4.5, 0}, {4, -4}, {-2.5, 2}},
	{.Search, {-5, -1}, {4, 4}, {-1, -1}},
	{.Chat, {0, -5}, {-3, 4}, {3, 4}},
	{.History, {0, -2}, {5, 0}, {-2, 1}},
	{.Pin, {0, 5}, {0, -5}, {0, -2}},
	{.Close, {-3, -3}, {3, -3}, {0, 4}},
	{.Library, {2.5, 3}, {-5, 0}, {3.8, -5}},
	{.Settings_Gear, {0, -6.5}, {2.5, 0}, {0, 0}},
	{.Close_X, {-4, 4}, {4, 4}, {4, 0}},
	{.Refresh, {0, 5.5}, {4, -6}, {-1.5, -5.5}},
	{.Sliders, {-2, -5.5}, {2.5, 1.5}, {-4, 2}},
	{.Warning_Triangle, {0, -5.5}, {-4, 5.5}, {-2, 3}},
}

icon_origin :: proc(i: int) -> [2]f64 {
	return {f64(8 + (i%7)*32 + 16), f64(6 + (i/7)*36 + 18)}
}

@(test)
test_all_icon_landmarks :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {return}
	defer fixture_destroy(&f)
	buttons: [bi.ICON_ALL_COUNT]bv.Standalone
	for mark, i in LANDMARKS {
		o := icon_origin(i)
		buttons[i] = {kind = .Icon_Button, icon = mark.icon, rect = {f32(o.x)-15, f32(o.y)-15, 30, 30}}
	}
	themes := [?]bi.Bento_Theme{bi.theme_dark(), bi.theme_light()}
	for &th in themes {
		bg, fg, _ := bi.button_colors(bi.icon_theme_from_bento(th), false)
		delta := over(over(rgb8(BACKDROP_DARK), bg), fg) - over(rgb8(BACKDROP_DARK), bg)
		full := max(abs(delta.r), abs(delta.g), abs(delta.b))
		testing.expect(t, full > 40)
		for scale in 1 ..= 2 {
			img, ok := render(t, &f, scene(buttons[:], &th, BACKDROP_DARK), scale, BACKDROP_DARK)
			if !ok {return}
			for mark, i in LANDMARKS {
				o := icon_origin(i)
				base := pixel(img, o.x-10, o.y, scale)
				points := [3][2]f64{mark.a, mark.b, mark.gap}
				for pt, j in points {
					ink := pixel(img, o.x+pt.x, o.y+pt.y, scale)
					d := max(abs(ink.r-base.r), abs(ink.g-base.g), abs(ink.b-base.b))
					testing.expectf(t, 100*d >= 35*full if j < 2 else 100*d <= 12*full,
						"%v landmark %d at %dx contrast %d/%d", mark.icon, j, scale, d, full)
				}
				// Two different glyphs must not silently map to one shader input,
				// especially the two gear variants and the two close symbols.
				for k in 0 ..< i {
					other := icon_origin(k)
					different := false
					outer: for y in -8*scale ..< 8*scale {
						for x in -8*scale ..< 8*scale {
							dx, dy := f64(x)/f64(scale), f64(y)/f64(scale)
							if !near(pixel(img,o.x+dx,o.y+dy,scale), pixel(img,other.x+dx,other.y+dy,scale), 4) {
								different = true
								break outer
							}
						}
					}
					testing.expectf(t, different, "indistinguishable %v and %v", mark.icon, LANDMARKS[k].icon)
				}
			}
		}
	}
}

// landmark_holds is the same oracle as test_all_icon_landmarks for one glyph: both feature
// points are inked and the hole stays quiet.
landmark_holds :: proc(img: Image, mark: Landmark, o: [2]f64, scale: int, full: int) -> bool {
	base := pixel(img, o.x - 10, o.y, scale)
	points := [3][2]f64{mark.a, mark.b, mark.gap}
	for pt, j in points {
		ink := pixel(img, o.x + pt.x, o.y + pt.y, scale)
		d := max(abs(ink[0] - base[0]), abs(ink[1] - base[1]), abs(ink[2] - base[2]))
		if j < 2 && 100 * d < 35 * full {
			return false
		}
		if j == 2 && 100 * d > 12 * full {
			return false
		}
	}
	return true
}

// Negative control: the oracle must reject a swapped glyph and an omitted glyph, or its
// passes above would prove nothing.
@(test)
test_icon_oracle_rejects_swapped_and_omitted_glyphs :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f) {return}
	defer fixture_destroy(&f)
	th := bi.theme_dark()
	bg, fg, _ := bi.button_colors(bi.icon_theme_from_bento(th), false)
	delta := over(over(rgb8(BACKDROP_DARK), bg), fg) - over(rgb8(BACKDROP_DARK), bg)
	full := max(abs(delta.r), abs(delta.g), abs(delta.b))
	search := LANDMARKS[10]
	close_mark := LANDMARKS[14]
	testing.expect_value(t, search.icon, bi.Icon.Search)
	testing.expect_value(t, close_mark.icon, bi.Icon.Close)
	o := icon_origin(0)
	rect := bi.Rect{f32(o.x) - 15, f32(o.y) - 15, 30, 30}
	for scale in 1 ..= 2 {
		shown := [?]bi.Icon{.Search, .Close}
		for icon in shown {
			one := [1]bv.Standalone{{kind = .Icon_Button, icon = icon, rect = rect}}
			img, ok := render(t, &f, scene(one[:], &th, BACKDROP_DARK), scale, BACKDROP_DARK)
			if !ok {return}
			testing.expectf(t, landmark_holds(img, LANDMARKS[10 if icon == .Search else 14], o, scale, full), "own landmarks of %v at %dx", icon, scale)
			// Swap: the other glyph's landmarks must be rejected.
			other := close_mark if icon == .Search else search
			testing.expectf(t, !landmark_holds(img, other, o, scale, full), "oracle accepted %v's landmarks on a %v at %dx", other.icon, icon, scale)
		}
		// Omit: an icon-less button (the fill only) must fail every glyph's landmarks.
		none := [1]bv.Standalone{{kind = .Icon_Button, icon = .Search, rect = rect, disabled = false}}
		img, ok := render(t, &f, scene(none[:], &th, BACKDROP_DARK), scale, BACKDROP_DARK)
		if !ok {return}
		// Paint the glyph away by comparing against the fill: the base pixel itself.
		fill := pixel(img, o.x - 10, o.y, scale)
		// The idle fill may be fully transparent; it must still be the composited button base.
		testing.expectf(t, near(fill, over(rgb8(BACKDROP_DARK), bg), 2), "button base %v at %dx", fill, scale)
		blank := Image{w = img.w, h = img.h, px = make([]u8, len(img.px), context.temp_allocator)}
		for i in 0 ..< len(blank.px) {
			blank.px[i] = img.px[(i / 4) * 4 + i % 4] if i % 4 == 3 else u8(fill[i % 4])
		}
		for mark in LANDMARKS {
			testing.expectf(t, !landmark_holds(blank, mark, o, scale, full), "oracle accepted omitted glyph %v at %dx", mark.icon, scale)
		}
	}
}
