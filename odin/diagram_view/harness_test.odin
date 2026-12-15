#+build darwin
#+test
package emaki_diagram_view

// Shared fixtures and the offscreen Metal harness. Only this file (and the tests using it)
// creates a command buffer, blits to shared storage, waits and reads back. Production code
// never does.

import "core:math"
import "core:testing"
import dg "../diagram"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

Rig :: struct {
	renderer: metal.Renderer,
	pp:       paths.Painter,
	tp:       text.Painter,
	view:     View,
}

rig_init :: proc(t: ^testing.T, r: ^Rig) -> bool {
	if err := metal.renderer_init(&r.renderer); !testing.expectf(t, err == "", "renderer_init: %s", err) {
		if len(err) > 0 {delete(err)}
		return false
	}
	if e := paths.painter_init(&r.pp, &r.renderer); !testing.expectf(t, e == .None, "paths.painter_init: %v %s", e, paths.painter_detail(&r.pp)) {
		metal.renderer_destroy(&r.renderer)
		return false
	}
	if e := text.painter_init(&r.tp, &r.renderer); !testing.expectf(t, e == .None, "text.painter_init: %v", e) {
		paths.painter_destroy(&r.pp)
		metal.renderer_destroy(&r.renderer)
		return false
	}
	if e := view_init(&r.view, &r.renderer, &r.pp, &r.tp); !testing.expectf(t, e == .None, "view_init: %v", e) {
		text.painter_destroy(&r.tp)
		paths.painter_destroy(&r.pp)
		metal.renderer_destroy(&r.renderer)
		return false
	}
	return true
}

rig_destroy :: proc(r: ^Rig) {
	view_destroy(&r.view)
	text.painter_destroy(&r.tp)
	paths.painter_destroy(&r.pp)
	metal.renderer_destroy(&r.renderer)
}

// ---------------------------------------------------------------------------------------
// Fixtures. All slices are static so documents can be built without ownership concerns.
// ---------------------------------------------------------------------------------------

@(private = "file")
LIT0 :: dg.Coord{lit = 0}
@(private = "file")
LIT100 :: dg.Coord{lit = 100}

// A 100 x 100 rectangle path (scaled to the element box), fill only (no stroke).
@(private = "file")
rect_cmds := [5]dg.Path_Cmd {
	{kind = .Move_To, c = {LIT0, LIT0, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT100, LIT0, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT100, LIT100, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT0, LIT100, {}, {}, {}, {}}},
	{kind = .Close},
}

@(private = "file")
rect_paths := [1]dg.Path_Def{{w = i64(100), h = i64(100), fill = .Norm, no_stroke = true, cmds = rect_cmds[:]}}

@(private = "file")
rect_ports := [2]dg.Port_Def {
	{id = "n", x = {is_var = true, name = "hc"}, y = {lit = 0}},
	{id = "s", x = {is_var = true, name = "hc"}, y = {is_var = true, name = "b"}},
}

@(private = "file")
rect_shapes := [1]dg.Shape_Def {
	{
		id = "rect",
		default_size = {100, 60},
		text_rect = dg.Text_Rect_Def{l = {lit = 0}, t = {lit = 0}, r = {is_var = true, name = "r"}, b = {is_var = true, name = "b"}},
		ports = rect_ports[:],
		path_lst = rect_paths[:],
	},
}

fixture_catalog :: proc() -> dg.Shape_Catalog {
	return dg.Shape_Catalog{shapes = rect_shapes[:]}
}

// Canvas 96 x 64 logical at the given backing scale; origin is fractional on purpose.
fixture_input :: proc(doc: ^dg.Diagram_Doc, cat: ^dg.Shape_Catalog, sc: ^Sidecar_Input, zoom: u32, scale: f64, revision: u64) -> Prepare_Input {
	logical := [2]f64{100, 70}
	return Prepare_Input {
		doc = doc,
		catalog = cat,
		sidecar = sc,
		scene_revision = revision,
		camera = dg.camera_make(0, 0, zoom),
		origin = {3.25, 2.5},
		size = {96, 64},
		clip = metal.Rect{0, 0, logical.x, logical.y},
		target = paths.Target{logical = logical, pixels = {int(math.round(logical.x * scale)), int(math.round(logical.y * scale))}},
	}
}

// ---------------------------------------------------------------------------------------
// Offscreen readback.
// ---------------------------------------------------------------------------------------

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

CLEAR :: [4]f32{0.2, 0.4, 0.6, 1}

@(private = "file")
align256 :: proc(v: int) -> int {
	return (v + 255) / 256 * 256
}

// Prepares `in_`, encodes into a production-borrowed encoder over a private texture, then
// blits to shared storage, waits and decodes. `seed` (optional) is drawn nowhere: the pass
// clears to CLEAR.
render_input :: proc(t: ^testing.T, r: ^Rig, in_: ^Prepare_Input) -> (img: Image, ok: bool) {
	if e := view_prepare(&r.view, in_); !testing.expectf(t, e == .None, "view_prepare: %v", e) {return}
	return render_published(t, r, in_.target)
}

render_published :: proc(t: ^testing.T, r: ^Rig, target: paths.Target) -> (img: Image, ok: bool) {
	e: Error
	img, e, ok = render_raw(t, r, target, target, false)
	if ok {testing.expectf(t, e == .None, "view_encode: %v", e)}
	return img, ok && e == .None
}

// Like `render_published` but encodes with `encode_target` (which may mismatch) and may
// leave a narrow scissor from "earlier work". Returns the encode error without asserting.
render_raw :: proc(t: ^testing.T, r: ^Rig, target, encode_target: paths.Target, narrow_first: bool) -> (img: Image, enc_err: Error, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, h := target.pixels.x, target.pixels.y
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(h), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := r.renderer.device->newTextureWithDescriptor(td)
	if !testing.expect(t, tex != nil, "texture") {return}
	defer tex->release()

	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(tex)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(MTL.ClearColor{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])})
	cmd := r.renderer.queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {return}
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	if !testing.expect(t, enc != nil, "encoder") {return}
	enc->setViewport(MTL.Viewport{0, 0, f64(w), f64(h), 0, 1})
	if narrow_first {
		enc->setScissorRect(MTL.ScissorRect{x = 5, y = 5, width = 7, height = 7})
	}
	sub, e := view_encode(&r.view, enc, encode_target)
	enc->endEncoding()
	enc_err = e

	stride := align256(4 * w)
	buffer := r.renderer.device->newBufferWithLength(NS.UInteger(stride * h), MTL.ResourceOptions{})
	if !testing.expect(t, buffer != nil, "readback buffer") {return}
	defer buffer->release()
	blit := cmd->blitCommandEncoder()
	if !testing.expect(t, blit != nil, "blit encoder") {return}
	blit->copyFromTexture(tex, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{NS.UInteger(w), NS.UInteger(h), 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * h))
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	if !testing.expectf(t, cmd->status() == .Completed, "command status %v", cmd->status()) {return}
	view_submission_done(&r.view, sub)

	bytes := ([^]byte)(buffer->contents())[:stride * h]
	img = Image {
		w  = w,
		h  = h,
		px = make([]u8, w * h * 4, context.temp_allocator),
	}
	for y in 0 ..< h {
		for x in 0 ..< w {
			o := y * stride + 4 * x
			d := 4 * (y * w + x)
			img.px[d + 0] = bytes[o + 2]
			img.px[d + 1] = bytes[o + 1]
			img.px[d + 2] = bytes[o + 0]
			img.px[d + 3] = bytes[o + 3]
		}
	}
	return img, enc_err, true
}

// ---------------------------------------------------------------------------------------
// Independent compositor oracle (f64, source-over, rounded to a byte after every draw).
// ---------------------------------------------------------------------------------------

Oracle :: struct {
	w, h: int,
	px:   [][4]f64, // straight values in [0, 1]; alpha of the opaque clear stays one
}

oracle_init :: proc(w, h: int) -> Oracle {
	o := Oracle {
		w  = w,
		h  = h,
		px = make([][4]f64, w * h, context.temp_allocator),
	}
	for i in 0 ..< w * h {
		o.px[i] = {f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
		for k in 0 ..< 4 {
			o.px[i][k] = math.round(o.px[i][k] * 255) / 255
		}
	}
	return o
}

oracle_blend :: proc(o: ^Oracle, x, y: int, rgb: [3]f64, a: f64) {
	if x < 0 || y < 0 || x >= o.w || y >= o.h || !(a > 0) {return}
	d := &o.px[y * o.w + x]
	for k in 0 ..< 3 {
		d[k] = math.round((rgb[k] * a + d[k] * (1 - a)) * 255) / 255
	}
	d[3] = math.round((a + d[3] * (1 - a)) * 255) / 255
}

// A quad over the physical pixel box with `metal.edge_to_pixel` style rounding written
// out independently: first pixel whose center is not left of the edge.
oracle_quad :: proc(o: ^Oracle, lx, ly, lw, lh: f64, logical: [2]f64, color: [4]f32, clip: metal.Rect) {
	l := max(lx, clip.x, 0)
	t := max(ly, clip.y, 0)
	r := min(lx + lw, clip.x + clip.width, logical.x)
	b := min(ly + lh, clip.y + clip.height, logical.y)
	if !(l < r) || !(t < b) {return}
	// Same operation order as the production pixel rule so exact ties agree.
	px0 := int(math.ceil(l / logical.x * f64(o.w) - 0.5))
	py0 := int(math.ceil(t / logical.y * f64(o.h) - 0.5))
	px1 := int(math.ceil(r / logical.x * f64(o.w) - 0.5))
	py1 := int(math.ceil(b / logical.y * f64(o.h) - 0.5))
	for y in max(py0, 0) ..< min(py1, o.h) {
		for x in max(px0, 0) ..< min(px1, o.w) {
			oracle_blend(o, x, y, {f64(color[0]), f64(color[1]), f64(color[2])}, f64(color[3]))
		}
	}
}

// An axis-aligned polygon fill by the 4 x 4 lattice at offsets (2i + 1) / 8, in physical
// pixels, clipped by the half-open logical clip.
oracle_rect_fill :: proc(o: ^Oracle, px0, py0, px1, py1: f64, color: [4]f32, logical: [2]f64, clip: metal.Rect) {
	sx := f64(o.w) / logical.x
	sy := f64(o.h) / logical.y
	cx0, cy0 := clip.x * sx, clip.y * sy
	cx1, cy1 := (clip.x + clip.width) * sx, (clip.y + clip.height) * sy
	for y in 0 ..< o.h {
		for x in 0 ..< o.w {
			n := 0
			for j in 0 ..< 4 {
				for i in 0 ..< 4 {
					sxp := f64(x) + f64(2 * i + 1) * 0.125
					syp := f64(y) + f64(2 * j + 1) * 0.125
					if sxp >= px0 && sxp < px1 && syp >= py0 && syp < py1 && sxp >= cx0 && sxp < cx1 && syp >= cy0 && syp < cy1 {
						n += 1
					}
				}
			}
			if n > 0 {
				oracle_blend(o, x, y, {f64(color[0]), f64(color[1]), f64(color[2])}, f64(color[3]) * f64(n) / 16.0)
			}
		}
	}
}

// Compares every pixel. Pixels the oracle leaves exactly at the clear color must match
// exactly; others may differ by `tol` byte levels per channel. Reports the worst pixel.
compare_image :: proc(t: ^testing.T, img: Image, o: Oracle, tol: int, what: string) -> bool {
	worst := 0
	wx, wy, wc := -1, -1, 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			p := o.px[y * o.w + x]
			untouched := true
			clear := CLEAR
			for k in 0 ..< 4 {
				if p[k] != math.round(f64(clear[k]) * 255) / 255 {untouched = false}
			}
			for k in 0 ..< 4 {
				want := int(math.round(p[k] * 255))
				got := int(img.px[4 * (y * img.w + x) + k])
				diff := abs(want - got)
				limit := 0 if untouched else tol
				if diff > limit && diff > worst {
					worst = diff
					wx, wy, wc = x, y, k
				}
			}
		}
	}
	if worst > 0 {
		want := int(math.round(o.px[wy * o.w + wx][wc] * 255))
		got := int(img.px[4 * (wy * img.w + wx) + wc])
		testing.expectf(t, false, "%s: worst pixel (%d,%d) channel %d want %d got %d", what, wx, wy, wc, want, got)
		return false
	}
	return true
}
