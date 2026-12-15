// Package emaki_strip_controller is the headless carousel controller that a
// macOS Gekko host consumes. It composes odin/strip (reducer), odin/strip_layout
// (frame geometry) and odin/strip_gesture (pan state machine) without
// duplicating their logic, and owns what none of them can: stable pane IDs and
// metadata, weights, command and key routing, delayed wheel settlement with
// stale timer invalidation, camera retargeting, overview and divider input,
// pan capture, glide, deactivation and click replay.
//
// There is no toolkit object, clock read, callback, task, rendering or I/O in
// this package. The host passes monotonic millisecond times and normalized
// input values, services the effects each call returns, and renders from the
// frame the controller publishes.
//
// Ownership. The caller owns one Controller slot. `init` allocates every
// buffer from explicit Limits through the given allocator (which must support
// free). The slot has a single serialized owner and a fixed address: never copy
// a live controller (a copy is rejected as Invalid_State) and never init over a
// live slot. `release` is idempotent. Titles, triggers and pointer values are
// copied; nothing retains a caller pointer.
//
// Frames. Slices inside a Frame borrow controller storage and stay valid only
// until the next mutating call or release. Encode or copy before then.
// Effects in a Result are delivered by the host once, after the call returns,
// before it issues another mutation.
//
// Cost. Frames, motion, wheel, hit tests, divider updates, visibility and timer
// service allocate nothing through either allocator. Only structural strip
// edits can allocate (inside strip.apply). Preflight rejects an edit that would
// exceed a limit before any state, including a running gesture, is disturbed.
package emaki_strip_controller

import strip "../strip"
import layout "../strip_layout"
import gest "../strip_gesture"

#assert(size_of(int) == 8, "controller assumes 64-bit int")

Pane_Id :: strip.Pane_Id

WHEEL_SETTLE_MS :: 150
MAX_RESULT_EVENTS :: 3 * strip.MAX_EVENTS

Status :: enum u8 {
	Ok, // includes consumed-nothing passes and successful no-ops
	Invalid_State, // zero, released or copied controller; init over a live slot
	Invalid_Input, // bad tag, nonfinite value, stale clock, unregistered ID
	Insufficient_Capacity, // a configured limit would be exceeded
	Exhausted_Ids, // pane IDs, frame generations or timer serials are used up
	Stale, // input referring to geometry or a token that is no longer current
	Size_Overflow, // a limit product or byte size overflows
	Out_Of_Memory, // the allocator failed
	Unrepresentable, // an arithmetic result cannot be represented
}

Pane_Kind :: enum u8 {
	Code_Editor,
	Document_View,
	Rich_Editor,
	Pdf_Reader,
	Pdf_Catalog,
	Page_Images,
	Draw_Canvas,
	Diagram_Canvas,
	Custom,
}

Wheel_Snap :: enum u8 {
	Column, // wheel commit focuses the column nearest the visual position
	Free, // wheel commit sets the camera to the rounded visual position
}

// Limits are the explicit capacity contract. C live columns, P live panes,
// K panes per stack, B total live title bytes and T trigger entries. Zero is
// valid for each (no storage). Frame work is linear in C and P.
Limits :: struct {
	columns:     int,
	panes:       int,
	stack:       int,
	title_bytes: int,
	triggers:    int,
}

Config :: struct {
	gap:              u64,
	min_width:        u64, // zero is normalized to 1
	center:           strip.Center_Mode,
	overscan:         u64,
	wheel_inverted:   bool,
	wheel_snap:       Wheel_Snap,
	release:          gest.Pan_Release,
	threshold:        f32, // logical pixels; see gesture.drag_init
	triggers:         []gest.Pan_Trigger, // copied; an empty list disables pan
	default_triggers: bool, // bare Right and Alt+Left; triggers must then be empty
}

default_config :: proc() -> Config {
	return Config {
		gap = 8,
		min_width = 1,
		center = .Never,
		overscan = 1,
		wheel_snap = .Column,
		release = .Free,
		threshold = gest.DEFAULT_THRESHOLD,
		default_triggers = true,
	}
}

DEFAULT_TRIGGER_COUNT :: 2

default_triggers :: proc() -> [DEFAULT_TRIGGER_COUNT]gest.Pan_Trigger {
	return {{button = .Right}, {button = .Left, modifiers = {alt = true}}}
}

// ---------------------------------------------------------------------------
// Input values (normalized by the host)

Button :: enum u8 {
	Left,
	Right,
	Middle,
	Other, // unsupported buttons are tracked but never trigger a pan
}

Pointer :: struct {
	button:     Button,
	mods:       gest.Pan_Modifiers,
	pos:        gest.Pos, // screen coordinates
	click_count: u32,
	time_ms:    u64, // monotonic host time
	generation: u64, // frame generation the host hit-tested against (down only)
	token:      u64, // opaque host event token, echoed in replay
	over_strip: bool, // host hit test and occlusion result (down)
	any_button: bool, // physical button state (move)
	synthetic:  bool, // replayed event: bypasses capture and button bookkeeping
	source:     u8, // opaque host source tag, echoed in replay
}

Wheel_Event :: struct {
	dx, dy:   f64,
	shift:    bool,
	lines:    bool, // deltas are in lines (scaled by 40 once)
	ended:    bool, // terminal event of a scroll burst
	time_ms:  u64,
}

Pinch_Phase :: enum u8 {
	Started,
	Changed,
}

Key :: enum u8 {
	Other,
	H,
	J,
	K,
	L,
	R,
	F,
	O,
	Comma,
	Period,
	Left,
	Right,
}

Modifiers :: struct {
	platform, shift, alt, control: bool,
}

Chord :: struct {
	key:  Key,
	mods: Modifiers,
}

Command_Action :: enum u8 {
	Focus_Left,
	Focus_Right,
	Focus_Pane_Up,
	Focus_Pane_Down,
	Move_Column_Left,
	Move_Column_Right,
	Cycle_Column_Width,
	Toggle_Maximize_Column,
	Consume_Into_Column,
	Expel_From_Column,
	Toggle_Overview,
}

action_command :: proc "contextless" (a: Command_Action) -> strip.Command {
	switch a {
	case .Focus_Left:
		return strip.cmd_focus_step(-1)
	case .Focus_Right:
		return strip.cmd_focus_step(1)
	case .Focus_Pane_Up:
		return strip.cmd_focus_pane_step(-1)
	case .Focus_Pane_Down:
		return strip.cmd_focus_pane_step(1)
	case .Move_Column_Left:
		return strip.cmd_swap_columns(false)
	case .Move_Column_Right:
		return strip.cmd_swap_columns(true)
	case .Cycle_Column_Width:
		return strip.cmd_cycle_width_preset()
	case .Toggle_Maximize_Column:
		return strip.cmd_toggle_maximize()
	case .Consume_Into_Column:
		return strip.cmd_consume_right_into_focused()
	case .Expel_From_Column:
		return strip.cmd_expel_active_from_focused()
	case .Toggle_Overview:
		return strip.cmd_toggle_overview(45)
	}
	return strip.cmd_focus_step(0)
}

// chord_action maps the 13 default chords (command modifier held, exact).
chord_action :: proc "contextless" (ch: Chord) -> (Command_Action, bool) {
	m := ch.mods
	if !m.platform || m.alt || m.control {
		return {}, false
	}
	if m.shift {
		#partial switch ch.key {
		case .H:
			return .Move_Column_Left, true
		case .L:
			return .Move_Column_Right, true
		}
		return {}, false
	}
	#partial switch ch.key {
	case .H, .Left:
		return .Focus_Left, true
	case .L, .Right:
		return .Focus_Right, true
	case .K:
		return .Focus_Pane_Up, true
	case .J:
		return .Focus_Pane_Down, true
	case .R:
		return .Cycle_Column_Width, true
	case .F:
		return .Toggle_Maximize_Column, true
	case .Comma:
		return .Consume_Into_Column, true
	case .Period:
		return .Expel_From_Column, true
	case .O:
		return .Toggle_Overview, true
	}
	return {}, false
}

// ---------------------------------------------------------------------------
// Results and effects

// Capture is the window-level capture request. Capture has two holders, a
// claimed pan and a divider or header press, and the controller publishes one
// Acquire when the first holder starts and one Release when the last one ends
// (Left release inside or outside, lost buttons, deactivation, a closed pane or
// a geometry change). Deactivation and a pan release may repeat a Release; a
// host treats capture as a flag.
Capture :: enum u8 {
	None,
	Acquire, // start window-level capture of moves and ups
	Release, // stop capture
}

// Timer_Token identifies one wheel settlement. It is scoped to the controller
// instance so a reopened slot cannot revive an old timer.
Timer_Token :: struct {
	instance: u64,
	serial:   u64,
}

// Replay_Pair is a deferred synthetic click. The host delivers `down` then
// `up` with `synthetic` set, only when replay_valid still holds.
Replay_Pair :: struct {
	instance:   u64,
	target:     Pane_Id,
	generation: u64,
	down:       Pointer,
	up:         Pointer,
}

// Result is the value returned by every operation. Only events[:count] are
// meaningful. It borrows nothing.
Result :: struct {
	status:            Status,
	has_id:            bool,
	id:                Pane_Id,
	consumed:          bool,
	capture:           Capture,
	has_replay:        bool,
	replay:            Replay_Pair,
	redraw_now:        bool, // visible state changed: draw soon
	redraw_next_frame: bool, // animating or gliding: keep requesting frames
	has_deadline:      bool, // a wheel settlement is pending
	deadline_ms:       u64, // absolute host time
	token:             Timer_Token,
	count:             int,
	events:            [MAX_RESULT_EVENTS]strip.Event,
}

result_events :: proc "contextless" (r: ^Result) -> []strip.Event {
	return r.events[:r.count]
}

// Frame is the published geometry. Slices borrow controller storage.
Frame :: struct {
	status:       Status,
	generation:   u64,
	origin:       gest.Pos,
	clip:         Maybe(gest.Rect),
	viewport:     u64,
	height:       f64,
	mode:         strip.Strip_Mode,
	focus_column: u64,
	has_focus:    bool,
	focus_pane:   Pane_Id,
	camera:       u64, // logical camera
	position:     layout.Position, // visual position in the current mode
	scale:        f64,
	total_width:  u64,
	start, end:   u64,
	animating:    bool,
	layout:       layout.Frame_Result, // columns, panes, headers, dividers, changes, transitions
	hits:         []gest.Pane_Rect, // screen hits for mounted panes, strip order
}

Entry_Info :: struct {
	kind:   Pane_Kind,
	title:  string, // valid until the next mutation or release
	weight: f64,
}
