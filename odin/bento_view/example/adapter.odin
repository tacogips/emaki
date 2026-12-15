#+build darwin
package main

// Translation of window events into interaction events, and the single place the example
// calls view_route. Coordinates stay logical points. Effects are copied out of the view's
// borrowed storage before the host applies any of them.

import bv ".."
import bi "../interaction"
import window "../../../vendor/gekko/window"

// macOS hardware key codes.
KC_RETURN :: 36
KC_TAB :: 48
KC_SPACE :: 49
KC_ESCAPE :: 53
KC_KEYPAD_ENTER :: 76
KC_LEFT :: 123
KC_RIGHT :: 124
KC_DOWN :: 125
KC_UP :: 126

Outcome :: struct {
	redraw:   bool,
	consumed: bool,
	failed:   bool,
}

Adapter :: struct {
	view:       ^bi.View,
	painter:    ^bv.Painter,
	effects:    [bi.MAX_EFFECTS]bi.Effect,
	neffects:   int,
	last:       bi.Status,
	// Observation counters, used by the smoke script.
	events:     u64,
	activated:  u64,
	committed:  u64,
	cancelled:  u64,
	hovers:     u64,
	last_grid_ok: bool,
}

adapter_init :: proc(ad: ^Adapter, v: ^bi.View) {
	ad^ = {}
	ad.view = v
}

key_code :: proc(code: u16) -> bi.Key_Code {
	switch code {
	case KC_TAB:
		return .Tab
	case KC_SPACE:
		return .Space
	case KC_RETURN, KC_KEYPAD_ENTER:
		return .Return
	case KC_ESCAPE:
		return .Escape
	case KC_UP:
		return .Up
	case KC_DOWN:
		return .Down
	case KC_LEFT:
		return .Left
	case KC_RIGHT:
		return .Right
	}
	return .Other
}

@(private = "file")
dispatch :: proc(ad: ^Adapter, ev: bi.Event) -> Outcome {
	ad.events += 1
	r := bi.view_route(ad.view, ev)
	ad.last = r.status
	ad.neffects = min(len(r.effects), len(ad.effects))
	copy(ad.effects[:ad.neffects], r.effects[:ad.neffects])
	for i in 0 ..< ad.neffects {
		#partial switch ad.effects[i].kind {
		case .Activated:
			ad.activated += 1
		case .Drag_Committed:
			ad.committed += 1
		case .Drag_Cancelled:
			ad.cancelled += 1
		case .Hover_Changed:
			ad.hovers += 1
		}
	}
	// A rejected grid operation is reported by the view and stays visible there; only a view
	// level failure is a host failure.
	failed := r.status != .Ok && r.status != .Grid_Failed
	return Outcome{redraw = r.redraw, consumed = r.consumed, failed = failed}
}

adapter_pointer :: proc(ad: ^Adapter, e: window.Pointer) -> Outcome {
	return dispatch(ad, bi.Pointer_Event{kind = bi.Pointer_Kind(e.kind), x = e.x, y = e.y})
}

adapter_scroll :: proc(ad: ^Adapter, e: window.Scroll) -> Outcome {
	return dispatch(ad, bi.Scroll_Event{x = e.x, y = e.y, dx = e.dx, dy = e.dy, precise = e.precise})
}

adapter_key :: proc(ad: ^Adapter, k: window.Key) -> Outcome {
	if k.kind == .Flags_Changed {
		return {}
	}
	code := key_code(k.key_code)
	if code == .Other {
		return {}
	}
	return dispatch(ad, bi.Key_Event{code = code, shift = .Shift in k.modifiers, is_repeat = k.is_repeat, down = k.kind == .Down})
}

adapter_focus :: proc(ad: ^Adapter, active: bool) -> Outcome {
	return dispatch(ad, bi.Focus_Event{active = active})
}

adapter_cancel :: proc(ad: ^Adapter) -> Outcome {
	return dispatch(ad, bi.Cancel_Event{})
}

adapter_resize :: proc(ad: ^Adapter, m: window.Metrics) -> Outcome {
	vm := bi.View_Metrics {
		width            = f32(m.width),
		height           = f32(m.height),
		scale            = f32(m.scale),
		margin           = bi.DEFAULT_MARGIN,
		min_column_width = 240,
		column_gap       = 8,
		row_gap          = 8,
	}
	r := bi.view_resize(ad.view, vm)
	ad.last = r.status
	ad.neffects = min(len(r.effects), len(ad.effects))
	copy(ad.effects[:ad.neffects], r.effects[:ad.neffects])
	return Outcome{redraw = true, consumed = r.consumed, failed = r.status != .Ok && r.status != .Grid_Failed}
}
