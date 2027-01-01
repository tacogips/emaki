#+test
package emaki_controls

import "core:testing"

@(test)
example_placement :: proc(t: ^testing.T) {
	box := Rect{10, 4, 60, 20}
	label := Text{advance = 30, cap = 16, ink = {2, 59}}
	testing.expect_value(t, place(box, label, {pad = 8}, {2, 2}).pen, [2]f64{24.5, 18})
	p := place(box, label, {pad = 8, icon = {10, 10}, gap = 4}, {2, 2})
	testing.expect_value(t, p.pen, [2]f64{31.5, 18})
	testing.expect_value(t, p.icon, Rect{18.5, 9, 10, 10})
	testing.expect_value(t, place(box, label, {align = .Start, pad = 8}, {2, 2}).pen.x, 18)
	testing.expect_value(t, place(box, label, {align = .End, pad = 8}, {2, 2}).pen.x, 32)
}

@(test)
natural_width_fits :: proc(t: ^testing.T) {
	for i in 0 ..< 20000 {
		scale := f64(1 + i % 2)
		advance := f64(i % 241) / scale
		cap := 1 + i % 37
		spec := Spec{pad = 8, icon = {10, 10} if i % 3 == 0 else {}, gap = 4}
		box := Rect{f64(i % 29 - 14)/8, f64(i % 17 - 8)/8, natural_width(advance, spec), 32}
		label := Text{advance = advance, cap = cap}
		group := int(advance * scale)
		if spec.icon.x > 0 {
			group += int(10 * scale)
			if advance > 0 do group += int(4 * scale)
		}
		p := place(box, label, spec, {scale, scale})
		if !testing.expect(t, p.fits) do return
		first := int(p.icon.x*scale) if spec.icon.x > 0 else int(p.pen.x*scale)
		left := first - int(p.clip.x*scale)
		right := int(p.clip.w*scale) - left - group
		testing.expect(t, left >= 0 && right >= 0 && abs(left-right) <= 1)
		above := int((p.pen.y - p.clip.y)*scale) - cap
		below := int(p.clip.h*scale) - above - cap
		testing.expect(t, abs(above-below) <= 1)
		for align in ([2]Align{.Start,.End}) {
			other := spec
			other.align = align
			r := place(box,label,other,{scale,scale})
			testing.expect(t,r.fits && r.pen.y == p.pen.y)
			testing.expect(t,r.pen.x >= r.clip.x && r.pen.x + advance <= r.clip.x+r.clip.w)
		}
	}
}

@(test)
degenerate_room :: proc(t: ^testing.T) {
	p := place({0, 0, 4, 2}, {}, {pad = 4}, {1, 1})
	testing.expect(t, p.fits && p.clip.w == 0)
	p = place({0, 0, 4, 2}, {cap = 8}, {pad = 4, icon = {2, 2}}, {1, 1})
	testing.expect(t, !p.fits && p.icon.y == 0)
	testing.expect_value(t, baseline(0, 20, {ascent = 10, descent = 2}, 1), 14)
}
