package widgets

import "core:math"
import "core:unicode/utf8"
import ui "../gekko/ui"

Action :: distinct u64
Item :: struct { id: ui.ID, action: Action, label: string, selected, disabled: bool }
Rect :: struct { left, top, right, bottom: f64 }
Row :: struct { origin: [2]f64, clip: Rect, items: []Item }
Metric :: struct { advance, height: f64 }
Box :: struct {
	id: ui.ID,
	action: Action,
	selected, disabled: bool,
	rect: ui.Rect,
	bounds: ui.Bounds,
	visible: bool,
}
Kind :: enum u8 { Down, Move, Up, Cancel, Leave, Deactivate, Activate }
Event :: struct { kind: Kind, point: ui.Point }
Activation :: struct { generation: u64, id: ui.ID, action: Action }
Error :: enum u8 {
	None, Not_Initialized, Closed, Already_Initialized, Busy, Already_Staged,
	Not_Staged, No_Frame, Invalid_Ticket, Exhausted, Invalid_Allocator,
	Invalid_Renderer, Invalid_Scale, Invalid_Viewport, Invalid_Palette,
	Invalid_Font, Invalid_Count, Invalid_Origin, Invalid_Clip, Zero_ID,
	Duplicate_ID, Too_Long, Invalid_UTF8, Hard_Break, Invalid_Metric,
	Range, Overlap, Capacity, Allocation, Scene, Text, GPU, Invalid_Target,
}

button :: proc(id: ui.ID, label: string, action: Action) -> Item {
	return {id = id, label = label, action = action}
}

toggle_button :: proc(id: ui.ID, label: string, action: Action, selected: bool) -> Item {
	return {id = id, label = label, action = action, selected = selected}
}

disabled :: proc(item: Item) -> Item {
	out := item
	out.disabled = true
	return out
}

toolbar :: proc(origin: [2]f64, clip: Rect, items: []Item) -> Row {
	return {origin = origin, clip = clip, items = items}
}

@(private)
finite :: proc(x: f64) -> bool { return !math.is_nan(x) && !math.is_inf(x) }

@(private)
coordinate_valid :: proc(x: f64) -> bool { return finite(x) && abs(x) <= 131072 }

// Validation is allocation-free and checks items in row-major order. Borrowed
// slices and strings must remain valid throughout the call.
validate :: proc(viewport: [2]f64, scale: int, rows: []Row) -> Error {
	if scale != 1 && scale != 2 { return .Invalid_Scale }
	for d in viewport {
		pixels := d * f64(scale)
		if !finite(d) || pixels < 1 || pixels > 16384 || math.floor(pixels) != pixels {
			return .Invalid_Viewport
		}
	}
	if len(rows) < 0 || (len(rows) > 0 && raw_data(rows) == nil) { return .Invalid_Count }
	count := 0
	for row in rows {
		if len(row.items) < 0 || (len(row.items) > 0 && raw_data(row.items) == nil) || len(row.items) > max(int) - count {
			return .Invalid_Count
		}
		count += len(row.items)
	}
	for row, ri in rows {
		if !coordinate_valid(row.origin[0]) || !coordinate_valid(row.origin[1]) { return .Invalid_Origin }
		c := row.clip
		if !coordinate_valid(c.left) || !coordinate_valid(c.top) || !coordinate_valid(c.right) || !coordinate_valid(c.bottom) ||
			c.right < c.left || c.bottom < c.top || c.right - c.left > 131072 || c.bottom - c.top > 131072 {
			return .Invalid_Clip
		}
		left, _ := coordinate_ticks(c.left)
		top, _ := coordinate_ticks(c.top)
		right, _ := coordinate_ticks(c.right)
		bottom, _ := coordinate_ticks(c.bottom)
		if right - left > 1 << 23 || bottom - top > 1 << 23 { return .Invalid_Clip }
		for item, ii in row.items {
			if item.id == 0 { return .Zero_ID }
			for prior, pi in rows[:ri+1] {
				limit := len(prior.items)
				if pi == ri { limit = ii }
				for prev in prior.items[:limit] {
					if prev.id == item.id { return .Duplicate_ID }
				}
			}
			if len(item.label) > 1 << 24 { return .Too_Long }
			if len(item.label) < 0 || (len(item.label) > 0 && raw_data(item.label) == nil) { return .Invalid_Count }
			i := 0
			for i < len(item.label) {
				r, width := utf8.decode_rune_in_string(item.label[i:])
				if r == utf8.RUNE_ERROR && width <= 1 { return .Invalid_UTF8 }
				switch r {
				case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029: return .Hard_Break
				}
				i += width
			}
		}
	}
	return .None
}
