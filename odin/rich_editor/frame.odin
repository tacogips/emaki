#+build darwin
package rich_editor

// Paint preparation and damage acknowledgement. The parent owns the renderer, the Gekko text
// painter, rp.Painter, the command buffer, the render pass and the encoder.

import rl "../rich_layout"
import rp "../rich_paint"

Dress :: struct {
	// lifetime: the caller owns these view-coordinate backgrounds until
	// prepare returns. The painter copies what it draws during prepare_panel.
	under: []rl.Background,
	// lifetime: the caller owns swaps until prepare returns.
	swaps: []rp.Color_Swap,
	// An unset value keeps the panel's caret color. Blur can still hide it.
	caret: Maybe(rl.Color),
	// An unset value keeps the panel's composition color.
	composition: Maybe(rl.Color),
}

// prepare builds the panel's draw data from the current layout. The returned panel handle is
// pinned to `frame` until the parent submits or aborts it. A stale layout is never painted.
prepare :: proc(p: ^Panel, painter: ^rp.Painter, frame: rp.Frame_Handle, media: rp.Media_Provider, dress: Dress = {}) -> (rp.Panel_Handle, Error) {
	if p == nil || !p.ready {
		return {}, .Closed
	}
	if painter == nil {
		return {}, .Invalid
	}
	if p.busy != 0 {
		return {}, .Busy
	}
	p.busy += 1
	defer p.busy -= 1
	return prepare_locked(p, painter, frame, media, dress)
}

@(private)
prepare_locked :: proc(p: ^Panel, painter: ^rp.Painter, frame: rp.Frame_Handle, media: rp.Media_Provider, dress: Dress = {}) -> (rp.Panel_Handle, Error) {
	if !p.vp_valid {
		return {}, .Invalid
	}
	if !is_current(p) {
		return {}, .Stale
	}
	v := rl.view(&p.plan)
	caret, composition := p.style.caret, p.style.composition
	if color, ok := dress.caret.(rl.Color); ok {caret = color}
	if color, ok := dress.composition.(rl.Color); ok {composition = color}
	if !p.focused {
		caret[3] = 0 // hide the caret on blur with a transparent color
	}
	params := rp.Panel_Params {
		origin      = {p.vp.bounds.x, p.vp.bounds.y},
		bounds      = p.vp.bounds,
		clip        = p.vp.clip,
		gutter      = p.style.gutter,
		composition = composition,
		cursor      = caret,
		content_key = v.inputs.content_key,
		font_key    = v.inputs.font_key,
		meta        = rp.Paint_Meta{selection = .Native, under = dress.under, swaps = dress.swaps},
		media       = media,
	}
	window, range_err := rp.panel_row_range(painter, frame, v, &params)
	if range_err != .None {
		return {}, paint_error(range_err)
	}
	classes, cerr := rp.classify_rows(&owner(p).store, v.rows[window[0]:window[1]], p.allocator)
	if cerr != .None {
		return {}, paint_error(cerr)
	}
	defer delete(classes)
	params.meta.classes = classes[:]
	h, err := rp.prepare_panel(painter, frame, v, &params)
	if err != .None {
		return {}, paint_error(err)
	}
	return h, .None
}

@(private)
paint_error ::proc(e: rp.Error) -> Error {
	#partial switch e {
	case .Out_Of_Memory:
		return .Allocation
	case .Stale:
		return .Stale
	case .Busy, .Limit:
		return .Busy
	case .Overflow, .Exhausted:
		return .Overflow
	case .Metal:
		return .GPU
	}
	return .Paint
}

// frame_finished acknowledges damage only. Success clears the dirty flag when the generation
// matches the live one; an older generation is Stale and never clears newer damage. A failed
// frame retains the damage.
frame_finished :: proc(p: ^Panel, generation: u64, success: bool) -> Error {
	if p == nil || !p.ready {
		return .Closed
	}
	if generation > p.generation {
		return .Invalid
	}
	if generation < p.generation {
		return .Stale
	}
	if success {
		p.dirty = false
		p.acked = generation
	}
	return .None
}
