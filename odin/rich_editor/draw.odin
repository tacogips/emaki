#+build darwin
package rich_editor

// The one encode path shared by the window adapter and the offscreen tests:
// begin_frame, prepare, create the encoder, set the pixel viewport, encode_panel and
// endEncoding. The created encoder is ended exactly once on every path. Nothing here commits,
// presents or submits: the parent decides that and owns the command buffer.

import gm "../../vendor/gekko/gpu"
import rp "../rich_paint"
import rc "../rich_commands"
import rich "../rich"

@(private)
Media_Encode :: struct {
	active: bool,
	generation: u64,
	fallback: rp.Media_Provider,
}

@(private)
ordered_media :: proc(user: rawptr, enc: ^gm.Encoder, req: ^rp.Media_Draw) -> bool {
	p := (^Panel)(user)
	scope := p.media_encode
	if !scope.active || p.busy == 0 || scope.generation != p.generation {return false}
	for el in rc.elements(owner(p)) {
		if el.id != req.id {continue}
		if video, is_video := el.media.(rich.Video); is_video && p.media_attached && p.media_observer.draw_video != nil {
			o := p.media_observer
			if !o.draw_video(o.user, req.renderer, enc, &req.request, p.layout_gen) {return false}
			b := p.blocks
			if b != nil && b.config.video_failed != nil && b.config.video_failed(b.config.video_user, el.id) {
				return draw_prefixed(b, "Video unavailable: ", file_name(video.src), enc, req)
			}
			return true
		}
		if claimed, ok := blocks_draw(p, el, enc, req); claimed {return ok}
		return scope.fallback.draw == nil || scope.fallback.draw(scope.fallback.user, enc, req)
	}
	return false
}

BACKGROUND :: gm.Clear_Color{0.97, 0.97, 0.98, 1}

// encode_frame writes one panel into the render pass of `cmd`. On success the returned frame
// handle is still open and pinned: the parent aborts it when the buffer will never execute or
// submits it (rp.submit) once the commit is certain. gen is the damage generation covered.
encode_frame :: proc(
	p: ^Panel,
	painter: ^rp.Painter,
	cmd: ^gm.Command,
	pass: ^gm.Pass,
	logical: [2]f64,
	media: rp.Media_Provider,
	clear: gm.Clear_Color = BACKGROUND,
	debt: ^bool = nil,
) -> (
	frame: rp.Frame_Handle,
	gen: u64,
	err: Error,
) {
	if p == nil || painter == nil || cmd == nil || pass == nil {
		return {}, 0, .Invalid
	}
	if !p.ready {return {}, 0, .Closed}
	if p.busy != 0 {return {}, 0, .Busy}
	p.busy += 1
	defer p.busy -= 1
	provider := media
	if p.blocks != nil || p.media_attached && p.media_observer.draw_video != nil {
		p.media_encode = {active = true, generation = p.generation, fallback = media}
		provider = {user = p, draw = ordered_media}
	}
	defer p.media_encode = {}
	target := gm.color_target(pass)
	if target == nil {return {}, 0, .GPU}
	f, berr := rp.begin_frame(painter, cmd, pass, target, logical, true, clear)
	if berr != .None {
		return {}, 0, paint_error(berr)
	}
	handle, perr := prepare_locked(p, painter, f, provider)
	if perr != .None {
		if rp.abort(painter, f) != .None && debt != nil {debt^ = true; return f,0,.GPU}
		return {}, 0, perr
	}
	// Preparation can clamp scrolling and advance the visual generation.
	// The ordered provider and returned damage must describe the layout that
	// will actually be encoded, not the state before preparation.
	gen = p.generation
	if p.media_encode.active {p.media_encode.generation = gen}
	pixels := gm.target_size(target)
	enc := gm.begin_clear(painter.renderer, cmd, pass, pixels, clear)
	if enc == nil {
		if rp.abort(painter, f) != .None && debt != nil {debt^ = true; return f,0,.GPU}
		return {}, 0, .GPU
	}
	gm.restore_full(enc, pixels)
	eerr := rp.encode_panel(painter, handle, enc)
	gm.end_overlay(enc)
	if eerr != .None {
		if rp.abort(painter, f) != .None { // a poisoned frame can only be aborted
			blocks_pin(p, f) // unresolved debt keeps its drawings
			if debt != nil {debt^ = true; return f,0,.GPU}
		} else {
			blocks_discard(p)
		}
		return {}, 0, paint_error(eerr)
	}
	blocks_pin(p, f)
	return f, gen, .None
}
