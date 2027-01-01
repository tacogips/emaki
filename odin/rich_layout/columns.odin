#+build darwin
package rich_layout

import "core:strings"
import r "../rich"

// A byte segment of a logical line laid out in an independent column.
Column_Box :: struct {
	bytes: R,
	x, width: f32,
	align: r.Block_Align,
	wrap: bool,
}

@(private)
columns_valid :: proc(data: Content, options: Options) -> bool {
	if len(data.columns) == 0 {return true}
	if !options.inputs.wrap || strings.index_byte(data.text, '\n') >= 0 ||
	   strings.index_byte(data.text, '\r') >= 0 || len(data.pads) != 0 || data.lead != 0 ||
	   len(data.elements) != 0 || len(data.blocks) != 0 || len(options.previews) != 0 {return false}
	end: uint
	right: f32
	for box in data.columns {
		if box.bytes.from != end || box.bytes.to <= end || box.bytes.to > uint(len(data.text)) ||
		   (end > 0 && data.text[end] & 0xc0 == 0x80) ||
		   !finite32(box.x) || !finite32(box.width) || !finite32(box.x + box.width) ||
		   box.x < right || box.width <= 0 {return false}
		end, right = box.bytes.to, box.x + box.width
	}
	return end == uint(len(data.text))
}

@(private)
layout_columns :: proc(b: ^Builder) -> (Paragraph_Stack, Error) {
	width, wrap, align := b.width, b.wrap, b.align
	defer {
		b.width, b.wrap, b.align = width, wrap, align
		b.column_x, b.in_column = 0, false
	}
	b.in_column = true
	stack: Paragraph_Stack
	for box in b.data.columns {
		b.width, b.wrap, b.align, b.column_x = box.width, box.wrap, box.align, box.x
		part, err := layout_text(b, box.bytes, {})
		if err != .None {return {}, err}
		stack.height = max(stack.height, part.height)
	}
	return stack, .None
}

@(private)
interval_distance :: proc(x, lo, hi: f32) -> f32 {
	return max(lo - x, x - hi, 0)
}

@(private)
hit_column :: proc(view: View, point: Point) -> (Hit, bool) {
	best := -1
	best_x, best_y: f32
	for row, i in view.rows {
		if len(row.positions) == 0 {continue}
		top := row_top(view, i)
		dx := interval_distance(point.x, row.column[0], row.column[1])
		dy := interval_distance(point.y, top, top + row.height)
		if best < 0 || dx < best_x || dx == best_x && dy < best_y {
			best, best_x, best_y = i, dx, dy
		}
	}
	if best < 0 {return {}, false}
	position, ok := nearest_position(view.rows[best].positions, point.x)
	return Hit{uint(best), position, view.rows[best].block}, ok
}
