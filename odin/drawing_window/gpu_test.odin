#+test
#+build darwin
package emaki_drawing_window

// Real offscreen Metal readback of the window's production rendering path: host_init_render,
// compose_prepare, compose_encode (toolbar_build, toolbar_validate, toolbar_emit and the
// drawing_view frame) into a private BGRA8 texture at 1x and 2x, a blit to shared storage and
// a waited completion. A missing device, an empty picture or a failed command buffer fails
// the test (there is no skip path). No AppKit window is created and no file outside a
// sandbox below .raven is touched. Every positive check has a negative control, among them a
// blank picture, a stale highlight expectation, a wrong attachment, a held frame and a
// duplicate completion.

import "core:testing"
import "core:fmt"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import g "../drawing_input"
import v "../drawing_view"
import gm "../../vendor/gekko/metal"
import window "../../vendor/gekko/window"

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

metrics_at :: proc(w, h, scale: f64, rev: u64) -> window.Metrics {
	return window.Metrics{width = w, height = h, scale = scale, pixel_w = int(w * scale), pixel_h = int(h * scale), revision = rev}
}

align256 :: proc(n: int) -> int {
	return (n + 255) / 256 * 256
}

new_texture :: proc(r: ^gm.Renderer, w, h: int, format: MTL.PixelFormat) -> ^MTL.Texture {
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(format,NS.UInteger(w), NS.UInteger(h), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	return r.device->newTextureWithDescriptor(td)
}

// Creates the renderer, a headless demo host with real painters bound to it and the given
// metrics delivered through the resize hook.
gpu_open :: proc(t: ^testing.T, r: ^gm.Renderer, m: window.Metrics) -> (h: ^Host, ok: bool) {
	h, ok = host_make_demo(false)
	if !testing.expect(t, ok, "the demo opens") {
		return nil, false
	}
	return gpu_bind(t, h, r, m)
}

gpu_open_file :: proc(t: ^testing.T, r: ^gm.Renderer, path: string, m: window.Metrics) -> (h: ^Host, ok: bool) {
	h, ok = host_make_file(path, false)
	if !testing.expect(t, ok, "the file opens") {
		return nil, false
	}
	return gpu_bind(t, h, r, m)
}

gpu_bind :: proc(t: ^testing.T, h: ^Host, r: ^gm.Renderer, m: window.Metrics) -> (^Host, bool) {
	if !testing.expectf(t, host_init_render(h, r), "render init: %s", diag_text(h)) {
		host_free(h)
		return nil, false
	}
	h.renderer = r
	host_resize(nil, h, m)
	return h, true
}

gpu_renderer :: proc(t: ^testing.T, r: ^gm.Renderer) -> bool {
	if err := gm.renderer_init(r); !testing.expectf(t, err == "", "renderer_init: %s", err) {
		if len(err) > 0 {
			delete(err)
		}
		return false
	}
	return true
}

// Prepares slot 0 and encodes it into a private texture, blits to shared storage, waits for
// completion and decodes. Unless `hold` is set the ticket is retired; with `hold` the live
// ticket is returned and the caller owes frame_done.
render_offscreen :: proc(t: ^testing.T, h: ^Host, r: ^gm.Renderer, m: window.Metrics, want_canvas: bool, hold := false) -> (img: Image, sub: v.Submission, ok: bool) {
	hs := &h.slots[0]
	target, perr := compose_prepare(h, 0, m, nil)
	if !testing.expectf(t, perr == .None, "compose_prepare: %v %s", perr, diag_text(h)) {
		return
	}
	defer toolbar_release(&hs.tb) // after the wait below: the sprites are no longer in flight
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, ht := target.pixels.x, target.pixels.y
	tex := new_texture(r, w, ht, gm.PIXEL_FORMAT)
	if !testing.expect(t, tex != nil, "texture") {
		return
	}
	defer tex->release()
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	rpd->colorAttachments()->object(0)->setTexture(tex)
	cmd := r.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		return
	}
	enc_sub, eerr := compose_encode(h, 0, cmd, rpd, target)
	if eerr != .None {
		cmd->commit()
		cmd->waitUntilCompleted()
		if enc_sub.frame != nil {
			_ = v.frame_done(enc_sub)
		}
		testing.expectf(t, false, "compose_encode: %v %s", eerr, diag_text(h))
		return
	}
	testing.expectf(t, (enc_sub.frame != nil) == want_canvas, "a canvas submission exists exactly when the canvas is visible (got %v)", enc_sub.frame != nil)
	stride := align256(4 * w)
	buffer := r.device->newBufferWithLength(NS.UInteger(stride * ht), MTL.ResourceOptions{})
	if !testing.expect(t, buffer != nil, "readback buffer") {
		cmd->commit()
		cmd->waitUntilCompleted()
		if enc_sub.frame != nil {
			_ = v.frame_done(enc_sub)
		}
		return
	}
	defer buffer->release()
	blit := cmd->blitCommandEncoder()
	if !testing.expect(t, blit != nil, "blit encoder") {
		cmd->commit()
		cmd->waitUntilCompleted()
		if enc_sub.frame != nil {
			_ = v.frame_done(enc_sub)
		}
		return
	}
	blit->copyFromTexture(tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(w), NS.UInteger(ht), 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * ht))
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	good := cmd->status() == .Completed
	testing.expectf(t, good, "command status %v", cmd->status())
	if !hold || !good {
		if enc_sub.frame != nil {
			testing.expect_value(t, v.frame_done(enc_sub), v.Error.None)
		}
	}
	if !good {
		return
	}
	bytes := ([^]byte)(buffer->contents())[:stride * ht]
	img = Image {
		w  = w,
		h  = ht,
		px = make([]u8, w * ht * 4, context.temp_allocator),
	}
	for y in 0 ..< ht {
		for x in 0 ..< w {
			o := y * stride + 4 * x
			dst := 4 * (y * w + x)
			img.px[dst + 0] = bytes[o + 2]
			img.px[dst + 1] = bytes[o + 1]
			img.px[dst + 2] = bytes[o + 0]
			img.px[dst + 3] = bytes[o + 3]
		}
	}
	if hold {
		sub = enc_sub
	}
	return img, sub, true
}

// ---- pixel helpers -------------------------------------------------------------------------------

rgb_of :: proc(c: [4]f32) -> [3]int {
	return {int(c[0] * 255 + 0.5), int(c[1] * 255 + 0.5), int(c[2] * 255 + 0.5)}
}

px_at :: proc(img: Image, lx, ly, scale: f64) -> [3]int {
	x := min(max(int(lx * scale), 0), img.w - 1)
	y := min(max(int(ly * scale), 0), img.h - 1)
	i := 4 * (y * img.w + x)
	return {int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}
}

rgb_near :: proc(a, b: [3]int, tol: int) -> bool {
	for k in 0 ..< 3 {
		if abs(a[k] - b[k]) > tol {
			return false
		}
	}
	return true
}

// Physical pixel range of a logical box, clamped to the image.
box_range :: proc(img: Image, b: Box, scale: f64) -> (x0, y0, x1, y1: int) {
	x0 = clamp(int(b.x * scale), 0, img.w)
	y0 = clamp(int(b.y * scale), 0, img.h)
	x1 = clamp(int((b.x + b.w) * scale), 0, img.w)
	y1 = clamp(int((b.y + b.h) * scale), 0, img.h)
	return
}

// Pixels of the box in which the two pictures differ in any channel.
diff_in :: proc(a, b: Image, bx: Box, scale: f64) -> int {
	if a.w != b.w || a.h != b.h {
		return -1
	}
	x0, y0, x1, y1 := box_range(a, bx, scale)
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := 4 * (y * a.w + x)
			if a.px[i] != b.px[i] || a.px[i + 1] != b.px[i + 1] || a.px[i + 2] != b.px[i + 2] {
				n += 1
			}
		}
	}
	return n
}

// Pixels of the box that differ from `ref` by more than `tol` in some channel.
count_off :: proc(img: Image, bx: Box, scale: f64, ref: [3]int, tol: int) -> int {
	x0, y0, x1, y1 := box_range(img, bx, scale)
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := 4 * (y * img.w + x)
			if !rgb_near({int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}, ref, tol) {
				n += 1
			}
		}
	}
	return n
}

// Pure blue pixels (the demo line's stroke).
count_blue :: proc(img: Image, bx: Box, scale: f64) -> int {
	x0, y0, x1, y1 := box_range(img, bx, scale)
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := 4 * (y * img.w + x)
			if img.px[i] < 40 && img.px[i + 1] < 40 && img.px[i + 2] > 200 {
				n += 1
			}
		}
	}
	return n
}

blank_image :: proc(w, h: int) -> Image {
	img := Image {
		w  = w,
		h  = h,
		px = make([]u8, w * h * 4, context.temp_allocator),
	}
	bg := rgb_of({f32(CANVAS_BACKGROUND[0]), f32(CANVAS_BACKGROUND[1]), f32(CANVAS_BACKGROUND[2]), 1})
	for i in 0 ..< w * h {
		img.px[4 * i] = u8(bg[0])
		img.px[4 * i + 1] = u8(bg[1])
		img.px[4 * i + 2] = u8(bg[2])
		img.px[4 * i + 3] = 255
	}
	return img
}

expected_fill :: proc(f: Facts, ctl: Ctl) -> [3]int {
	st := ctl_state(f, ctl)
	switch {
	case !st.enabled:
		return rgb_of(COL_DISABLED)
	case st.active:
		return rgb_of(COL_ACTIVE)
	}
	return rgb_of(COL_CELL)
}

label_box :: proc(l: ^Layout, ctl: Ctl) -> Box {
	cell := l.cells[ctl]
	switch ctl {
	case .Cyan, .Green, .Red:
		return Box{cell.x + 22, cell.y, cell.w - 22, cell.h}
	case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus, .Undo, .Redo, .Save:
	}
	return cell
}

// Whether the picture shows the toolbar of the facts: the bar background, every visible
// control's fill (the active highlight and the disabled state), the swatch chips, rendered
// label glyphs in every cell and the status line text. Returns the first mismatch.
toolbar_check :: proc(l: ^Layout, f: Facts, img: Image, scale: f64) -> (ok: bool, why: string) {
	if !rgb_near(px_at(img, l.size.x - 2, 2, scale), rgb_of(COL_BAR), 4) {
		return false, "the bar background is missing"
	}
	for ctl in Ctl {
		if !l.visible[ctl] {
			continue
		}
		cell := l.cells[ctl]
		fill := expected_fill(f, ctl)
		got := px_at(img, cell.x + 2, cell.y + 2, scale)
		if !rgb_near(got, fill, 4) {
			return false, fmt.tprintf("%v fill %v, expected %v", ctl, got, fill)
		}
		if count_off(img, label_box(l, ctl), scale, fill, 40) < 15 {
			return false, fmt.tprintf("%v shows no label glyphs", ctl)
		}
		switch ctl {
		case .Cyan, .Green, .Red:
			chip := rgb_of(swatch_rgba(ctl_swatch(ctl)))
			chip_got := px_at(img, cell.x + 13, cell.y + 15, scale)
			if !rgb_near(chip_got, chip, 4) {
				return false, fmt.tprintf("%v chip %v, expected %v", ctl, chip_got, chip)
			}
		case .Select, .Pen, .Rect, .Ellipse, .Line, .Arrow, .Width_Minus, .Width_Plus, .Zoom_Minus, .Zoom_Plus, .Undo, .Redo, .Save:
		}
	}
	if count_off(img, l.status, scale, rgb_of(COL_BAR), 12) < 50 {
		return false, "the status line shows no text"
	}
	return true, ""
}

// ---- the scene at 1x and 2x ------------------------------------------------------------------------

@(test)
test_gpu_toolbar_and_canvas_readback_at_1x :: proc(t: ^testing.T) {
	scene_at(t, 1)
}

@(test)
test_gpu_toolbar_and_canvas_readback_at_2x :: proc(t: ^testing.T) {
	scene_at(t, 2)
}

scene_at :: proc(t: ^testing.T, scale: f64) {
	renderer: gm.Renderer
	if !gpu_renderer(t, &renderer) {
		return
	}
	defer gm.renderer_destroy(&renderer)
	m := metrics_at(1100, 720, scale, 2)
	h, ok := gpu_open(t, &renderer, m)
	if !ok {
		return
	}
	defer host_free(h)
	l := &h.layout
	canvas := l.canvas
	testing.expect(t, l.valid && l.canvas_valid)

	// Base picture: the demo, Pen and the default swatch active, Undo and Redo disabled.
	img0, _, ok0 := render_offscreen(t, h, &renderer, m, true)
	if !ok0 {return}
	f0 := host_facts(h)
	good, why := toolbar_check(l, f0, img0, scale)
	testing.expectf(t, good, "base toolbar @%vx: %s", scale, why)
	testing.expect(t, ctl_state(f0, .Pen).active && !ctl_state(f0, .Undo).enabled)
	// Negative controls of the checker itself: a blank picture and a stale expectation.
	blank := blank_image(img0.w, img0.h)
	bad, _ := toolbar_check(l, f0, blank, scale)
	testing.expect(t, !bad, "a blank picture must not pass as a toolbar")
	testing.expect(t, count_blue(img0, canvas, scale) > 10, "the demo line is drawn on the canvas")
	testing.expect(t, count_blue(blank, canvas, scale) == 0)

	// Tool and swatch change: the highlights move, the canvas does not.
	press_ctl(h, .Rect)
	press_ctl(h, .Red)
	img1, _, ok1 := render_offscreen(t, h, &renderer, m, true)
	if !ok1 {return}
	f1 := host_facts(h)
	testing.expect(t, ctl_state(f1, .Rect).active && ctl_state(f1, .Red).active && !ctl_state(f1, .Pen).active && !ctl_state(f1, .Cyan).active)
	good, why = toolbar_check(l, f1, img1, scale)
	testing.expectf(t, good, "Rect and Red active @%vx: %s", scale, why)
	stale, _ := toolbar_check(l, f0, img1, scale)
	testing.expect(t, !stale, "the old Pen highlight must no longer be painted")
	early, _ := toolbar_check(l, f1, img0, scale)
	testing.expect(t, !early, "the new highlight must not appear before the change")
	testing.expect_value(t, diff_in(img0, img1, canvas, scale), 0)

	// A live drag previews the rectangle inside its bounds and nowhere else on the canvas.
	rect := Box{canvas.x + 40, canvas.y + 48, 120, 64}
	zone := Box{rect.x - 6, rect.y - 6, rect.w + 12, rect.h + 12}
	pointer(h, .Down, rect.x, rect.y)
	pointer(h, .Drag, rect.x + rect.w, rect.y + rect.h)
	_, has_preview := g.preview(host_ctrl(h))
	testing.expect(t, has_preview, "a drag has a live preview")
	img_pv, _, okp := render_offscreen(t, h, &renderer, m, true)
	if !okp {return}
	in_pv := diff_in(img1, img_pv, zone, scale)
	all_pv := diff_in(img1, img_pv, canvas, scale)
	testing.expectf(t, in_pv > 40, "the preview changes the pixels of its rectangle (%d)", in_pv)
	testing.expect_value(t, all_pv - in_pv, 0)

	// Release commits: the final picture differs from the base only inside the rectangle.
	pointer(h, .Up, rect.x + rect.w, rect.y + rect.h)
	img_fin, _, okf := render_offscreen(t, h, &renderer, m, true)
	if !okf {return}
	in_fin := diff_in(img1, img_fin, zone, scale)
	testing.expectf(t, in_fin > 40, "the committed rectangle is visible (%d)", in_fin)
	testing.expect_value(t, diff_in(img1, img_fin, canvas, scale) - in_fin, 0)
	f_fin := host_facts(h)
	testing.expect(t, f_fin.undo_depth == 1 && ctl_state(f_fin, .Undo).enabled)
	good, why = toolbar_check(l, f_fin, img_fin, scale)
	testing.expectf(t, good, "toolbar after the edit @%vx: %s", scale, why)

	// Undo returns to the base canvas exactly; redo returns to the final one exactly.
	press_ctl(h, .Undo)
	img_un, _, oku := render_offscreen(t, h, &renderer, m, true)
	if !oku {return}
	testing.expect_value(t, diff_in(img1, img_un, canvas, scale), 0)
	testing.expect(t, diff_in(img_fin, img_un, canvas, scale) > 40, "undo is visible")
	f_un := host_facts(h)
	good, why = toolbar_check(l, f_un, img_un, scale)
	testing.expectf(t, good, "toolbar after undo @%vx: %s", scale, why)
	press_ctl(h, .Redo)
	img_re, _, okr := render_offscreen(t, h, &renderer, m, true)
	if !okr {return}
	testing.expect_value(t, diff_in(img_fin, img_re, canvas, scale), 0)
	ok2, why2 := lc_invariants(&h.lc)
	testing.expectf(t, ok2, "%s", why2)
}

// ---- clipping ----------------------------------------------------------------------------------------

@(test)
test_gpu_canvas_is_clipped_to_its_viewport_at_1x :: proc(t: ^testing.T) {
	clip_at(t, 1)
}

@(test)
test_gpu_canvas_is_clipped_to_its_viewport_at_2x :: proc(t: ^testing.T) {
	clip_at(t, 2)
}

clip_at :: proc(t: ^testing.T, scale: f64) {
	renderer: gm.Renderer
	if !gpu_renderer(t, &renderer) {
		return
	}
	defer gm.renderer_destroy(&renderer)
	m := metrics_at(1100, 720, scale, 2)
	h, ok := gpu_open(t, &renderer, m)
	if !ok {
		return
	}
	defer host_free(h)
	canvas := h.layout.canvas
	above := Box{0, 0, h.layout.size.x, canvas.y}
	// Match the Modified indicator on both frames. A one-point horizontal
	// pan leaves the vertical clipping test and the demo line height intact.
	px, py := canvas.x + 600, canvas.y + 300
	_ = key(h, KC_SPACE)
	pointer(h, .Down, px, py)
	pointer(h, .Drag, px + 1, py)
	pointer(h, .Up, px + 1, py)
	_ = key(h, KC_SPACE, {}, .Up)
	testing.expect(t, !h.lc.clean)
	base, _, okb := render_offscreen(t, h, &renderer, m, true)
	if !okb {return}
	inside_before := count_blue(base, canvas, scale)
	testing.expect(t, inside_before > 10, "the demo line is visible before panning")
	testing.expect_value(t, count_blue(base, above, scale), 0)
	// Space + drag pans the canvas up by 17 points: the 2.5 point line now straddles the top
	// edge of the canvas, mostly outside it.
	_ = key(h, KC_SPACE)
	pointer(h, .Down, px, py)
	pointer(h, .Drag, px, py - 17)
	pointer(h, .Up, px, py - 17)
	_ = key(h, KC_SPACE, {}, .Up)
	cam := host_canvas(h).camera
	testing.expect(t, cam.pan_y > 16.5 && cam.pan_y < 17.5, "the canvas was panned")
	img, _, okp := render_offscreen(t, h, &renderer, m, true)
	if !okp {return}
	testing.expect_value(t, count_blue(img, above, scale), 0)
	testing.expect(t, count_blue(img, canvas, scale) < inside_before / 2, "the line left the visible canvas")
	// With matching status the entire toolbar must be byte identical.
	testing.expect_value(t, diff_in(base, img, above, scale), 0)
}

// ---- encode rejections and the debt protocol --------------------------------------------------------

@(test)
test_gpu_zero_canvas_encodes_the_toolbar_without_a_debt :: proc(t: ^testing.T) {
	renderer: gm.Renderer
	if !gpu_renderer(t, &renderer) {
		return
	}
	defer gm.renderer_destroy(&renderer)
	m := metrics_at(360, 100, 1, 2)
	h, ok := gpu_open(t, &renderer, m)
	if !ok {
		return
	}
	defer host_free(h)
	testing.expect(t, h.layout.valid && !h.layout.canvas_valid, "no canvas remains below the toolbar")
	img, sub, okr := render_offscreen(t, h, &renderer, m, false, true)
	if !okr {return}
	testing.expect(t, sub.frame == nil, "no canvas submission: nothing is owed to drawing_view")
	testing.expect_value(t, v.frame_done(sub), v.Error.Stale)
	testing.expect(t, rgb_near(px_at(img, 358, 2, 1), rgb_of(COL_BAR), 4), "the toolbar is drawn over the whole target")
	testing.expect(t, count_off(img, Box{0, 0, 360, 100}, 1, rgb_of(COL_BAR), 40) > 200, "labels and cells are painted")
	testing.expect_value(t, v.frame_destroy(&h.slots[0].frame), v.Error.None)
}

@(test)
test_gpu_wrong_attachments_are_rejected_before_any_debt :: proc(t: ^testing.T) {
	renderer: gm.Renderer
	if !gpu_renderer(t, &renderer) {
		return
	}
	defer gm.renderer_destroy(&renderer)
	m := metrics_at(1100, 720, 1, 2)
	h, ok := gpu_open(t, &renderer, m)
	if !ok {
		return
	}
	defer host_free(h)
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	hs := &h.slots[0]
	target, perr := compose_prepare(h, 0, m, nil)
	if !testing.expectf(t, perr == .None, "compose_prepare: %v %s", perr, diag_text(h)) {
		return
	}
	defer toolbar_release(&hs.tb)
	// Wrong size, then wrong pixel format: both refused, neither leaves a held frame.
	cases := [2]struct {
		w, h: int,
		format: MTL.PixelFormat,
	}{{target.pixels.x - 1, target.pixels.y, gm.PIXEL_FORMAT}, {target.pixels.x, target.pixels.y, .RGBA8Unorm}}
	for c, i in cases {
		tex := new_texture(&renderer, c.w, c.h, c.format)
		if !testing.expectf(t, tex != nil, "texture %d", i) {
			return
		}
		rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
		rpd->colorAttachments()->object(0)->setTexture(tex)
		cmd := renderer.queue->commandBuffer()
		sub, eerr := compose_encode(h, 0, cmd, rpd, target)
		testing.expectf(t, eerr != .None, "case %d is rejected", i)
		testing.expectf(t, sub.frame == nil, "case %d leaves no submission debt", i)
		testing.expect_value(t, v.frame_destroy(&h.slots[0].frame), v.Error.None)
		tex->release()
		if i == 0 {
			// The rejected encoder acquired no debt. Retire its toolbar
			// payload too, as host_draw does before reusing the slot.
			toolbar_release(&hs.tb)
			target, perr = compose_prepare(h, 0, m, nil)
			if !testing.expectf(t, perr == .None, "compose_prepare again: %v", perr) {
				return
			}
		}
	}
}

@(test)
test_gpu_held_frame_cannot_be_destroyed_and_completes_once :: proc(t: ^testing.T) {
	renderer: gm.Renderer
	if !gpu_renderer(t, &renderer) {
		return
	}
	defer gm.renderer_destroy(&renderer)
	m := metrics_at(1100, 720, 1, 2)
	h, ok := gpu_open(t, &renderer, m)
	if !ok {
		return
	}
	defer host_free(h)
	_, sub, okr := render_offscreen(t, h, &renderer, m, true, true)
	if !okr {return}
	testing.expect(t, sub.frame != nil, "a visible canvas owes one completion")
	testing.expect_value(t, v.frame_destroy(&h.slots[0].frame), v.Error.Busy)
	testing.expect_value(t, v.frame_done(sub), v.Error.None)
	testing.expect_value(t, v.frame_done(sub), v.Error.Stale)
	testing.expect_value(t, v.frame_destroy(&h.slots[0].frame), v.Error.None)
}

// ---- saved and reopened -------------------------------------------------------------------------------

@(test)
test_gpu_saved_file_reopens_to_the_same_canvas_pixels :: proc(t: ^testing.T) {
	renderer: gm.Renderer
	if !gpu_renderer(t, &renderer) {
		return
	}
	defer gm.renderer_destroy(&renderer)
	dir, path, fok := fixture_sandbox(t)
	if !fok {return}
	defer sandbox_remove(dir, "fixture.json")
	m := metrics_at(1100, 720, 1, 2)
	ha, aok := gpu_open_file(t, &renderer, path, m)
	if !aok {return}
	defer host_free(ha)
	hc, cok := gpu_open_file(t, &renderer, path, m) // the unedited document, kept as the control
	if !cok {return}
	defer host_free(hc)
	canvas := ha.layout.canvas
	press_ctl(ha, .Rect)
	drag_rect(ha, 40, 48, 160, 112)
	zone := Box{canvas.x + 34, canvas.y + 42, 132, 76}
	final_img, _, ok1 := render_offscreen(t, ha, &renderer, m, true)
	if !ok1 {return}
	orig_img, _, ok2 := render_offscreen(t, hc, &renderer, m, true)
	if !ok2 {return}
	testing.expect(t, diff_in(orig_img, final_img, zone, 1) > 40, "the edit is visible")
	testing.expect(t, key(ha, KC_S, {.Command}))
	testing.expect(t, ha.lc.baseline == 2 && ha.lc.clean, "the edit was saved")
	hb, bok := gpu_open_file(t, &renderer, path, m)
	if !bok {return}
	defer host_free(hb)
	reopened, _, ok3 := render_offscreen(t, hb, &renderer, m, true)
	if !ok3 {return}
	testing.expect_value(t, diff_in(final_img, reopened, canvas, 1), 0)
	testing.expect(t, diff_in(orig_img, reopened, zone, 1) > 40, "the reopened picture is not the original one")
}
