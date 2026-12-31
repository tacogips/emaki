#+build darwin
package rich_editor

// Host-owned edits for a toolbar or a quote, and the pending work of attached blocks. None
// of these take or need focus.

import d "../drawing"
import rc "../rich_commands"
import rich "../rich"
import rp "../rich_paint"
import gm "../../vendor/gekko/gpu"

// A host-owned edit without focus: Insert, Toggle_Style, Align, Insert_Element. Busy while
// composing or busy, Invalid for another kind. Focus is unchanged.
edit :: proc(p: ^Panel, event: Event) -> Result {
	if p == nil || !p.ready {return Result{err = .Closed}}
	#partial switch event.kind {
	case .Insert, .Toggle_Style, .Align, .Insert_Element:
	case:
		return Result{err = .Invalid}
	}
	if p.busy != 0 || p.comp.active || p.grant {return Result{err = .Busy}}
	p.grant = true
	defer p.grant = false
	return dispatch(p, event)
}

composing :: proc(p: ^Panel) -> bool {
	return p != nil && p.ready && p.comp.active
}

// Adds an empty drawing to the pool and its anchor to the text, as one history entry. The id
// is above every pool id and every anchor id. A failed anchor leaves an unreferenced pool
// row, which the save filters out.
insert_drawing :: proc(p: ^Panel, title: string) -> Result {
	if p == nil || !p.ready {return Result{err = .Closed}}
	if p.busy != 0 || p.comp.active {return Result{err = .Busy}}
	top: u64
	for &canvas in rc.canvases(&p.cmds) {top = max(top, canvas.id)}
	for el in rc.elements(&p.cmds) {
		if anchor, ok := el.media.(rich.Canvas); ok {top = max(top, anchor.canvas_id)}
	}
	if top == max(u64) {return Result{err = .Overflow}}
	id := top + 1
	empty: d.Canvas_Doc
	if e := d.canvas_init(&empty, id, title, p.allocator); e != .None {
		return Result{err = .Allocation if e == .Out_Of_Memory else .Invalid}
	}
	defer d.canvas_destroy(&empty)
	if e := rc.append_canvas(&p.cmds, &empty); e != .None {return Result{err = command_error(e)}}
	return edit(p, Event{kind = .Insert_Element, media = rich.Canvas{canvas_id = id, title = title}})
}

// Takes finished pictures and drops unwanted requests. True when the picture changed.
service_blocks :: proc(p: ^Panel) -> bool {
	if p == nil || !p.ready || p.blocks == nil || p.busy != 0 {return false}
	p.busy += 1
	defer p.busy -= 1
	b := p.blocks
	if b.config.pictures.poll == nil {return false}
	waiting := 0
	for &entry in b.sources {
		if !entry.pending {continue}
		wanted := false
		for el in rc.elements(owner(p)) {
			if image, ok := el.media.(rich.Image); ok && image.src == entry.src {wanted = true; break}
		}
		if wanted {
			waiting += 1
		} else {
			drop_picture(b, entry.src)
			entry.pending = false
		}
	}
	if waiting == 0 {return false}
	if err := sync_images(p); err != .None {
		b.error = err
		return false
	}
	left := 0
	for entry in b.sources {
		if entry.pending {left += 1}
	}
	if left == waiting || !generation_ok(p) {return false}
	visual_damage(p)
	return true
}

blocks_pending :: proc(p: ^Panel) -> bool {
	if p == nil || !p.ready || p.blocks == nil {return false}
	for entry in p.blocks.sources {
		if entry.pending {return true}
	}
	return false
}

// Paints a placeholder inside a media callback. False without attached blocks.
label_media :: proc(p: ^Panel, label: string, enc: ^gm.Encoder, req: ^rp.Media_Draw) -> bool {
	if p == nil || !p.ready || p.blocks == nil {return false}
	return draw_label(p.blocks, label, enc, req)
}

Format :: struct {
	styles: bit_set[rc.Inline_Style],
	align:  rich.Block_Align,
}

format :: proc(p: ^Panel) -> (f: Format) {
	if p == nil || !p.ready {return}
	for style in rc.Inline_Style {
		if rc.style_on(&p.cmds, style) {f.styles += {style}}
	}
	f.align = rc.head_align(&p.cmds)
	return
}
