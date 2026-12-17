#+build darwin
package stream_composer

import "base:runtime"
import "core:math"
import gpu "../../vendor/gekko/gpu"
import win "../../vendor/gekko/window"

History_View :: struct {
	rows: []Row,
	viewport, clip: gpu.Rect,
	generation: u64,
	anchor: Position,
	residual, scroll_x, max_x: f64,
	following, selected: bool,
	first,last: Position,
}

@(private)
Transcript :: struct {
	history: History,
	projection: History_Projection,
	view: History_View,
	ordinal: int,
	top: u64,
	fraction: f64,
}

@(private)
transcript_init :: proc(t: ^Transcript,family: string,size: f64,a,maps: runtime.Allocator) {
	history_init(&t.history,a)
	t.projection.family,t.projection.size,t.projection.map_allocator = family,size,maps
	t.view.following = true
}

@(private)
transcript_destroy :: proc(t: ^Transcript) {
	for &page in t.projection.pages {page_release(&page,t.history.allocator)}
	history_destroy(&t.history)
	t^ = {}
}

@(private)
scroll_points :: proc(top: u64,frac,delta: f64) -> (u64,f64) {
	// Split the small wheel delta before combining it with the potentially
	// very large integer document position.
	if delta >= f64(max(i64)) {return max(u64),0}
	if delta <= -f64(max(i64)) {return 0,0}
	d := i64(delta)
	f := frac+(delta-f64(d))
	if f < 0 {d -= 1; f += 1}
	if f >= 1 {d += 1; f -= 1}
	if d >= 0 {
		step := u64(d)
		if top > max(u64)-step {return max(u64),0}
		return top+step,f
	}
	step := u64(-d)
	if top < step {return 0,0}
	return top-step,f
}

@(private)
finite_point :: proc(x: f64) -> bool {return !math.is_inf(x) && !math.is_nan(x)}

// Stage layout against the future tree. Publishing after the stream write
// needs no allocation. The old projection remains readable on every error.
@(private)
transcript_apply :: proc(t: ^Transcript,viewport: gpu.Rect,update: ^History_Update = nil,
                         wheel: win.Scroll = {}) -> Error {
	h,p := &t.history,&t.projection
	v := t.view
	if v.generation == max(u64) {return .Overflow}
	if !finite_point(viewport.x) || !finite_point(viewport.y) ||
	   !finite_point(viewport.width) || !finite_point(viewport.height) ||
	   !finite_point(viewport.x+viewport.width) || !finite_point(viewport.y+viewport.height) ||
	   viewport.width < 0 || viewport.height < 0 {return .Invalid}
	if viewport.height > 509*20 {return .Overflow}
	unit := 1.0 if wheel.precise else 20.0
	dx,dy := wheel.dx*unit,wheel.dy*unit
	if .Shift in wheel.modifiers && dx == 0 {dx,dy = dy,0}
	if !finite_point(dx) || !finite_point(dy) || !finite_point(v.scroll_x-dx) {return .Invalid}
	total := h.total
	if update != nil {
		if err := history_stage(h,update); err != .None {return err}
		total += update.rows
	}
	if v.viewport != viewport {v.clip = viewport}
	v.viewport = viewport
	v.generation += 1
	want,frac := t.top,t.fraction
	if !v.following && update != nil {
		entry,ordinal := int(v.anchor.id),t.ordinal
		if len(v.rows) == 0 {
			// A suspended pane has no published row. Recover its anchor
			// from the committed tree before applying the staged prefix.
			found: bool
			entry,ordinal,found = history_seek(h,t.top/20)
			if !found {return .Invalid}
		}
		rank := history_prefix(h,entry,update)+u64(ordinal)
		want = rank*20+t.top%20
	}
	if dy != 0 {
		want,frac = scroll_points(want,frac,-dy)
		v.following = false
	}
	height := u64(viewport.height)
	f := viewport.height-f64(height)
	top,res,_ := clamp_position(want,total*20,height,frac,f,v.following)
	bottom,tail,_ := clamp_position(0,total*20,height,0,f,true)
	v.following = top == bottom && res == tail
	first := top/20
	limit := 0
	if viewport.height > 0 && viewport.width > 12 {
		limit = int(math.ceil((viewport.height+f64(top%20)+res)/20))+1
		if first > 0 {first -= 1; limit += 1}
	}
	if err := history_project(h,p,first,limit,update); err != .None {return err}
	next := &p.pages[1-p.active]
	v.rows = next.rows[:next.count]
	v.max_x = max(0,next.widest-max(0,viewport.width-12))
	v.scroll_x = clamp(v.scroll_x-dx,0,v.max_x)
	v.selected,v.first,v.last = p.selected,p.first,p.last
	v.anchor,v.residual = {},0
	ordinal := 0
	if len(v.rows) != 0 {
		row := &v.rows[int(top/20-first)]
		v.anchor = {row.entry.id,row.base}
		v.residual = f64(top%20)+res
		ordinal = int(row.ordinal)
	}
	if update != nil {
		if err := history_commit(h,update); err != .None {
			page_release(next,h.allocator)
			return err
		}
	}
	t.view,t.ordinal,t.top,t.fraction = v,ordinal,top,res
	history_publish(h,p)
	return .None
}

@(private)
transcript_start :: proc(t: ^Transcript) -> (u64,Error) {
	u := History_Update{kind=.Start}
	err := transcript_apply(t,t.view.viewport,&u)
	if err != .None {return 0,err}
	return u64(u.index),.None
}

@(private)
transcript_chunk :: proc(t: ^Transcript,id: u64,chunk: string,finish: bool) -> (bool,Error) {
	s := &t.history.store
	if finish {
		if !assistant_finish_target(s,id) {return false,.None}
	} else {
		live,e := assistant_append_target(s,id,chunk)
		if e != .None {return false,.Invalid}
		if !live || len(chunk) == 0 {return live,.None}
	}
	u := History_Update{index=int(id),chunk=chunk}
	u.kind = .Finish if finish else .Append
	err := transcript_apply(t,t.view.viewport,&u)
	return err == .None,err
}
