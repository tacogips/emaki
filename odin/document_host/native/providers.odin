#+build darwin
package document_host_native

// Typed block providers for rich media. The Surface adapts rich_paint's
// boolean media callback to the four concrete element kinds: a typed proc
// may draw (Drawn), decline without drawing (Unsupported), or fail the
// whole frame (Failed). Nil and Unsupported draw a clipped placeholder;
// Failed always poisons the frame through rich_paint.

import host ".."
import gpu "../../../vendor/gekko/gpu"
import rich "../../rich"
import rp "../../rich_paint"

Provider_Result :: enum u8 {
	Unsupported, // no draws were encoded; the placeholder is drawn instead
	Drawn,
	Failed, // poisons the frame even if nothing was encoded
}

// Block_Request is borrowed for one synchronous provider call. The media
// rects are target-space logical points from rich_paint; the encoder must
// not be ended, reset or committed by a provider.
Block_Request :: struct {
	host_lifetime: u64,
	source_epoch:  u64,
	id:            u64,
	marker_from:   uint,
	marker_to:     uint,
	read_only:     bool,
	selected:      bool,
	renderer:      ^gpu.Renderer,
	encoder:       ^gpu.Encoder,
	media:         rp.Media_Request,
	// Live color target of the frame being encoded, borrowed for this call.
	// Nil in synthetic requests.
	target:        ^gpu.Texture,
}

Image_Provider :: #type proc(user: rawptr, request: ^Block_Request, image: rich.Image) -> Provider_Result
Video_Provider :: #type proc(user: rawptr, request: ^Block_Request, video: rich.Video) -> Provider_Result
Canvas_Provider :: #type proc(user: rawptr, request: ^Block_Request, canvas: rich.Canvas) -> Provider_Result
Custom_Provider :: #type proc(user: rawptr, request: ^Block_Request, custom: rich.Custom) -> Provider_Result

// Providers is the set of optional typed callbacks. A nil proc for a kind
// (including a missing canvas handler) falls back to the placeholder.
Providers :: struct {
	user:   rawptr,
	image:  Image_Provider,
	video:  Video_Provider,
	canvas: Canvas_Provider,
	custom: Custom_Provider,
}

PLACEHOLDER_COLOR :: rp.Color{1, 0, 1, 1}
OUTLINE_COLOR :: rp.Color{0, 0, 0, 1}
OUTLINE_WIDTH :: 1.0

provider_action :: enum u8 {
	Placeholder,
	Call_Image,
	Call_Video,
	Call_Canvas,
	Call_Custom,
	Failed,
}

// provider_action_for is the pure dispatch decision for one cloned element.
provider_action_for :: proc(p: Providers, el: rich.Rich_Element) -> provider_action {
	switch _ in el.media {
	case rich.Image:
		return .Call_Image if p.image != nil else .Placeholder
	case rich.Video:
		return .Call_Video if p.video != nil else .Placeholder
	case rich.Canvas:
		return .Call_Canvas if p.canvas != nil else .Placeholder
	case rich.Custom:
		return .Call_Custom if p.custom != nil else .Placeholder
	case:
		return .Failed
	}
}

// emit_block_quad draws one solid quad inside the request clip. A missing
// encoder or renderer is a failure, never a silent skip.
emit_block_quad :: proc(request: ^Block_Request, bounds: gpu.Rect, color: rp.Color) -> bool {
	if request == nil || request.renderer == nil || request.encoder == nil {
		return false
	}
	if bounds.width <= 0 || bounds.height <= 0 {
		return true
	}
	quad := gpu.Quad{bounds = bounds, clip = request.media.clip, rgba = color}
	gpu.emit_quads(request.renderer, request.encoder, request.media.logical, request.media.pixels, []gpu.Quad{quad}, nil)
	return true
}

emit_placeholder :: proc(request: ^Block_Request) -> bool {
	return emit_block_quad(request, request.media.clip, PLACEHOLDER_COLOR)
}

// emit_selected_outline draws a one-point border inside the clip after the
// provider (or placeholder) has painted.
emit_selected_outline :: proc(request: ^Block_Request) -> bool {
	if !request.selected {
		return true
	}
	clip := request.media.clip
	if clip.width < 2 * OUTLINE_WIDTH || clip.height < 2 * OUTLINE_WIDTH {
		return emit_block_quad(request, clip, OUTLINE_COLOR)
	}
	edges := []gpu.Rect {
		{clip.x, clip.y, clip.width, OUTLINE_WIDTH},
		{clip.x, clip.y + clip.height - OUTLINE_WIDTH, clip.width, OUTLINE_WIDTH},
		{clip.x, clip.y, OUTLINE_WIDTH, clip.height},
		{clip.x + clip.width - OUTLINE_WIDTH, clip.y, OUTLINE_WIDTH, clip.height},
	}
	for e in edges {
		if !emit_block_quad(request, e, OUTLINE_COLOR) {
			return false
		}
	}
	return true
}

// media_context is Surface-owned adapter state; it must outlive encode.
media_context :: struct {
	surface:  ^Surface,
	renderer: ^gpu.Renderer,
	// The rich_paint draw being dispatched, set only for one synchronous
	// provider call. A resource owner copies it to call a rich_paint provider
	// with its own resource id. It never outlives that call.
	draw:     ^rp.Media_Draw,
}

media_provider :: proc(ctx: ^media_context) -> rp.Media_Provider {
	return {ctx, surface_media_draw}
}

// surface_media_draw is the rich_paint Media_Proc. Returning false poisons
// the frame: the caller must abort it and never submit.
surface_media_draw :: proc(user: rawptr, enc: ^gpu.Encoder, media: ^rp.Media_Draw) -> bool {
	ctx := (^media_context)(user)
	if ctx == nil || ctx.surface == nil || media == nil {
		return false
	}
	s := ctx.surface
	s.provider_calls += 1
	outer_draw := ctx.draw
	ctx.draw = media
	defer ctx.draw = outer_draw
	snap, snap_ok := host.snapshot(s.host)
	if !snap_ok || snap.source_epoch != s.prepared_epoch {
		return false // stale publication: fail closed
	}
	if s.preview.draw != nil {return s.preview.draw(s.preview.user,enc,media)}
	elements, els_ok := host.rich_elements(s.host)
	found := false
	el: rich.Rich_Element
	for item in elements {
		if item.id == media.id {
			el, found = item, true
			break
		}
	}
	if !els_ok || !found {
		s.provider_fallbacks += 1
		// Unknown or missing content still gets a visible placeholder.
		request := Block_Request{
			host_lifetime = host.lifetime(s.host),
			source_epoch  = snap.source_epoch,
			id            = media.id,
			read_only     = true,
			renderer      = media.renderer if media.renderer != nil else ctx.renderer,
			encoder       = enc,
			media         = media.request,
			target        = media.target,
		}
		return emit_placeholder(&request)
	}
	sel, sel_ok := host.selection_bytes(s.host)
	selected := false
	if sel_ok {
		lo, hi := min(sel.anchor, sel.head), max(sel.anchor, sel.head)
		selected = lo < el.pos + 3 && el.pos < hi
	}
	request := Block_Request{
		host_lifetime = host.lifetime(s.host),
		source_epoch  = snap.source_epoch,
		id            = el.id,
		marker_from   = el.pos,
		marker_to     = el.pos + 3,
		read_only     = true,
		selected      = selected,
		renderer      = media.renderer if media.renderer != nil else ctx.renderer,
		encoder       = enc,
		media         = media.request,
		target        = media.target,
	}
	result: Provider_Result
	switch provider_action_for(s.providers, el) {
	case .Placeholder:
		result = .Unsupported
	case .Call_Image:
		result = s.providers.image(s.providers.user, &request, el.media.(rich.Image))
	case .Call_Video:
		result = s.providers.video(s.providers.user, &request, el.media.(rich.Video))
	case .Call_Canvas:
		result = s.providers.canvas(s.providers.user, &request, el.media.(rich.Canvas))
	case .Call_Custom:
		result = s.providers.custom(s.providers.user, &request, el.media.(rich.Custom))
	case .Failed:
		return false
	}
	switch result {
	case .Drawn:
		return emit_selected_outline(&request)
	case .Unsupported:
		s.provider_fallbacks += 1
		return emit_placeholder(&request) && emit_selected_outline(&request)
	case .Failed:
		return false
	}
	return false
}
