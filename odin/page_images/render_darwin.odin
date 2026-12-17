#+build darwin
package page_images

// render_darwin.odin: cancellable RGBA render of one page through an ImageIO thumbnail.
//
// Pixels are top row first, straight-alpha sRGB RGBA8 at exactly the requested size.
// Orientation is applied once by the ImageIO thumbnail transform. The decode never falls
// back to an unrestricted full decode: the thumbnail request is bounded by thumbnail_edge.

import "base:runtime"
import "core:c"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import keys_io "../mac/imageio"
import "../page"

@(private)
Render_Stage :: enum u8 {
	Entry,
	After_Source,
	After_Decode,
	Before_Alloc,
	After_Draw,
	Row,
	Before_Transfer,
}

// Test seam: called at each cancellation checkpoint (nil in production).
@(private, thread_local)
render_barrier: proc(stage: Render_Stage, row: int)

// Test seam: what the last native thumbnail decode actually asked for and returned. Written
// only under ODIN_TEST. The production render path has exactly one decode API,
// CGImageSourceCreateThumbnailAtIndex; check.py audits that no full-image API is referenced.
@(private)
Thumb_Obs :: struct {
	requests:  int, // CGImageSourceCreateThumbnailAtIndex calls
	max_pixel: u64, // keys_io.kCGImageSourceThumbnailMaxPixelSize of the last request
	tw, th:    u64, // dimensions the last call returned
}

@(private, thread_local)
thumb_obs: Thumb_Obs

// Test seam: nonzero fills the destination bitmap before the draw (zero in production).
@(private, thread_local)
dest_prefill: u8

@(private)
poll :: proc(cancel: ^page.Cancel_Token, stage: Render_Stage, row := 0) -> bool {
	when ODIN_TEST {
		if hook := render_barrier; hook != nil {
			hook(stage, row)
		}
	}
	return cancel != nil && page.cancel_token_is_cancelled(cancel^)
}

@(private)
cancelled_result :: proc() -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	return {}, page.Render_Error{kind = .Cancelled}, .None
}

// A native failure. Cancellation observed at this point wins over the failure.
@(private)
backend_result :: proc(cancel: ^page.Cancel_Token, msg: string, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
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

@(private)
render_page :: proc(
	bytes: []u8,
	dw, dh: u32,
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

	edge := thumbnail_edge(dw, dh, w, h)

	// A fresh source: ShouldCache is deliberately absent from these options.
	data, src := open_source(bytes, nil)
	defer release(data)
	if src == nil {
		return backend_result(cancel, "image source unavailable", allocator)
	}
	defer release(src)
	if poll(cancel, .After_Source) {
		return cancelled_result()
	}

	max_size: i64 = i64(edge)
	size_num: rawptr
	if !inject_fault() {
		size_num = acquire(CFNumberCreate(nil, KCF_NUMBER_SINT64, &max_size))
	}
	if size_num == nil {
		return backend_result(cancel, "thumbnail size unavailable", allocator)
	}
	defer release(size_num)
	keys := [4]rawptr {
		keys_io.kCGImageSourceCreateThumbnailFromImageAlways,
		keys_io.kCGImageSourceCreateThumbnailWithTransform,
		keys_io.kCGImageSourceShouldCacheImmediately,
		keys_io.kCGImageSourceThumbnailMaxPixelSize,
	}
	vals := [4]rawptr{rawptr(CF.kBooleanTrue), rawptr(CF.kBooleanTrue), rawptr(CF.kBooleanTrue), size_num}
	opts := make_dict(keys[:], vals[:])
	if opts == nil {
		return backend_result(cancel, "thumbnail options unavailable", allocator)
	}
	defer release(opts)

	thumb: rawptr
	if !inject_fault() {
		when ODIN_TEST {
			thumb_obs.requests += 1
			thumb_obs.max_pixel = u64(max_size)
			thumb_obs.tw, thumb_obs.th = 0, 0
		}
		thumb = acquire(CGImageSourceCreateThumbnailAtIndex(src, 0, opts))
	}
	if thumb == nil {
		return backend_result(cancel, "thumbnail decode failed", allocator)
	}
	defer release(thumb)
	tw, th := u64(CGImageGetWidth(thumb)), u64(CGImageGetHeight(thumb))
	when ODIN_TEST {
		thumb_obs.tw, thumb_obs.th = tw, th
	}
	if poll(cancel, .After_Decode) {
		return cancelled_result()
	}
	if CGImageSourceGetStatus(src) != 0 || CGImageSourceGetStatusAtIndex(src, 0) != 0 {
		return backend_result(cancel, "image data incomplete", allocator)
	}
	if !thumbnail_dims_ok(tw, th, dw, dh, w, h, edge) {
		return backend_result(cancel, "unexpected thumbnail size", allocator)
	}

	if poll(cancel, .Before_Alloc) {
		return cancelled_result()
	}
	out, ares := page.bitmap_init(w, h, allocator)
	if ares != .None {
		return {}, {}, ares
	}
	ok := false
	defer if !ok {
		page.bitmap_destroy(&out)
	}
	when ODIN_TEST {
		// Test seam: start from a nonzero destination so the copy blend is observable.
		if dest_prefill != 0 {
			for i in 0 ..< len(out.pixels) {
				out.pixels[i] = dest_prefill
			}
		}
	}

	space: rawptr
	if !inject_fault() {
		space = acquire(CGColorSpaceCreateWithName(rawptr(CG.ColorSpaceSRGB)))
	}
	if space == nil {
		return backend_result(cancel, "color space unavailable", allocator)
	}
	defer release(space)
	{
		ctx: rawptr
		if !inject_fault() {
			ctx = acquire(CGBitmapContextCreate(raw_data(out.pixels), c.size_t(w), c.size_t(h), 8, c.size_t(4) * c.size_t(w), space, BITMAP_INFO_RGBA_PREMUL))
		}
		if ctx == nil {
			return backend_result(cancel, "bitmap context unavailable", allocator)
		}
		defer release(ctx)
		CGContextSetBlendMode(ctx, BLEND_COPY)
		CGContextSetInterpolationQuality(ctx, INTERPOLATION_HIGH)
		CGContextDrawImage(ctx, CGRect{0, 0, f64(w), f64(h)}, thumb)
	}
	if poll(cancel, .After_Draw) {
		return cancelled_result()
	}

	px := out.pixels
	for y in 0 ..< int(h) {
		if poll(cancel, .Row, y) {
			return cancelled_result()
		}
		base := y * int(w) * 4
		if !page.unpremultiply_rgba8(px[base:][:int(w) * 4]) {
			return backend_result(cancel, "invalid RGBA row", allocator)
		}
	}
	if poll(cancel, .Before_Transfer) {
		return cancelled_result()
	}
	ok = true
	return out, {}, .None
}

// Number of native objects still live (zero when every acquisition has been released).
@(private)
native_balance :: proc() -> int {
	return native_live
}

// Decode the first oriented frame of a borrowed image without opening a
// file. Refuse the destination before allocating it. Caller owns the bitmap.
thumbnail :: proc(bytes: []u8, max_edge: u32, budget: u64, allocator := context.allocator) -> (page.Rgba_Bitmap, bool) {
	if len(bytes) == 0 || len(bytes) > 16<<20 || max_edge == 0 || max_edge > 4096 {return {},false}
	w,h,err := probe_image(bytes,true)
	if !error_is_ok(err) {return {},false}
	edge := max(w,h)
	size := min(edge,max_edge)
	tw := max(u32(1),u32(u64(w)*u64(size)/u64(edge)))
	th := max(u32(1),u32(u64(h)*u64(size)/u64(edge)))
	if target_bytes(tw,th) > budget {return {},false}
	bm,failure,res := render_page(bytes,w,h,true,tw,th,nil,allocator)
	defer page.render_error_destroy(&failure)
	if res != .None || failure.kind != .None {
		page.bitmap_destroy(&bm)
		return {},false
	}
	return bm,true
}
