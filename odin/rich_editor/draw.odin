#+build darwin
package rich_editor

// The one encode path shared by the window adapter and the offscreen tests:
// begin_frame, prepare, create the encoder, set the pixel viewport, encode_panel and
// endEncoding. The created encoder is ended exactly once on every path. Nothing here commits,
// presents or submits: the parent decides that and owns the command buffer.

import rp "../rich_paint"
import MTL "vendor:darwin/Metal"

BACKGROUND :: MTL.ClearColor{0.97, 0.97, 0.98, 1}

// encode_frame writes one panel into the render pass of `cmd`. On success the returned frame
// handle is still open and pinned: the parent aborts it when the buffer will never execute or
// submits it (rp.submit) once the commit is certain. gen is the damage generation covered.
encode_frame :: proc(
	p: ^Panel,
	painter: ^rp.Painter,
	cmd: ^MTL.CommandBuffer,
	pass: ^MTL.RenderPassDescriptor,
	logical: [2]f64,
	media: rp.Media_Provider,
	clear: MTL.ClearColor = BACKGROUND,
) -> (
	frame: rp.Frame_Handle,
	gen: u64,
	err: Error,
) {
	if p == nil || painter == nil || cmd == nil || pass == nil {
		return {}, 0, .Invalid
	}
	att := pass->colorAttachments()->object(0)
	if att == nil {
		return {}, 0, .GPU
	}
	target := att->texture()
	if target == nil {
		return {}, 0, .GPU
	}
	att->setLoadAction(.Clear)
	att->setStoreAction(.Store)
	att->setClearColor(clear)
	f, berr := rp.begin_frame(painter, cmd, pass, target, logical, true, clear)
	if berr != .None {
		return {}, 0, paint_error(berr)
	}
	gen = p.generation
	handle, perr := prepare(p, painter, f, media)
	if perr != .None {
		_ = rp.abort(painter, f)
		return {}, 0, perr
	}
	enc := cmd->renderCommandEncoderWithDescriptor(pass)
	if enc == nil {
		_ = rp.abort(painter, f)
		return {}, 0, .GPU
	}
	enc->setViewport(MTL.Viewport{0, 0, f64(target->width()), f64(target->height()), 0, 1})
	eerr := rp.encode_panel(painter, handle, enc)
	enc->endEncoding()
	if eerr != .None {
		_ = rp.abort(painter, f) // a poisoned frame can only be aborted
		return {}, 0, paint_error(eerr)
	}
	return f, gen, .None
}
