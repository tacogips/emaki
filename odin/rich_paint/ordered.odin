#+build darwin
package rich_paint

import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import ga "../../vendor/gekko/atlas"

// The cursor names a single synchronous visit. No frame slices or atlas
// references escape the painter. Its caller opens and closes the encoder.
Cursor :: distinct u64
Visitor :: proc(cursor: Cursor, user: rawptr) -> Error
Media_Scan :: proc(request: Media_Request, ordinal: int, user: rawptr) -> Error

Scope_Target :: struct {
	binding: Frame_Binding,
	pass: ^gpu.Pass,
	command: ^gpu.Command,
	target: ^gpu.Target,
	renderer: ^gpu.Renderer,
	logical: [2]f64,
	pixels: [2]int,
	parent: gpu.Pixel_Box,
	clear: bool,
	color: gpu.Clear_Color,
}

@(private)
Traversal :: struct {
	p: ^Painter,
	fr: ^Frame_Rec,
	spans: []Span,
	parent: gpu.Pixel_Box,
	scanned, checked, scanning: bool,
	index, sub, ordinal: int,
	failure: Error,
	quads: gpu.Encode_Stats,
	sprites: ga.Stats,
}

@(private, thread_local)
visiting: ^Traversal
@(private, thread_local)
cursor_serial: u64

@(private)
access_visit :: proc(cursor: Cursor) -> (^Traversal, Error) {
	if visiting == nil || cursor == 0 || u64(cursor) != cursor_serial {return nil,.Stale}
	if visiting.scanning {return nil,.Busy}
	if visiting.failure != .None {return nil,visiting.failure}
	return visiting,.None
}

@(private)
add_stats :: proc(p: ^Painter, quads: gpu.Encode_Stats, sprites: ga.Stats, calls: u64) {
	p.stats.quad_draws += quads.draws
	p.stats.sprite_draws += sprites.draws
	p.stats.batch_flushes += sprites.flushes
	p.stats.page_switches += sprites.page_switches
	p.stats.scissor_sets += sprites.scissor_sets
	p.stats.media_calls += calls
}

// Visitor return includes outer encoder closure and all Ready cancellations.
// After admission even a failure before the first emit poisons this frame.
visit_panel :: proc(p: ^Painter, panel: Panel_Handle, target: Scope_Target, visit: Visitor, user: rawptr) -> Error {
	if p == nil || !p.ready {return .Not_Ready}
	if painter_excluded(p) || visiting != nil {return .Busy}
	if visit == nil || target.renderer == nil {return .Bad_Input}
	if e := ledger_encode_check(&p.ledger,panel); e != .None {return e}
	if cursor_serial == max(u64) {return .Overflow}
	fr := frame_rec(p,panel.frame.slot)
	rec := fr.panels[panel.index]
	if fr.binding.owner != 0 || panel.index != 0 || len(fr.panels) != 1 || !is_routing_provider(rec.provider) {return .Bad_Input}
	if fr.command != target.command || fr.target != target.target || fr.renderer != target.renderer ||
	   p.renderer != fr.renderer || p.renderer^ != fr.renderer_snapshot || fr.logical != target.logical ||
	   fr.pixels != target.pixels || fr.clear_pass != target.clear || (target.clear && fr.clear_color != target.color) {return .Stale}
	box := target.parent
	if box.left < 0 || box.top < 0 || box.right > fr.pixels.x || box.bottom > fr.pixels.y ||
	   box.left > box.right || box.top > box.bottom {return .Bad_Input}
	key := target.binding
	if key.frame != panel.frame || key.owner == 0 || key.serial == 0 || key.command != uintptr(fr.command) {return .Stale}
	if target.pass == nil || gpu.color_target(target.pass) != fr.target || gpu.target_size(fr.target) != fr.pixels {return .Bad_Input}
	if text.validate_pass_descriptor(p.tp,fr.command,target.pass,fr.target,fr.logical,fr.clear_pass,target.color) != .None {return .Bad_Input}
	scale,ok := text.scale_for_target(fr.logical.x,fr.logical.y,fr.pixels.x,fr.pixels.y)
	if !ok || scale != fr.scale {return .Bad_Input}
	fr.binding = key
	p.traversing = true
	defer p.traversing = false
	v := Traversal{p=p,fr=fr,spans=fr.spans[rec.span_first:rec.span_first+rec.span_count],parent=box}
	cursor_serial += 1
	visiting = &v
	err := visit(Cursor(cursor_serial),user)
	visiting = nil
	if v.failure != .None {err = v.failure}
	if err == .None && (!v.scanned || !v.checked || v.index != len(v.spans)) {err = .Callback}
	add_stats(p,v.quads,v.sprites,u64(v.ordinal))
	finish := ledger_encode_finish(&p.ledger,panel,err != .None)
	return err if err != .None else finish
}

scan_media :: proc(cursor: Cursor, scan: Media_Scan, user: rawptr) -> Error {
	v,err := access_visit(cursor)
	if err != .None {return err}
	if v.scanned || scan == nil {v.failure = .Bad_Input;return v.failure}
	v.scanning = true
	defer v.scanning = false
	ordinal := 0
	for span in v.spans {
		if span.kind != .Media {continue}
		for op in v.fr.medias[span.first:span.first+span.count] {
			v.failure = scan(media_request(v.fr,op),ordinal,user)
			if v.failure != .None {return v.failure}
			ordinal += 1
		}
	}
	v.scanned = true
	return .None
}

// A prepared atlas view is lexical to this paint callback only.
preflight_ordered :: proc(cursor: Cursor, enc: ^gpu.Encoder) -> Error {
	v,err := access_visit(cursor)
	if err != .None {return err}
	if !v.scanned || v.checked {v.failure = .Bad_Input;return v.failure}
	if v.parent.left == v.parent.right || v.parent.top == v.parent.bottom {
		v.index = len(v.spans)
		v.checked = true
		return .None
	}
	p,fr := v.p,v.fr
	if enc == nil || !gpu.owns_encoder(p.renderer,enc) {v.failure = .Metal;return v.failure}
	first,last := panel_sprite_range(v.spans)
	if first >= 0 {
		_,e := ga.preflight(&p.pipeline,enc,fr.target,fr.pixels,p.textures[:len(p.pages)],fr.draws[first:last])
		if e != .None {v.failure = .Metal;return v.failure}
	}
	v.checked = true
	return .None
}

@(private)
clip_parent :: proc(a,b: gpu.Pixel_Box) -> (gpu.Pixel_Box,bool) {
	c := gpu.Pixel_Box{max(a.left,b.left),max(a.top,b.top),min(a.right,b.right),min(a.bottom,b.bottom)}
	return c,c.left < c.right && c.top < c.bottom
}

// Emit up to the next media sibling. The caller acknowledges that sibling
// only after its ordered hooks finish, then resumes in a new paint callback.
emit_until_media :: proc(cursor: Cursor, enc: ^gpu.Encoder) -> (req: Media_Request, ordinal: int, found: bool, err: Error) {
	v,e := access_visit(cursor)
	if e != .None {err = e;return}
	defer if err != .None {v.failure = err}
	p,fr := v.p,v.fr
	if !v.checked || v.sub < 0 || enc == nil {err = .Bad_Input;return}
	if !gpu.owns_encoder(p.renderer,enc) {err = .Metal;return}
	size := fr.pixels
	full := v.parent == gpu.Pixel_Box{0,0,size.x,size.y}
	gpu.restore_full(enc,size)
	defer {
		gpu.restore_full(enc,size)
		if !gpu.set_clip(enc,size,v.parent) && err == .None {err = .Bad_Input}
	}
	for v.index < len(v.spans) {
		s := v.spans[v.index]
		switch s.kind {
		case .Media:
			req = media_request(fr,fr.medias[s.first+v.sub])
			v.sub = -v.sub-1
			return req,v.ordinal,true,.None
		case .Quad:
			quads := fr.quads[s.first:s.first+s.count]
			if full {
				gpu.emit_quads(p.renderer,enc,fr.logical,size,quads,&v.quads)
			} else {
				for q in quads {
					box,ok := gpu.quad_pixel_box(q,fr.logical.x,fr.logical.y,size.x,size.y)
					if !ok {continue}
					c,visible := clip_parent(box,v.parent)
					if !visible {continue}
					rect := gpu.Rect{f64(c.left),f64(c.top),f64(c.right-c.left),f64(c.bottom-c.top)}
					gpu.emit_quads(p.renderer,enc,{f64(size.x),f64(size.y)},size,[]gpu.Quad{{rect,rect,q.rgba}},&v.quads)
				}
			}
		case .Sprite:
			draws := fr.draws[s.first:s.first+s.count]
			if full {
				err = emit_local(v,enc,draws)
				if err != .None {return}
			} else {
				for raw in draws {
					sc := raw.scissor
					c,ok := clip_parent({int(sc[0]),int(sc[1]),int(sc[2]),int(sc[3])},v.parent)
					if !ok {continue}
					draw := raw
					draw.scissor = {u32(c.left),u32(c.top),u32(c.right),u32(c.bottom)}
					err = emit_local(v,enc,[]ga.Draw{draw})
					if err != .None {return}
				}
			}
		}
		v.index += 1
	}
	return
}

@(private)
emit_local :: proc(v: ^Traversal, enc: ^gpu.Encoder, draws: []ga.Draw) -> Error {
	p,fr := v.p,v.fr
	view,e := ga.preflight(&p.pipeline,enc,fr.target,fr.pixels,p.textures[:len(p.pages)],draws)
	if e != .None || ga.emit_prepared(&view,0,len(draws),&v.sprites) != .None {return .Metal}
	return .None
}

finish_media :: proc(cursor: Cursor, ordinal: int) -> Error {
	v,e := access_visit(cursor)
	if e != .None {return e}
	if v.sub >= 0 || v.ordinal != ordinal {v.failure = .Bad_Input;return v.failure}
	v.ordinal += 1
	v.sub = -v.sub
	if v.sub == v.spans[v.index].count {v.index += 1;v.sub = 0}
	return .None
}
