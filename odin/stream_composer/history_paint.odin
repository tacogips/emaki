#+build darwin
#+private
package stream_composer

import "base:runtime"
import gpu "../../vendor/gekko/gpu"
import tx "../../vendor/gekko/text"
import win "../../vendor/gekko/window"
import mv "../metalview"

HISTORY_BYTES :: 128*1024*1024

// A cached line and the single in-flight frame hold independent references.
// The pin list never points into a CPU page that another edit may release.
History_Sprite :: struct {
	owner: ^History_Painter,
	sprite: tx.Sprite,
	scale: [2]f64,
	bytes: int,
	cached,pinned: bool,
}
History_Painter :: struct {
	text: tx.Painter,
	a: runtime.Allocator,
	renderer: ^gpu.Renderer,
	budget,bytes,peak_bitmap,records,uploads: int,
	pins: [512]^History_Sprite,
	draws: [512]tx.Draw,
	quads: [1025]gpu.Quad,
	n,q: int,
	logical: [2]f64,
	pixels: [2]int,
	reserved: bool,
}

paint_init :: proc(p: ^History_Painter,r: ^gpu.Renderer,a: runtime.Allocator) -> Error {
	if p.renderer != nil {return .Busy}
	if !gpu.ready(r) || a.procedure == nil {return .Invalid}
	if tx.painter_init(&p.text,r,a) != .None {return .Paint}
	p.renderer,p.a,p.budget = r,a,HISTORY_BYTES
	return .None
}

sprite_collect :: proc(record: ^History_Sprite) {
	if record.pinned || record.cached {return}
	p := record.owner
	tx.sprite_destroy(&record.sprite)
	p.bytes -= record.bytes
	p.records -= 1
	free(record,p.a)
}

uncache :: proc(line: ^History_Line) {
	record := line.sprite
	if record == nil {return}
	line.sprite = nil
	record.cached = false
	sprite_collect(record)
}

// Called only after a completion fence or proof that the buffer was abandoned.
paint_release :: proc(p: ^History_Painter) {
	for i in 0..<p.n {
		record := p.pins[i]
		p.pins[i],p.draws[i] = nil,{}
		record.pinned = false
		sprite_collect(record)
	}
	p.n,p.q,p.reserved = 0,0,false
}

paint_destroy :: proc(p: ^History_Painter,t: ^Transcript) -> Error {
	if p.reserved {return .Busy}
	if p.renderer == nil {return .None}
	page := &t.projection.pages[t.projection.active]
	for line in page.lines[:page.count] {uncache(line)}
	assert(p.records == 0 && p.bytes == 0)
	tx.painter_destroy(&p.text)
	p^ = {}
	return .None
}

prepare_sprite :: proc(p: ^History_Painter,line: ^History_Line,scale: [2]f64) -> Error {
	if line.sprite != nil {return .None}
	bm: tx.Bitmap
	if e := tx.rasterize(&bm,&line.line,{0.10,0.12,0.16,1},scale,p.a); e != .None {
		return .Allocation if e == .Allocation else .Paint
	}
	defer tx.bitmap_destroy(&bm)
	p.peak_bitmap = max(p.peak_bitmap,len(bm.pixels))
	if bm.width < 0 || bm.height < 0 || p.bytes > p.budget ||
	   (bm.height > 0 && bm.width > (p.budget-p.bytes)/4/bm.height) {return .Paint}
	cost := bm.width*bm.height*4
	record,err := new(History_Sprite,p.a)
	if err != nil {return .Allocation}
	record.owner,record.bytes,record.scale = p,cost,scale
	p.bytes += cost
	p.records += 1
	if e := tx.upload(&record.sprite,&p.text,&bm); e != .None {
		sprite_collect(record)
		return .Allocation if e == .Allocation else .Paint
	}
	p.uploads += 1
	record.cached,line.sprite = true,record
	return .None
}

// Find the visible anchor rather than treating the overscan row as visible.
history_origin :: proc(v: History_View) -> (f64,bool) {
	for row,i in v.rows {
		if row.entry.id == v.anchor.id && row.base == v.anchor.offset {
			return v.viewport.y-v.residual-f64(i)*20,true
		}
	}
	return 0,false
}

history_row_box :: proc(v: History_View,top: f64) -> gpu.Rect {
	return clip_box(clip_box({v.viewport.x,top,v.viewport.width,20},v.viewport),v.clip)
}

paint_prepare :: proc(p: ^History_Painter,t: ^Transcript,m: win.Metrics) -> (err: Error) {
	if p.reserved {return .Busy}
	if p.renderer == nil || !win.metrics_valid(m) {return .Invalid}
	scale,ok := tx.scale_for_target(m.width,m.height,m.pixel_w,m.pixel_h)
	if !ok {return .Invalid}
	p.reserved = true
	defer if err != .None {paint_release(p)}
	p.logical,p.pixels = {m.width,m.height},{m.pixel_w,m.pixel_h}
	v := t.view
	// The projection ceiling is 512 rows; the pin and draw arrays are
	// preallocated for exactly that. Refuse larger views instead of
	// writing past the reserved frame storage.
	if len(v.rows) > 512 {return .Overflow}
	p.quads[0] = {v.viewport,v.clip,{0.96,0.97,0.99,1}}
	p.q = 1
	if len(v.rows) == 0 {return}
	origin,found := history_origin(v)
	if !found {return .Layout}
	page := &t.projection.pages[t.projection.active]
	if page.count != len(v.rows) {return .Layout}
	for line,i in page.lines[:page.count] {
		if line.sprite == nil {continue}
		if line.sprite.owner != p {return .Busy}
		box := history_row_box(v,origin+20*f64(i))
		text_clip := clip_box(box,{v.viewport.x+12,v.viewport.y,max(0,v.viewport.width-12),v.viewport.height})
		if line.sprite.scale != scale || text_clip.width == 0 || text_clip.height == 0 {
			uncache(line)
		}
	}
	x := v.viewport.x+12-v.scroll_x
	for row,i in v.rows {
		top := origin+20*f64(i)
		box := history_row_box(v,top)
		if box.height == 0 {continue}
		ink := [4]f32{0.26,0.35,0.49,1}
		if row.entry.role == .User {ink = {0.14,0.36,0.85,1}}
		else if row.entry.streaming {ink = {0.08,0.65,0.42,1}}
		p.quads[p.q] = {{v.viewport.x+3,top+2,5,16},box,ink}
		p.q += 1
		clip := clip_box(box,{v.viewport.x+12,v.viewport.y,max(0,v.viewport.width-12),v.viewport.height})
		// The ancestor may expose only the role strip. In that case text is
		// invisible and must not allocate, upload, or pin a sprite.
		if clip.width <= 0 || clip.height <= 0 {continue}
		line := page.lines[i]
		if e := prepare_sprite(p,line,scale); e != .None {return e}
		if row.selection.anchor != row.selection.head {
			a,ea := tx.caret_at(&line.line,mv.display_of_source(&line.display,int(row.selection.anchor)))
			b,eb := tx.caret_at(&line.line,mv.display_of_source(&line.display,int(row.selection.head)))
			if ea != .None || eb != .None {return .Layout}
			if a.x != b.x {
				p.quads[p.q] = {{x+min(a.x,b.x),top,abs(a.x-b.x),20},clip,{0.63,0.80,1,1}}
				p.q += 1
			}
		}
		record := line.sprite
		assert(!record.pinned)
		record.pinned = true
		p.pins[p.n] = record
		y := tx.baseline_y(tx.line_metrics(&line.line),top,20)
		p.draws[p.n] = {&record.sprite,{x,y},clip}
		p.n += 1
	}
	return
}

paint_encode :: proc(p: ^History_Painter,frame: win.Frame) -> Error {
	if !p.reserved || frame.renderer != p.renderer || frame.command_buffer == nil ||
	   frame.pass == nil || frame.sequence == 0 {return .Invalid}
	m := frame.metrics
	if p.logical != ([2]f64{m.width,m.height}) || p.pixels != ([2]int{m.pixel_w,m.pixel_h}) {return .Invalid}
	target := gpu.color_target(frame.pass)
	if gpu.check_overlay(p.renderer,frame.command_buffer,target,p.pixels) != .None {return .Paint}
	if p.q == 0 {return .None}
	enc := gpu.begin_preserving(frame.command_buffer,frame.pass,target)
	if enc == nil {return .Paint}
	stats: gpu.Encode_Stats
	gpu.emit_quads(p.renderer,enc,p.logical,p.pixels,p.quads[:p.q],&stats)
	gpu.end_overlay(enc)
	if tx.encode(&p.text,frame.command_buffer,target,p.logical,p.draws[:p.n]) != .None {return .Paint}
	return .None
}
