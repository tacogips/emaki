#+build darwin
package rich_layout

import "core:math"

// Content_Top is a vertical content coordinate in units of 2^-24 points.
Content_Top :: distinct i64
TOP_UNIT :: 1 << 24

// content_top converts a point coordinate for a row constructed outside the
// layout. The zero coordinate is valid; the error describes a failed conversion.
content_top :: proc(points: f32) -> (Content_Top, Error) {
	return fixed_top(f64(points))
}

@(private)
fixed_top :: proc(points: f64) -> (Content_Top, Error) {
	if math.is_nan(points) || math.is_inf(points) {return 0, .Invalid_Data}
	scaled := math.round(points * TOP_UNIT)
	if scaled < -f64(1 << 63) || scaled >= f64(1 << 63) {return 0, .Overflow}
	return Content_Top(scaled), .None
}

@(private)
offset_top :: proc(line: Content_Top, points: f64) -> (Content_Top, Error) {
	offset, err := fixed_top(points)
	if err != .None {return 0, err}
	return add_top(line, offset)
}

@(private)
add_top :: proc(line, offset: Content_Top) -> (Content_Top, Error) {
	if (offset > 0 && line > max(Content_Top) - offset) ||
	   (offset < 0 && line < min(Content_Top) - offset) {return 0, .Overflow}
	return line + offset, .None
}

// frame_translation projects document Y into the viewport at the frame pixel scale.
frame_translation :: proc(inputs: Inputs) -> f64 {
	scroll := f64(inputs.scroll_y)
	scale := f64(inputs.pixel_scale)
	if scale > 0 {
		// Device pixel ties round half away from zero.
		scroll = math.round(scroll * scale) / scale
	}
	return f64(inputs.viewport.y) - scroll
}

@(private)
project_top :: proc(top: Content_Top, translation: f64) -> f32 {
	// Cancel the integral coordinates before adding the fraction. At large
	// content positions an f64 may otherwise lose low bits before scrolling.
	whole, fraction := i64(top) / TOP_UNIT, i64(top) % TOP_UNIT
	return f32((f64(whole) + translation) + f64(fraction) / TOP_UNIT)
}

// Row_Box stores the three rectangle components independent of frame position.
Row_Box :: struct {x, w, h: i32}

@(private)
row_box :: proc(rect: IRect) -> Row_Box {
	return {rect.x, rect.w, rect.h}
}

@(private)
place_box :: proc(box: Row_Box, y: i32) -> IRect {
	return {box.x, y, box.w, box.h}
}

// Row_Run_Geometry records a run box relative to its row and its source byte range.
Row_Run_Geometry :: struct {
	bytes:     R,
	box:       Row_Box,
	composing: bool,
}

// Row_Visual identifies one wrapped or block row and its run geometry.
Row_Visual :: struct {
	line:       uint,
	wrap_index: u32,
	bytes:      R,
	box:        Row_Box,
	runs:       []Row_Run_Geometry,
}

// Row_Ime holds the stops and glyph spans used by the input method.
Row_Ime :: struct {
	stops:  []Ime_Stop,
	glyphs: []Ime_Glyph,
}
