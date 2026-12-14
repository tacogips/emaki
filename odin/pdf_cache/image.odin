#+build darwin
// image.odin: owned immutable page images and the Metal RGBA8 upload.
//
// A Ready lookup hands out an Image_Lease: one reference to a heap Image that is independent of
// the cache. The cache holds its own reference while the image is resident or a pending drop;
// every get acquires another one and every lease is released exactly once. The allocator that
// created the image must outlive all leases.
//
// Headless images own the packed RGBA bitmap that the page source produced (moved, never
// copied) and expose it read-only. Metal images own one RGBA8Unorm shader-readable texture,
// filled by a single replaceRegion at stride 4 * width, and keep no CPU copy: the bitmap is
// destroyed right after the synchronous upload. No channel swap and no per-pixel loop exist:
// the shader samples the source channel order directly.
package pdf_cache

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import page "../page"

// Largest 2D texture edge supported by every macOS Metal GPU family.
MAX_TEXTURE_DIM :: 16384

Image :: struct {
	allocator:  runtime.Allocator,
	refs:       int, // atomic
	generation: u64,
	bytes:      u64,
	width:      u32,
	height:     u32,
	texture:    ^MTL.Texture, // Metal mode, owned (+1)
	bitmap:     page.Rgba_Bitmap, // headless mode, owned
}

// Zero lease is empty. Copying a lease does not acquire a reference: release exactly one copy.
Image_Lease :: struct {
	image: ^Image,
}

// Borrowed texture, nil for headless images and empty leases. A command buffer that retains
// its resources keeps the texture alive through completion even after the lease is released.
image_texture :: proc(image: Image_Lease) -> ^MTL.Texture {
	if image.image == nil {
		return nil
	}
	return image.image.texture
}

// Read-only borrowed pixels of a headless image (RGBA, row-major, no padding); nil in Metal
// mode.
image_pixels :: proc(image: Image_Lease) -> []u8 {
	if image.image == nil {
		return nil
	}
	return image.image.bitmap.pixels
}

image_size :: proc(image: Image_Lease) -> (width, height: u32) {
	if image.image == nil {
		return 0, 0
	}
	return image.image.width, image.image.height
}

image_generation :: proc(image: Image_Lease) -> u64 {
	if image.image == nil {
		return 0
	}
	return image.image.generation
}

image_bytes :: proc(image: Image_Lease) -> u64 {
	if image.image == nil {
		return 0
	}
	return image.image.bytes
}

// Identity comparison of the underlying images.
image_same :: proc(a, b: Image_Lease) -> bool {
	return a.image != nil && a.image == b.image
}

// Release one reference and clear the lease. The last reference frees the texture or bitmap.
image_release :: proc(image: ^Image_Lease) {
	img := image.image
	image^ = {}
	if img == nil {
		return
	}
	if intrinsics.atomic_sub_explicit(&img.refs, 1, .Acq_Rel) == 1 {
		image_free(img)
	}
}

@(private)
image_acquire :: proc(img: ^Image) -> Image_Lease {
	intrinsics.atomic_add_explicit(&img.refs, 1, .Relaxed)
	return Image_Lease{image = img}
}

@(private)
image_free :: proc(img: ^Image) {
	if img.texture != nil {
		img.texture->release()
		img.texture = nil
	}
	if img.bitmap.pixels != nil {
		page.bitmap_destroy(&img.bitmap)
	}
	allocator := img.allocator
	free(img, allocator)
}

// Allocate and fill a shader-readable RGBA8Unorm texture. Unified-memory devices use shared
// storage, others managed storage; both accept a single CPU replaceRegion. Returns +1 or nil.
@(private)
upload_texture :: proc(device: ^MTL.Device, width, height: u32, pixels: []u8) -> ^MTL.Texture {
	if width == 0 || height == 0 || width > MAX_TEXTURE_DIM || height > MAX_TEXTURE_DIM {
		return nil
	}
	if u64(len(pixels)) != u64(width) * u64(height) * 4 {
		return nil
	}
	NS.scoped_autoreleasepool()
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(.RGBA8Unorm, NS.UInteger(width), NS.UInteger(height), false)
	if td == nil {
		return nil
	}
	td->setUsage({.ShaderRead})
	mode := MTL.StorageMode.Managed
	if bool(device->hasUnifiedMemory()) {
		mode = .Shared
	}
	td->setStorageMode(mode)
	tex := device->newTextureWithDescriptor(td)
	if tex == nil {
		return nil
	}
	region := MTL.Region {
		origin = {0, 0, 0},
		size   = {NS.UInteger(width), NS.UInteger(height), 1},
	}
	tex->replaceRegion_mipmapLevel_withBytes_bytesPerRow(region, 0, raw_data(pixels), NS.UInteger(width) * 4)
	return tex
}

// Build an image from a rendered bitmap, consuming it on every path (the bitmap is cleared).
// With a device the pixels are uploaded once and released at once; otherwise the bitmap is
// moved into the image. The returned image carries the creator's reference.
@(private)
image_create :: proc(c: ^Page_Bitmap_Cache, bm: ^page.Rgba_Bitmap, generation: u64) -> (img: ^Image, res: page.Resource_Error) {
	bytes := u64(len(bm.pixels))
	node, e := new(Image, c.allocator)
	if e != .None {
		page.bitmap_destroy(bm)
		return nil, page.resource_from_alloc(e)
	}
	node.allocator = c.allocator
	node.refs = 1
	node.generation = generation
	node.bytes = bytes
	node.width = bm.width
	node.height = bm.height
	if c.device == nil {
		node.bitmap = bm^
		bm^ = {}
		return node, .None
	}
	tex := upload_texture(c.device, bm.width, bm.height, bm.pixels)
	page.bitmap_destroy(bm)
	if tex == nil {
		free(node, c.allocator)
		return nil, .Out_Of_Memory
	}
	node.texture = tex
	c.uploads += 1
	return node, .None
}
