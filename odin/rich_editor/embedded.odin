#+build darwin
package rich_editor

import rp "../rich_paint"
import gm "../../vendor/gekko/gpu"

// Prepares and encodes into the caller's open frame and encoder, with blocks and observer.
// On every result the caller completes or aborts the frame, then calls retire_block_frame.
encode_embedded :: proc(
	p: ^Panel,
	painter: ^rp.Painter,
	frame: rp.Frame_Handle,
	enc: ^gm.Encoder,
	media: rp.Media_Provider,
) -> (
	gen: u64,
	err: Error,
) {
	if p == nil || !p.ready {return 0, .Closed}
	if painter == nil || enc == nil {return 0, .Invalid}
	if p.busy != 0 {return 0, .Busy}
	p.busy += 1
	defer p.busy -= 1
	provider := media
	if p.blocks != nil || p.media_attached && p.media_observer.draw_video != nil {
		p.media_encode = {active = true, generation = p.generation, fallback = media}
		provider = {user = p, draw = ordered_media}
	}
	defer p.media_encode = {}
	handle, perr := prepare_locked(p, painter, frame, provider)
	if perr != .None {
		blocks_pin(p, frame)
		return 0, perr
	}
	// Preparation can clamp scrolling and advance the visual generation.
	gen = p.generation
	if p.media_encode.active {p.media_encode.generation = gen}
	eerr := rp.encode_panel(painter, handle, enc)
	blocks_pin(p, frame)
	if eerr != .None {return 0, paint_error(eerr)}
	return gen, .None
}
