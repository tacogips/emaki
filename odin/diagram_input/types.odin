#+build darwin
// types.odin: public types of the diagram canvas input controller (port of
// emaki-gpui kit/diagram_canvas/input.rs). See design.md and implementation.md.
//
// The controller is headless and native-event free. A host adapter translates platform events
// into `Event` values (canvas-local logical points, normalized deltas) and calls
// `handle_event`; it renders with `frame_build` and presenter.Frame_Params.
package emaki_diagram_input

import dg "../diagram"
import cat "../diagram_catalog"
import edit "../diagram_edit"
import "core:mem"

// Why an operation did not complete. Everything except .Ok leaves the document, projection,
// catalog, both history stacks, the generation, the camera and every outstanding session
// borrow unchanged. Input-side state may have changed only where documented (cancellation,
// synchronization after an external change).
Status :: enum u8 {
	Ok,
	Invalid_Argument, // nil or uninitialized controller or output
	Not_Bound, // no active binding (never bound or detached)
	Invalid_Binding, // nil/zero source, catalog pairing or misaligned projection
	Stale, // captured key or interaction serial no longer current
	Read_Only, // edit or history requested while not editable
	Invalid_Input, // nonfinite or invalid numbers, invalid text
	Capacity, // a count or counter does not fit
	Allocation,
	Geometry, // evaluation, routing or hit-test failure
	Reducer, // the reducer rejected the batch; see Outcome.batch.error
	Generation_Exhausted,
	Revision_Exhausted, // the overlay revision cannot advance
}

status_string :: proc(s: Status) -> string {
	switch s {
	case .Ok:
		return "ok"
	case .Invalid_Argument:
		return "invalid argument"
	case .Not_Bound:
		return "not bound"
	case .Invalid_Binding:
		return "invalid binding"
	case .Stale:
		return "stale"
	case .Read_Only:
		return "read only"
	case .Invalid_Input:
		return "invalid input"
	case .Capacity:
		return "capacity"
	case .Allocation:
		return "allocation failed"
	case .Geometry:
		return "geometry failure"
	case .Reducer:
		return "reducer rejected"
	case .Generation_Exhausted:
		return "generation exhausted"
	case .Revision_Exhausted:
		return "revision exhausted"
	}
	return "unknown"
}

// Host-owned identities, the same shape as presenter.Source. Epochs are nonzero and fresh per
// owner (never wrapped or recycled for a different owner, even at the same address).
Binding :: struct {
	session:       ^edit.Session,
	catalog:       ^cat.Catalog,
	session_epoch: u64,
	catalog_epoch: u64,
}

// K: the key every gesture and draft is captured under.
Key :: struct {
	session_epoch: u64,
	generation:    u64,
	catalog_epoch: u64,
}

Tool_Kind :: enum u8 {
	Select,
	Insert,
	Connect_Straight,
	Connect_Orthogonal,
}

Mouse_Button :: enum u8 {
	Left,
	Middle,
}

// Semantic actions. Keys of the label draft take priority over document shortcuts.
Command :: enum u8 {
	Enter,
	Escape,
	Backspace,
	Delete,
	Undo,
	Redo,
	Select_All,
	Flip_H,
	Flip_V,
	Space_Down,
	Space_Up,
	Focus_Lost,
	Zoom_In, // toolbar factor 1.25 about the viewport center
	Zoom_Out, // toolbar factor 0.8 about the viewport center
	Fit,
}

// `token` fields hold the interaction serial returned by `controller_token` when the gesture
// started; zero means "the current interaction". A nonzero token that does not match the
// current interaction is rejected as Stale without touching a newer gesture.
Pointer_Down :: struct {
	pos:    [2]f64,
	button: Mouse_Button,
	shift:  bool,
}

Pointer_Move :: struct {
	pos:   [2]f64,
	shift: bool,
	token: u64,
}

// A left release with `pos` samples the final move before the release in one transition. A
// bare release uses the last sample. A middle release ends a middle pan.
Pointer_Up :: struct {
	button: Mouse_Button,
	pos:    Maybe([2]f64),
	shift:  bool,
	token:  u64,
}

// Release outside the canvas.
Pointer_Exit :: struct {
	button: Mouse_Button,
	token:  u64,
}

Double_Click :: struct {
	pos: [2]f64,
}

// `delta` is the normalized scroll displacement (points); `zoom` selects wheel zoom.
Wheel :: struct {
	pos:   [2]f64,
	delta: [2]f64,
	zoom:  bool,
}

// `delta` is the normalized logarithmic increment (log1p of the native delta).
Pinch :: struct {
	pos:   [2]f64,
	delta: f64,
}

Text_Input :: struct {
	text:  string, // borrowed for the call
	token: u64, // draft serial; zero means the current draft
}

// `token` names the gesture or draft the key targets (Escape, Backspace, Enter, Focus_Lost);
// a nonzero token that matches no live gesture or draft is Stale and changes nothing.
Key_Event :: struct {
	cmd:   Command,
	token: u64,
}

Event :: union {
	Pointer_Down,
	Pointer_Move,
	Pointer_Up,
	Pointer_Exit,
	Double_Click,
	Wheel,
	Pinch,
	Text_Input,
	Key_Event,
}

Outcome_Kind :: enum u8 {
	None,
	Camera,
	Batch,
	Undo,
	Redo,
}

// Explicit owned output of one event. `batch` (when has_batch) is independently allocated from
// the result allocator and must be released once with `outcome_destroy`, errors included.
Outcome :: struct {
	kind:           Outcome_Kind,
	camera:         dg.Diagram_Camera, // valid for kind == .Camera
	camera_changed: bool,
	doc_changed:    bool, // a document revision was published (edit, undo or redo)
	has_batch:      bool,
	batch:          edit.Batch_Result,
	history:        edit.History_Info, // valid for .Undo and .Redo
}

outcome_destroy :: proc(o: ^Outcome) {
	if o == nil {return}
	if o.has_batch {edit.batch_result_destroy(&o.batch)}
	o^ = Outcome{}
}

Drag_Kind :: enum u8 {
	None,
	Pan,
	Marquee,
	Move,
	Resize,
	Rotate,
	Adjust,
	Insert,
	Connect,
}

// An owned port reference (copied element and port IDs).
Port_Own :: struct {
	has:      bool,
	el, port: string,
}

// One active pointer gesture. Origins are scalars and exact IDs; immutable originals are
// reacquired from the live snapshot only while the captured key still matches.
Drag :: struct {
	kind:        Drag_Kind,
	button:      Mouse_Button,
	key:         Key,
	serial:      u64,
	id:          string, // owned element ID (Resize, Rotate, Adjust)
	shape:       string, // owned shape ID (Insert)
	start, cur:  [2]f64, // world; for Pan `start` is the last screen point; Move keeps the delta in `cur`
	orig:        [5]f64, // x y w h rot at press
	handle:      dg.Resize_Handle,
	rect:        [4]f64, // current x y w h (Resize)
	rot:         f64, // current rotation (Rotate)
	start_angle: f64,
	handle_idx:  int,
	adj:         []dg.Adj_Entry, // owned current adjustments (Adjust)
	ids:         [dynamic]string, // owned move targets in document order
	routing:     dg.Routing_Kind,
	from:        [2]f64,
	source:      Port_Own,
	target:      Port_Own,
}

// The active label draft. Mutually exclusive with a pointer gesture.
Draft :: struct {
	active:       bool,
	key:          Key,
	serial:       u64,
	edits:        u64,
	id:           string, // owned
	slot:         string, // owned; empty for connectors
	is_connector: bool,
	text:         [dynamic]u8,
}

// The controller must stay at one address between controller_init and controller_destroy.
// Calls must be serialized with edits, frame assembly, swaps and shutdown.
Controller :: struct {
	allocator:   mem.Allocator,
	ready:       bool,
	bound:       bool,
	binding:     Binding,
	gen_seen:    u64, // generation the input state is synchronized with
	serial:      u64, // interaction serial (checked, never wraps)
	tool:        Tool_Kind,
	tool_shape:  string, // owned
	selected:    [dynamic]string, // owned unique exact IDs in byte order
	drag:        Drag,
	draft:       Draft,
	space_held:  bool,
	editable:    bool,
	camera:      dg.Diagram_Camera,
	viewport:    [2]f64,
	last_sample: [2]f64,
	has_sample:  bool,
	overlay_rev: u64, // overlay revision (checked, never wraps)
	exhausted:   bool, // a change could not be given a new revision
	dirty:       bool, // transient: overlay changed during the current call
}
