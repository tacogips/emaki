// Package bento_interaction is the headless view owner of the Bento view. It owns copied
// content, the public odin/bento_grid layout core, measured geometry, routed input, typed
// effects and the pure frame-retirement transitions. It imports only the standard library
// and odin/bento_grid: no Gekko, no Metal, no window. See ../design.md and ../implementation.md.
package bento_interaction

import "core:math"

// Hsla is the archived GPUI color: hue, saturation and lightness in [0,1] plus alpha.
Hsla :: struct {
	h, s, l, a: f32,
}

hsla :: proc "contextless" (h, s, l, a: f32) -> Hsla {
	return Hsla{h, s, l, a}
}

// with_opacity multiplies alpha (GPUI Hsla::opacity).
with_opacity :: proc "contextless" (c: Hsla, factor: f32) -> Hsla {
	return Hsla{c.h, c.s, c.l, c.a * factor}
}

// opaque_hsla returns an opaque (a = 1) copy: only alpha changes.
opaque_hsla :: proc "contextless" (c: Hsla) -> Hsla {
	return Hsla{c.h, c.s, c.l, 1}
}

@(private)
unit :: proc "contextless" (v: f32) -> f32 {
	if !(v >= 0) {
		return 0
	}
	if v > 1 {
		return 1
	}
	return v
}

// hsla_to_rgba converts to straight RGBA in [0,1] once at the drawing boundary. Alpha is
// carried unchanged and applied exactly once by the blend.
hsla_to_rgba :: proc(c: Hsla) -> [4]f32 {
	h := c.h
	if !(h >= 0) || h - h != 0 {
		h = 0
	}
	h = math.mod(h, f32(1.0))
	h6 := h * 6.0
	s := unit(c.s)
	l := unit(c.l)
	chroma := (1.0 - abs(2.0 * l - 1.0)) * s
	x := chroma * (1.0 - abs(math.mod(h6, f32(2.0)) - 1.0))
	m := l - chroma * 0.5
	r, g, b: f32
	switch int(h6) {
	case 0:
		r, g, b = chroma, x, 0
	case 1:
		r, g, b = x, chroma, 0
	case 2:
		r, g, b = 0, chroma, x
	case 3:
		r, g, b = 0, x, chroma
	case 4:
		r, g, b = x, 0, chroma
	case:
		r, g, b = chroma, 0, x
	}
	return [4]f32{unit(r + m), unit(g + m), unit(b + m), unit(c.a)}
}

// Bento_Theme mirrors BentoTheme of bento.rs: palette and geometry tokens. Every field is
// caller-mutable; the view copies the value it is given.
Bento_Theme :: struct {
	window_tint:      Hsla,
	surface:          Hsla,
	surface_elevated: Hsla,
	surface_subtle:   Hsla,
	border:           Hsla,
	border_subtle:    Hsla,
	text_primary:     Hsla,
	text_secondary:   Hsla,
	text_muted:       Hsla,
	accent:           Hsla,
	accent_muted:     Hsla,
	positive:         Hsla,
	warning:          Hsla,
	critical:         Hsla,
	card_radius:      f32,
	tile_radius:      f32,
	card_padding:     f32,
}

// Appearance mirrors the four GPUI WindowAppearance values.
Appearance :: enum u8 {
	Light,
	Dark,
	Vibrant_Light,
	Vibrant_Dark,
}

// theme_dark is BentoTheme::dark(): every HSLA literal of the archive, unchanged.
theme_dark :: proc() -> Bento_Theme {
	return Bento_Theme {
		window_tint = hsla(0.62, 0.14, 0.08, 0.42),
		surface = hsla(0.62, 0.12, 0.14, 0.56),
		surface_elevated = hsla(0.62, 0.12, 0.19, 0.72),
		surface_subtle = hsla(0.62, 0.10, 0.11, 0.38),
		border = hsla(0.0, 0.0, 1.0, 0.14),
		border_subtle = hsla(0.0, 0.0, 1.0, 0.08),
		text_primary = hsla(0.0, 0.0, 0.96, 1.0),
		text_secondary = hsla(0.62, 0.08, 0.76, 1.0),
		text_muted = hsla(0.62, 0.06, 0.58, 1.0),
		accent = hsla(0.58, 0.78, 0.60, 1.0),
		accent_muted = hsla(0.58, 0.60, 0.52, 0.28),
		positive = hsla(0.39, 0.66, 0.52, 1.0),
		warning = hsla(0.11, 0.88, 0.58, 1.0),
		critical = hsla(0.99, 0.78, 0.60, 1.0),
		card_radius = 12.0,
		tile_radius = 8.0,
		card_padding = 14.0,
	}
}

// theme_light is BentoTheme::light().
theme_light :: proc() -> Bento_Theme {
	return Bento_Theme {
		window_tint = hsla(0.60, 0.18, 0.95, 0.45),
		surface = hsla(0.0, 0.0, 0.98, 0.62),
		surface_elevated = hsla(0.0, 0.0, 1.0, 0.78),
		surface_subtle = hsla(0.60, 0.12, 0.93, 0.48),
		border = hsla(0.62, 0.15, 0.12, 0.14),
		border_subtle = hsla(0.62, 0.15, 0.12, 0.08),
		text_primary = hsla(0.62, 0.14, 0.12, 1.0),
		text_secondary = hsla(0.62, 0.10, 0.32, 1.0),
		text_muted = hsla(0.62, 0.08, 0.48, 1.0),
		accent = hsla(0.58, 0.78, 0.46, 1.0),
		accent_muted = hsla(0.58, 0.65, 0.48, 0.20),
		positive = hsla(0.39, 0.66, 0.38, 1.0),
		warning = hsla(0.10, 0.88, 0.46, 1.0),
		critical = hsla(0.99, 0.76, 0.48, 1.0),
		card_radius = 12.0,
		tile_radius = 8.0,
		card_padding = 14.0,
	}
}

// theme_default is BentoTheme::default(): dark.
theme_default :: proc() -> Bento_Theme {
	return theme_dark()
}

// theme_from_appearance is BentoTheme::from_window_appearance.
theme_from_appearance :: proc(a: Appearance) -> Bento_Theme {
	switch a {
	case .Dark, .Vibrant_Dark:
		return theme_dark()
	case .Light, .Vibrant_Light:
		return theme_light()
	}
	return theme_dark()
}

// Icon_Theme mirrors IconTheme of icon_button.rs: ten independent tokens.
Icon_Theme :: struct {
	surface_bg:     Hsla,
	text:           Hsla,
	border:         Hsla,
	hover_bg:       Hsla,
	active_bg:      Hsla,
	active_fg:      Hsla,
	active_border:  Hsla,
	tooltip_bg:     Hsla,
	tooltip_border: Hsla,
	tooltip_text:   Hsla,
}

// icon_theme_default is IconTheme::default().
icon_theme_default :: proc() -> Icon_Theme {
	return Icon_Theme {
		surface_bg = hsla(0.0, 0.0, 0.12, 1.0),
		text = hsla(0.0, 0.0, 0.90, 1.0),
		border = hsla(0.0, 0.0, 0.28, 1.0),
		hover_bg = hsla(0.0, 0.0, 0.24, 1.0),
		active_bg = hsla(0.58, 0.72, 0.56, 1.0),
		active_fg = hsla(0.0, 0.0, 0.10, 1.0),
		active_border = hsla(0.58, 0.72, 0.56, 1.0),
		tooltip_bg = hsla(0.0, 0.0, 0.16, 1.0),
		tooltip_border = hsla(0.0, 0.0, 0.28, 1.0),
		tooltip_text = hsla(0.0, 0.0, 0.90, 1.0),
	}
}

// icon_theme_from_bento is bento_icon_theme: the opaque tooltip surface is the only
// derived alpha change.
icon_theme_from_bento :: proc(t: Bento_Theme) -> Icon_Theme {
	return Icon_Theme {
		surface_bg = t.surface_subtle,
		text = t.text_secondary,
		border = t.border_subtle,
		hover_bg = t.surface_elevated,
		active_bg = t.accent_muted,
		active_fg = t.text_primary,
		active_border = t.accent,
		tooltip_bg = opaque_hsla(t.surface_elevated),
		tooltip_border = t.border,
		tooltip_text = t.text_primary,
	}
}

// button_colors is IconTheme::button_colors: (background, foreground, border).
button_colors :: proc(t: Icon_Theme, active: bool) -> (bg, fg, border: Hsla) {
	if active {
		return t.active_bg, t.active_fg, t.active_border
	}
	return t.surface_bg, t.text, t.border
}
