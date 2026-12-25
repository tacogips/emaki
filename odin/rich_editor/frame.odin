#+build darwin
package rich_editor

// Paint preparation and damage acknowledgement. The parent owns the renderer, the Gekko text
// painter, rp.Painter, the command buffer, the render pass and the encoder.

import rl "../rich_layout"
import rich "../rich"
import rp "../rich_paint"

// prepare builds the panel's draw data from the current layout. The returned panel handle is
// pinned to `frame` until the parent submits or aborts it. A stale layout is never painted.
prepare :: proc(p: ^Panel, painter: ^rp.Painter, frame: rp.Frame_Handle, media: rp.Media_Provider) -> (rp.Panel_Handle, Error) {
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
	return prepare_locked(p, painter, frame, media)
}

@(private)
prepare_locked :: proc(p: ^Panel, painter: ^rp.Painter, frame: rp.Frame_Handle, media: rp.Media_Provider) -> (rp.Panel_Handle, Error) {
	if !p.vp_valid {
		return {}, .Invalid
	}
	if !is_current(p) {
		return {}, .Stale
	}
	v := rl.view(&p.plan)
	caret := p.style.caret
	if !p.focused {
		caret[3] = 0 // hide the caret on blur with a transparent color
	}
	classes, cerr := derive_classes(p, v)
	if cerr != .None {
		return {}, cerr
	}
	defer delete(classes)
	params := rp.Panel_Params {
		origin      = {p.vp.bounds.x, p.vp.bounds.y},
		bounds      = p.vp.bounds,
		clip        = p.vp.clip,
		gutter      = p.style.gutter,
		composition = p.style.composition,
		cursor      = caret,
		content_key = v.inputs.content_key,
		font_key    = v.inputs.font_key,
		meta        = rp.Paint_Meta{classes = classes[:], selection = .Native},
		media       = media,
	}
	h, err := rp.prepare_panel(painter, frame, v, &params)
	if err != .None {
		return {}, paint_error(err)
	}
	return h, .None
}

// derive_classes classifies every text segment of the view like the layout planner: a segment
// is sized when its block is justified or an active font-size span overlaps it. Segments are
// keyed by (line, segment bytes), shared by all wraps, in strictly increasing order. Media
// rows are not text segments and get no class. The caller owns the array and deletes it: its
// capacity is one entry per row, so a slice of it would not release it whole.
@(private)
derive_classes :: proc(p: ^Panel, v: rl.View) -> ([dynamic]rp.Segment_Class, Error) {
	store := &owner(p).store
	spans := rich.spans(store)
	out, merr := make([dynamic]rp.Segment_Class, 0, len(v.rows), p.allocator)
	if merr != nil {
		return nil, .Allocation
	}
	for row in v.rows {
		if row.block.present {
			continue
		}
		n := len(out)
		if n > 0 && out[n - 1].line == row.visual.line && out[n - 1].bytes == row.segment {
			continue // another wrap of the same segment
		}
		sized := rich.block(store, row.visual.line).align == .Justify
		if !sized {
			for s in spans {
				if s.font_size.present && s.from < s.to && max(s.from, row.segment.from) < min(s.to, row.segment.to) {
					sized = true
					break
				}
			}
		}
		if _, aerr := append(&out, rp.Segment_Class{line = row.visual.line, bytes = row.segment, sized = sized}); aerr != nil {
			delete(out)
			return nil, .Allocation
		}
	}
	return out, .None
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
