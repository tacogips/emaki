#+build darwin
package emaki_diagram_view

import "core:math"
import dg "../diagram"

// Straight (non-premultiplied) RGBA in [0, 1].
Rgba :: [4]f32

// Overlay colors of the canvas: HSL (0.6, 0.8, 0.5) blue and (0.1, 0.9, 0.5) orange.
BLUE_HSL :: [3]f64{0.6, 0.8, 0.5}
ORANGE_HSL :: [3]f64{0.1, 0.9, 0.5}
GRAY_15_HSL :: [3]f64{0.0, 0.0, 0.15}

hex_digit :: proc(c: u8) -> (v: int, ok: bool) {
	switch c {
	case '0' ..= '9':
		return int(c - '0'), true
	case 'a' ..= 'f':
		return int(c - 'a') + 10, true
	case 'A' ..= 'F':
		return int(c - 'A') + 10, true
	}
	return 0, false
}

// #RGB, #RGBA, #RRGGBB and #RRGGBBAA. The alpha (255 when absent) is multiplied once by
// the opacity clamped to [0, 1]. Anything else, including a nonfinite opacity, is invalid.
parse_hex_color :: proc(s: string, opacity: f64) -> (c: Rgba, ok: bool) {
	if !dg.is_finite(opacity) {return {}, false}
	if len(s) < 1 || s[0] != '#' {return {}, false}
	body := s[1:]
	n := len(body)
	if n != 3 && n != 4 && n != 6 && n != 8 {return {}, false}
	ch: [4]int = {0, 0, 0, 255}
	if n <= 4 {
		for i in 0 ..< n {
			d, dok := hex_digit(body[i])
			if !dok {return {}, false}
			ch[i] = d * 17
		}
	} else {
		for i in 0 ..< n / 2 {
			hi, hok := hex_digit(body[2 * i])
			lo, lok := hex_digit(body[2 * i + 1])
			if !hok || !lok {return {}, false}
			ch[i] = hi * 16 + lo
		}
	}
	op := clamp(opacity, 0.0, 1.0)
	return Rgba{f32(f64(ch[0]) / 255.0), f32(f64(ch[1]) / 255.0), f32(f64(ch[2]) / 255.0), f32(f64(ch[3]) / 255.0 * op)}, true
}

@(private)
hue_channel :: proc(lo, hi, t0: f64) -> f64 {
	t := t0
	if t < 0 {t += 1}
	if t > 1 {t -= 1}
	if t < 1.0 / 6.0 {return lo + (hi - lo) * 6.0 * t}
	if t < 0.5 {return hi}
	if t < 2.0 / 3.0 {return lo + (hi - lo) * (2.0 / 3.0 - t) * 6.0}
	return lo
}

// Convert the diagram overlay HSL palette in f64 and narrow only the output channels.
hsl_to_rgba :: proc(hsl: [3]f64, a: f64) -> Rgba {
	h, s, l := hsl[0], hsl[1], hsl[2]
	h = h - math.floor(h)
	q := l * (1.0 + s) if l < 0.5 else l + s - l * s
	p := 2.0 * l - q
	if s == 0 {
		return Rgba{f32(l), f32(l), f32(l), f32(a)}
	}
	return Rgba{f32(hue_channel(p, q, h + 1.0 / 3.0)), f32(hue_channel(p, q, h)), f32(hue_channel(p, q, h - 1.0 / 3.0)), f32(a)}
}

rgba_to_hsl :: proc(c: Rgba) -> (hsl: [3]f64) {
	r, g, b := f64(c[0]), f64(c[1]), f64(c[2])
	mx := max(r, g, b)
	mn := min(r, g, b)
	l := (mx + mn) / 2.0
	d := mx - mn
	if d == 0 {
		return {0, 0, l}
	}
	s := d / (2.0 - mx - mn) if l > 0.5 else d / (mx + mn)
	h: f64
	if mx == r {
		h = (g - b) / d + (6.0 if g < b else 0.0)
	} else if mx == g {
		h = (b - r) / d + 2.0
	} else {
		h = (r - g) / d + 4.0
	}
	return {h / 6.0, s, l}
}

// The fill shade of an evaluated path: lightness only, alpha preserved. `None` suppresses
// the fill.
shade_fill_color :: proc(c: Rgba, mode: dg.Path_Fill) -> (out: Rgba, ok: bool) {
	hsl := rgba_to_hsl(c)
	l := hsl[2]
	switch mode {
	case .None:
		return {}, false
	case .Norm:
	case .Lighten:
		l = l + (1.0 - l) * 0.4
	case .Lighten_Less:
		l = l + (1.0 - l) * 0.2
	case .Darken:
		l = l * 0.6
	case .Darken_Less:
		l = l * 0.8
	}
	if mode == .Norm {
		return c, true
	}
	return hsl_to_rgba({hsl[0], hsl[1], l}, f64(c[3])), true
}
