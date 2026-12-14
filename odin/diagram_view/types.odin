#+build darwin
package emaki_diagram_view

// Production painter of the diagram canvas for macOS Metal. See design.md and
// implementation.md. The host owns the window, input, document edits, the render pass and
// submission; this package owns preparation (evaluation, shaping, Metal path and sprite
// objects) and the ordered encoding of one prepared generation into a BORROWED encoder.
//
// Units: logical points on the target (top left origin, y down) unless a name says world.

import "base:runtime"
import dg "../diagram"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import MTL "vendor:darwin/Metal"

Error :: enum u8 {
	None,
	Bad_Input, // nonfinite or invalid argument, duplicate item ID, malformed sidecar
	Not_Ready, // view, painter or renderer is not usable, or nothing has been prepared
	Stale, // the generation does not match the target, device or document revision
	Limit, // a documented ceiling was exceeded (never truncated)
	Busy, // all generation slots are held by outstanding submissions
	Allocation,
	Geometry, // evaluation or routing failed
	Paths, // gekko paths rejected the work
	Text, // gekko text rejected the work
	Metal,
}

error_string :: proc(e: Error) -> string {
	switch e {
	case .None:
		return "ok"
	case .Bad_Input:
		return "bad input"
	case .Not_Ready:
		return "not ready"
	case .Stale:
		return "stale generation"
	case .Limit:
		return "limit exceeded"
	case .Busy:
		return "busy"
	case .Allocation:
		return "allocation failed"
	case .Geometry:
		return "geometry failure"
	case .Paths:
		return "path failure"
	case .Text:
		return "text failure"
	case .Metal:
		return "metal failure"
	}
	return "unknown"
}

// Inclusive ceilings. Tests inject smaller values through `View.limits`.
Limits :: struct {
	generations:    int, // live generations including the candidate
	items:          int,
	grid_dots:      int,
	spans:          int,
	sprites:        int, // sprite draws of one generation
	label_bytes:    int, // label text bytes of one generation
	shaped_bytes:   u64, // cumulative text bytes passed to the shaper per preparation
	commands:       int, // expanded path commands per preparation
	scratch_bytes:  u64, // live preparation scratch
	retained_bytes: u64, // payload retained across generations and the sprite cache
	arc_segments:   int, // chords of one arc
}

DEFAULT_LIMITS :: Limits {
	generations    = 3,
	items          = 65536,
	grid_dots      = 262144,
	spans          = 8192,
	sprites        = 4096,
	label_bytes    = 1 << 20,
	shaped_bytes   = 16 << 20,
	commands       = 1048576,
	scratch_bytes  = 64 << 20,
	retained_bytes = 256 << 20,
	arc_segments   = 4096,
}

// ---------------------------------------------------------------------------------------
// Rendering-only style sidecar (fields `../diagram` does not carry), keyed by ID.
// ---------------------------------------------------------------------------------------

Cap :: enum u8 {
	Butt,
	Round,
	Square,
}

Join :: enum u8 {
	Miter,
	Round,
	Bevel,
}

Dash_Preset :: enum u8 {
	Solid,
	Dashed,
	Dotted,
}

// Presence is kept apart from explicit values with Maybe. `dash_array` present but empty
// overrides presets. Stroke width is NOT here: it stays in `dg.Visual_Style`.
Style_Fields :: struct {
	fill, stroke: Maybe(string),
	opacity:      Maybe(f64),
	cap:          Maybe(Cap),
	join:         Maybe(Join),
	miter_limit:  Maybe(f64),
	dash_preset:  Maybe(Dash_Preset),
	dash_array:   Maybe([]f64),
	dash_phase:   Maybe(f64),
	font_size:    Maybe(f64),
}

Style_Entry :: struct {
	id:     string,
	fields: Style_Fields,
}

// Element labels are keyed by element ID and slot. Connector labels use `slot == ""`.
Label_Entry :: struct {
	id, slot, text: string,
}

// Borrowed during preparation only; every retained key and datum is copied.
Sidecar_Input :: struct {
	shapes:           []Style_Entry, // keyed by shape ID (the shape's style defaults)
	classes:          []Style_Entry, // keyed by style class ID
	elements:         []Style_Entry, // inline element styles
	connectors:       []Style_Entry, // inline connector styles
	element_labels:   []Label_Entry,
	connector_labels: []Label_Entry,
	font_family:      string, // empty selects the system UI font
}

// ---------------------------------------------------------------------------------------
// Overlay and per-frame input.
// ---------------------------------------------------------------------------------------

Port_Ref :: struct {
	element, port: string,
}

Preview_Element :: struct {
	id:      string, // never replaces a committed item
	element: dg.Element,
}

Preview_Connector :: struct {
	from, to: [2]f64,
	routing:  dg.Routing_Kind,
}

Editing_Label :: struct {
	id, text: string, // overrides every slot of the element, including an empty draft
}

Overlay :: struct {
	selected_ids:     []string,
	hovered_port:     Maybe(Port_Ref),
	show_ports_for:   Maybe(string),
	marquee_world:    Maybe(dg.World_Rect),
	preview_elements: []Preview_Element,
	preview_connector: Maybe(Preview_Connector),
	editing_label:    Maybe(Editing_Label),
}

// Everything one preparation reads. Slices and strings are borrowed during `view_prepare`.
// `scene_revision` identifies the document, catalog, scene ID and sidecar: bump it on any
// change to them. `overlay_revision` identifies the overlay content. Equal revisions and
// equal geometry inputs reuse the published generation without any work.
Prepare_Input :: struct {
	doc:              ^dg.Diagram_Doc,
	catalog:          ^dg.Shape_Catalog,
	sidecar:          ^Sidecar_Input,
	scene_id:         string, // empty selects the first scene or "main"
	scene_revision:   u64,
	camera:           dg.Diagram_Camera,
	origin:           [2]f64, // canvas origin on the target, logical points
	size:             [2]f64, // canvas size, logical points
	clip:             metal.Rect, // host clip, logical points
	target:           paths.Target,
	overlay:          ^Overlay, // may be nil
	overlay_revision: u64,
}

// Counters for tests and host telemetry. Additive.
Stats :: struct {
	prepares:     u64, // preparations that built a candidate
	reuses:       u64, // preparations satisfied by the published generation
	evaluations:  u64, // shapes evaluated during frame builds
	scene_builds: u64,
	paths_built:  u64,
	sprites_made: u64, // shaped, rasterized and uploaded
	sprite_hits:  u64,
	shaped_bytes: u64,
	encodes:      u64,
	published:    u64,
	rejected:     u64,
}

// Proof obligations tie to these constants (Paint.lean).
HANDLE_SIZE_PT :: 9.0
HANDLE_HALF_PT :: 4.5
DIAMOND_RADIUS_PT :: 5.0
PORT_RING_RADIUS_PT :: 5.0
PORT_RING_SEGMENTS :: 16
PORT_RING_WIDTH_PT :: 2.0
LABEL_BOX_PT :: [2]f64{200, 24}
// Conservative bound of every fixed screen-size overhang (handles, ports, label boxes).
SCREEN_PAD_PT :: 128.0

// An opaque token returned by `view_encode`; give it back to `view_submission_done` when the
// host learns the submission completed.
Submission :: struct {
	frame: ^Frame,
}

@(private)
to_error_paths :: proc(e: paths.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Limit:
		return .Limit
	case .Allocation:
		return .Allocation
	case .Metal:
		return .Metal
	case .Not_Ready:
		return .Not_Ready
	case .Bad_Input, .Unsupported_Target, .Already_Initialized:
		return .Paths
	}
	return .Paths
}

@(private)
to_error_text :: proc(e: text.Error) -> Error {
	switch e {
	case .None:
		return .None
	case .Too_Large:
		return .Limit
	case .Allocation:
		return .Allocation
	case .Metal:
		return .Metal
	case .Not_Ready:
		return .Not_Ready
	case .Invalid_UTF8, .Hard_Break, .Bad_Size, .Bad_Input, .Native, .Inconsistent_Ranges, .Stale_Scale:
		return .Text
	}
	return .Text
}

@(private)
alloc_or_nil :: proc(a: runtime.Allocator) -> runtime.Allocator {
	if a.procedure == nil {return context.allocator}
	return a
}

@(private)
device_of :: proc(r: ^metal.Renderer) -> ^MTL.Device {
	if r == nil {return nil}
	return r.device
}
