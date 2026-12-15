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
	{.Back, {-2, 0}, {2, -4}, {2, 0}},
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
