package main

import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import metal "../../vendor/gekko/metal"
import text "../../vendor/gekko/text"
import re "../../odin/rich_editor"
import rp "../../odin/rich_paint"

// Render the production panel, including IME, and keep the full drawable.
// The parent owns submission and reads pixels only after the GPU finishes.
render :: proc(p: ^re.Panel, scale: int) -> []u32 {
	r: metal.Renderer
	assert(metal.renderer_init(&r) == "")
	defer metal.renderer_destroy(&r)
	t: text.Painter
	assert(text.painter_init(&t,&r) == .None)
	defer text.painter_destroy(&t)
	paint: rp.Painter
	assert(rp.painter_init(&paint,&r,&t,context.allocator,rp.DEFAULT_LIMITS) == .None)
	defer assert(rp.painter_destroy(&paint) == .None)
	w, h := NS.UInteger(600*scale), NS.UInteger(400*scale)
	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(metal.PIXEL_FORMAT,w,h,false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	target := r.device->newTextureWithDescriptor(td)
	assert(target != nil)
	defer target->release()
	pass := MTL.RenderPassDescriptor.renderPassDescriptor()
	pass->colorAttachments()->object(0)->setTexture(target)
	cmd := r.queue->commandBuffer()
	frame, _, err := re.encode_frame(p,&paint,cmd,pass,{600,400},{})
	assert(err == .None)
	token, se := rp.submit(&paint,frame)
	assert(se == .None)
	stride := (w*4 + 255) / 256 * 256
	buf := r.device->newBufferWithLength(stride*h, MTL.ResourceOptions{})
	assert(buf != nil)
	defer buf->release()
	blit := cmd->blitCommandEncoder()
	blit->copyFromTexture(target,0,0,MTL.Origin{},MTL.Size{w,h,1},buf,0,stride,stride*h)
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	assert(cmd->status() == .Completed)
	assert(rp.complete(&paint, token) == .None)
	out := make([]u32, int(w*h))
	src := ([^]u32)(buf->contents())
	for y in 0..<int(h) {
		copy(out[y*int(w):][:int(w)],src[y*int(stride/4):][:int(w)])
	}
	return out
}

compare_shift :: proc(first, second: []u32, scale: int) {
	width := 600*scale
	ink := 0
	for pixel, i in first {
		x, y := i%width, i/width
		if pixel != first[0] {
			assert(x >= 31*scale && x < 451*scale && y >= 47*scale && y < 277*scale)
			ink += 1
		}
		want := first[0]
		if x >= 40*scale && y >= 20*scale {want = first[i-(20*width+40)*scale]}
		assert(second[i] == want)
	}
	assert(ink > 50*scale*scale)
}
