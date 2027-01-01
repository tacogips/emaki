#+build darwin
package paint

import controls "../../controls"
import measure "../../controls/measure"
import "base:runtime"
import "core:unicode/utf8"
import widgets ".."
import decor "../../decor"
import atlas "../../gekko/atlas"
import gpu "../../gekko/gpu"
import shapes "../../gekko/shapes"
import text "../../gekko/text"

Ticket :: struct {owner: ^View, serial: u64}
Work :: struct {
	fill_instances, fill_draws, fill_uploads: u64,
	lines, rasters, atlas_uploads: u64,
	stats: atlas.Stats,
}

@(private)
Colors :: struct {selected,base,hover,ink: decor.Rgba}

@(private)
release_arrays :: proc(s: ^Slot,a: runtime.Allocator) {
	delete(s.fills,a)
	delete(s.indices,a)
	delete(s.draws,a)
	s.fills,s.indices,s.draws = nil,nil,nil
	s.nf,s.nd = 0,0
}

@(private)
reserve_arrays :: proc(s: ^Slot,n: int,a: runtime.Allocator) -> widgets.Error {
	s.nf,s.nd = 0,0
	if n <= len(s.fills) {return .None}
	if n > max(int)/size_of(shapes.Inst) || n > max(int)/size_of(atlas.Draw) {return .Capacity}
	release_arrays(s,a)
	ok := false
	defer if !ok {release_arrays(s,a)}
	err: runtime.Allocator_Error
	s.fills,err = make([]shapes.Inst,n,a)
	if err != nil {return .Allocation}
	s.indices,err = make([]int,n,a)
	if err != nil {return .Allocation}
	s.draws,err = make([]atlas.Draw,n,a)
	if err != nil {return .Allocation}
	ok = true
	return .None
}

@(private)
color :: proc(c: Colors,b: widgets.Box,obs: widgets.Snapshot) -> decor.Rgba {
	base := c.selected if b.selected else c.base
	if b.disabled {return decor.rgba_mul_alpha(base,0.5)}
	if obs.pressed == b.id {
		out := c.hover
		for i in 0..<3 {out[i] *= 0.8}
		return out
	}
	return c.hover if obs.hot == b.id else base
}

// Valid for one prepare call only. Family, size, scale and palette are
// fixed for the call. Never retain borrowed label bytes in a render slot.
@(private)
Last_Label :: struct {
	valid, disabled: bool,
	metrics: controls.Text,
	owner: int,
	bearing, extent, crop: [2]int,
	draw: atlas.Draw,
}

@(private)
label :: proc(d: ^View_Data,s: ^Slot,line: ^text.Line,b: widgets.Box,clip: [4]int,scale, cap: int,
              shelf: ^Shelf,work: ^Work,owner: int,last: ^Last_Label) -> widgets.Error {
	ink := s.colors.ink
	if b.disabled {ink = decor.rgba_mul_alpha(ink,0.5)}
	bm: text.Bitmap
	f := f64(scale)
	box := controls.Rect{f64(b.rect.left), f64(b.rect.top), f64(b.rect.width), f64(b.rect.height)}
	spec := controls.Spec{align = .Start, pad = controls.WIDGET_PAD}
	if last.valid && last.disabled == b.disabled && last.owner == owner {
		p := controls.place(box, last.metrics, spec, {f, f})
		pen := [2]int{int(p.pen.x*f), int(p.pen.y*f)}
		// Recalculate the crop in bitmap coordinates. A partial upload can
		// serve a smaller cut, but must never supply pixels it does not own.
		placed := pen + last.bearing
		start := [2]int{max(0,clip[0]-placed.x),max(0,clip[1]-placed.y)}
		end := [2]int{min(last.extent.x,clip[2]-placed.x),min(last.extent.y,clip[3]-placed.y)}
		if start.x >= end.x || start.y >= end.y {return .None}
		delta := start - last.crop
		if delta.x >= 0 && delta.y >= 0 &&
		   end.x-last.crop.x <= int(last.draw.size.x) && end.y-last.crop.y <= int(last.draw.size.y) {
			draw := last.draw
			draw.atlas += [2]i32{i32(delta.x),i32(delta.y)}
			draw.size = {i32(end.x-start.x),i32(end.y-start.y)}
			draw.origin = {i32(placed.x+start.x),i32(placed.y+start.y)}
			s.draws[s.nd] = draw
			s.nd += 1
			return .None
		}
	}
	work.rasters += 1
	if err := text.rasterize(&bm,line,ink,{f,f},d.allocator); err != .None {
		if err == .Allocation {return .Allocation}
		return .Text
	}
	defer text.bitmap_destroy(&bm)
	if text.bitmap_empty(&bm) {return .None}
	m := measure.of_bitmap(text.line_metrics(line), &bm, cap, ink[3])
	p := controls.place(box, m, spec, {f, f})
	left,top := int(p.pen.x*f)+bm.left,int(p.pen.y*f)+bm.top
	x0,y0 := max(left,clip[0]),max(top,clip[1])
	x1,y1 := min(left+bm.width,clip[2]),min(top+bm.height,clip[3])
	if x0 >= x1 || y0 >= y1 {return .None}
	w,h := x1-x0,y1-y0
	if bm.stride <= 0 || bm.width > bm.stride/4 || bm.height > len(bm.pixels)/bm.stride {return .Text}
	offset := (y0-top)*bm.stride+(x0-left)*4
	if (h-1)*bm.stride + w*4 > len(bm.pixels)-offset {return .Text}
	region,ok := shelf_reserve(shelf,w,h)
	if !ok {return .Capacity}
	if s.page.tex == nil && atlas.create(&d.pipeline,&s.page,{4096,4096}) != .None {return .GPU}
	if atlas.upload(&d.pipeline,&s.page,region,bm.pixels,offset,bm.stride) != .None {return .GPU}
	work.atlas_uploads += 1
	s.draws[s.nd] = {atlas={i32(region.x),i32(region.y)},size={i32(w),i32(h)},origin={i32(x0),i32(y0)},
	                  scissor={0,0,u32(s.pixels.x),u32(s.pixels.y)}}
	last^ = {valid=true, disabled=b.disabled, owner=owner, metrics=m,
	         bearing={bm.left,bm.top}, extent={bm.width,bm.height},
	         crop={x0-left,y0-top}, draw=s.draws[s.nd]}
	s.nd += 1
	return .None
}

@(private)
upload :: proc(s: ^Slot,work: ^Work) -> widgets.Error {
	if s.nf == 0 {return .None}
	_,err := shapes.upload(&s.painter,s.fills[:s.nf])
	if err == .Limit {return .Capacity}
	if err != .None {return .GPU}
	work.fill_uploads += 1
	return .None
}

@(private)
prepare_slot :: proc(d: ^View_Data,s: ^Slot,lines: ^Lines,scale: int,work: ^Work) -> widgets.Error {
	shelf: Shelf
	last: Last_Label
	cap := 0
	if len(lines.lines) > 0 {
		font: text.Font
		first := &lines.lines[0]
		err := text.font_init(&font, first.family, first.size, d.allocator)
		if err == .Allocation {return .Allocation}
		if err == .None {
			defer text.font_destroy(&font)
			cap, err = measure.cap_rows(&font, {f64(scale), f64(scale)}, d.allocator)
			if err != .None {return .Allocation}
		}
	}
	for owner,i in lines.owners {
		line := &lines.lines[owner]
		b,ok := widgets.staged_box(&d.state,i)
		if !ok {return .Scene}
		if !b.visible {continue}
		edges := [4]f32{b.bounds.x0,b.bounds.y0,b.bounds.x1,b.bounds.y1}
		clip: [4]int
		mask: [4]f32
		for x,j in edges {
			clip[j] = widgets.edge_to_pixel(i64(x*64),scale,s.pixels[j%2])
			mask[j] = f32(clip[j])
		}
		if clip[0] >= clip[2] || clip[1] >= clip[3] {continue}
		x,y := b.rect.left,b.rect.top
		f := f32(scale)
		s.indices[s.nf] = i
		s.fills[s.nf] = {box=mask,clip=mask,color=color(s.colors,b,{}),
		                 a={4*f,0,0,0},b={x*f,y*f,(x+b.rect.width)*f,(y+b.rect.height)*f}}
		s.nf += 1
		if err := label(d,s,line,b,clip,scale,cap,&shelf,work,owner,&last); err != .None {return err}
	}
	return upload(s,work)
}

update :: proc(v: ^View, viewport: [2]f64, scale: int, rows: []widgets.Row,
               palette: ^decor.Palette, family: string, size_pt: f64) -> (widgets.Result,widgets.Error) {
	if v == nil {return {},.Not_Initialized}
	out := widgets.Result{generation=v.generation}
	if v.closed {return out,.Closed}
	d := v.impl
	if d == nil {return out,.Not_Initialized}
	d.work = {}
	if d.pinned {return out,.Busy}
	if v.generation == max(u64) {return out,.Exhausted}
	if err := widgets.validate(viewport,scale,nil); err != .None {return out,err}
	if palette == nil || !palette.ready {return out,.Invalid_Palette}
	colors := Colors{palette.selection,palette.status_bg,palette.active_line,palette.text}
	for rgba in ([4]decor.Rgba{colors.selected,colors.base,colors.hover,colors.ink}) {
		for x in rgba {if !(x >= 0 && x <= 1) {return out,.Invalid_Palette}}
	}
	if !(size_pt > 0 && size_pt <= 4096) || len(family) < 0 || len(family) > 1024 ||
	   (len(family) > 0 && raw_data(family) == nil) || !utf8.valid_string(family) {return out,.Invalid_Font}
	if err := widgets.validate(viewport,scale,rows); err != .None {return out,err}
	n := 0
	for row in rows {n += len(row.items)}
	lines: Lines
	if err := lines_init(&lines,rows,n,family,size_pt,d.allocator); err != .None {return out,err}
	defer lines_destroy(&lines)
	if err := widgets.stage(&d.state,viewport,scale,rows,lines.metrics); err != .None {return out,err}
	defer if widgets.inspect(&d.state).staged {widgets.discard(&d.state)}
	s := &d.slots[1-d.live]
	if err := reserve_arrays(s,n,d.allocator); err != .None {return out,err}
	s.colors = colors
	s.pixels = {int(viewport.x*f64(scale)),int(viewport.y*f64(scale))}
	d.work.lines = u64(lines.initialized)
	if err := prepare_slot(d,s,&lines,scale,&d.work); err != .None {return out,err}
	result,err := widgets.publish(&d.state)
	if err != .None {return result,err}
	// prepare uploaded the base colors for this newly published slot.
	d.uploaded_hot,d.uploaded_pressed,d.upload_failed = 0,0,false
	d.live,v.generation = 1-d.live,result.generation
	return result,.None
}

last_update_work :: proc(v: ^View) -> Work {
	if v == nil || v.impl == nil {return {}}
	return v.impl.work
}

// No commands are emitted until both pipelines are ready. Once pinned,
// even an error must return the ticket so the host can abandon and retire.
encode :: proc(v: ^View,enc: ^gpu.Encoder,target: ^gpu.Target,pixels: [2]int) -> (ticket: Ticket,work: Work,err: widgets.Error) {
	if v == nil {return {},{},.Not_Initialized}
	if v.closed {return {},{},.Closed}
	d := v.impl
	if d == nil {return {},{},.Not_Initialized}
	if d.pinned {return {},{},.Busy}
	if v.generation == 0 {return {},{},.No_Frame}
	s := &d.slots[d.live]
	extent,ok := gpu.encoder_extent(d.renderer,enc,target)
	if !ok || extent != pixels || pixels != s.pixels {return {},{},.Invalid_Target}
	if s.nf == 0 && s.nd == 0 {return}
	if d.serial == max(u64) {return {},{},.Exhausted}
	// Intermediate events can change focus or cancel one another before
	// submission. Only the final hot and pressed owners affect fill colors.
	obs := widgets.inspect(&d.state)
	if d.upload_failed || d.uploaded_hot != u64(obs.hot) || d.uploaded_pressed != u64(obs.pressed) {
		for &fill,i in s.fills[:s.nf] {
			b,found := widgets.box(&d.state,s.indices[i])
			if !found {return {},{},.Scene}
			fill.color = color(s.colors,b,obs)
		}
		when #config(WIDGETS_TEST_HOOKS, false) {
			if encode_failpoint == 1 {d.upload_failed = true; return {},work,.GPU}
		}
		if e := upload(s,&work); e != .None {d.upload_failed = true; return {},work,e}
		d.uploaded_hot,d.uploaded_pressed,d.upload_failed = u64(obs.hot),u64(obs.pressed),false
	}
	prepared: atlas.Prepared
	if s.nd != 0 {
		when #config(WIDGETS_TEST_HOOKS, false) {if encode_failpoint == 2 {return {},work,.GPU}}
		ae: atlas.Error
		prepared,ae = atlas.preflight(&d.pipeline,enc,target,pixels,([^]atlas.Texture)(&s.page)[:1],s.draws[:s.nd])
		if ae != .None {return {},work,.GPU}
	}
	d.serial += 1
	d.pinned = true
	ticket = {owner=v,serial=d.serial}
	if s.nf > 0 {
		when #config(WIDGETS_TEST_HOOKS, false) {if encode_failpoint == 3 {return ticket,work,.GPU}}
		if !shapes.emit(&s.painter,enc,pixels,0,s.nf) {return ticket,work,.GPU}
		work.fill_instances,work.fill_draws = u64(s.nf),1
	}
	when #config(WIDGETS_TEST_HOOKS, false) {if s.nd > 0 && encode_failpoint == 4 {return ticket,work,.GPU}}
	if s.nd > 0 && atlas.emit_prepared(&prepared,0,s.nd,&work.stats) != .None {return ticket,work,.GPU}
	return
}

retire :: proc(v: ^View,ticket: Ticket) -> widgets.Error {
	if v == nil {return .Not_Initialized}
	if v.closed {return .Closed}
	d := v.impl
	if d == nil {return .Not_Initialized}
	if !d.pinned || ticket.owner != v || ticket.serial != d.serial {return .Invalid_Ticket}
	d.pinned = false
	return .None
}
