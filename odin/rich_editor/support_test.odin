#+build darwin
#+test
package rich_editor

// Shared fixtures: a real CoreText panel, deterministic clipboards and a failing allocator.

import "base:runtime"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import rc "../rich_commands"
import rl "../rich_layout"
import typography "../typography"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"

test_style :: proc(tt: ^testing.T) -> (Style, bool) {
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(tt, status, typography.Status.Ok) {
		return {}, false
	}
	return Style {
			font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
			font_key = 1,
			wrap = true,
			cursor = .Bar,
			foreground = {0, 0, 0, 1},
			caret = {0, 0, 0, 1},
			composition = {0.2, 0.2, 0.9, 1},
		},
		true
}

test_metrics :: proc(scale: f64, w, h: f64) -> window.Metrics {
	return window.Metrics{width = w, height = h, scale = scale, pixel_w = int(w * scale), pixel_h = int(h * scale), revision = 1}
}

// The panel sits at a nonzero window origin (10, 20) so offset bugs show.
PANEL_X :: 10.0
PANEL_Y :: 20.0

test_viewport :: proc(scale: f64, focused := true, width := 300.0, height := 100.0) -> Viewport {
	box := gpu.Rect{PANEL_X, PANEL_Y, width, height}
	return Viewport{bounds = box, clip = box, metrics = test_metrics(scale, 400, 300), focused = focused}
}

Fixture :: struct {
	p:     Panel,
	style: Style,
	scale: f64,
}

fixture_init :: proc(tt: ^testing.T, f: ^Fixture, text: string, scale := 1.0, focused := true, allocator := context.allocator) -> bool {
	style, ok := test_style(tt)
	if !ok {
		return false
	}
	f.style = style
	f.scale = scale
	if !testing.expect_value(tt, init(&f.p, text, nil, style, allocator), Error.None) {
		return false
	}
	r := configure(&f.p, test_viewport(scale, focused), style)
	if !testing.expect_value(tt, r.err, Error.None) {
		destroy(&f.p)
		return false
	}
	if !testing.expect_value(tt, layout(&f.p), Error.None) {
		destroy(&f.p)
		return false
	}
	return true
}

fixture_destroy :: proc(tt: ^testing.T, f: ^Fixture) {
	testing.expect_value(tt, destroy(&f.p), Error.None)
	testing.expect_value(tt, destroy(&f.p), Error.None) // repeatable
}

key :: proc(name: string, mods: window.Modifiers = {}) -> Event {
	return Event{kind = .Key, key = name, mods = mods}
}

panel_text :: proc(f: ^Fixture) -> string {
	return rc.text(owner(&f.p))
}

// Directed endpoints of the active owner.
endpoints :: proc(f: ^Fixture) -> (anchor, head: uint) {
	s := rc.selection(owner(&f.p))
	return s.anchor, s.head
}

set_sel :: proc(f: ^Fixture, anchor, head: uint) {
	rc.set_selection(owner(&f.p), {anchor, head})
	bump(&f.p)
}

Memory_Clip :: struct {
	value:      string,
	present:    bool,
	read_ok:    bool,
	write_ok:   bool,
	written:    string,
	writes:     int,
}

mem_read :: proc(user: rawptr) -> (string, bool, bool) {
	m := (^Memory_Clip)(user)
	return m.value, m.present, m.read_ok
}

mem_write :: proc(user: rawptr, value: string) -> bool {
	m := (^Memory_Clip)(user)
	m.writes += 1
	if !m.write_ok {
		return false
	}
	delete(m.written)
	m.written = strings.clone(value)
	return true
}

mem_clipboard :: proc(m: ^Memory_Clip) -> Clipboard {
	return Clipboard{user = m, read = mem_read, write = mem_write}
}

Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int, // 0 = never fail; else the allocation ordinal that fails
	refused: runtime.Source_Code_Location, // the caller of the last refused allocation
	// Calls and requested bytes of allocations and resizes, by mode.
	calls:   [runtime.Allocator_Mode]int,
	bytes:   [runtime.Allocator_Mode]int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	state := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		state.calls[mode] += 1
		state.bytes[mode] += size
		if state.fail_at != 0 && state.count == state.fail_at {
			state.refused = loc
			return nil, .Out_Of_Memory
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(s: ^Fail_State) -> runtime.Allocator {
	return runtime.Allocator{fail_proc, s}
}

// The independent scalar-prefix oracle: UTF-16 units before a scalar boundary.
oracle_units :: proc(text: string, byte_offset: uint) -> uint {
	n: uint
	i := 0
	for i < int(byte_offset) {
		r, w := utf8.decode_rune_in_string(text[i:])
		n += 2 if r >= 0x10000 else 1
		i += w
	}
	return n
}

// Center of the first glyph fragment of a unit range, in window points.
point_of_units :: proc(f: ^Fixture, from, to: uint) -> (rl.Point, bool) {
	r, ok := bounds_for_range(&f.p, rc.UTF16_Range{from, to})
	if !ok {
		return {}, false
	}
	return rl.Point{r.x + r.w / 2, r.y + r.h / 2}, true
}
