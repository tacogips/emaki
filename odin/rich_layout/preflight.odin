#+build darwin
package rich_layout

// Raw finiteness of every floating input of a build request, checked before
// any default or clamp is applied and before any cache or workspace state can
// change. Both the cached and the uncached public paths run it through
// validate.

import dec "../decor"
import r "../rich"
import t "../typography"

@(private)
finite_color :: proc(color: Color) -> bool {
	return finite32(color[0]) && finite32(color[1]) && finite32(color[2]) && finite32(color[3])
}

@(private)
finite_maybe_color :: proc(value: Maybe(Color)) -> bool {
	if color, has := value.?; has {
		return finite_color(color)
	}
	return true
}

@(private)
finite_maybe_f32 :: proc(value: Maybe(f32)) -> bool {
	if number, has := value.?; has {
		return finite32(number)
	}
	return true
}

@(private)
finite_opt_color :: proc(value: r.Opt(Color)) -> bool {
	return !value.present || finite_color(value.value)
}

@(private)
finite_line_style :: proc(style: dec.Line_Format_Style) -> bool {
	if !finite_maybe_color(style.background) || !finite_maybe_color(style.color) || !finite_maybe_f32(style.opacity) {
		return false
	}
	if !finite_maybe_color(style.bar_color) || !finite_maybe_f32(style.bar_width) || !finite_maybe_color(style.gutter_background) {
		return false
	}
	if marker, has := style.gutter_marker.?; has && !finite_color(marker.color) {
		return false
	}
	return true
}

@(private)
finite_mark_style :: proc(style: dec.Mark_Style) -> bool {
	if !finite_maybe_color(style.color) || !finite_maybe_color(style.background) || !finite_maybe_color(style.strike) {
		return false
	}
	if !finite_maybe_f32(style.opacity) || !finite_maybe_f32(style.min_width) {
		return false
	}
	if underline, has := style.underline.?; has && !finite_color(underline.color) {
		return false
	}
	return true
}

@(private)
finite_palette :: proc(palette: ^dec.Palette) -> bool {
	if palette == nil {
		return true
	}
	colors := [?]Color {
		palette.text,
		palette.gutter,
		palette.gutter_bg,
		palette.cursor,
		palette.composition,
		palette.label_fill,
		palette.label_text,
		palette.handle,
		palette.selection,
		palette.background,
		palette.active_line,
		palette.status_bg,
		palette.status_text,
	}
	for color in colors {
		if !finite_color(color) {
			return false
		}
	}
	for entry in palette.tokens {
		if !finite_color(entry.color) {
			return false
		}
	}
	return true
}

// preflight_finite reports whether every floating input is finite, and the
// active family names are valid UTF-8. It never mutates anything.
@(private)
preflight :: proc(data: Content, options: Options) -> Error {
	if _, _, status := t.family_list_for_slot(options.font.family); status != .Ok {
		return .Invalid_Utf8
	}
	font := options.font
	if !finite32(font.size) || !finite32(font.weight) || !finite32(font.tracking) || !finite32(font.line_height) {
		return .Invalid_Data
	}
	inputs := options.inputs
	if !finite32(inputs.scroll_y) || !finite64(inputs.scroll_x) || !finite64(inputs.scroll_y_f64) {
		return .Invalid_Data
	}
	if !finite_color(options.foreground) || !finite_palette(options.palette) {
		return .Invalid_Data
	}
	for format in options.formats {
		if !finite_line_style(format.style) {
			return .Invalid_Data
		}
	}
	for mark in options.marks {
		if !finite_mark_style(mark.style) {
			return .Invalid_Data
		}
	}
	for span in data.spans {
		if (span.font_size.present && !finite32(span.font_size.value)) || !finite_opt_color(span.color) || !finite_opt_color(span.highlight) {
			return .Invalid_Data
		}
	}
	for entry in data.blocks {
		layout := entry.layout
		if !finite32(layout.indent) || !finite32(layout.space_before) || !finite32(layout.space_after) || !finite_opt_color(layout.background) {
			return .Invalid_Data
		}
	}
	for element in data.elements {
		metrics := element.metrics
		if !finite32(metrics.width) || !finite32(metrics.height) || !finite32(metrics.ascent) {
			return .Invalid_Data
		}
	}
	return .None
}
