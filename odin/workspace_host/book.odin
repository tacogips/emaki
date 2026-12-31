#+build darwin
package emaki_workspace_host

import rd "../pdf_reader"
import cv "../catalog_view"
import pc "../pdf_cache"
import sw "../strip_window"
import pair "./reading"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import dec "./decision"
import page "../page"
import "base:runtime"

Book :: struct {
	pages: pair.Pair,
	gpu: rd.Gpu,
	paths: paths.Painter,
	capture: cv.Capture_Id,
	live, focus_reader: bool,
	reader_key: u64,
	pressed: int,
	selection: rd.Event,
}

Book_Frame :: struct {
	reader: ^rd.Ticket,
	catalog: rd.Frame_Id,
}

// The PDF Reader and the Scans reader each own one Book: cache, registry, reader, painter
// and Gpu. They never share selection, tickets or source lifetime.
book_of :: proc(b: ^Pane_Box) -> ^Book {
	return &b.ws.scans if b.kind == .Scans else &b.ws.book
}

book_is_reader :: proc(b: ^Pane_Box) -> bool {
	return b.kind == .Reader || b.kind == .Scans
}

book_attach :: proc(ws: ^Workspace, app: ^sw.App) -> bool {
	for spec,i in ws.specs {
		#partial switch spec.kind {
		case .Reader:
			if !book_attach_one(&ws.book,app,ws.cfg.book,ws.dec_keys[i],false,ws.allocator) {return false}
		case .Scans:
			if !book_attach_one(&ws.scans,app,ws.cfg.scans,ws.dec_keys[i],true,ws.allocator) {return false}
		}
	}
	return true
}

book_attach_one :: proc(p: ^Book, app: ^sw.App, src: page.Page_Source, key: u64, reader_only: bool, allocator: runtime.Allocator) -> bool {
	p.reader_key = key
	if paths.painter_init(&p.paths,app.renderer) != .None {return false}
	if rd.gpu_init(&p.gpu,app.renderer,&p.paths,&app.tp) != .None {
		paths.painter_destroy(&p.paths)
		return false
	}
	device := gm.borrow_device(app.renderer)
	ok := pair.init_reader(&p.pages,src,device,allocator) if reader_only else pair.init(&p.pages,src,device,allocator)
	if !ok {
		rd.gpu_destroy(&p.gpu)
		paths.painter_destroy(&p.paths)
		return false
	}
	p.live = true
	return true
}

book_close :: proc(p: ^Book) -> bool {
	if !p.live {return true}
	if !pair.close(&p.pages) {return false}
	rd.event_destroy(&p.selection)
	rd.gpu_destroy(&p.gpu)
	paths.painter_destroy(&p.paths)
	p.live = false
	return true
}

book_busy :: proc(p: ^Book) -> bool {
	return p.live && (p.focus_reader || pc.cache_needs_poll(&p.pages.cache))
}

book_service :: proc(ws: ^Workspace) {
	book_service_one(ws,&ws.book)
	book_service_one(ws,&ws.scans)
}

book_service_one :: proc(ws: ^Workspace, p: ^Book) {
	if !p.live {return}
	if p.focus_reader {
		p.focus_reader = false
		_ = focus(ws,p.reader_key,sw.now_ms(ws.app))
	}
	count, err := rd.registry_poll(&p.pages.registry)
	if err != .None {fail(ws,.Component);return}
	if count > 0 {sw.host_damage(&ws.app.host)}
}

book_visibility :: proc(b: ^Pane_Box, visible: bool) {
	p := book_of(b)
	if !p.live {return}
	if book_is_reader(b) && rd.reader_set_visible(&p.pages.reader,visible) != .None {fail(b.ws,.Component)}
	if b.kind == .Catalog && cv.set_visible(p.pages.catalog,visible) != .None {fail(b.ws,.Component)}
}

book_cancel :: proc(b: ^Pane_Box) {
	p := book_of(b)
	if !p.live {return}
	if book_is_reader(b) {p.pressed = 0; rd.reader_cancel_drag(&p.pages.reader)}
	if b.kind == .Catalog {
		_ = cv.cancel(p.pages.catalog)
		p.capture = {}
	}
}

book_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if !book_of(b).live || !fill_body_clip(b,pl,c,{0.15,0.16,0.18,1}) {pane_note(b, "book unavailable or background rejected"); return .Failed}
	if dec.rect_empty(b.body_clip) {return .Ok}
	s := pin_for_draw(b,c.slot)
	if s == nil {return .Failed}
	return custom_submit(b,c,{user=s,prepare=book_prepare,encode=book_encode,retire=book_retire})
}

book_prepare :: proc(user: rawptr, viewport, clip: gm.Rect, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	b := s.box
	p := book_of(b)
	r, c := b.body,b.body_clip
	params := rd.Frame_Params{logical=b.placement.logical,pixels=b.placement.pixels,clip={c.x,c.y,c.w,c.h}}
	if book_is_reader(b) {
		reader := &p.pages.reader
		if err := rd.reader_set_bounds(reader,true,{f32(r.x),f32(r.y),f32(r.w),f32(r.h)}); err != .None {pane_note(b, "reader_set_bounds", err); return false}
		t,err := rd.reader_prepare(reader,&p.gpu,params)
		if err != .None {pane_note(b, "reader_prepare", err); return false}
		s.book.reader = t
	} else {
		h := p.pages.catalog
		if err := cv.set_viewport(h,{r.x,r.y,r.w,r.h},params); err != .None {pane_note(b, "catalog set_viewport", err); return false}
		id,err := cv.prepare(h,&p.gpu)
		if err != .None {pane_note(b, "catalog prepare", err); return false}
		s.book.catalog = id
	}
	return true
}

book_encode :: proc(user: rawptr, enc: ^gm.Encoder, attachment: ^gm.Texture, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	if s.kind == .Reader || s.kind == .Scans {
		e,_ := rd.ticket_encode(s.book.reader,enc,attachment)
		if e != .None {pane_note(s.box, "reader ticket_encode", e)}
		return e == .None
	}
	e,_ := rd.frame_encode(s.book.catalog,enc,attachment)
	if e != .None {pane_note(s.box, "catalog frame_encode", e)}
	return e == .None
}

book_retire :: proc(user: rawptr) {
	s := (^Ticket_Slot)(user)
	b := s.box
	result := ticket_observation(b,s)
	if result == .Pending {fail(b.ws,.GPU);return}
	ok := true
	if t := s.book.reader; t != nil {
		ok = rd.ticket_abort(t) if result == .Discard else rd.ticket_retire_external(t)
	} else if id := s.book.catalog; id.id != 0 {
		ok = rd.frame_abort(id) if result == .Discard else rd.frame_retire_external(id)
	}
	if !ok {fail(b.ws,.GPU);return}
	s.book = {}
	ticket_finish(b,s)
}

book_catalog_reply :: proc(b: ^Pane_Box, reply: cv.Result) -> sw.Reply {
	p := book_of(b)
	if reply.err != .None {return {}}
	r := sw.Reply{handled=reply.consumed,damage=reply.invalidate}
	if reply.capture.serial != 0 {p.capture = reply.capture; r.capture = .Acquire}
	if reply.release_capture {p.capture = {};r.capture = .Release}
	if pair.activate(&p.pages,reply.event) {
		if !book_clear_selection(p) {fail(b.ws,.Component)}
		// Focus only after the strip exits the child callback.
		p.focus_reader = true
		r.handled,r.damage = true,true
		service_ensure(b.ws)
	}
	return r
}

book_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> sw.Reply {
	p := book_of(b)
	if !p.live {return {}}
	if b.kind == .Catalog {
		h := p.pages.catalog
		switch ev.phase {
		case .Down: return book_catalog_reply(b,cv.pointer_down(h,{ev.window.x,ev.window.y}))
		case .Move: return book_catalog_reply(b,cv.pointer_move(h,p.capture,{ev.window.x,ev.window.y}))
		case .Up: return book_catalog_reply(b,cv.pointer_up(h,p.capture,{ev.window.x,ev.window.y}))
		}
	}
	if ev.phase == .Down {
		if i := book_tool_at(b,ev.window); i >= 0 {
			p.pressed = i+1
			return {handled=true,damage=true,capture=.Acquire}
		}
	}
	if p.pressed != 0 {
		if ev.phase != .Up {return {handled=true}}
		i := p.pressed-1
		p.pressed = 0
		if i == book_tool_at(b,ev.window) && !book_choose(p,rd.Tool(i)) {fail(b.ws,.Component)}
		return {handled=true,damage=true,capture=.Release}
	}
	r := &p.pages.reader
	pos := [2]f32{f32(ev.window.x),f32(ev.window.y)}
	out: rd.Input_Result
	switch ev.phase {
	case .Down: out = rd.reader_mouse_down(r,pos)
	case .Move: out = rd.reader_mouse_move(r,pos)
	case .Up: out = rd.reader_mouse_up(r)
	}
	defer rd.event_destroy(&out.event)
	if out.err != .None {fail(b.ws,.Component)}
	if ev.phase == .Up && out.consumed {
		picked := out.event.kind == .Selection_Extracted
		if !book_select(p,&out.event) {
			fail(b.ws,.Component)
		} else if picked && b.kind == .Reader {
			quote_take(b.ws,p.selection.selection.text)
		}
	}
	reply := sw.Reply{handled=out.consumed,damage=out.invalidate}
	if ev.phase == .Down && out.consumed {reply.capture = .Acquire}
	if ev.phase == .Up {reply.capture = .Release}
	return reply
}

book_wheel :: proc(b: ^Pane_Box, ev: sw.Wheel_Event) -> sw.Reply {
	p := book_of(b)
	if !p.live || ev.shift || .Shift in ev.mods || abs(ev.dx) > abs(ev.dy) {return {}}
	unit := rd.Scroll_Unit.Lines if ev.lines else rd.Scroll_Unit.Pixels
	if b.kind == .Catalog {
		return book_catalog_reply(b,cv.wheel(p.pages.catalog,{ev.window.x,ev.window.y},ev.dy,unit,true))
	}
	r := rd.reader_scroll(&p.pages.reader,f32(ev.dy),unit)
	return {handled=r.consumed,damage=r.invalidate}
}

book_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	p := book_of(b)
	if !p.live {return {}}
	if book_is_reader(b) && ev.mods == {.Command} && !ev.is_repeat {
		letter := ev.shortcut if ev.shortcut != 0 else rune_for_code(ev.code)
		if letter != 'c' || len(p.selection.selection.text) == 0 {return {}}
		clip := workspace_clipboard(b)
		if clip.write != nil {_ = clip.write(clip.user,p.selection.selection.text)}
		return {handled=true}
	}
	if ev.mods != {} {return {}}
	if b.kind == .Catalog {
		k: cv.Key
		switch ev.code {
		case 123: k = .Left
		case 124: k = .Right
		case 125: k = .Down
		case 126: k = .Up
		case 36,76: k = .Enter
		case 53: k = .Escape
		case: return {}
		}
		return book_catalog_reply(b,cv.key(p.pages.catalog,k,true))
	}
	r := &p.pages.reader
	if tool,ok := rd.tool_shortcut(ev.code); ok {
		if ev.is_repeat || r.drag.active {return {handled=true}}
		return {handled=true,damage=book_choose(p,tool)}
	}
	next := r.cur
	switch ev.code {
	case 53: return {handled=true,damage=book_clear_selection(p)}
	case 116,126: next = dec.page_step(r.cur,r.count,false)
	case 121,125: next = dec.page_step(r.cur,r.count,true)
	case: return {}
	}
	changed := next != r.cur && rd.reader_go_to_page(r,next)
	if changed && !book_clear_selection(p) {fail(b.ws,.Component)}
	return {handled=true,damage=changed}
}
