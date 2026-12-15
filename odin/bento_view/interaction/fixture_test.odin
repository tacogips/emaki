#+test
package bento_interaction

// Shared fixtures for the in-package tests: a fixed-width measurer (10 points per rune, so
// every width is calculable by hand), content builders and a failing allocator.

import "base:runtime"
import "core:testing"
import "core:unicode/utf8"

fx_width :: proc(user: rawptr, text: string, size: f32, bold: bool) -> f32 {
	return f32(utf8.rune_count_in_string(text)) * 10
}

fx_fit :: proc(user: rawptr, text: string, size: f32, bold: bool, max_width: f32) -> int {
	used: f32 = 0
	n := 0
	for r in text {
		if used + 10 > max_width + 0.001 {
			break
		}
		used += 10
		n += utf8.rune_size(r)
	}
	return n
}

fx_measurer :: proc() -> Measurer {
	return Measurer{width = fx_width, fit = fx_fit}
}

// Fail_Alloc fails the fail_at-th allocation or resize counted from arming (1 based).
Fail_Alloc :: struct {
	inner:   runtime.Allocator,
	calls:   int,
	fail_at: int,
	failed:  int,
}

fail_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.fail_at != 0 && f.calls == f.fail_at {
			f.failed += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_alloc_make :: proc(f: ^Fail_Alloc) -> runtime.Allocator {
	f.inner = context.allocator
	return runtime.Allocator{procedure = fail_alloc_proc, data = f}
}

FX_METRICS :: View_Metrics {
	width            = 400,
	height           = 600,
	scale            = 1,
	margin           = 16,
	min_column_width = 100,
	column_gap       = 8,
	row_gap          = 8,
}

// fx_view builds a view over three panels (ids 1, 2, 3) of the given design height.
fx_view :: proc(t: ^testing.T, v: ^View, height: f32, m: View_Metrics, items: []Item = nil) -> bool {
	if view_init(v, Config{max_panels = 8}, context.allocator) != .Ok {
		testing.fail_now(t, "view_init")
	}
	view_set_measurer(v, fx_measurer())
	panels := [3]Panel {
		{id = 1, height = height, title = "A", items = items},
		{id = 2, height = height, title = "B", items = items},
		{id = 3, height = height, title = "C", items = items},
	}
	r := view_load(v, Content{panels = panels[:]})
	if r.status != .Ok {
		testing.fail_now(t, "view_load")
	}
	r = view_resize(v, m)
	if r.status != .Ok {
		testing.fail_now(t, "view_resize")
	}
	return true
}

fx_order :: proc(v: ^View, out: []u64) -> []u64 {
	n, _ := view_all_items(v, out)
	return out[:n]
}

grip_key :: proc(id: u64) -> Key {
	return Key{scope = .Panel, has_panel = true, panel = id, role = .Grip}
}

hide_key :: proc(id: u64) -> Key {
	return Key{scope = .Panel, has_panel = true, panel = id, role = .Hide}
}

rect_center :: proc(r: Rect) -> (x, y: f64) {
	return f64(r.x + r.w * 0.5), f64(r.y + r.h * 0.5)
}

ptr :: proc(v: ^View, kind: Pointer_Kind, x, y: f64) -> Result {
	return view_route(v, Pointer_Event{kind = kind, x = x, y = y})
}

key_ev :: proc(v: ^View, code: Key_Code, shift := false, rep := false) -> Result {
	return view_route(v, Key_Event{code = code, shift = shift, is_repeat = rep, down = true})
}

effect_kinds :: proc(r: Result, out: []Effect_Kind) -> []Effect_Kind {
	n := min(len(r.effects), len(out))
	for i in 0 ..< n {
		out[i] = r.effects[i].kind
	}
	return out[:n]
}

expect_kinds :: proc(t: ^testing.T, r: Result, want: ..Effect_Kind, loc := #caller_location) {
	buf: [MAX_EFFECTS]Effect_Kind
	got := effect_kinds(r, buf[:])
	if len(got) != len(want) {
		testing.expectf(t, false, "effects: got %v want %v", got, want, loc = loc)
		return
	}
	for i in 0 ..< len(want) {
		if got[i] != want[i] {
			testing.expectf(t, false, "effects: got %v want %v", got, want, loc = loc)
			return
		}
	}
}
