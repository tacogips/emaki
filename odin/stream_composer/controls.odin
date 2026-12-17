#+build darwin
package stream_composer

import "core:math"
import "core:strings"
import "core:unicode/utf8"
import ed "../editor"
import doc "../document"
import re "../rich_editor"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"
import gpu "../../vendor/gekko/gpu"
import policy "./decisions"

@(private)
set_viewport :: proc(s: ^Owner,b: ^Bundle,v: re.Viewport) -> Error {
	if s.options.mode == .Rich {
		return panel_error(re.configure(&b.panel,v,s.options.style).err)
	}
	ed.engine_set_viewport_height(&b.code,f32(v.bounds.height))
	return .None
}

@(private)
valid_box :: proc(r: gpu.Rect) -> bool {
	return abs(r.x)<1e7 && abs(r.y)<1e7 && r.width>=0 && r.width<1e7 && r.height>=0 && r.height<1e7
}

@(private)
clip_box :: proc(a,b: gpu.Rect) -> gpu.Rect {
	x,y := max(a.x,b.x),max(a.y,b.y)
	right,bottom := min(a.x+a.width,b.x+b.width),min(a.y+a.height,b.y+b.height)
	// An empty intersection has no visible origin. Canonicalizing it avoids
	// treating movement of an entirely hidden ancestor as a viewport change.
	if right <= x || bottom <= y {return {}}
	return {x,y,right-x,bottom-y}
}

@(private)
pixel_edge :: proc(x,size: f64,pixels: int) -> int {
	return int(math.round(clamp(x,0,size)/size*f64(pixels)))
}

configure :: proc(c: ^Composer,bounds,ancestor_clip: gpu.Rect,metrics: win.Metrics,active: bool) -> (outcome: Result) {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer finish_input(s,outcome)
	m := metrics
	if !valid_box(bounds) || !valid_box(ancestor_clip) || !win.metrics_valid(m) ||
	   m.width >= 1e7 || m.height >= 1e7 || m.pixel_w > int(max(u32)) || m.pixel_h > int(max(u32)) {
		return {err=.Invalid}
	}
	x := pixel_edge(bounds.x,m.width,m.pixel_w)
	y := pixel_edge(bounds.y,m.height,m.pixel_h)
	right := pixel_edge(bounds.x+bounds.width,m.width,m.pixel_w)
	bottom := pixel_edge(bounds.y+bounds.height,m.height,m.pixel_h)
	h,_ := policy.split(u32(bottom-y))
	sx,sy := m.width/f64(m.pixel_w),m.height/f64(m.pixel_h)
	mid := f64(y+int(h))*sy
	upper := gpu.Rect{f64(x)*sx,f64(y)*sy,f64(right-x)*sx,f64(h)*sy}
	lower := gpu.Rect{upper.x,mid,upper.width,f64(bottom-y-int(h))*sy}
	// Reject an unrepresentable history viewport before resolving an IME mark.
	// transcript_apply enforces the same limit, but does so after focus loss.
	if upper.height > 509*20 {return {err=.Overflow}}
	v := re.Viewport{bounds=lower,clip=clip_box(lower,ancestor_clip),metrics=m}
	gutter := s.options.code.line_numbers if s.options.mode == .Code else s.options.style.gutter.enabled
	inset := 40.0 if gutter else 0.0
	usable := lower.width >= inset+1 && lower.height >= 1 &&
	            v.clip.width > 0 && v.clip.height > 0 && v.clip.x+v.clip.width > lower.x+inset
	v.focused = active && s.pane == .Editor && usable
	top := clip_box(upper,ancestor_clip)
	if v == s.viewport && upper == s.transcript.view.viewport && top == s.transcript.view.clip && active == s.active {return {handled=true}}
	if s.viewport.focused && !v.focused {
		if r := resolve_mark(s); r.err != .None {return r}
	}
	if err := transcript_apply(&s.transcript,upper); err != .None {
		return {err=err}
	}
	if err := set_viewport(s,s.input,v); err != .None {return {err=err}}
	s.transcript.view.clip = top
	cancel_capture(s)
	s.viewport,s.active,s.usable = v,active,usable
	return {handled=true,redraw=true}
}

@(private)
panel_dispatch :: proc(s: ^Owner,ev: re.Event) -> Result {
	p := re.dispatch(&s.input.panel,ev,s.options.clipboard)
	if p.submitted && p.err == .None {return submit_locked(s)}
	if p.err == .None && (p.input_changed || p.changed || p.selection_changed) {
		p.err = re.bridge_sync(&s.input.input.rich)
	}
	return {handled=p.handled,changed=p.changed || p.selection_changed,redraw=p.redraw,err=panel_error(p.err)}
}

@(private)
insert_locked :: proc(s: ^Owner,text: string) -> Result {
	if !utf8.valid_string(text) {return {err=.Invalid}}
	if !s.viewport.focused {return {}}
	if input_blocked(s) {return deliver_locked(s,.Insert,text,ime.MISSING,ime.MISSING)}
	if len(text) == 0 {return {handled=true}}
	if s.options.mode == .Rich {return panel_dispatch(s,{kind=.Insert,text=text})}
	engine := &s.input.code
	if !ed.engine_allows_text_input(engine) {return {handled=true}}
	return replace_code_selection(s,text)
}

@(private)
replace_code_selection :: proc(s: ^Owner,text: string) -> Result {
	engine := &s.input.code
	sel := ed.engine_selection(engine)
	from,to := doc.selection_from(sel),doc.selection_to(sel)
	if uint(len(text)) > uint(max(int))-from {return {err=.Overflow}}
	changed,e := ed.engine_apply_edit(engine,{from,to,text},doc.selection_cursor(from+uint(len(text))),.Input_Type,true)
	// Raw edits do not reveal the new caret; the editor's insertion helper does.
	if e == .None && changed {ed.engine_scroll_to_caret(engine)}
	return resync_after(s,{handled=true,changed=changed,redraw=changed,err=code_error(e)})
}

insert_text :: proc(c: ^Composer,text: string) -> (outcome: Result) {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer finish_input(s,outcome)
	return insert_locked(s,text)
}

@(private)
key_locked :: proc(s: ^Owner,name: string,mods: win.Modifiers) -> Result {
	if s.active && s.pane == .History {return history_key(s,name,mods)}
	if !s.viewport.focused {return {}}
	enter := strings.equal_fold(name,"enter") || strings.equal_fold(name,"return")
	if enter && .Command in mods {
		if input_blocked(s) || read_draft(s).marked {return {handled=true}}
		if s.options.mode == .Rich {return panel_dispatch(s,{kind=.Key,key="enter",mods=mods})}
		return submit_locked(s)
	}
	if input_blocked(s) {
		if strings.equal_fold(name,"escape") {return resolve_mark(s,true)}
		// Only composer shortcuts resolve the marked text. Unrecognized
		// Command keys belong to the host and must leave composition intact.
		shortcut := mods == {.Command} && (strings.equal_fold(name,"a") || strings.equal_fold(name,"c") ||
		            strings.equal_fold(name,"x") || strings.equal_fold(name,"v") || strings.equal_fold(name,"z")) ||
		            mods == {.Command,.Shift} && strings.equal_fold(name,"z")
		if !shortcut {return {}}
		if r := resolve_mark(s); r.err != .None {return r}
	}
	if s.options.mode == .Rich {return panel_dispatch(s,{kind=.Key,key=name,mods=mods})}
	if mods == {.Command} {
		engine := &s.input.code
		clip := s.options.clipboard
		if strings.equal_fold(name,"a") {
			before := ed.engine_selection(engine)
			ed.engine_select_all(engine)
			changed := before != ed.engine_selection(engine)
			return resync_after(s,{handled=true,changed=changed,redraw=changed})
		}
		cut := strings.equal_fold(name,"x")
		if cut || strings.equal_fold(name,"c") {
			if cut && !ed.engine_allows_text_input(engine) {return {handled=true}}
			value := ed.engine_selected_text(engine)
			if len(value) == 0 {return {handled=true}}
			if clip.write == nil || !clip.write(clip.user,value) {return {handled=true,err=.Clipboard}}
			if cut {return replace_code_selection(s,"")}
			return {handled=true}
		}
		if strings.equal_fold(name,"v") {
			if !ed.engine_allows_text_input(engine) {return {handled=true}}
			if clip.read == nil {return {handled=true,err=.Clipboard}}
			value,present,ok := clip.read(clip.user)
			if !ok || (present && !utf8.valid_string(value)) {return {handled=true,err=.Clipboard}}
			if !present {return {handled=true}}
			owned,err := strings.clone(value,s.a)
			if err != nil {return {handled=true,err=.Allocation}}
			defer delete(owned,s.a)
			return replace_code_selection(s,owned)
		}
	}
	if enter && mods == {} {return insert_locked(s,"\n")}
	if strings.equal_fold(name,"z") && (mods == {.Command} || mods == {.Command,.Shift}) {
		engine := &s.input.code
		if !ed.engine_allows_text_input(engine) {return {handled=true}}
		changed: bool
		err: ed.Error
		if .Shift in mods {changed,err = ed.engine_redo(engine)}
		else {changed,err = ed.engine_undo(engine)}
		return resync_after(s,{handled=true,changed=changed,redraw=changed,err=code_error(err)})
	}
	return {}
}

key :: proc(c: ^Composer,name: string,mods: win.Modifiers) -> (outcome: Result) {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer finish_input(s,outcome)
	return key_locked(s,name,mods)
}

rich_event :: proc(c: ^Composer,ev: re.Event) -> (outcome: Result) {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer finish_input(s,outcome)
	if s.options.mode != .Rich {return {err=.Unsupported}}
	if !s.viewport.focused {return {}}
	switch ev.kind {
	case .Key: return key_locked(s,ev.key,ev.mods)
	case .Insert: return insert_locked(s,ev.text)
	case .Toggle_Style,.Align,.Insert_Element,.Select: return panel_dispatch(s,ev)
	case .Down,.Drag,.Up,.Scroll,.Mark,.Commit,.Unmark,.Cancel,.Invalidate: return {err=.Unsupported}
	}
	return {err=.Invalid}
}

focus :: proc(c: ^Composer,pane: Pane) -> (outcome: Result) {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer finish_input(s,outcome)
	return focus_locked(s,pane)
}

@(private)
focus_locked :: proc(s: ^Owner,pane: Pane) -> Result {
	if pane != .History && pane != .Editor {return {err=.Invalid}}
	if pane == s.pane {return {handled=true}}
	if s.viewport.focused {
		if r := resolve_mark(s); r.err != .None {return r}
	}
	v := s.viewport
	v.focused = s.active && s.usable && pane == .Editor
	if v.metrics.pixel_w > 0 {
		if err := set_viewport(s,s.input,v); err != .None {return {err=err}}
	}
	cancel_capture(s)
	s.viewport,s.pane = v,pane
	return {handled=true,redraw=true}
}

@(private)
contains_point :: proc(r: gpu.Rect,x,y: f64) -> bool {
	return x>=r.x && x<r.x+r.width && y>=r.y && y<r.y+r.height
}

scroll :: proc(c: ^Composer,wheel: win.Scroll) -> (outcome: Result) {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer finish_input(s,outcome)
	if !finite_point(wheel.x) || !finite_point(wheel.y) || !finite_point(wheel.dx) || !finite_point(wheel.dy) {
		return {err=.Invalid}
	}
	if !s.active {return {}}
	v := s.transcript.view.viewport
	if contains_point(s.transcript.view.clip,wheel.x,wheel.y) {
		if v.width <= 12 {return {}}
		if wheel.dx == 0 && wheel.dy == 0 {return {handled=true}}
		err := transcript_apply(&s.transcript,v,wheel=wheel)
		return {handled=true,redraw=err == .None,err=err}
	}
	if !s.usable || !contains_point(s.viewport.clip,wheel.x,wheel.y) {return {}}
	if s.options.mode == .Rich {
		return panel_dispatch(s,{kind=.Scroll,x=wheel.x,y=wheel.y,dy=wheel.dy,precise=wheel.precise})
	}
	engine := &s.input.code
	delta := wheel.dy if wheel.precise else wheel.dy*f64(s.options.code.line_height)
	old := ed.engine_scroll_top(engine)
	if !finite_point(f64(f32(delta))) || !finite_point(f64(old-f32(delta))) {return {err=.Invalid}}
	ed.engine_scroll_by(engine,-f32(delta))
	return {handled=true,redraw=ed.engine_scroll_top(engine) != old}
}
