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

book_attach :: proc(ws: ^Workspace, app: ^sw.App) -> bool {
	p := &ws.book
	for spec,i in ws.specs {
		if spec.kind != .Reader {continue}
		p.reader_key = ws.dec_keys[i]
		if paths.painter_init(&p.paths,app.renderer) != .None {return false}
		if rd.gpu_init(&p.gpu,app.renderer,&p.paths,&app.tp) != .None {
			paths.painter_destroy(&p.paths)
			return false
		}
		if !pair.init(&p.pages,ws.cfg.book,gm.borrow_device(app.renderer),ws.allocator) {
			rd.gpu_destroy(&p.gpu)
			paths.painter_destroy(&p.paths)
			return false
		}
		p.live = true
		break
	}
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
	p := &ws.book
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
	p := &b.ws.book
	if !p.live {return}
	if b.kind == .Reader && rd.reader_set_visible(&p.pages.reader,visible) != .None {fail(b.ws,.Component)}
	if b.kind == .Catalog && cv.set_visible(p.pages.catalog,visible) != .None {fail(b.ws,.Component)}
}

book_cancel :: proc(b: ^Pane_Box) {
	p := &b.ws.book
	if !p.live {return}
	if b.kind == .Reader {p.pressed = 0; rd.reader_cancel_drag(&p.pages.reader)}
	if b.kind == .Catalog {
		_ = cv.cancel(p.pages.catalog)
		p.capture = {}
	}
}

book_draw :: proc(b: ^Pane_Box, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	if !b.ws.book.live || !fill_body_clip(b,pl,c,{0.15,0.16,0.18,1}) {return .Failed}
	if dec.rect_empty(b.body_clip) {return .Ok}
	s := pin_for_draw(b,c.slot)
	if s == nil {return .Failed}
	return custom_submit(b,c,{user=s,prepare=book_prepare,encode=book_encode,retire=book_retire})
}

book_prepare :: proc(user: rawptr, viewport, clip: gm.Rect, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	b := s.box
	p := &b.ws.book
	r, c := b.body,b.body_clip
	params := rd.Frame_Params{logical=b.placement.logical,pixels=b.placement.pixels,clip={c.x,c.y,c.w,c.h}}
	if b.kind == .Reader {
		reader := &p.pages.reader
		if rd.reader_set_bounds(reader,true,{f32(r.x),f32(r.y),f32(r.w),f32(r.h)}) != .None {return false}
		t,err := rd.reader_prepare(reader,&p.gpu,params)
		if err != .None {return false}
		s.book.reader = t
	} else {
		h := p.pages.catalog
		if cv.set_viewport(h,{r.x,r.y,r.w,r.h},params) != .None {return false}
		id,err := cv.prepare(h,&p.gpu)
		if err != .None {return false}
		s.book.catalog = id
	}
	return true
}

book_encode :: proc(user: rawptr, enc: ^gm.Encoder, attachment: ^gm.Texture, target: paths.Target) -> bool {
	s := (^Ticket_Slot)(user)
	if s.kind == .Reader {
		e,_ := rd.ticket_encode(s.book.reader,enc,attachment)
		return e == .None
	}
	e,_ := rd.frame_encode(s.book.catalog,enc,attachment)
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
	p := &b.ws.book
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
	p := &b.ws.book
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
	if ev.phase == .Up && out.consumed && !book_select(p,&out.event) {fail(b.ws,.Component)}
	reply := sw.Reply{handled=out.consumed,damage=out.invalidate}
	if ev.phase == .Down && out.consumed {reply.capture = .Acquire}
	if ev.phase == .Up {reply.capture = .Release}
	return reply
}

book_wheel :: proc(b: ^Pane_Box, ev: sw.Wheel_Event) -> sw.Reply {
	p := &b.ws.book
	if !p.live || ev.shift || .Shift in ev.mods || abs(ev.dx) > abs(ev.dy) {return {}}
	unit := rd.Scroll_Unit.Lines if ev.lines else rd.Scroll_Unit.Pixels
	if b.kind == .Catalog {
		return book_catalog_reply(b,cv.wheel(p.pages.catalog,{ev.window.x,ev.window.y},ev.dy,unit,true))
	}
	r := rd.reader_scroll(&p.pages.reader,f32(ev.dy),unit)
	return {handled=r.consumed,damage=r.invalidate}
}

book_key :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> sw.Reply {
	p := &b.ws.book
	if !p.live {return {}}
	if b.kind == .Reader && ev.mods == {.Command} && !ev.is_repeat {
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
	next := r.cur
	switch ev.code {
	case 53: return {handled=true,damage=book_clear_selection(p)}
	case 11: return {handled=true,damage=book_choose(p,.Browse)}
	case 17: return {handled=true,damage=book_choose(p,.Text_Drag)}
	case 37: return {handled=true,damage=book_choose(p,.Lasso)}
	case 116,126: if next > 0 {next -= 1}
	case 121,125: if next+1 < r.count {next += 1}
	case: return {}
	}
	changed := next != r.cur && rd.reader_go_to_page(r,next)
	if changed && !book_clear_selection(p) {fail(b.ws,.Component)}
	return {handled=true,damage=changed}
}
