#+build darwin
package emaki_workspace_host

import controls "../controls"
import pb "../pdf_bridge"
import vsrc "../viewer_source"
import wv "./video"

import sw "../strip_window"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import drawing_view "../drawing_view"
import drawing_input "../drawing_input"
import graph "./diagram_pane"

DIAGRAM_BG :: [4]f32{0.98, 0.98, 0.99, 1}
import diagram_view "../diagram_view"
import rich_editor "../rich_editor"
import rich_paint "../rich_paint"
import dec "./decision"

pane_draw :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	b := (^Pane_Box)(user)
	if b == nil || b.host_id != id {
		if b != nil && b.ws.app != nil {sw.host_note(&b.ws.app.host, id, "pane registration mismatch")}
		return .Failed
	}
	if b.tier == .Offscreen || !pl.visible {
		return .Ok
	}
	b.placement, b.has_placement = pl,true
	compute_bands(b, pl)
	// Composition started since the last frame disarms the button before it paints.
	lasso_yield(b)
	chrome_ok, hint_box := paint_chrome(b, c, pl)
	if !chrome_ok || !canvas_tools_paint(b, c) {
		pane_note(b, "pane toolbar canvas rejected", c.text_status)
		return .Failed
	}
	// The note takes cache space only after the body has finished drawing.
	key := b.ws.dec_keys[b.spec_index]
	note := pl.focused && b.ws.hop_note == key && b.ws.save_note != key
	defer if note {paint_hop_note(b, c, pl, hint_box)}
	switch b.kind {
	case .Code:
		return code_draw(b, pl, c)
	case .Document:
		return document_draw(b, pl, c)
	case .Rich:
		return rich_draw(b, pl, c)
	case .Draw:
		return draw_draw(b, pl, c)
	case .Reader, .Catalog, .Scans: return book_draw(b, pl, c)
	case .Stream: return stream_draw(b, pl, c)
	case .Diagram:
		return diagram_draw(b, pl, c)
	}
	return .Ok
}

// custom_submit pins a ticket, then records one Custom_Op. A refused
// prepare (canvas_custom false with no retire call) finishes the ticket
// locally; a retire during canvas_custom (append failure) already did.
custom_submit :: proc(b: ^Pane_Box, c: ^sw.Canvas, op: sw.Custom_Op) -> sw.Draw_Status {
	slot := (^Ticket_Slot)(op.user)
	if !sw.canvas_custom(c, op) {
		pane_note(b, "custom operation prepare or append rejected")
		if slot.active {
			// Prepare refused before recording: no host retire will come.
			kind_finish_prepare_fail(b, slot)
			return .Failed
		}
		return .Failed
	}
	return .Ok
}

kind_finish_prepare_fail :: proc(b: ^Pane_Box, slot: ^Ticket_Slot) {
	// Kind-specific partial cleanup for a failed prepare: nothing was
	// encoded, so only the ticket settles.
	ticket_finish(b, slot)
}

fill_body_clip :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas, rgba: [4]f32) -> bool {
	saved := c.clip
	clip_r := dec.rect_intersect(b.body, dec.Rect{pl.clip.x, pl.clip.y, pl.clip.width, pl.clip.height})
	if dec.rect_empty(clip_r) {
		return true
	}
	c.clip = sw.Rect{clip_r.x, clip_r.y, clip_r.w, clip_r.h}
	ok := sw.canvas_fill(c, to_sw_rect(b.body), rgba)
	c.clip = saved
	return ok
}

// ---- Rich ----

rich_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if !b.panel_ready || !b.ws.frame.valid {
		pane_note(b, "Rich panel or frame not ready")
		return .Failed
	}
	if err := rich_attach_painters(b, b.ws.frame.renderer, b.ws.frame.tp); err != .None {
		pane_note(b, "attach painters", err)
		return .Failed
	}
	if !fill_body_clip(b, pl, c, RICH_BG) {
		pane_note(b, "body background rejected")
		return .Failed
	}
	// The toolbar stays when the pan has moved the text out of the clip.
	if b.kit != nil && !kit_paint(b, c) {
		pane_note(b, "Rich toolbar canvas rejected", c.text_status)
		return .Failed
	}
	if dec.rect_empty(rich_clip(b, pl)) {
		return .Ok
	}
	slot := pin_for_draw(b, c.slot)
	if slot == nil {
		return .Failed
	}
	// Optional editable lasso. The layout is made current first so the
	// projection and the paint come from the same frame revision.
	proj: Lasso_Projection
	collect := false
	ready := false
	lasso_yield(b)
	if b.lasso.up {
		ready = rich_configure(b, pl)
		collect = ready && lasso_wants_projection(b)
		if collect {
			lasso_projection_begin(&proj, b, 0, 0, 0, 0)
			lasso_project_rich(&proj, b)
		}
	}
	op := sw.Custom_Op{user = slot, prepare = rich_prepare_proc, encode = rich_encode_proc, retire = rich_retire_proc}
	status := custom_submit(b, c, op)
	if b.lasso.up {
		lasso_finish(b, &proj, collect, ready && status == .Ok && sw.canvas_ok(c))
		if status == .Ok {
			lasso_paint(b, c)
		}
	}
	return status
}

rich_prepare_proc :: proc(user: rawptr, viewport, clip: gm.Rect, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	b := s.box
	compute_bands(b, b.placement)
	if b.kind == .Document {
		s.doc_serial = b.doc_reload.serial
		return document_prepare(b)
	}
	if !rich_configure(b, b.placement) {
		return false
	}
	s.rp_gen = b.panel.generation
	return true
}

rich_encode_proc :: proc(user: rawptr, enc: ^gm.Encoder, attachment: ^gm.Texture, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	b := s.box
	ws := b.ws
	if !ws.frame.valid || ws.frame.cmd == nil || ws.frame.pass == nil {
		pane_note(b, "frame command or pass missing")
		return false
	}
	painter := &b.rich_painters[s.phys]
	if !b.rp_ready[s.phys] {
		pane_note(b, "Rich painter not ready")
		return false
	}
	clear := gm.Clear_Color{f64(sw.BG_COLOR[0]), f64(sw.BG_COLOR[1]), f64(sw.BG_COLOR[2]), f64(sw.BG_COLOR[3])}
	handle, berr := rich_paint.begin_frame(painter, ws.frame.cmd, ws.frame.pass, attachment, target.logical, true, clear)
	if berr != .None {
		pane_note(b, "begin_frame", berr)
		return false
	}
	s.rp_frame = handle
	s.rp_open = true
	s.rp_ok = false
	if b.kind == .Document {
		s.rp_ok = document_encode(b, s.phys, painter, handle, enc)
		if !s.rp_ok {
			_ = rich_paint.abort(painter, handle)
			s.rp_open = false
		}
		return s.rp_ok
	}
	media: rich_paint.Media_Provider
	// Outlives prepare and encode_panel, which call the provider.
	scope: Video_Media
	if b.ws.cfg.embeds.acquire != nil {
		view, ok := rich_editor.view(&b.panel)
		if ok {
			p := &b.panel
			media, ok = embed_media(b,s.phys,rich_editor.state(p).content.elements,view,p.vp.bounds,p.vp.clip)
		}
		if !ok {
			pane_note(b, "embedded media acquisition rejected")
			_ = rich_paint.abort(painter,handle)
			rich_frame_retired(b, handle)
			s.rp_open = false
			return false
		}
	}
	defer pb.end_media(b.embeds[s.phys])
	if b.kit != nil {
		// Blocks and the movie observer share one provider inside the editor.
		gen, err := rich_editor.encode_embedded(&b.panel, painter, handle, enc, media)
		if err != .None {
			pane_note(b, "encode_embedded", err)
			_ = rich_paint.abort(painter, handle)
			rich_frame_retired(b, handle)
			s.rp_open = false
			return false
		}
		s.rp_gen, s.rp_ok = gen, true
		return true
	}
	if b.video != nil {
		scope = {box = b, fallback = media}
		media = {user = &scope, draw = video_media}
	}
	ph, perr := rich_editor.prepare(&b.panel, painter, handle, media)
	if perr != .None {
		pane_note(b, "prepare", perr)
		_ = rich_paint.abort(painter, handle)
		s.rp_open = false
		return false
	}
	s.rp_gen = b.panel.generation
	if eerr := rich_paint.encode_panel(painter, ph, enc); eerr != .None {
		pane_note(b, "encode_panel", eerr)
		_ = rich_paint.abort(painter, handle)
		s.rp_open = false
		return false
	}
	s.rp_ok = true
	return true
}

rich_retire_proc :: proc(user: rawptr) {
	s := (^Ticket_Slot)(user)
	b := s.box
	outcome := ticket_observation(b,s)
	if outcome == .Pending {fail(b.ws,.GPU); return}
	if s.rp_open {
		painter := &b.rich_painters[s.phys]
		if outcome == .Discard {
			_ = rich_paint.abort(painter,s.rp_frame)
		} else if tok, err := rich_paint.submit(painter, s.rp_frame); err == .None {
			_ = rich_paint.complete(painter, tok)
			if b.kind == .Rich && s.rp_ok && outcome == .Success {
				_ = rich_editor.frame_finished(&b.panel, s.rp_gen, true)
			}
			if b.kind == .Document && s.rp_ok && outcome == .Success {
				b.doc_reload, _, _ = vsrc.step(b.doc_reload, .Publish, {serial = s.doc_serial, current = true})
			}
		} else {
			_ = rich_paint.abort(painter, s.rp_frame)
		}
		rich_frame_retired(b, s.rp_frame)
		s.rp_open = false
		s.rp_ok = false
	}
	if b.has_tier && b.tier == .Offscreen {embed_drop(b,s.phys)}
	if b.video != nil {wv.retire(b.video, s.phys, s.incarnation, outcome != .Discard, outcome == .Success)}
	ticket_finish(b, s)
}

// A completed or aborted frame releases the drawings it recorded.
rich_frame_retired :: proc(b: ^Pane_Box, frame: rich_paint.Frame_Handle) {
	if b.kind == .Rich && b.kit != nil {rich_editor.retire_block_frame(&b.panel, frame)}
}

// ---- Draw ----

draw_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if !b.draw_ready || !draw_attach(b) {
		pane_note(b, "drawing attach rejected")
		return .Failed
	}
	if !fill_body_clip(b, pl, c, DRAW_BG) {
		pane_note(b, "body background rejected")
		return .Failed
	}
	if dec.rect_empty(b.body_clip) {
		return .Ok
	}
	slot := pin_for_draw(b, c.slot)
	if slot == nil {
		return .Failed
	}
	op := sw.Custom_Op{user = slot, prepare = draw_prepare_proc, encode = draw_encode_proc, retire = draw_retire_proc}
	return custom_submit(b, c, op)
}

draw_prepare_proc :: proc(user: rawptr, viewport, clip: gm.Rect, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	b := s.box
	compute_bands(b, b.placement)
	pv, has := drawing_input.preview(&b.ctrl)
	pvp: ^drawing_input.Preview
	if has {
		pvp = &pv
	}
	in_ := drawing_view.Prepare_Input {
		doc      = &b.doc,
		preview  = pvp,
		camera   = b.doc.camera,
		viewport = gm.Rect{b.body.x, b.body.y, b.body.w, b.body.h},
		clip     = gm.Rect{b.body_clip.x, b.body_clip.y, b.body_clip.w, b.body_clip.h},
		target   = target,
	}
	painters := drawing_view.Painters{renderer = b.renderer, paths_painter = &b.paths_painter, text_painter = b.tp}
	err := drawing_view.frame_prepare(&s.dv_frame, painters, in_, b.allocator)
	if err != .None {pane_note(b, "drawing frame_prepare", err)}
	return err == .None
}

draw_encode_proc :: proc(user: rawptr, enc: ^gm.Encoder, attachment: ^gm.Texture, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	sub, err := drawing_view.frame_encode(&s.dv_frame, enc, attachment, target)
	s.dv_sub = sub
	if err != .None {pane_note(s.box, "drawing frame_encode", err)}
	return err == .None
}

draw_retire_proc :: proc(user: rawptr) {
	s := (^Ticket_Slot)(user)
	b := s.box
	if s.dv_sub.frame != nil {
		_ = drawing_view.frame_done(s.dv_sub)
		s.dv_sub = {}
	}
	ticket_finish(b, s)
}

// ---- Diagram ----

diagram_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if !b.ws.frame.valid || !graph.attach(&b.graph, b.ws.frame.renderer, b.ws.frame.tp) {
		pane_note(b, "diagram attach rejected")
		return .Failed
	}
	if !fill_body_clip(b, pl, c, DIAGRAM_BG) {
		pane_note(b, "body background rejected")
		return .Failed
	}
	if dec.rect_empty(b.body_clip) {
		return .Ok
	}
	slot := pin_for_draw(b, c.slot)
	if slot == nil {
		return .Failed
	}
	op := sw.Custom_Op{user = slot, prepare = diagram_prepare_proc, encode = diagram_encode_proc, retire = diagram_retire_proc}
	return custom_submit(b, c, op)
}

diagram_prepare_proc :: proc(user: rawptr, viewport, clip: gm.Rect, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	b := s.box
	compute_bands(b, b.placement)
	body := gm.Rect{b.body.x, b.body.y, b.body.w, b.body.h}
	visible := gm.Rect{b.body_clip.x, b.body_clip.y, b.body_clip.w, b.body_clip.h}
	ok := graph.prepare(&b.graph, body, visible, target)
	if !ok {pane_note(b, "diagram prepare rejected")}
	return ok
}

diagram_encode_proc :: proc(user: rawptr, enc: ^gm.Encoder, attachment: ^gm.Texture, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	b := s.box
	sub, err := diagram_view.view_encode(&b.graph.view, enc, target)
	s.dg_sub = sub
	if err != .None {pane_note(b, "diagram view_encode", err)}
	return err == .None
}

diagram_retire_proc :: proc(user: rawptr) {
	s := (^Ticket_Slot)(user)
	b := s.box
	if s.dg_sub.frame != nil {
		diagram_view.view_submission_done(&b.graph.view, s.dg_sub)
		s.dg_sub = {}
	}
	ticket_finish(b, s)
}

// True when the overlay is gone and the document stands.
@(private)
overlay_withdrawn :: proc(c: ^sw.Canvas, mark: sw.Canvas_Mark) -> bool {
	return !sw.canvas_contended(c) && sw.canvas_rollback(c, mark)
}

@(private = "file")
paint_hop_note :: proc(b: ^Pane_Box, c: ^sw.Canvas, pl: sw.Placement, box: dec.Rect) {
	if !sw.canvas_ok(c) {return}
	mark := sw.canvas_mark(c)
	c.clip = sw.rect_intersect(to_sw_rect(b.chrome), pl.clip)
	if _, drawn := sw.canvas_label(c, HOP_REFUSED, to_sw_rect(box), {align = controls.Align.Start}, 11, {0.26, 0.08, 0.05, 1}); !drawn {
		_ = sw.canvas_rollback(c, mark)
	}
	c.clip = mark.clip
}
