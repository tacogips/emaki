#+build darwin
package pdf_cache

// Offscreen macOS Metal gate for the RGBA8 upload path. A missing Metal device leaves the
// gate UNVERIFIED (the test fails and returns); it never silently passes as verified.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import page "../page"

// Samples the cached texture at texel centers into the target: no filtering, no blending, no
// channel swizzle. The target is RGBA8Unorm so readback bytes equal the uploaded bytes.
SHADER_SOURCE :: `
#include <metal_stdlib>
using namespace metal;
struct VOut { float4 pos [[position]]; };
vertex VOut v_main(uint vid [[vertex_id]]) {
	float2 p = float2(float((vid << 1) & 2), float(vid & 2));
	VOut o;
	o.pos = float4(p * 2.0 - 1.0, 0.0, 1.0);
	return o;
}
fragment float4 f_main(VOut in [[stage_in]], texture2d<float> tex [[texture(0)]]) {
	constexpr sampler s(filter::nearest, coord::pixel, address::clamp_to_edge);
	return tex.sample(s, in.pos.xy);
}
`

FIX_W :: 5
FIX_H :: 3

// Asymmetric: odd width, several rows, red unequal to blue, alpha neither 0 nor 255 nor equal.
fixture_pixel :: proc(x, y: int) -> [4]u8 {
	return {u8(20 + x * 37 + y * 3), u8(100 + x * 5 + y * 40), u8(240 - x * 31 - y * 11), u8(255 - (x + y * FIX_W) * 14)}
}

Fixture :: struct {
	renders: int,
}

fixture_id :: proc(state: rawptr) -> u64 {
	return 9
}

fixture_count :: proc(state: rawptr) -> u32 {
	return 4
}

fixture_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	if pg == 2 {
		// Very wide and one row tall: a texture beyond the device limit that stays small.
		return page.Page_Meta{width = 20000, height = 1, kind = page.source_kind_pdf()}, true
	}
	return page.Page_Meta{width = FIX_W, height = FIX_H, kind = page.source_kind_pdf()}, true
}

fixture_render :: proc(state: rawptr, pg, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	f := (^Fixture)(state)
	intrinsics.atomic_add(&f.renders, 1)
	bm, res := page.bitmap_init(width_px, height_px, allocator)
	if res != .None {
		return {}, {}, res
	}
	for y in 0 ..< int(height_px) {
		for x in 0 ..< int(width_px) {
			px: [4]u8
			if pg == 0 {
				px = fixture_pixel(x, y)
			} else {
				px = {0xAA, 0x55, 0x11, 0xFF}
			}
			o := (y * int(width_px) + x) * 4
			copy(bm.pixels[o:o + 4], px[:])
		}
	}
	return bm, {}, .None
}

fixture_table := page.Page_Source_Table {
	source_id     = fixture_id,
	page_count    = fixture_count,
	page_meta     = fixture_meta,
	text_layer    = fake_text,
	image_regions = fake_regions,
	render        = fixture_render,
}

@(private = "file")
ns_text :: proc(e: ^NS.Error) -> string {
	if e == nil {
		return "unknown error"
	}
	return e->localizedDescription()->odinString()
}

@(private = "file")
make_pipeline :: proc(t: ^testing.T, device: ^MTL.Device) -> ^MTL.RenderPipelineState {
	src := NS.String.alloc()->initWithOdinString(SHADER_SOURCE)
	library, lib_err := device->newLibraryWithSource(src, nil)
	src->release()
	if !testing.expectf(t, library != nil, "shader library: %s", ns_text(lib_err)) {
		return nil
	}
	vfn := library->newFunctionWithName(NS.AT("v_main"))
	ffn := library->newFunctionWithName(NS.AT("f_main"))
	library->release()
	if !testing.expect(t, vfn != nil && ffn != nil, "shader functions") {
		return nil
	}
	desc := MTL.RenderPipelineDescriptor.alloc()->init()
	desc->setVertexFunction(vfn)
	desc->setFragmentFunction(ffn)
	desc->setRasterSampleCount(1)
	desc->colorAttachments()->object(0)->setPixelFormat(.RGBA8Unorm)
	perr: ^NS.Error
	pipeline := device->newRenderPipelineStateWithDescriptor_error(desc, &perr)
	desc->release()
	vfn->release()
	ffn->release()
	testing.expectf(t, pipeline != nil, "pipeline: %s", ns_text(perr))
	return pipeline
}

// Encode one frame that samples `source` into `target` and blits the target to `buffer` with
// 256-byte-aligned rows. The command buffer is returned uncommitted.
@(private = "file")
encode_frame :: proc(t: ^testing.T, queue: ^MTL.CommandQueue, pipeline: ^MTL.RenderPipelineState, source, target: ^MTL.Texture, buffer: ^MTL.Buffer) -> ^MTL.CommandBuffer {
	cmd := queue->commandBuffer()
	if !testing.expect(t, cmd != nil, "command buffer") {
		return nil
	}
	rpd := MTL.RenderPassDescriptor.renderPassDescriptor()
	att := rpd->colorAttachments()->object(0)
	att->setTexture(target)
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(MTL.ClearColor{0, 0, 0, 0})
	enc := cmd->renderCommandEncoderWithDescriptor(rpd)
	enc->setRenderPipelineState(pipeline)
	enc->setFragmentTexture(source, 0)
	enc->drawPrimitives(.Triangle, 0, 3)
	enc->endEncoding()
	blit := cmd->blitCommandEncoder()
	stride := 256
	blit->copyFromTexture(target, 0, 0, MTL.Origin{0, 0, 0}, MTL.Size{FIX_W, FIX_H, 1}, buffer, 0, NS.UInteger(stride), NS.UInteger(stride * FIX_H))
	blit->endEncoding()
	return cmd
}

@(private = "file")
make_target :: proc(device: ^MTL.Device) -> ^MTL.Texture {
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(.RGBA8Unorm, FIX_W, FIX_H, false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	return device->newTextureWithDescriptor(td)
}

@(private = "file")
check_readback :: proc(t: ^testing.T, buffer: ^MTL.Buffer, which: string) {
	bytes := ([^]u8)(buffer->contents())[:256 * FIX_H]
	for y in 0 ..< FIX_H {
		for x in 0 ..< FIX_W {
			want := fixture_pixel(x, y)
			for ch in 0 ..< 4 {
				got := bytes[y * 256 + x * 4 + ch]
				if got != want[ch] {
					testing.expectf(t, false, "%s: texel (%d,%d) channel %d: got %d want %d", which, x, y, ch, got, want[ch])
					return
				}
			}
		}
	}
}

@(test)
test_metal_rgba_texture_survives_eviction_and_shutdown_before_commit :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	device := MTL.CreateSystemDefaultDevice()
	if device == nil {
		testing.expect(t, false, "UNVERIFIED: no Metal device; the device gate did not run")
		return
	}
	defer device->release()
	queue := device->newCommandQueue()
	if !testing.expect(t, queue != nil, "command queue") {
		return
	}
	defer queue->release()
	pipeline := make_pipeline(t, device)
	if pipeline == nil {
		return
	}
	defer pipeline->release()
	target1 := make_target(device)
	target2 := make_target(device)
	buffer1 := device->newBufferWithLength(256 * FIX_H, MTL.ResourceOptions{})
	buffer2 := device->newBufferWithLength(256 * FIX_H, MTL.ResourceOptions{})
	if !testing.expect(t, target1 != nil && target2 != nil && buffer1 != nil && buffer2 != nil, "target and readback allocation") {
		return
	}
	defer target1->release()
	defer target2->release()
	defer buffer1->release()
	defer buffer2->release()

	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	fix: Fixture
	source := page.Page_Source {
		state = &fix,
		table = &fixture_table,
	}
	c: Page_Bitmap_Cache
	testing.expect_value(t, cache_init(&c, small_config(), device, a), page.Resource_Error.None)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, source)
	key := Cache_Key {
		source_id = 9,
		page      = 0,
		lod       = .Page,
		width_px  = FIX_W,
	}
	cache_request(&c, id, []Cache_Key{key})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	look: Lookup
	lease1, lease2, lease3: Image_Lease
	look, lease1, _ = cache_get(&c, key)
	testing.expect_value(t, look, Lookup.Ready)
	tex := image_texture(lease1)
	if !testing.expect(t, tex != nil, "metal lease carries a texture") {
		return
	}
	testing.expect(t, image_pixels(lease1) == nil, "no second CPU copy")
	testing.expect_value(t, tex->pixelFormat(), MTL.PixelFormat.RGBA8Unorm)
	testing.expect_value(t, int(tex->width()), FIX_W)
	testing.expect_value(t, int(tex->height()), FIX_H)
	cache_mark_painted(&c, key)

	cmd1 := encode_frame(t, queue, pipeline, tex, target1, buffer1)
	look, lease2, _ = cache_get(&c, key)
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect(t, image_texture(lease2) == tex, "a hit reuses the texture")
	testing.expect_value(t, cache_uploads(&c), 1)
	testing.expect_value(t, intrinsics.atomic_load(&fix.renders), 1)
	cmd2 := encode_frame(t, queue, pipeline, image_texture(lease2), target2, buffer2)
	if cmd1 == nil || cmd2 == nil {
		return
	}

	// Release every owner before either frame is committed.
	image_release(&lease1)
	image_release(&lease2)
	cache_release_consumer(&c, id)
	rec: Recorder
	defer delete(rec.events)
	flush_into(&c, &rec)
	testing.expect_value(t, len(rec.events), 1)
	testing.expect_value(t, rec.events[0].reason, Evict_Reason.Source_Released)
	testing.expect_value(t, cache_payloads(&c), 0)

	// Replace the evicted image: the new texture must not alias the one still being encoded.
	id2, _ := cache_register(&c, source)
	other := Cache_Key {
		source_id = 9,
		page      = 1,
		lod       = .Page,
		width_px  = FIX_W,
	}
	cache_request(&c, id2, []Cache_Key{other})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.None)
	look, lease3, _ = cache_get(&c, other)
	testing.expect_value(t, look, Lookup.Ready)
	testing.expect(t, image_texture(lease3) != tex, "evicted texture is not recycled")
	image_release(&lease3)
	cache_shutdown(&c) // before commit; the command buffers keep the first texture alive

	cmd1->commit()
	cmd2->commit()
	cmd1->waitUntilCompleted()
	cmd2->waitUntilCompleted()
	testing.expect_value(t, cmd1->status(), MTL.CommandBufferStatus.Completed)
	testing.expect_value(t, cmd2->status(), MTL.CommandBufferStatus.Completed)
	check_readback(t, buffer1, "frame 1")
	check_readback(t, buffer2, "frame 2")
}

@(test)
test_metal_upload_failure_is_deferred_without_leaks :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	device := MTL.CreateSystemDefaultDevice()
	if device == nil {
		testing.expect(t, false, "UNVERIFIED: no Metal device; the device failure gate did not run")
		return
	}
	defer device->release()
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	fix: Fixture
	source := page.Page_Source {
		state = &fix,
		table = &fixture_table,
	}
	c: Page_Bitmap_Cache
	testing.expect_value(t, cache_init(&c, small_config(), device, a), page.Resource_Error.None)
	defer cache_shutdown(&c)
	id, _ := cache_register(&c, source)

	// Injected device allocation failure.
	c.fail_upload_at = 1
	k1 := Cache_Key {
		source_id = 9,
		page      = 0,
		lod       = .Page,
		width_px  = FIX_W,
	}
	cache_request(&c, id, []Cache_Key{k1})
	testing.expect_value(t, settle(t, &c), page.Resource_Error.Out_Of_Memory)
	testing.expect_value(t, inspect(&c.core, k1).lookup, Lookup.Deferred)
	testing.expect_value(t, cache_uploads(&c), 0)

	// A texture beyond the device limit fails the real allocation path.
	k2 := Cache_Key {
		source_id = 9,
		page      = 2,
		lod       = .Thumbnail,
		width_px  = MAX_TEXTURE_DIM + 1,
	}
	cache_request(&c, id, []Cache_Key{k2})
	settle(t, &c)
	testing.expect_value(t, inspect(&c.core, k2).lookup, Lookup.Deferred)
	testing.expect_value(t, cache_payloads(&c), 0)
	testing.expect_value(t, live_bytes(&c.core), u64(0))
}
