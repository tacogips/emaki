#+build darwin
package stream_composer

import "core:math"
import gpu "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"
import win "../../vendor/gekko/window"
import tx "../../vendor/gekko/text"
import mv "../metalview"
import re "../rich_editor"

@(private)
Capture :: struct {
	active: bool,
	pane: Pane,
	anchor: Position,
}

@(private)
cancel_capture :: proc(s: ^Owner) {
	if !s.capture.active {return}
	if s.capture.pane == .Editor {
		if s.input.view != nil {mv.cancel_capture(&s.input.view.view)}
		else if s.options.mode == .Rich {
			_ = re.dispatch(&s.input.panel,{kind=.Up})
		}
	}
	s.capture = {}
}

@(private)
clamped_point :: proc(r: gpu.Rect,x,y: f64) -> (f64,f64) {
	return clamp(x,r.x,math.nextafter(r.x+r.width,r.x)),clamp(y,r.y,math.nextafter(r.y+r.height,r.y))
}

@(private)
history_position :: proc(id,base,offset: u64) -> (Position,bool) {
	if offset > max(u64)-base {return {},false}
	return {id,base+offset},true
}

@(private)
history_hit :: proc(t: ^Transcript,x,y: f64) -> (Position,bool) {
	v := t.view
	origin,ok := history_origin(v)
	if !ok {return {},false}
	// A captured drag may extend past the last row into empty space.
	end := origin+20*f64(len(v.rows))
	if y >= end {
		row := v.rows[len(v.rows)-1]
		return history_position(row.entry.id,row.base,u64(len(row.entry.content)))
	}
	i := clamp(int((y-origin)/20),0,len(v.rows)-1)
	row := &v.rows[i]
	line := t.projection.pages[t.projection.active].lines[i]
	caret,e := tx.hit_test(&line.line,x-(v.viewport.x+12-v.scroll_x))
	if e != .None {return {},false}
	at := mv.source_of_display(&line.display,caret.byte_offset)
	if !mv.is_scalar_boundary(row.entry.content,at) {return {},false}
	return history_position(row.entry.id,row.base,u64(at))
}

@(private)
history_pointer :: proc(s: ^Owner,event: win.Pointer) -> Result {
	v := s.transcript.view
	text := clip_box({v.viewport.x+12,v.viewport.y,max(0,v.viewport.width-12),v.viewport.height},v.clip)
	if text.width <= 0 || text.height <= 0 {return {}}
	if event.kind == .Down && !contains_point(text,event.x,event.y) {return {}}
	// An empty history still owns its text area and must take focus. There is
	// no position to select or capture until an entry exists.
	if len(v.rows) == 0 {
		if event.kind == .Down {return focus_locked(s,.History)}
		return {}
	}
	x,y := clamped_point(text,event.x,event.y)
	pos,ok := history_hit(&s.transcript,x,y)
	if !ok {return {err=.Layout}}
	anchor := s.capture.anchor
	focus_redraw := false
	if event.kind == .Down {
		focused := focus_locked(s,.History)
		if focused.err != .None {return focused}
		focus_redraw = focused.redraw
		anchor = v.first if .Shift in event.modifiers && v.selected else pos
	}
	r := select_locked(s,anchor,pos)
	r.redraw = r.redraw || focus_redraw
	if r.err == .None && event.kind == .Down {
		s.capture = {true,.History,anchor}
		r.redraw = true
	}
	return r
}

@(private)
editor_pointer :: proc(s: ^Owner,event: win.Pointer) -> Result {
	focus_redraw := false
	v := s.viewport
	gutter := s.options.code.line_numbers if s.options.mode == .Code else s.options.style.gutter.enabled
	box := v.bounds
	if gutter {box.x += 40;box.width -= 40}
	clip := clip_box(box,v.clip)
	if !s.usable || clip.width <= 0 || clip.height <= 0 {return {}}
	if event.kind == .Down {
		if !contains_point(clip,event.x,event.y) {return {}}
		r := focus_locked(s,.Editor)
		if r.err != .None {return r}
		focus_redraw = r.redraw
		if mark_result := resolve_mark(s); mark_result.err != .None {
			mark_result.redraw = mark_result.redraw || focus_redraw
			return mark_result
		}
	}
	r := editor_pointer_focused(s,event,clip)
	r.redraw = r.redraw || focus_redraw
	return r
}

@(private)
editor_pointer_focused :: proc(s: ^Owner,event: win.Pointer,clip: gpu.Rect) -> Result {
	x,y := clamped_point(clip,event.x,event.y)
	if s.options.mode == .Rich {
		ev := re.Event{kind=.Drag,x=x,y=y,mods=event.modifiers}
		if event.kind == .Down {ev.kind = .Down}
		r := panel_dispatch(s,ev)
		if event.kind == .Up && r.err == .None {
			// The panel's Up ends capture but does not hit-test the release
			// point. Apply the final drag first, then propagate release errors.
			up := panel_dispatch(s,{kind=.Up,x=x,y=y,mods=event.modifiers})
			r.handled = r.handled || up.handled
			r.changed = r.changed || up.changed
			r.redraw = r.redraw || up.redraw
			r.err = up.err
			if up.err == .None {s.capture = {}}
		}
		if event.kind == .Down && r.err == .None {
			s.capture = {active=re.state(&s.input.panel).dragging,pane=.Editor}
			r.redraw = true
		}
		return r
	}
	cv := s.input.view
	if cv == nil {return {err=.Closed}}
	if e := prepare_input(s); e != .None {return {err=e}}
	point := ui.Point{f32(x),f32(y)}
	out: mv.Input_Result
	err: mv.Error
	#partial switch event.kind {
	case .Down: out,err = mv.pointer_down(&cv.view,point,.Shift in event.modifiers)
	case .Drag: out,err = mv.pointer_move(&cv.view,point)
	case .Up: out,err = mv.pointer_up(&cv.view,point)
	}
	if err != .None {return {err=.Layout}}
	if event.kind == .Down {s.capture = {active=out.handled,pane=.Editor}}
	return resync_after(s,{handled=out.handled,changed=out.selection_changed,redraw=out.handled})
}

pointer :: proc(c: ^Composer,event: win.Pointer) -> (outcome: Result) {
	s,e := access(c,true)
	if e != .None {return {err=e}}
	defer finish_input(s,outcome)
	if !s.active {return {}}
	if !finite_point(event.x) || !finite_point(event.y) {
		cancel_capture(s)
		return {err=.Invalid}
	}
	pane := s.capture.pane
	#partial switch event.kind {
	case .Down:
		cancel_capture(s)
		v := s.transcript.view.clip
		if contains_point(v,event.x,event.y) {pane = .History}
		else if contains_point(s.viewport.clip,event.x,event.y) {pane = .Editor}
		else {return {}}
	case .Drag,.Up:
		if !s.capture.active {return {}}
	case: return {}
	}
	r := history_pointer(s,event) if pane == .History else editor_pointer(s,event)
	if event.kind == .Up || r.err != .None {cancel_capture(s)}
	return r
}
