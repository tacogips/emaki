#+build darwin
package page_images

// render_darwin.odin: cancellable RGBA render of one page through Gekko's bounded decoder.
//
// Pixels are top row first, straight-alpha sRGB RGBA8 at exactly the requested size.
// Gekko checks the framing, bounds the thumbnail request and applies the orientation once.
// The alpha conversion stays here so that cancellation is polled before every row.

import "base:runtime"
import codec "../../vendor/gekko/image_codec"
import "../page"

@(private)
DECK_FORMATS :: codec.Formats{.PNG, .JPEG, .WebP, .TIFF}
@(private)
INLINE_FORMATS :: codec.Formats{.PNG, .JPEG, .WebP, .GIF}
@(private)
MAX_INLINE_ENCODED :: 16 << 20
@(private)
MAX_INLINE_EDGE :: 4096

// Checkpoints polled by this package. Gekko polls the same token after opening the source,
// after decoding (directly before the allocation), after drawing and before returning.
@(private)
Render_Stage :: enum u8 {
	Entry,
	Row,
	Before_Transfer,
}

// Test seam: called at each checkpoint above (nil in production).
@(private, thread_local)
render_barrier: proc(stage: Render_Stage, row: int)

// Test seam: called before every read of the token, including Gekko's polls.
@(private, thread_local)
poll_hook: proc()

@(private)
poll :: proc(cancel: ^page.Cancel_Token, stage: Render_Stage, row := 0) -> bool {
	when ODIN_TEST {
		if hook := render_barrier; hook != nil {
			hook(stage, row)
		}
	}
	return codec_poll(cancel)
}

// codec.Cancel callback. ctx is a ^page.Cancel_Token and may be nil.
@(private)
codec_poll :: proc(ctx: rawptr) -> bool {
	when ODIN_TEST {
		if hook := poll_hook; hook != nil {
			hook()
		}
	}
	cancel := (^page.Cancel_Token)(ctx)
	return cancel != nil && page.cancel_token_is_cancelled(cancel^)
}

@(private)
cancelled_result :: proc() -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	return {}, page.Render_Error{kind = .Cancelled}, .None
}

// A native failure. Cancellation observed at this point wins over the failure.
@(private)
backend_result :: proc(cancel: ^page.Cancel_Token, msg: string, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	if codec_poll(cancel) {
		return cancelled_result()
	}
	err, ok, res := page.render_error_backend(msg, allocator)
	if res != .None {
		return {}, {}, res
	}
	if !ok {
		return {}, {}, .Overflow
	}
	return {}, err, .None
}

// Take over the pixels of a tight RGBA8 image. The image must not be destroyed afterwards.
@(private)
bitmap_from_image :: proc(image: codec.Image) -> page.Rgba_Bitmap {
	return {allocator = image.allocator, width = image.width, height = image.height, pixels = image.data}
}

@(private)
render_page :: proc(
	bytes: []u8,
	valid_page: bool,
	w, h: u32,
	cancel: ^page.Cancel_Token,
	allocator: runtime.Allocator,
) -> (
	bm: page.Rgba_Bitmap,
	rerr: page.Render_Error,
	res: page.Resource_Error,
) {
	cancelled := poll(cancel, .Entry)
	switch render_entry(cancelled, valid_page, w, h) {
	case .Cancelled:
		return cancelled_result()
	case .Page_Out_Of_Range:
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	case .Zero_Axis:
		return backend_result(cancel, "zero target axis", allocator)
	case .Overflow:
		return {}, {}, .Overflow
	case .Ok:
	}

	options := codec.Options {
		formats = DECK_FORMATS,
		size    = codec.Exact{w, h},
		cancel  = {ctx = cancel, poll = codec_poll},
	}
	image, err := codec.decode(bytes, options, allocator)
	switch err {
	case .None:
	case .Cancelled:
		return cancelled_result()
	case .Out_Of_Memory:
		return {}, {}, .Out_Of_Memory
	case .Too_Large:
		return {}, {}, .Overflow
	case .Truncated:
		return backend_result(cancel, "image data incomplete", allocator)
	case .Malformed, .Unsupported:
		return backend_result(cancel, "image decode failed", allocator)
	case .Native, .Invalid_Argument:
		return backend_result(cancel, "image decoder unavailable", allocator)
	}
	ok := false
	defer if !ok {
		codec.destroy(&image)
	}

	for y in 0 ..< int(h) {
		if poll(cancel, .Row, y) {
			return cancelled_result()
		}
		if !page.unpremultiply_rgba8(image.data[y * image.stride:][:image.stride]) {
			return backend_result(cancel, "invalid RGBA row", allocator)
		}
	}
	if poll(cancel, .Before_Transfer) {
		return cancelled_result()
	}
	ok = true
	return bitmap_from_image(image), {}, .None
}

// Decode the first oriented frame of a borrowed image without opening a
// file. Refuse the destination before allocating it. Caller owns the bitmap.
thumbnail :: proc(bytes: []u8, max_edge: u32, budget: u64, allocator := context.allocator) -> (page.Rgba_Bitmap, bool) {
	// A zero limit selects Gekko's ceiling, so an empty budget is refused here.
	if max_edge == 0 || max_edge > MAX_INLINE_EDGE || budget == 0 {
		return {}, false
	}
	image, err := codec.decode(bytes, {
		formats = INLINE_FORMATS,
		limits  = {encoded = MAX_INLINE_ENCODED, output = int(min(budget, codec.MAX_OUTPUT))},
		size    = codec.Fit{max_edge, max_edge},
		layout  = {alpha = .Straight},
	}, allocator)
	if err != .None {
		return {}, false
	}
	return bitmap_from_image(image), true
}
