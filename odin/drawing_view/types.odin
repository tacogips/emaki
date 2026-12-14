#+build darwin
// Package drawing_view paints the canvas portion of the drawing editor with Metal.
// It accepts a real drawing.Canvas_Doc, an optional drawing_input.Preview, a camera, a
// clipped viewport and the target scale, prepares caller-owned per-slot Frames with the
// pinned Gekko metal, paths and text packages, and encodes them into a borrowed encoder.
// See design.md (frozen declarations and invariants) and implementation.md.
//
// Ownership: every Frame has one serialized owner. Document, preview and strings are
// borrowed for the duration of frame_prepare only. A Frame owns quads, individually
// allocated paths.Prepared and text.Sprite records and an ordered range list. A
// successful frame_encode that returns a ticket pins the payload until the host calls
// frame_done after terminal command-buffer completion (or irrevocable discard).
package drawing_view

import "base:runtime"
import d "../drawing"
import i "../drawing_input"
import lc "lifecycle"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import MTL "vendor:darwin/Metal"

Error :: enum u8 {
	None,
	Bad_Input,
	Not_Ready,
	Busy,
	Stale,
	Limit,
	Allocation,
	Paths,
	Text,
	Metal,
}

#assert(u8(Error.None) == u8(lc.Error.None))
#assert(u8(Error.Bad_Input) == u8(lc.Error.Bad_Input))
#assert(u8(Error.Not_Ready) == u8(lc.Error.Not_Ready))
#assert(u8(Error.Busy) == u8(lc.Error.Busy))
#assert(u8(Error.Stale) == u8(lc.Error.Stale))
#assert(u8(Error.Limit) == u8(lc.Error.Limit))
#assert(u8(Error.Allocation) == u8(lc.Error.Allocation))
#assert(u8(Error.Paths) == u8(lc.Error.Paths))
#assert(u8(Error.Text) == u8(lc.Error.Text))
#assert(u8(Error.Metal) == u8(lc.Error.Metal))

Painters :: struct {
	renderer:      ^metal.Renderer,
	paths_painter: ^paths.Painter,
	text_painter:  ^text.Painter,
}

Prepare_Input :: struct {
	doc:      ^d.Canvas_Doc,
	preview:  ^i.Preview,
	camera:   d.Canvas_Camera,
	viewport: metal.Rect,
	clip:     metal.Rect,
	target:   paths.Target,
}

Frame :: struct {
	storage: Storage,
}

Submission :: struct {
	frame:  ^Frame,
	serial: u64,
}

// ---------------------------------------------------------------------------------------
// Package-private storage. Callers zero-initialize a slot and never inspect or copy it.
// ---------------------------------------------------------------------------------------

@(private)
Range_Kind :: enum u8 {
	Quads,
	Paths,
	Sprites,
}

// Adjacent like operations coalesce; expanding the ranges reproduces paint order.
@(private)
Range :: struct {
	kind:         Range_Kind,
	first, count: int,
}

// What one successful preparation owns. Moved as a unit into a slot; nothing in it points
// at caller memory.
@(private)
Payload :: struct {
	allocator:   runtime.Allocator,
	painters:    Painters,
	device:      ^MTL.Device,
	target:      paths.Target,
	quads:       [dynamic]metal.Quad,
	prepared:    [dynamic]^paths.Prepared, // owned, stable addresses
	draws:       [dynamic]paths.Draw, // point only into `prepared`
	sprites:     [dynamic]^text.Sprite, // owned, stable addresses
	text_draws:  [dynamic]text.Draw, // point only into `sprites`
	ranges:      [dynamic]Range,
	bytes:       u64, // retained buffer lengths plus sprite texel bytes
	has_omitted: bool, // true when formerly retained work was culled before storage
	live:        bool,
}

@(private)
Storage :: struct {
	slot:    lc.Slot,
	payload: Payload,
}

// ---------------------------------------------------------------------------------------
// Application ceilings (inclusive; one over is Limit). See design.md "Finite domain".
// ---------------------------------------------------------------------------------------

@(private)
MAX_PIXEL_AXIS :: 16384
@(private)
MIN_SCALE :: 1.0 / 8.0
@(private)
MAX_SCALE :: 8.0
@(private)
MIN_ZOOM :: 1.0 / 1024.0
@(private)
MAX_ZOOM :: 256.0
@(private)
MIN_LOGICAL_AXIS :: 1.0 / 8.0
@(private)
MAX_LOGICAL_AXIS :: 131072.0
@(private)
MAX_ABS_COORD :: 16777216.0 // 2^24
@(private)
MAX_PHYSICAL_COORD :: 65536.0

@(private)
MAX_SHAPES :: 65536
@(private)
MAX_GRID_CANDIDATES :: 262144
@(private)
MAX_INPUT_POINTS :: 1048576
@(private)
MAX_COMMANDS :: 1048576
@(private)
MAX_COMMANDS_PER_PATH :: 65536
@(private)
MAX_PATH_DRAWS :: 4096
@(private)
MAX_LABEL_BYTES :: 1 << 20
@(private)
MAX_TEXT_LINES :: 4096
@(private)
MAX_SPRITES :: 4096
@(private)
MAX_RETAINED_BYTES :: u64(256) << 20

@(private)
GRID_DOT :: 1.5
@(private)
GRID_COLOR :: [4]f32{0.22, 0.27, 0.36, 0.45}
@(private)
SELECTION_COLOR :: [4]f32{235.0 / 255.0, 203.0 / 255.0, 139.0 / 255.0, 1}
@(private)
SELECTION_PAD :: 4.0
@(private)
SELECTION_WIDTH :: 1.5
@(private)
ELLIPSE_SEGMENTS :: 28
@(private)
ARROW_HEAD :: 10.0
@(private)
ARROW_SPREAD :: 0.45
@(private)
TEXT_SIZE :: 14.0
@(private)
TEXT_LINE :: 18.0

// Overrides for tests (failure injection). The zero value is the production default.
@(private)
Test_Hooks :: struct {
	max_sprites: int, // lowers the sprite ceiling when nonzero
	max_draws:   int, // lowers the path draw ceiling when nonzero
	max_serial:  u64, // lowers the ticket ceiling when nonzero
	max_bytes:   u64, // lowers the retained-byte ceiling when nonzero
	late_error:  Error, // when set, emit fails with it once the first range is recorded
}

@(private)
@(thread_local)
test_hooks: Test_Hooks
