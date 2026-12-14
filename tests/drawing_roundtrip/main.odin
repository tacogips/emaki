#+build darwin
package main

import "core:fmt"
import "core:slice"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"
import d "../../odin/drawing"
import g "../../odin/drawing_input"
import v "../../odin/drawing_view"
import c "../../odin/rich_codec"
import m "../../vendor/gekko/metal"
import p "../../vendor/gekko/paths"
import t "../../vendor/gekko/text"

render :: proc(painters: v.Painters, doc: ^d.Canvas_Doc, scale: int, preview: ^g.Preview = nil) -> []u8 {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w, h := 256*scale, 128*scale
	target := p.Target{{256,128},{w,h}}
	frame: v.Frame
	input := v.Prepare_Input{doc, preview, doc.camera, {8,8,240,112}, {8,8,240,112}, target}
	err := v.frame_prepare(&frame, painters, input)
	if err != .None {fmt.eprintfln("frame_prepare %v",err)}
	assert(err == .None)
	defer {assert(v.frame_destroy(&frame) == .None)}

	td := MTL.TextureDescriptor.texture2DDescriptorWithPixelFormat(m.PIXEL_FORMAT, NS.UInteger(w), NS.UInteger(h), false)
	td->setUsage({.RenderTarget})
	td->setStorageMode(.Private)
	tex := painters.renderer.device->newTextureWithDescriptor(td)
	assert(tex != nil)
	defer tex->release()
	pass := MTL.RenderPassDescriptor.renderPassDescriptor()
	color := pass->colorAttachments()->object(0)
	color->setTexture(tex)
	color->setLoadAction(.Clear)
	color->setStoreAction(.Store)
	color->setClearColor(MTL.ClearColor{0,0,0,1})
	cmd := painters.renderer.queue->commandBuffer()
	assert(cmd != nil)
	enc := cmd->renderCommandEncoderWithDescriptor(pass)
	assert(enc != nil)
	enc->setViewport(MTL.Viewport{0,0,f64(w),f64(h),0,1})
	sub, status := v.frame_encode(&frame, enc, tex, target)
	enc->endEncoding()
	assert(status == .None)
	assert(v.frame_destroy(&frame) == .Busy)
	size := w*h*4
	buf := painters.renderer.device->newBufferWithLength(NS.UInteger(size), MTL.ResourceOptions{})
	assert(buf != nil)
	defer buf->release()
	blit := cmd->blitCommandEncoder()
	assert(blit != nil)
	blit->copyFromTexture(tex, 0, 0, MTL.Origin{}, MTL.Size{NS.UInteger(w),NS.UInteger(h),1}, buf, 0, NS.UInteger(w*4), NS.UInteger(size))
	blit->endEncoding()
	cmd->commit()
	cmd->waitUntilCompleted()
	assert(cmd->status() == .Completed)
	assert(v.frame_done(sub) == .None)
	assert(v.frame_done(sub) == .Stale)
	bytes := ([^]u8)(buf->contents())[:size]
	for y in 0 ..< h {
		for x in 0 ..< w {
			if x < 8*scale || x >= w-8*scale || y < 8*scale || y >= h-8*scale {
				at := 4*(w*y+x)
				assert(bytes[at] == 0 && bytes[at+1] == 0 && bytes[at+2] == 0 && bytes[at+3] == 255)
			}
		}
	}
	return slice.clone(bytes)
}

check :: proc(painters: v.Painters, scale: int) {
	docs: [1]d.Canvas_Doc
	doc := &docs[0]
	assert(d.canvas_init(doc, 87, "作図") == .None)
	defer d.canvas_destroy(doc)
	bg := render(painters, doc, scale)
	defer delete(bg)
	_, err := d.add_shape(doc, d.Text{origin={12,8}, w=188, h=34, label="日本語の描画"}, {})
	assert(err == .None)
	base := render(painters, doc, scale)
	defer delete(base)
	assert(!slice.equal(bg,base))
	ctrl: g.Controller
	assert(g.init(&ctrl, doc, true) == .None)
	defer g.destroy(&ctrl)
	assert(g.dispatch(&ctrl, g.Set_Bounds{{true, {{8,8},{240,112}}}}).err == .None)
	assert(g.dispatch(&ctrl, g.Set_Tool{.Rect}).err == .None)
	assert(g.dispatch(&ctrl, g.Down{.Left,{26,52}}).err == .None)
	token := g.state(&ctrl).left
	assert(g.dispatch(&ctrl, g.Move{token,{208,102}}).err == .None)
	pv, ok := g.preview(&ctrl)
	assert(ok)
	preview := render(painters, doc, scale, &pv)
	defer delete(preview)
	assert(!slice.equal(base,preview))
	assert(.Changed in g.dispatch(&ctrl, g.Up{.Left,token,{208,102}}).events)
	final := render(painters, doc, scale)
	defer delete(final)
	assert(!slice.equal(preview,final))
	assert(.Changed in g.dispatch(&ctrl, g.Toolbar{.Undo}).events)
	undo := render(painters, doc, scale)
	defer delete(undo)
	assert(slice.equal(base,undo))
	assert(.Changed in g.dispatch(&ctrl, g.Toolbar{.Redo}).events)
	encoded: c.Encoded
	defer c.encoded_destroy(&encoded)
	assert(c.encode(&encoded, {doc_format="rich", text="本文", canvases=docs[:]}).code == .None)
	reopened: c.Doc_Envelope
	defer c.destroy(&reopened)
	assert(c.decode(&reopened, c.json(&encoded)).code == .None)
	loaded := c.view(&reopened)
	assert(len(loaded.canvases) == 1)
	after := render(painters, &loaded.canvases[0], scale)
	defer delete(after)
	assert(slice.equal(final,after))
	fmt.printfln("%dx: %d BGRA bytes matched through edit, undo, redo, save and reopen", scale, len(final))
}

main :: proc() {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	r: m.Renderer
	pp: p.Painter
	tp: t.Painter
	assert(m.renderer_init(&r) == "")
	defer m.renderer_destroy(&r)
	assert(p.painter_init(&pp,&r) == .None)
	defer p.painter_destroy(&pp)
	assert(t.painter_init(&tp,&r) == .None)
	defer t.painter_destroy(&tp)
	for scale in 1 ..= 2 {check({&r,&pp,&tp}, scale)}
}
