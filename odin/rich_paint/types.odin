#+build darwin
// Package rich_paint paints an immutable odin/rich_layout.View on Gekko Metal.
//
// It is a painter, not a second layout engine: every pen, glyph ID, face, color,
// rectangle and clip comes from the View (or from the caller's explicit metadata)
// and is never recomputed. See design.md for the reviewed ordering invariant and
// implementation.md for what is implemented and what is still open.
//
// Ownership. The parent owns the renderer, the Gekko text painter, the command
// buffer, the render pass, the encoder, the layout Plan and the media content.
// A Painter borrows the renderer and text painter and must stay at a stable
// address. All calls are serialized by the parent on one thread. A View is read
// only during prepare_panel; everything retained is copied.
package rich_paint

import "base:runtime"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"

A :: runtime.Allocator

// Straight (non-premultiplied) normalized RGBA, the same as rich_layout.Color.
Color :: [4]f32

Error :: enum u8 {
	None,
	Bad_Input, // nil, non-finite, empty or inconsistent argument
	Not_Ready, // painter not initialized or already destroyed
	Busy, // no free frame slot
	Stale, // handle generation, token or content revision no longer matches
	Foreign, // handle belongs to another painter
	Wrong_Phase, // operation not legal in the current phase (including duplicates)
	Poisoned, // the frame failed while encoding and may only be aborted
	Limit, // configured capacity would be exceeded
	Overflow, // checked arithmetic overflow
	Out_Of_Memory,
	Native, // CoreText / CoreGraphics failure
	Metal, // Metal or Gekko text failure
	Bad_Face, // face index out of range or font could not be created
	Face_Substituted, // CoreText returned another face name or size
	Missing_Provenance, // selection substitution without producer metadata
	Bad_Meta, // segment classes or background edits are inconsistent with the View
	Mismatch, // media and raw_media do not describe the same snapshot
	Callback, // a media callback reported failure
	Pinned, // resources are still referenced by a pending frame
	Exhausted, // generation space of a slot is used up
}

Limits :: struct {
	max_frames:        int, // concurrently open or submitted frames
	max_panels:        int, // per frame
	max_cache_entries: int, // distinct glyph and label regions (at most MAX_CACHE_ENTRIES)
	max_cache_bytes:   u64, // budget of all atlas page textures
	max_fonts:         int,
	max_span:          int, // longest span of adjacent identical operations
	max_ops:           int, // quads + draws + media per frame
	atlas_page_dim:    int, // edge of one square atlas page texture, in texels
	max_atlas_pages:   int, // pages ever resident at once
}

MAX_CACHE_ENTRIES :: 1 << 20
MIN_ATLAS_DIM :: 16
MAX_ATLAS_DIM :: 8192
MAX_ATLAS_PAGES :: 1024

DEFAULT_LIMITS :: Limits {
	max_frames        = 4,
	max_panels        = 16,
	max_cache_entries = 1 << 15,
	max_cache_bytes   = 1 << 27,
	max_fonts         = 256,
	max_span          = 1 << 16,
	max_ops           = 1 << 22,
	atlas_page_dim    = 1024,
	max_atlas_pages   = 16,
}

// Which of the two Rust collections a text segment belongs to. Ordinary wrapped
// lines are drawn before sized or justified fragments.
Segment_Class :: struct {
	line:  uint,
	bytes: rl.R, // equals Row.segment of every wrap of the segment
	sized: bool,
}

// One literal replacement in View.backgrounds: starting at `at`, `remove` entries
// are dropped and `rects` are emitted once, in order, with `color`. remove == 0
// inserts. Edits must be sorted and must not overlap.
Background_Edit :: struct {
	at, remove: int,
	rects:      []rl.Rect,
	color:      Color,
}

Selection_Mode :: enum u8 {
	Native, // View.backgrounds already contains the selection fill; emit it literally
	Edited, // apply Paint_Meta.edits (provenance supplied by the producer)
}

Color_Swap :: struct {from, to: Color}
Tint :: struct {
	bytes: rl.R,
	color: Color,
}

// Information the View alone cannot carry. See design.md "Information missing from View".
Paint_Meta :: struct {
	// Caller owns the classes. A supplied list must cover every text segment in
	// panel_row_range, may cover more, and missing entries return Bad_Meta.
	classes:   []Segment_Class, // empty: every row is ordinary
	selection: Selection_Mode,
	edits:     []Background_Edit,
	// lifetime: the caller owns these view-coordinate backgrounds until
	// prepare_panel returns. It copies the draw data into the frame.
	under:     []rl.Background,
	// lifetime: the caller owns swaps until prepare_panel returns. The first
	// match wins, and glyphs are cached under the color actually drawn.
	swaps: []Color_Swap,
	// lifetime: caller owns these sorted, nonoverlapping ranges until prepare_panel
	// returns. Offsets match Glyph.bytes in View.text (raw source for a source
	// panel, the layout's input text for Markdown, before display expansion).
	tints: []Tint,
}

// Stable placement data. All rectangles are target-space logical points.
// The callback must draw only inside `clip` / `clip_px`; the scissor is already set
// to clip_px and the callback must restore it after switching pipelines.
Media_Request :: struct {
	id:      u64,
	slot:    gpu.Rect, // full translated slot, never shrunk to the visible part
	clip:    gpu.Rect, // raw slot ∩ published slot ∩ text mask ∩ ancestor clip
	clip_px: gpu.Pixel_Box,
	logical: [2]f64,
	pixels:  [2]int,
	scale:   [2]f64,
}

// GPU references expire when the callback returns. Retain only request
// for hit testing, recording or comparison with the next frame.
Media_Draw :: struct {
	using request: Media_Request,
	renderer:      ^gpu.Renderer,
	target:        ^gpu.Texture,
}

Media_Proc :: #type proc(user: rawptr, enc: ^gpu.Encoder, draw: ^Media_Draw) -> bool

Media_Provider :: struct {
	user: rawptr,
	draw: Media_Proc, // nil: every slot stays empty
}

// routing_provider records media operations for a scoped consumer. Ordinary
// replay must fail closed if it encounters this marker.
routing_provider :: proc() -> Media_Provider {
	return Media_Provider{nil, routing_draw}
}

// Scoped admission must accept only the canonical marker, including its nil
// context. A different callback or a borrowed context is not routing authority.
@(private)
is_routing_provider :: proc(provider: Media_Provider) -> bool {
	return provider.user == nil && provider.draw == routing_draw
}

@(private)
routing_draw :: proc(user: rawptr, enc: ^gpu.Encoder, request: ^Media_Draw) -> bool {
	_ = user
	_ = enc
	_ = request
	return false
}

Gutter :: struct {
	enabled:     bool,
	family:      string, // base font family of the editor
	size:        f32,
	line_height: f32,
	background:  Color,
	foreground:  Color,
}

GUTTER_WIDTH :: 40.0
GUTTER_PAD :: 5.0
COMPOSITION_THICKNESS :: rl.PAINT_COMPOSITION_THICKNESS

Panel_Params :: struct {
	origin:      [2]f64, // translation of View coordinates into target space
	bounds:      gpu.Rect, // panel bounds in target space
	clip:        gpu.Rect, // ancestor clip in target space
	gutter:      Gutter,
	composition: Color,
	cursor:      Color,
	content_key: u64, // must equal View.inputs.content_key
	font_key:    u64, // must equal View.inputs.font_key
	meta:        Paint_Meta,
	media:       Media_Provider,
}

Frame_Handle :: struct {
	owner: u64,
	slot:  u32,
	gen:   u64,
}

Panel_Handle :: struct {
	frame: Frame_Handle,
	index: u32,
}

// Identifies one submitted frame until complete() retires it.
Token :: struct {
	owner: u64,
	slot:  u32,
	gen:   u64,
}

// Counters only ever grow. Region hits/misses are glyph_hits/glyph_misses. A "cold" panel
// rastered at least one new region, a "warm" panel none.
Stats :: struct {
	rows_walked, glyphs_walked: u64,
	range_refused: u64, // panels whose supplied paint range the painter rejected
	ascent_mismatches: u64, // checked faces whose native ascent disagrees with layout
	glyph_hits, glyph_misses: u64,
	uploads:                  u64, // regions written into a page
	upload_bytes:             u64,
	evictions:                u64, // regions dropped by page resets
	quad_draws, sprite_draws: u64,
	media_calls:              u64,
	retired:                  u64,
	aborted:                  u64,
	page_creates:             u64, // atlas page textures created
	page_resets:              u64, // unpinned pages emptied for reuse
	page_releases:            u64, // page textures released by painter_trim
	shelf_allocs:             u64, // region placements
	alloc_failures:           u64, // placements refused (.Limit)
	batch_flushes:            u64, // setVertexBytes + draw batches of sprites
	page_switches:            u64, // texture rebinds inside sprite spans
	scissor_sets:             u64,
	write_refusals:           u64, // region writes refused because a submitted frame pins the page
	cold_panels:              u64,
	warm_panels:              u64,
}
