#+private
#+build darwin
// render.odin: sRGB RGBA raster of one page through CoreGraphics.
package pdf_source

import pdf "../../vendor/odin-pdf"

import CG "core:sys/darwin/CoreGraphics"

import "base:runtime"
import "core:sync"
import NS "core:sys/darwin/Foundation"
import page "../page"

cancelled :: proc(token: ^page.Cancel_Token) -> bool {
	return token != nil && page.cancel_token_is_cancelled(token^)
}

// A Backend error with an owned diagnostic. A resource failure returns a zero error.
backend_error :: proc(message: string, allocator: runtime.Allocator) -> (err: page.Render_Error, res: page.Resource_Error) {
	made, ok, mres := page.render_error_backend(message, allocator)
	if mres != .None {
		return {}, mres
	}
	if !ok {
		// Messages here are static ASCII, so this cannot happen.
		return page.Render_Error{kind = .Backend}, .None
	}
	return made, .None
}

// Order of checks: borrowed token cancellation, page bounds, positive target and usable
// geometry, checked sizes, policy limits, then the work. Errors publish no bitmap.
render_page :: proc(st: ^State, index, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (bm: page.Rgba_Bitmap, rerr: page.Render_Error, res: page.Resource_Error) {
	if cancelled(cancel) {
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	if int(index) >= len(st.pages) {
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	}
	info := st.pages[index]
	if width_px == 0 || height_px == 0 || !info.usable {
		berr, bres := backend_error("invalid raster dimensions", allocator)
		return {}, berr, bres
	}
	cells := u64(width_px) * u64(height_px)
	if cells > u64(max(int)) / 4 {
		return {}, {}, .Overflow
	}
	if width_px > MAX_RASTER_SIDE || height_px > MAX_RASTER_SIDE || cells > MAX_RASTER_PIXELS {
		berr, bres := backend_error("raster size exceeds the policy limit", allocator)
		return {}, berr, bres
	}
	bitmap, ires := page.bitmap_init(width_px, height_px, allocator)
	if ires != .None {
		return {}, {}, ires
	}

	when ODIN_TEST {
		if hooks.before_lock != nil {sync.wait_group_done(hooks.before_lock)}
	}
	status := draw_locked(st, index, info, &bitmap, cancel)
	switch status {
	case .Done:
		return bitmap, {}, .None
	case .Cancelled:
		page.bitmap_destroy(&bitmap)
		return {}, page.Render_Error{kind = .Cancelled}, .None
	case .Missing_Page:
		page.bitmap_destroy(&bitmap)
		return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
	case .No_Color_Space:
		page.bitmap_destroy(&bitmap)
		berr, bres := backend_error("failed to create the sRGB color space", allocator)
		return {}, berr, bres
	case .No_Context:
		page.bitmap_destroy(&bitmap)
		berr, bres := backend_error("failed to create the bitmap context", allocator)
		return {}, berr, bres
	}
	page.bitmap_destroy(&bitmap)
	return {}, {}, .None
}

Draw_Status :: enum u8 {
	Done,
	Cancelled,
	Missing_Page,
	No_Color_Space,
	No_Context,
}

// Holds the CG lock for the whole draw. The bitmap context is released before the pixels move.
draw_locked :: proc(st: ^State, index: u32, info: Page_Info, bm: ^page.Rgba_Bitmap, cancel: ^page.Cancel_Token) -> Draw_Status {
	NS.scoped_autoreleasepool()
	sync.mutex_lock(&st.cg_mu)
	defer sync.mutex_unlock(&st.cg_mu)
	if cancelled(cancel) {
		return .Cancelled
	}
	if hooks.after_lock != nil {
		hooks.after_lock()
	}
	pg := pdf.darwin_cg_page(&st.document, u32(index) + 1)
	if pg == nil {
		return .Missing_Page
	}
	space: Rawref = nil
	if !hooks.fail_srgb {
		space = rawptr(CG.ColorSpaceCreateWithName(CG.ColorSpaceSRGB))
	}
	if space == nil {
		return .No_Color_Space
	}
	defer CGColorSpaceRelease(space)

	width, height := uint(bm.width), uint(bm.height)
	ctx: Rawref = nil
	if !hooks.fail_context {
		ctx = CGBitmapContextCreate(raw_data(bm.pixels), width, height, 8, width * 4, space, BITMAP_INFO_RGBA_PREMULTIPLIED_BIG)
	}
	if ctx == nil {
		return .No_Context
	}

	target_w, target_h := f64(bm.width), f64(bm.height)
	CGContextSetRGBFillColor(ctx, 1, 1, 1, 1)
	CGContextFillRect(ctx, Rect{Point{0, 0}, Size{target_w, target_h}})
	CGContextSetInterpolationQuality(ctx, INTERPOLATION_HIGH)
	CGContextSetAllowsAntialiasing(ctx, true)
	CGContextSetShouldAntialias(ctx, true)
	CGContextSetAllowsFontSmoothing(ctx, true)
	CGContextSetShouldSmoothFonts(ctx, true)
	CGContextSetAllowsFontSubpixelPositioning(ctx, true)
	CGContextSetShouldSubpixelPositionFonts(ctx, true)

	// Center and scale uniformly (enlarging too), clip to the page box, then map the rotated
	// box with the cached transform. The drawing transform neither scales up nor clips.
	scale := min(target_w / info.w, target_h / info.h)
	offset_x := (target_w - info.w * scale) * 0.5
	offset_y := (target_h - info.h * scale) * 0.5
	CGContextTranslateCTM(ctx, offset_x, offset_y)
	CGContextScaleCTM(ctx, scale, scale)
	CGContextClipToRect(ctx, Rect{Point{0, 0}, Size{info.w, info.h}})
	CGContextConcatCTM(ctx, info.t)
	CGContextDrawPDFPage(ctx, pg)
	// Release the context before the pixels can move or be freed.
	CGContextRelease(ctx)

	if hooks.after_draw != nil {
		hooks.after_draw()
	}
	if cancelled(cancel) {
		return .Cancelled
	}
	return .Done
}
