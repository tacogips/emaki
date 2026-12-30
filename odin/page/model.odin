// model.odin: page model, text layers, the PageSource contract, cancellation and bitmaps.
//
// Conventions: page indices are zero-based u32. Text positions are half-open UTF-8 byte
// offsets within one block (uint, narrowed to int only after checking against the string
// length). Strings must be valid UTF-8; ingestion rejects invalid bytes, it never replaces.
//
// Ownership: every successful allocating call transfers one complete owner with a matching
// *_destroy procedure that frees with the stored allocator and clears the handle. Layer,
// region and highlight views borrow nested buffers from their producer (a lease).
package page

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:strings"
import "core:unicode/utf8"

// Resource failures are reported separately from domain errors and absence.
Resource_Error :: enum u8 {
	None,
	Overflow, // a size, count or sum does not fit
	Out_Of_Memory, // the allocator refused
}

resource_from_alloc :: proc(e: mem.Allocator_Error) -> Resource_Error {
	if e == .None {
		return .None
	}
	return .Out_Of_Memory
}

checked_add :: proc(a, b: int) -> (sum: int, ok: bool) {
	if a < 0 || b < 0 || a > max(int) - b {
		return 0, false
	}
	return a + b, true
}

Source_Kind_Tag :: enum u8 {
	Pdf,
	Scanned_Image,
}

// Pdf, or ScannedImage(has_ocr). has_ocr is only meaningful for Scanned_Image.
Source_Kind :: struct {
	tag:     Source_Kind_Tag,
	has_ocr: bool,
}

source_kind_pdf :: proc() -> Source_Kind {
	return Source_Kind{tag = .Pdf}
}

source_kind_scanned :: proc(has_ocr: bool) -> Source_Kind {
	return Source_Kind{tag = .Scanned_Image, has_ocr = has_ocr}
}

// Only Pdf and images with OCR support text selection.
source_kind_supports_text :: proc(k: Source_Kind) -> bool {
	switch k.tag {
	case .Pdf:
		return true
	case .Scanned_Image:
		return k.has_ocr
	}
	return false
}

Page_Meta :: struct {
	width, height: f32,
	kind:          Source_Kind,
}

Word_Box :: struct {
	start, end: uint, // half-open UTF-8 byte range within the block text
	rect:       Norm_Rect,
}

Text_Block :: struct {
	id:    u32,
	text:  string,
	words: []Word_Box,
}

Text_Layer :: struct {
	blocks: []Text_Block,
}

Image_Region :: struct {
	id:   u32,
	rect: Norm_Rect,
}

// RGBA channels in r,g,b,a order, each in [0,1].
Page_Highlight :: struct {
	id:    u64,
	page:  u32,
	rects: []Norm_Rect,
	rgba:  [4]f32,
}

text_is_valid :: proc(s: string) -> bool {
	return utf8.valid_string(s)
}

// Rust's is_char_boundary: 0 and len are boundaries, anything past len is not, otherwise the
// byte must not be a continuation byte.
is_char_boundary :: proc(s: string, off: uint) -> bool {
	n := uint(len(s))
	if off == 0 || off == n {
		return true
	}
	if off > n {
		return false
	}
	return (s[int(off)] & 0xC0) != 0x80
}

// Reject invalid UTF-8; the block only borrows text and words.
text_block_init :: proc(id: u32, text: string, words: []Word_Box) -> (block: Text_Block, ok: bool) {
	if !text_is_valid(text) {
		return {}, false
	}
	return Text_Block{id = id, text = text, words = words}, true
}

// Stable in-place compaction of the words of one block. Keeps a word iff
// start < end <= len(text), both ends are scalar boundaries and start >= last, where last
// (initially 0) is updated to the start of each retained word only. Equal starts and overlaps
// survive. Rectangles and text are untouched. The view is shortened; the caller keeps the
// original slice for deallocation. Returns the number of removed words.
text_block_validate_words :: proc(block: ^Text_Block) -> (removed: int) {
	total := len(block.words)
	kept := 0
	last: uint = 0
	size := uint(len(block.text))
	for i in 0 ..< total {
		w := block.words[i]
		if w.start < w.end && w.end <= size && is_char_boundary(block.text, w.start) && is_char_boundary(block.text, w.end) && w.start >= last {
			block.words[kept] = w
			kept += 1
			last = w.start
		}
	}
	block.words = block.words[:kept]
	return total - kept
}

// Validate every block of an exclusively mutable layer. Search and selection never do this
// implicitly. Returns the number of removed words.
text_layer_validate_words :: proc(layer: ^Text_Layer) -> (removed: int) {
	for i in 0 ..< len(layer.blocks) {
		removed += text_block_validate_words(&layer.blocks[i])
	}
	return
}

// ---------------------------------------------------------------------------
// Leases

Lease_Release :: #type proc(owner: rawptr)

// An acquired immutable snapshot. It stays valid across later source calls and source
// closure until released exactly once (also when the view is empty). A nil release is a
// no-op, for static data.
Text_Layer_Lease :: struct {
	layer:   Text_Layer,
	owner:   rawptr,
	release: Lease_Release,
}

Image_Region_Lease :: struct {
	regions: []Image_Region,
	owner:   rawptr,
	release: Lease_Release,
}

text_layer_lease_release :: proc(l: ^Text_Layer_Lease) {
	if l.release != nil {
		l.release(l.owner)
	}
	l^ = {}
}

image_region_lease_release :: proc(l: ^Image_Region_Lease) {
	if l.release != nil {
		l.release(l.owner)
	}
	l^ = {}
}

// ---------------------------------------------------------------------------
// Cancellation

Cancel_Cell :: struct {
	allocator: runtime.Allocator,
	refs:      int,
	flag:      bool,
}

// Handle to shared, initially false atomic storage. Copies handed to workers must be made
// with cancel_token_retain and each one released. A zero handle is invalid.
Cancel_Token :: struct {
	cell: ^Cancel_Cell,
}

cancel_token_create :: proc(allocator := context.allocator) -> (t: Cancel_Token, res: Resource_Error) {
	cell, e := new(Cancel_Cell, allocator)
	if e != .None {
		return {}, resource_from_alloc(e)
	}
	cell.allocator = allocator
	// Relaxed: the token is not published yet, and every later access to refs is atomic.
	intrinsics.atomic_store_explicit(&cell.refs, 1, .Relaxed)
	return Cancel_Token{cell = cell}, .None
}

// Owned clone referring to the same cell.
cancel_token_retain :: proc(t: Cancel_Token) -> Cancel_Token {
	ensure(t.cell != nil, "retain of an invalid cancel token")
	intrinsics.atomic_add_explicit(&t.cell.refs, 1, .Relaxed)
	return t
}

// Release one owner; the last release frees the cell. Clears the handle.
cancel_token_release :: proc(t: ^Cancel_Token) {
	if t.cell == nil {
		return
	}
	cell := t.cell
	t.cell = nil
	old := intrinsics.atomic_sub_explicit(&cell.refs, 1, .Acq_Rel)
	if old == 1 {
		free(cell, cell.allocator)
	}
}

// Relaxed store of true. There is no reset. A zero or released handle is a no-op, like
// cancel_token_release (only retain traps, because it would mint an owner from nothing).
cancel_token_cancel :: proc(t: Cancel_Token) {
	if t.cell == nil {
		return
	}
	intrinsics.atomic_store_explicit(&t.cell.flag, true, .Relaxed)
}

// A zero or released handle reports false: it can never have been cancelled.
cancel_token_is_cancelled :: proc(t: Cancel_Token) -> bool {
	if t.cell == nil {
		return false
	}
	return intrinsics.atomic_load_explicit(&t.cell.flag, .Relaxed)
}

// ---------------------------------------------------------------------------
// Render results

Render_Error_Kind :: enum u8 {
	None,
	Cancelled,
	Page_Out_Of_Range,
	Backend,
}

// Backend carries an owned UTF-8 message.
Render_Error :: struct {
	kind:      Render_Error_Kind,
	message:   string,
	allocator: runtime.Allocator,
}

// Clone a backend message. ok is false for invalid UTF-8 (never replaced).
render_error_backend :: proc(message: string, allocator := context.allocator) -> (err: Render_Error, ok: bool, res: Resource_Error) {
	if !text_is_valid(message) {
		return {}, false, .None
	}
	copy_msg, e := strings.clone(message, allocator)
	if e != .None {
		return {}, false, resource_from_alloc(e)
	}
	return Render_Error{kind = .Backend, message = copy_msg, allocator = allocator}, true, .None
}

render_error_destroy :: proc(e: ^Render_Error) {
	if e.message != "" {
		delete(e.message, e.allocator)
	}
	e^ = {}
}

Rgba_Bitmap :: struct {
	allocator: runtime.Allocator,
	width:     u32,
	height:    u32,
	pixels:    []u8, // width * height * 4 bytes, RGBA
}

// Packed allocation: u64 width * height is checked against max(int)/4 before the factor
// four. Requested dimensions never imply a safe size; oversized input is Overflow with no
// allocation. The pixels are zeroed.
bitmap_init :: proc(width, height: u32, allocator := context.allocator) -> (bm: Rgba_Bitmap, res: Resource_Error) {
	cells := u64(width) * u64(height)
	if cells > u64(max(int)) / 4 {
		return {}, .Overflow
	}
	buf, e := make([]u8, int(cells) * 4, allocator)
	if e != .None {
		return {}, resource_from_alloc(e)
	}
	return Rgba_Bitmap{allocator = allocator, width = width, height = height, pixels = buf}, .None
}

bitmap_destroy :: proc(bm: ^Rgba_Bitmap) {
	delete(bm.pixels, bm.allocator)
	bm^ = {}
}

// ---------------------------------------------------------------------------
// PageSource

// Typed procedure table. The first argument of every callback is the opaque state.
// Bukko keeps state and table alive for all calls and permits concurrent calls (the Rust
// trait was Send + Sync); backends synchronize caches and any shared allocator.
Page_Source_Table :: struct {
	source_id:     proc(state: rawptr) -> u64,
	page_count:    proc(state: rawptr) -> u32,
	// (meta, present): absent for an unknown page.
	page_meta:     proc(state: rawptr, page: u32) -> (Page_Meta, bool),
	// (lease, present, status): absent when the page has no text layer (a normal outcome).
	text_layer:    proc(state: rawptr, page: u32, allocator: runtime.Allocator) -> (Text_Layer_Lease, bool, Resource_Error),
	// (lease, status): a possibly empty list is a normal outcome; release it even when empty.
	image_regions: proc(state: rawptr, page: u32, allocator: runtime.Allocator) -> (Image_Region_Lease, Resource_Error),
	// (bitmap, render error, status). cancel is borrowed and may be nil. Backend decisions
	// on error precedence are kept.
	render:        proc(state: rawptr, page, width_px, height_px: u32, cancel: ^Cancel_Token, allocator: runtime.Allocator) -> (Rgba_Bitmap, Render_Error, Resource_Error),
	// Optional. A nil slot answers Unsupported.
	text_boxes: proc(state: rawptr, page: u32, place: Text_Place, out: []Norm_Rect, cancel: ^Cancel_Token, allocator: runtime.Allocator) -> (int, Boxes_Status, Resource_Error),
}

// Non-owning raw state pointer plus table.
Page_Source :: struct {
	state: rawptr,
	table: ^Page_Source_Table,
}

page_source_id :: proc(s: Page_Source) -> u64 {
	return s.table.source_id(s.state)
}

page_source_page_count :: proc(s: Page_Source) -> u32 {
	return s.table.page_count(s.state)
}

page_source_page_meta :: proc(s: Page_Source, page: u32) -> (Page_Meta, bool) {
	return s.table.page_meta(s.state, page)
}

page_source_text_layer :: proc(s: Page_Source, page: u32, allocator := context.allocator) -> (Text_Layer_Lease, bool, Resource_Error) {
	return s.table.text_layer(s.state, page, allocator)
}

page_source_image_regions :: proc(s: Page_Source, page: u32, allocator := context.allocator) -> (Image_Region_Lease, Resource_Error) {
	return s.table.image_regions(s.state, page, allocator)
}

page_source_render :: proc(s: Page_Source, page, width_px, height_px: u32, cancel: ^Cancel_Token, allocator := context.allocator) -> (Rgba_Bitmap, Render_Error, Resource_Error) {
	return s.table.render(s.state, page, width_px, height_px, cancel, allocator)
}

// Query a borrowed source. Only out[:count] has meaning on success.
page_source_text_boxes :: proc(s: Page_Source, page: u32, place: Text_Place, out: []Norm_Rect,
	cancel: ^Cancel_Token = nil, allocator := context.allocator) -> (count: int, status: Boxes_Status, res: Resource_Error) {
	if s.table == nil || s.table.text_boxes == nil do return 0, .Unsupported, .None
	if cancel != nil && cancel_token_is_cancelled(cancel^) do return 0, .Cancelled, .None
	n, answer, err := s.table.text_boxes(s.state, page, place, out, cancel, allocator)
	if err != .None do return 0, .Unsupported, err
	return n, answer, .None
}
