#+build darwin
// Package emaki_strip_window is the reusable macOS Gekko Metal carousel host. One host owns
// one strip_controller.Controller, a table of typed pane callbacks, a Gekko text cache and
// two completion slots. Applications register heterogeneous panes (stable ID, userdata and a
// procedure table) and observe ordered strip events. The host never keeps a second model:
// order, stack weights, tiers, selected column, camera, wheel serials and pan state all
// come from the controller's public API.
//
// Headless core (host.odin, routing.odin, compose.odin, lifecycle.odin, textcache.odin,
// canvas.odin) runs on an injected clock and environment with no AppKit and no device.
// Native hooks, Metal encoding and completion blocks live in native.odin, encode.odin and
// run.odin.
package emaki_strip_window

import strip "../strip"
import ctl "../strip_controller"
import layout "../strip_layout"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"

Pane_Id :: ctl.Pane_Id
Tier :: layout.Tier
Rect :: gm.Rect

// Modifier keys as seen by the host. The host maps them to controller values exactly once.
Mod :: enum u8 {
	Shift,
	Control,
	Option,
	Command,
}
Mods :: bit_set[Mod;u8]

Source :: enum u8 {
	Physical, // delivered by the native event path
	Synthetic, // a replayed click (down then up) delivered directly to a child
}

Pointer_Phase :: enum u8 {
	Down,
	Move,
	Up,
}

// Position values keep both coordinate systems. `local` is relative to the child's full
// sampled bounds (clipping never shifts the origin); `window` is top-left logical points.
Pointer_Event :: struct {
	token: u64, // physical capture observed before dispatch, zero for replay
	phase:       Pointer_Phase,
	button:      ctl.Button,
	local:       [2]f64,
	window:      [2]f64,
	mods:        Mods,
	click_count: u32,
	source:      Source,
	time_ms:     u64,
}

Wheel_Event :: struct {
	local:   [2]f64,
	window:  [2]f64,
	dx, dy:  f64, // raw native deltas, never rescaled or inverted by the host
	lines:   bool, // deltas are lines (not precise pixels)
	shift:   bool,
	ended:   bool, // terminal phase including momentum
	mods:    Mods,
	time_ms: u64,
}

Key_Event :: struct {
	key:     ctl.Key,
	code:    u16,
	mods:    Mods,
	is_repeat: bool,
	shortcut: rune, // layout shortcut (letter, comma, period or Ctrl-[), 0 if unavailable, -1 if unmapped
}

// Character input. A pane can resolve a native event as a modal command.
// lifetime: text and native_event borrow from the delivery caller until the handler returns.
Text_Event :: struct {
	text:         string,
	native_event: rawptr,
}

// The gesture owning a child was cancelled (blur, removal, resize, mode change, lost button).
Cancel_Event :: struct {token: u64}

Event :: union {
	Pointer_Event,
	Wheel_Event,
	Key_Event,
	Text_Event,
	Cancel_Event,
}

Capture_Request :: enum u8 {
	None,
	Acquire, // the child wants the rest of this button sequence
	Release, // the child ends its capture
}

Reply :: struct {
	handled: bool,
	damage:  bool, // the child's appearance changed: a new image is needed
	capture: Capture_Request,
}

// Everything a child needs to lay itself out and draw. Values are copies.
Placement :: struct {
	id:         Pane_Id,
	column:     u64,
	index:      u64, // position in its stack
	bounds:     Rect, // full sampled display rectangle in window points
	clip:       Rect, // effective clip (viewport, host clip and drawable); empty when width or height is zero
	visible:    bool, // clip is nonempty
	tier:       Tier,
	focused:    bool, // effective focus: focused pane of the focused column in an active window
	generation: u64, // controller frame generation of the sample
	logical:    [2]f64, // window size in points
	pixels:     [2]int, // actual attachment pixels
	scale:      [2]f64, // pixels per point per axis
}

Draw_Status :: enum u8 {
	Ok,
	Failed,
}

// Typed callbacks of one registered pane. Every callback receives the controller ID and the
// registration userdata. A nil procedure means the capability is absent.
Pane_Ops :: struct {
	// Inspect the still-installed capture before the strip revokes it.
	before_cancel: proc(id: Pane_Id, user: rawptr, receipt: Cancel_Receipt),
	visibility: proc(id: Pane_Id, user: rawptr, tier: Tier),
	layout:     proc(id: Pane_Id, user: rawptr, p: Placement),
	draw:       proc(id: Pane_Id, user: rawptr, p: Placement, c: ^Canvas) -> Draw_Status,
	focus:      proc(id: Pane_Id, user: rawptr, active: bool),
	event:      proc(id: Pane_Id, user: rawptr, e: Event) -> Reply,
	destroy:    proc(id: Pane_Id, user: rawptr),
}

// Registration transfers responsibility for calling `ops.destroy` exactly once, but only
// after host_add_pane returned a success. A rejected registration stays with the caller.
Registration :: struct {
	kind:  ctl.Pane_Kind,
	title: string, // copied
	width: strip.Width_Spec,
	user:  rawptr,
	ops:   Pane_Ops,
	// The pane serves Command-J itself, as a mounted Code_Editor does.
	claims_cmd_j: bool,
}

// ---- metrics and input values ----------------------------------------------------------------

Metrics_In :: struct {
	width, height:  f64, // logical points
	scale:          f64,
	pixel_w:        int,
	pixel_h:        int,
	revision:       u64,
}

metrics_ok :: proc(m: Metrics_In) -> bool {
	fin :: proc(v: f64) -> bool {
		return v == v && abs(v) <= 1.0e15
	}
	return fin(m.width) && fin(m.height) && m.width >= 1 && m.height > 0 && m.pixel_w > 0 && m.pixel_h > 0 && fin(m.scale) && m.scale > 0
}

Pointer_In :: struct {
	phase:       Pointer_Phase,
	button:      ctl.Button,
	pos:         [2]f64, // top-left logical points
	mods:        Mods,
	click_count: u32,
	any_button:  bool, // physical button state (moves)
	occluded:    bool, // another view covers this point
	token:       u64, // opaque event token echoed in replays
}

Wheel_In :: struct {
	pos:     [2]f64,
	dx, dy:  f64,
	precise: bool,
	mods:    Mods,
	ended:   bool,
}

Key_In :: struct {
	code:         u16, // hardware key code
	mods:         Mods,
	is_repeat:    bool,
	text:         string, // borrowed UTF-8 characters of the event (may be empty)
	native_event: rawptr, // lifetime: caller owns the optional event for host_key
	shortcut:     rune, // layout shortcut (letter, comma, period or Ctrl-[), 0 if unavailable, -1 if unmapped
}

// ---- Gekko sink ---------------------------------------------------------------------------------

// A typed draw operation recorded by a child through Canvas. `prepare` runs synchronously
// inside canvas_custom while the child's borrows are valid; `encode` runs once during the
// slot's encode; `retire` runs exactly once after the slot's completion (or abandonment, or
// a failed compose) and is the point after which the child may free what encode used.
Custom_Op :: struct {
	user:     rawptr,
	viewport: Rect, // the child's full bounds
	clip:     Rect, // the effective clip (set by the host)
	prepare:  proc(user: rawptr, viewport, clip: Rect, target: paths.Target) -> bool,
	encode:   proc(user: rawptr, enc: ^gm.Encoder, attachment: ^gm.Texture, target: paths.Target) -> bool,
	retire:   proc(user: rawptr),
}
