package rich_commands

// Incremental paragraph row stacking (stack_rules.rs), independent of any
// window. Heights accumulate in f32 exactly as Rust does; the running text
// height is never rounded.

import "core:math"

IRect :: struct {
	x, y, w, h: i32,
}

Paragraph_Stack :: struct {
	origin_y, height: f32,
}

stack_init :: proc(origin_y: f32) -> Paragraph_Stack {
	return Paragraph_Stack{origin_y, 0}
}

stack_y :: proc(s: ^Paragraph_Stack) -> f32 {
	return s.origin_y + s.height
}

stack_height :: proc(s: ^Paragraph_Stack) -> f32 {
	return s.height
}

push_text :: proc(s: ^Paragraph_Stack, height: f32) {
	s.height += height
}

// Rust `f32 as i32`: saturating, NaN becomes zero. Odin's conversion of an
// out-of-range float is undefined, so the bounds are applied first.
@(private)
sat_i32 :: proc(x: f32) -> i32 {
	if x != x {
		return 0
	}
	if x >= 2147483648.0 {
		return max(i32)
	}
	if x <= -2147483648.0 {
		return min(i32)
	}
	return i32(x)
}

// push_block returns x and width unchanged, the floor of the current y and
// max(ceil(height), 1) as the row height (Rust f32::max ignores a NaN operand),
// then advances by the returned integer height.
push_block :: proc(s: ^Paragraph_Stack, x, width: i32, height: f32) -> IRect {
	whole := math.ceil(height)
	if !(whole > 1) {
		whole = 1
	}
	rect := IRect{x, sat_i32(math.floor(stack_y(s))), width, sat_i32(whole)}
	s.height += f32(rect.h)
	return rect
}
