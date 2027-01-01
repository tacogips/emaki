#+build darwin
package emaki_workspace_host

import controls "../controls"
import eh "../element_host"
import pb "../pdf_bridge"

import "base:runtime"
import "core:strings"
import sw "../strip_window"
import doc_host "../document_host"
import doc_view "../document_view"
import hl "../highlight"
import mv "../markup_view"
import dec "./decision"
import native_doc "../document_host/native"
import gm "../../vendor/gekko/gpu"
import rp "../rich_paint"

DOC_BG :: [4]f32{0.96, 0.95, 0.92, 1}
DOC_TEXT :: [4]f32{0.12, 0.12, 0.14, 1}
DOC_HEADING :: [4]f32{0.55, 0.30, 0.08, 1}
DOC_PAD :: controls.EDGE

document_foreground :: proc(display: string) -> [4]f32 {
	i := 0
	for i < len(display) && display[i] == '#' {i += 1}
	if i > 0 && i <= 6 && i < len(display) && display[i] == ' ' {return DOC_HEADING}
	return DOC_TEXT
}

// Djot headings carry DOC_HEADING in their spans. A visible "# " is ordinary text there.
djot_foreground :: proc(display: string) -> [4]f32 {return DOC_TEXT}

DOC_STYLE :: mv.Style{text = DOC_TEXT, heading = DOC_HEADING}

document_init :: proc(b: ^Pane_Box, spec: Pane_Spec) -> Error {
	b.doc_source_text = strings.clone(spec.doc_text, b.allocator)
	if len(spec.doc_text) > 0 && len(b.doc_source_text) == 0 {
		return .Allocation
	}
	pair, aerr := new(Doc_Pair, b.allocator)
	if aerr != nil {
		return .Allocation
	}
	b.shown = pair
	b.doc_reload = {phase = .Live} // the seed text has no producer version
	if doc_host.host_init(&b.doc_host, document_config(b)) != .None {
		return .Component
	}
	b.doc_ready = true
	src := doc_view.Source(doc_view.Text_Source{text = b.doc_source_text, language = hl.Language_Id.Markdown})
	if spec.doc_format == .Markdown && b.ws.cfg.embeds.acquire != nil {
		if eh.markdown_init(&b.doc_markdown,b.doc_source_text,b.allocator) != .None {return .Component}
		src = eh.markdown_source(&b.doc_markdown)
	}
	bound: doc_host.Error
	if spec.doc_format == .Djot {
		bound = native_doc.bind_djot(&b.doc_host, &b.doc_djot, {b.doc_source_text, DOC_STYLE}, b.allocator)
	} else {
		bound = doc_host.bind(&b.doc_host, src).err
	}
	if bound != .None {
		doc_host.host_destroy(&b.doc_host)
		b.doc_ready = false
		return .Component
	}
	context.allocator = b.allocator
	if native_doc.surface_init(&b.doc_surface, &b.doc_host) != .None {
		return .Component
	}
	document_surface_setup(b, &b.doc_surface)
	if b.doc_djot.ready && native_doc.surface_set_markup(&b.doc_surface, &b.doc_djot) != .None {return .Component}
	pages, ok := document_pages(b, &b.doc_host)
	if !ok {return .Allocation}
	b.doc_pages = pages
	return .None
}

document_config :: proc(b: ^Pane_Box) -> doc_host.Config {
	return {allocator = b.allocator, sink = {user = b, write = document_clip_write}}
}

document_surface_setup :: proc(b: ^Pane_Box, s: ^native_doc.Surface) {
	native_doc.surface_set_fit(s, true)
	s.line_foreground = djot_foreground if b.ws.specs[b.spec_index].doc_format == .Djot else document_foreground
	s.lasso_copy = {user = b, write = document_clip_write}
}

// The board is resolved at copy time, so a silent run without a private board
// never reaches the shared one.
document_clip_write :: proc(user: rawptr, value: string) -> bool {
	board := workspace_clipboard((^Pane_Box)(user))
	return board.write != nil && board.write(board.user, value)
}

// Releases the Surface borrows before the Host and its storage.
doc_pair_destroy :: proc(b: ^Pane_Box, pair: ^Doc_Pair) {
	context.allocator = b.allocator
	if native_doc.surface_destroy(&pair.doc_surface) != .None {return} // still borrowed, never freed
	doc_host.host_destroy(&pair.doc_host)
	if pair.doc_markdown.ready {eh.markdown_destroy(&pair.doc_markdown)}
	mv.destroy(&pair.doc_djot)
	free(pair, b.allocator)
}

document_layout :: proc(b: ^Pane_Box, pl: sw.Placement) {
	if !b.doc_ready {return}
	context.allocator = b.allocator
	s := &b.doc_surface
	w := i32(clamp(b.body.w - 2 * DOC_PAD, 0, f64(max(i32))))
	h := i32(clamp(b.body.h, 0, f64(max(i32))))
	scale := f32(pl.scale[0])
	if !(scale > 0) {scale = 1}
	if !s.has_metrics || s.width != w || s.height != h || s.scale != scale {
		if native_doc.surface_resize(s, w, h, scale) != .None {
			s.has_metrics = false
		}
	}
}

document_prepare :: proc(b: ^Pane_Box) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	context.allocator = b.allocator
	document_layout(b, b.placement)
	if b.doc_reload.pending {
		ok := native_doc.apply_anchor(&b.doc_surface, b.doc_reload.anchor)
		if !ok {pane_note(b, "document anchor layout rejected")}
		return ok
	}
	_, err := native_doc.surface_prepare_published(&b.doc_surface)
	if err != .None {pane_note(b, "surface_prepare_published", err)}
	return err == .None
}

document_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if b.doc_hop_refused {
		b.doc_hop_refused = false
		document_hop_end(b)
	}
	if !b.doc_ready || !fill_body_clip(b, pl, c, DOC_BG) {pane_note(b, "document background rejected"); return .Failed}
	document_layout(b, pl)
	if dec.rect_empty(b.body_clip) || b.doc_surface.width < 1 || b.doc_surface.height < 1 {return .Ok}
	if !b.ws.frame.valid {pane_note(b, "document frame unavailable"); return .Failed}
	if err := rich_attach_painters(b, b.ws.frame.renderer, b.ws.frame.tp); err != .None {
		pane_note(b, "document attach painters", err)
		return .Failed
	}
	slot := pin_for_draw(b, c.slot)
	if slot == nil {return .Failed}
	result := custom_submit(b, c, {user = slot, prepare = rich_prepare_proc, encode = rich_encode_proc, retire = rich_retire_proc})
	if result != .Ok {return result}
	document_lasso_settle(b)
	mark := sw.canvas_mark(c)
	if !draw_ranges(b, c) && !overlay_withdrawn(c, mark) {
		pane_note(b, "document ranges rejected", c.text_status)
		return .Failed
	}
	mark = sw.canvas_mark(c)
	if !document_hop_paint(b, c) {
		if !overlay_withdrawn(c, mark) {
			pane_note(b, "document Hop overlay rejected", c.text_status)
			return .Failed
		}
		b.doc_hop_refused = true
		hop_refused(b)
	}
	document_lasso_paint(b, c)
	return result
}

// Borrow the exact measured rows used for hit testing. Only the clip moves
// when the strip pans across the document, never the line origin within it.
document_encode :: proc(b: ^Pane_Box, phys: int, painter: ^rp.Painter, frame: rp.Frame_Handle, enc: ^gm.Encoder) -> bool {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	context.allocator = b.allocator
	s := &b.doc_surface
	inner := dec.Rect{b.body.x + DOC_PAD, b.body.y, f64(s.width), f64(s.height)}
	clip := dec.rect_intersect(inner, b.body_clip)
	if dec.rect_empty(clip) {return true}
	panels, err := native_doc.surface_published_panels(s)
	if err != .None {pane_note(b, "surface_published_panels", err); return false}
	defer pb.end_media(b.embeds[phys])
	handles, alloc_err := make([]rp.Panel_Handle, len(panels), context.temp_allocator)
	if alloc_err != nil {pane_note(b, "document panel handles", alloc_err); return false}
	for pv, i in panels {
		params := rp.Panel_Params {
			origin = {inner.x, inner.y + pv.origin.y},
			bounds = {inner.x, inner.y, inner.w, inner.h},
			clip = {clip.x, clip.y, clip.w, clip.h},
			content_key = pv.view.inputs.content_key,
			font_key = pv.view.inputs.font_key,
		}
		if len(pv.view.raw_media) > 0 {
			els, ok := doc_host.rich_elements(&b.doc_host)
			if !ok {pane_note(b, "document rich elements unavailable"); return false}
			params.media, ok = embed_media(b,phys,els,pv.view,params.bounds,params.clip)
			if !ok {pane_note(b, "document embedded media acquisition rejected"); return false}
		}
		ph, perr := rp.prepare_panel(painter, frame, pv.view, &params)
		if perr != .None {pane_note(b, "document prepare_panel", perr); return false}
		handles[i] = ph
	}
	for ph in handles {
		if err := rp.encode_panel(painter, ph, enc); err != .None {pane_note(b, "document encode_panel", err); return false}
	}
	return true
}

document_pointer :: proc(b: ^Pane_Box, phase: sw.Pointer_Phase, local: [2]f64, shift: bool, window: [2]f64 = {}) -> sw.Reply {
	runtime.DEFAULT_TEMP_ALLOCATOR_TEMP_GUARD()
	if !b.doc_ready {return {}}
	if b.doc_press.direction != 0 || (phase == .Down && !shift) {
		if reply := range_pointer(b,phase,local); reply.handled {return reply}
	}
	if phase != .Down && !b.doc_drag {return {}}
	// The toggle cannot change while a press holds the pointer.
	if b.lasso.on {return document_lasso_pointer(b, phase, window)}
	context.allocator = b.allocator
	s := &b.doc_surface
	if !document_prepare(b) {
		if phase == .Up {
			b.doc_drag, s.has_anchor = false, false
			return {handled = true, capture = .Release}
		}
		return {}
	}
	x, y := local.x - DOC_PAD, local.y
	switch phase {
	case .Down:
		s.has_anchor = false
		if shift {
			r, err := doc_host.selection16(&b.doc_host)
			bytes, ok := doc_host.selection_bytes(&b.doc_host)
			if err == .None && ok {
				s.drag_anchor = int(r.location)
				if bytes.anchor > bytes.head {s.drag_anchor += int(r.length)}
				s.has_anchor = true
			}
		}
		r := native_doc.surface_pointer(s, .Down, x, y, shift)
		if r.err != .None || !s.has_anchor {
			s.has_anchor = false
			return {}
		}
		b.doc_drag = true
		return {handled = true, damage = true, capture = .Acquire}
	case .Move:
		r := native_doc.surface_pointer(s, .Drag, x, y)
		return {handled = true, damage = r.selection_changed || r.redraw}
	case .Up:
		r := native_doc.surface_pointer(s, .Up, x, y)
		b.doc_drag, s.has_anchor = false, false
		return {handled = true, damage = r.selection_changed || r.redraw, capture = .Release}
	}
	return {}
}

document_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	if !b.doc_ready {
		return {}
	}
	ki: doc_host.Key_Input
	ki.cmd = .Command in ev.mods
	ki.ctrl = .Control in ev.mods
	ki.alt = .Option in ev.mods
	ki.shift = .Shift in ev.mods
	switch ev.code {
	case 51, 117:
		ki.special = .None
		// Delete keys on a read-only document: dispatch edit kind Delete (refused read-only, still consumed).
		r := doc_host.dispatch(&b.doc_host, doc_host.Edit_Kind.Delete)
		return sw.Reply{handled = true, damage = r.selection_changed}
	case 123:
		ki.special = .Left
	case 124:
		ki.special = .Right
	case 126:
		ki.special = .Up
	case 125:
		ki.special = .Down
	case 115:
		ki.special = .Home
	case 119:
		ki.special = .End
	case 53:
		ki.special = .Escape
	case:
		if ki.cmd {
			// The layout shortcut names the chord; without one the key position does.
			ki.rune = ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
			if ki.rune == 'j' {
				if ev.is_repeat {return {handled=true}}
				// Hop labels the rows that are on screen now.
				_ = document_prepare(b)
			}
		} else if ki.ctrl {
			ki.rune = ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
		}
		// A printable key arrives as committed text, with the case and the
		// punctuation the layout gives it.
		if ki.rune == 0 {
			return {}
		}
	}
	return document_dispatch(b, ki)
}

// Vim motions of the read only viewer arrive as committed text.
document_text :: proc(b: ^Pane_Box, text: string) -> (reply: sw.Reply) {
	if !b.doc_ready {return}
	for r in text {
		one := document_dispatch(b, {rune = r})
		reply.handled ||= one.handled
		reply.damage ||= one.damage
	}
	return
}

// One key for the document host, and the settlement of a finished lasso pick.
document_dispatch :: proc(b: ^Pane_Box, ki: doc_host.Key_Input) -> sw.Reply {
	// Escape ends a live stroke first and keeps everything else.
	if ki.special == .Escape && document_stroke_phase(b) != .Idle {
		document_lasso_cancel(b)
		return sw.Reply{handled = true, damage = true}
	}
	context.allocator = b.allocator
	picked := &b.doc_surface.picked
	had := len(picked.text) > 0
	labels := document_hop_count(b)
	r := native_doc.surface_key(&b.doc_surface, ki)
	released := b.doc_lasso_done && (ki.special == .Escape || had && len(picked.text) == 0)
	if released {document_pick_release(b)}
	return sw.Reply{handled = r.consumed || ki.special != .None, damage = r.selection_changed || r.redraw || r.copied || released || labels != document_hop_count(b)}
}

rune_for_code :: proc(code: u16) -> rune {
	// Minimal hardware-keycode table for the letters our panes dispatch.
	switch code {
	case 0:
		return 'a'
	case 1:
		return 's'
	case 2:
		return 'd'
	case 3:
		return 'f'
	case 4:
		return 'h'
	case 5:
		return 'g'
	case 6:
		return 'z'
	case 7:
		return 'x'
	case 8:
		return 'c'
	case 9:
		return 'v'
	case 11:
		return 'b'
	case 12:
		return 'q'
	case 13:
		return 'w'
	case 14:
		return 'e'
	case 15:
		return 'r'
	case 16:
		return 'y'
	case 17:
		return 't'
	case 31:
		return 'o'
	case 32:
		return 'u'
	case 34:
		return 'i'
	case 35:
		return 'p'
	case 37:
		return 'l'
	case 38:
		return 'j'
	case 40:
		return 'k'
	case 45:
		return 'n'
	case 46:
		return 'm'
	}
	return 0
}
