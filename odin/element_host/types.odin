// Package element_host: a reusable registry for rich custom elements, host-scoped lifecycle
// bookkeeping for embedded elements, a PDF page/book handler behind a typed source provider,
// and a Markdown converter producing real rich block anchors.
//
// Port of custom_element.rs and pdf_embed/{host_embeds,renderer,markdown}.rs (reference commit
// 6937479). See design.md for the contract. All operations are synchronous on one owner
// thread. Registry owners must stay at stable addresses. Callbacks may not unwind, mutate
// their inputs or destroy the owner; nested calls on the same registry return .Busy.
package element_host

import "base:runtime"
import "../page"
import "../rich"

Error :: enum u8 {
	None,
	Invalid, // nil receiver, zero allocator, malformed argument
	Busy, // the registry is inside another operation
	In_Use, // live registry on init, frozen routes, initialized PDF value
	Closed, // operation on a zero or destroyed registry
	Missing, // unknown kind
	Stale, // zero, foreign, expired or released host, or unequal/absent revision or key
	Hidden, // the host is not visible
	Duplicate_Id,
	Overflow,
	Out_Of_Memory,
	Cancelled,
	Needs_Context,
	Invalid_Spec,
	Invalid_Source,
	Unavailable,
	Out_Of_Range,
	Backend,
	Callback,
}

// Host is a value token: registry incarnation and registry-wide serial. No pointers.
Host :: struct {
	incarnation: u64,
	serial:      u64,
}

Key :: struct {
	id:      u64,
	kind:    string,
	payload: string,
}

Context :: struct {
	host: Host,
	rev:  u64,
	key:  Key,
}

Request :: struct {
	width, height: u32, // full-page raster size in pixels
	index:         u64, // zero-based local book index
	cancel:        ^page.Cancel_Token, // borrowed, nil or zero token means uncancelled
	allocator:     runtime.Allocator, // output allocator
}

Result_Tag :: enum u8 {
	Empty,
	Placeholder,
	Token,
	Pdf,
}

Placeholder_Reason :: enum u8 {
	Missing,
	Needs_Context,
	Invalid_Spec,
	Invalid_Source,
	Unavailable,
	Out_Of_Range,
	Backend,
	Callback,
}

// Pdf_Pixels is owned: destroy through result_destroy.
Pdf_Pixels :: struct {
	bitmap:    page.Rgba_Bitmap,
	index:     u64, // absolute page index
	source_id: u64,
	meta:      page.Page_Meta,
	view:      page.Embed_View,
	lo, hi:    u32, // resolved half-open absolute range
	crop:      page.Px_Rect, // {0,0,w,h} when uncropped
	cropped:   bool,
}

Result :: struct {
	tag:    Result_Tag,
	reason: Placeholder_Reason,
	label:  string, // static
	kind:   string, // borrowed input kind (Missing only)
	token:  u64, // custom draw token, no ownership
	pdf:    Pdf_Pixels,
}

// result_destroy frees the bitmap whatever the tag says and zeroes the result. Safe twice.
result_destroy :: proc(r: ^Result) {
	if r == nil {
		return
	}
	if r.pdf.bitmap.pixels != nil {
		page.bitmap_destroy(&r.pdf.bitmap)
	}
	r^ = {}
}

// Renderer is an immutable borrowed table. Identity is the table address.
Renderer :: struct {
	user:         rawptr,
	draw:         proc(user: rawptr, kind, payload: string, request: Request) -> (Result, Error),
	// Contextual group: mount, draw_element and retire come together.
	mount:        proc(user: rawptr, ctx: Context, allocator: runtime.Allocator) -> (rawptr, Error),
	draw_element: proc(user: rawptr, ctx: Context, slot: rawptr, request: Request) -> (Result, Error),
	retire:       proc(user: rawptr, slot: rawptr),
	visibility:   proc(user: rawptr, slot: rawptr, visible: bool),
	// Infallible notifications, once per distinct renderer.
	document:     proc(user: rawptr, h: Host, rev: u64, keys: []Key),
	release_host: proc(user: rawptr, h: Host),
}

// PDF provider. acquire hands out a lease whose non-nil handle always carries one drop
// obligation, even next to an error.
Lease :: struct {
	handle: rawptr,
	source: page.Page_Source,
}

Provider :: struct {
	user:    rawptr,
	acquire: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (Lease, Error),
	drop:    proc(user: rawptr, handle: rawptr),
}

Pdf_Renderer :: struct {
	renderer: Renderer, // must stay first: registered by address
	provider: Provider,
	ready:    bool,
}

// Markdown owns converted text and the rich store anchoring the PDF blocks.
Markdown :: struct {
	buffer:    rich.Text_Buffer,
	store:     rich.Rich_Store,
	allocator: runtime.Allocator,
	ready:     bool,
}

Snapshot :: struct {
	has_rev:   bool,
	rev:       u64,
	visible:   bool,
	rows_len:  int,
	fifo_len:  int,
	host:      ^Host_State,
}

// Static diagnostics. Missing is followed by the separate kind field.
placeholder_label :: proc(reason: Placeholder_Reason) -> string {
	switch reason {
	case .Missing:
		return "Unsupported element: "
	case .Needs_Context:
		return "PDF embed needs a host context"
	case .Invalid_Spec:
		return "Invalid PDF embed"
	case .Invalid_Source:
		return "Invalid PDF source"
	case .Unavailable:
		return "PDF source unavailable"
	case .Out_Of_Range:
		return "PDF page out of range"
	case .Backend:
		return "PDF rendering failed"
	case .Callback:
		return "Element renderer failed"
	}
	return ""
}

// Maximum number of hidden deleted entries retained per host.
TOMBSTONES :: 16
