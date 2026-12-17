#+build darwin
package stream_composer

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import doc "../document"
import ed "../editor"
import hm "../heightmap"
import ms "../mac/sync"
import mv "../metalview"
import rl "../rich_layout"
import ime "../../vendor/gekko/ime"
import win "../../vendor/gekko/window"
import gpu "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"

@(private)
current_input :: proc(s: ^Owner) -> bool {
	if s == nil || !s.usable || s.host.window == nil || responder(s.host.native.view) != s {return false}
	m,ok := win.current_metrics(s.host.window)
	if !ok || m != s.viewport.metrics {return false}
	b := intrinsics.objc_send(NS.Rect,(^NS.Object)(s.host.native.view),"bounds")
	return f64(b.size.width) == m.width && f64(b.size.height) == m.height
}

// Reject malformed native text measurements before clipping; min/max may
// otherwise turn a NaN into an apparently valid screen rectangle.
@(private)
clip_native_candidate :: proc(r: rl.Rect, clip: gpu.Rect) -> (gpu.Rect,bool) {
 box := gpu.Rect{f64(r.x),f64(r.y),f64(r.w),f64(r.h)}
 if !valid_box(box) || !valid_box(clip) {return {},false}
 box.width = max(box.width,1)
 clipped := clip_box(box,clip)
 return clipped,clipped.width > 0 && clipped.height > 0
}

@(private)
valid_screen_rect :: proc(r: NS.Rect) -> bool {
 x,y,w,h := f64(r.origin.x),f64(r.origin.y),f64(r.size.width),f64(r.size.height)
 return finite_point(x) && finite_point(y) && finite_point(w) && finite_point(h) &&
        w > 0 && h > 0 && finite_point(x+w) && finite_point(y+h)
}

// Both layout engines use top-left points. AppKit's view, window and
// screen spaces can have different origins, even on the same display.
@(private)
to_screen :: proc(user: rawptr,r: rl.Rect) -> (ime.Rect,bool) {
	s := (^Owner)(user)
	if !current_input(s) {return {},false}
	v := s.viewport
	clipped,visible := clip_native_candidate(r,v.clip)
	if !visible {return {},false}
	view := (^NS.Object)(s.host.native.view)
	b := intrinsics.objc_send(NS.Rect,view,"bounds")
	origin := NS.Point{b.origin.x+clipped.x,b.origin.y+clipped.y}
	if !intrinsics.objc_send(bool,view,"isFlipped") {
		x,y,ok := win.from_top_left(clipped.x,clipped.y+clipped.height,b.origin.x,b.origin.y,v.metrics.width,v.metrics.height)
		if !ok {return {},false}
		origin = {x,y}
	}
	local := NS.Rect{origin=origin,size={clipped.width,clipped.height}}
	wr := intrinsics.objc_send(NS.Rect,view,"convertRect:toView:",local,(^NS.Object)(nil))
	rect := intrinsics.objc_send(NS.Rect,(^NS.Object)(s.host.native.window),"convertRectToScreen:",wr)
	if !valid_screen_rect(rect) {return {},false}
	return {rect.origin.x,rect.origin.y,rect.size.width,rect.size.height},true
}

@(private)
finite_screen_point :: proc(p: ime.Point) -> bool {
	return finite_point(p.x) && finite_point(p.y)
}

// A finite AppKit point may overflow when narrowed to the layout ABI.
@(private)
layout_point :: proc(x,y: f64) -> (rl.Point,bool) {
 if !finite_point(x) || !finite_point(y) || abs(x) > f64(max(f32)) || abs(y) > f64(max(f32)) {return {},false}
 return {f32(x),f32(y)},true
}

@(private)
from_screen :: proc(user: rawptr,p: ime.Point) -> (rl.Point,bool) {
	s := (^Owner)(user)
	// AppKit callers can supply arbitrary coordinates. Do not pass non-finite
	// values into native conversion or into the layout engine.
	if !finite_screen_point(p) || !current_input(s) {return {},false}
	view := (^NS.Object)(s.host.native.view)
	win_rect := intrinsics.objc_send(NS.Rect,(^NS.Object)(s.host.native.window),"convertRectFromScreen:",NS.Rect{origin={p.x,p.y}})
	pt := intrinsics.objc_send(NS.Point,view,"convertPoint:fromView:",win_rect.origin,(^NS.Object)(nil))
	b := intrinsics.objc_send(NS.Rect,view,"bounds")
	x,y := f64(pt.x-b.origin.x),f64(pt.y-b.origin.y)
	if !intrinsics.objc_send(bool,view,"isFlipped") {
		m := s.viewport.metrics
		ok: bool
		x,y,ok = win.to_top_left(pt.x,pt.y,b.origin.x,b.origin.y,m.width,m.height)
		if !ok {return {},false}
	}
	if !finite_point(x) || !finite_point(y) || !contains_point(s.viewport.clip,x,y) {return {},false}
	return layout_point(x,y)
}

@(private)
code_geometry :: proc(sync: ^ms.Sync) -> ^Owner {
	s := (^Owner)(sync.owner)
	if !current_input(s) || sync != &s.input.input.code || sync.dead || !sync.proj.valid ||
	   sync.proj.joined || sync.proj.base < 0 || sync.proj.rev != ed.engine_revision(&s.input.code) {return nil}
	cv := s.input.view
	if cv == nil {return nil}
	p := input_params(s)
	if !cv.focused || !mv.geometry_fresh(&cv.view,p) {
		if prepare_input(s) != .None || !mv.geometry_fresh(&cv.view,p) {return nil}
	}
	return s
}

// Candidate geometry must stay inside the text content, including when a
// scrolled row is only partly visible or the gutter occupies the pane.
@(private)
clip_code_caret :: proc(r: rl.Rect, content: ui.Rect) -> (rl.Rect, bool) {
	box := gpu.Rect{f64(r.x), f64(r.y), f64(r.w), f64(r.h)}
	viewport := gpu.Rect{f64(content.left), f64(content.top), f64(content.width), f64(content.height)}
	// Refuse malformed measurement results before min/max clipping can turn
	// a non-finite coordinate into apparently valid screen geometry.
	if !valid_box(box) || !valid_box(viewport) {return {}, false}
	clipped := clip_box(box, viewport)
	if clipped.width <= 0 || clipped.height <= 0 {return {}, false}
	return {f32(clipped.x), f32(clipped.y), f32(clipped.width), f32(clipped.height)}, true
}

@(private)
code_caret :: proc(user: rawptr,_: ime.View,lo,hi: int) -> (ime.Rect,int,bool) {
	sync := (^ms.Sync)(user)
	s := code_geometry(sync)
	if s == nil || lo < 0 || hi < lo || hi > sync.proj.length {return {},lo,false}
	engine := &s.input.code
	v := &s.input.view.view
	base := sync.proj.base
	d := ed.engine_doc(engine)
	row := doc.document_line_at_offset(d,uint(base+lo))
	span := doc.document_line_range(d,row)
	end := min(hi,int(span.to)-base)
	if end < lo || (hi > lo && end == lo) {return {},lo,false}
	src := doc.document_line_text(d,row)
	a,ok := mv.shaper_measure(&v.ctx,row,src,uint(base+lo)-span.from)
	if !ok {return {},lo,false}
	b := a
	if end > lo {
		b,ok = mv.shaper_measure(&v.ctx,row,src,uint(base+end)-span.from)
		if !ok {return {},lo,false}
	}
	c := mv.committed_content(v)
	top,height := mv.row_band(ed.engine_heightmap(engine),c.top,ed.engine_scroll_top(engine),row)
	local,visible := clip_code_caret({c.left+min(a,b),top,max(abs(b-a),1),height},c)
	if !visible {return {},lo,false}
	rect,found := to_screen(s,local)
	return rect,end,found
}

@(private)
code_hit :: proc(user: rawptr,_: ime.View,p: ime.Point) -> (int,bool) {
	sync := (^ms.Sync)(user)
	s := code_geometry(sync)
	if s == nil {return 0,false}
	pt,ok := from_screen(s,p)
	if !ok {return 0,false}
	engine := &s.input.code
	v := &s.input.view.view
	c := mv.committed_content(v)
	if pt.x < c.left || pt.x >= c.left+c.width || pt.y < c.top || pt.y >= c.top+c.height {return 0,false}
	scroll := ed.engine_scroll_top(engine)
	heights := ed.engine_heightmap(engine)
	row,_ := hm.line_at_height(heights,pt.y-c.top+scroll)
	top,height := mv.row_band(heights,c.top,scroll,row)
	if pt.y < top || pt.y >= top+height {return 0,false}
	d := ed.engine_doc(engine)
	local,found := mv.shaper_hit(&v.ctx,row,doc.document_line_text(d,row),pt.x-c.left)
	if !found {return 0,false}
	at := int(doc.document_line_range(d,row).from+local)-sync.proj.base
	return at,at >= 0 && at <= sync.proj.length
}

// AppKit may synchronously query geometry during invalidation. Publish
// the new projection and end mutation first, then allow read-only queries.
@(private)
finish_input :: proc(s: ^Owner,r: Result) {
	s.phase = .Idle
	if (!r.changed && !r.redraw) || s.host.window == nil || s.host.invalidating {return}
	s.host.invalidating = true
	defer s.host.invalidating = false
	view := (^NS.Object)(s.host.native.view)
	ctx := intrinsics.objc_send(^NS.Object,view,"inputContext")
	if ctx != nil {intrinsics.objc_send(nil,ctx,"invalidateCharacterCoordinates")}
}
