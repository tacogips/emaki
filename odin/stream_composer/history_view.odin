#+build darwin
package stream_composer

import "base:runtime"
import "core:unicode/utf8"
import "../document"
import dv "../document_view"
import mv "../metalview"
import "../stream"
import tx "../../vendor/gekko/text"

Position :: struct {id,offset: u64}
Row :: struct {
	entry: stream.Entry_View,
	base,ordinal: u64,
	lf: bool,
	selection: document.Selection,
}

@(private)
History_Line :: struct {
	sprite: ^History_Sprite,
	view: dv.View,
	display: mv.Display_Map,
	line: tx.Line,
}

@(private)
History_Page :: struct {
	rows: [512]Row,
	lines: [512]^History_Line,
	owned: [512]bool,
	count: int,
	widest: f64,
}

@(private)
History_Projection :: struct {
	pages: [2]History_Page,
	active: int,
	family: string,
	size: f64,
	map_allocator: runtime.Allocator,
	selected: bool,
	first,last: Position,
}

// Discard only owned lines. During staging, reused lines still belong to
// the old page. After commit, all ownership resides in the new page.
@(private)
page_release :: proc(p: ^History_Page,a: runtime.Allocator) {
	for line,i in p.lines[:p.count] {
		if p.owned[i] {
			uncache(line)
			tx.line_destroy(&line.line)
			mv.display_map_destroy(&line.display)
			dv.destroy(&line.view)
			free(line,a)
		}
		p.lines[i],p.owned[i],p.rows[i] = nil,false,{}
	}
	p.count,p.widest = 0,0
}

@(private)
history_shape :: proc(p: ^History_Projection, line: ^History_Line, row: ^Row,a: runtime.Allocator) -> Error {
	if e := dv.init(&line.view,a,p.map_allocator); e != .None {
		return .Allocation if e == .Out_Of_Memory else .Layout
	}
	entries := [1]stream.Entry_View{row.entry}
	if _,e := dv.set_source(&line.view,entries[:]); e != .None {
		return .Allocation if e == .Out_Of_Memory else .Layout
	}
	entry,bound := dv.entry_at(&line.view,0)
	range,valid := dv.line_range(&line.view,0)
	text,ok := dv.text(&line.view)
	if !bound || !valid || !ok || entry.id != row.entry.id || entry.role != row.entry.role ||
	   entry.streaming != row.entry.streaming || text != row.entry.content ||
	   range.from != 0 || range.to != uint(len(text)) {return .Layout}
	row.entry.content = text
	switch mv.display_map_init(&line.display,text,row.lf,a) {
	case .None:
	case .Allocation: return .Allocation
	case .Invalid_UTF8: return .Invalid
	case .Too_Large: return .Overflow
	}
	if e := tx.line_init(&line.line,line.display.display,p.family,p.size,a); e != .None {
		return .Allocation if e == .Allocation else .Layout
	}
	return .None
}

@(private)
history_relative :: proc(pos: Position,r: ^Row) -> (uint,bool) {
	if pos.id < r.entry.id || (pos.id == r.entry.id && pos.offset <= r.base) {return 0,true}
	text := r.entry.content
	if pos.id > r.entry.id || pos.offset-r.base >= u64(len(text)) {return uint(len(text)),true}
	offset := uint(pos.offset-r.base)
	return offset,utf8.valid_string(text[:offset])
}

@(private)
row_before :: proc(a,b: ^Row) -> bool {
	return a.entry.id < b.entry.id || (a.entry.id == b.entry.id && a.ordinal < b.ordinal)
}

// Both pages are sorted. Merge them in one pass and remember exactly which
// old slots would transfer ownership. Never mutate a reused view on failure.
@(private)
history_project :: proc(h: ^History,p: ^History_Projection,rank: u64,limit: int,
                        u: ^History_Update = nil) -> (err: Error) {
	old,next := &p.pages[p.active],&p.pages[1-p.active]
	if next.count != 0 {return .Busy}
	if limit < 0 || limit > len(next.rows) {return .Overflow}
	if limit == 0 {return}
	it,ok := history_cursor(h,rank,u)
	if !ok {return}
	defer if err != .None {page_release(next,h.allocator)}
	j := 0
	seg: History_Segment
	for next.count < limit && history_read(h,&it,&seg,u) {
		i := next.count
		r := &next.rows[i]
		r^ = {entry={id=seg.id,role=seg.role,streaming=seg.streaming,content=string(seg.bytes[:seg.length])},
		      base=u64(seg.base),ordinal=u64(seg.ordinal),lf=seg.lf}
		next.count += 1
		if p.selected {
			a,good_a := history_relative(p.first,r)
			b,good_b := history_relative(p.last,r)
			if !good_a || !good_b {return .Invalid}
			r.selection = {a,b}
		}
		for j < old.count && row_before(&old.rows[j],r) {j += 1}
		if j < old.count && old.rows[j].entry == r.entry && old.rows[j].base == r.base &&
		   old.rows[j].ordinal == r.ordinal && old.rows[j].lf == r.lf {
			next.lines[i] = old.lines[j]
			r.entry.content = old.rows[j].entry.content
		} else {
			line,e := new(History_Line,h.allocator)
			if e != nil {return .Allocation}
			next.lines[i],next.owned[i] = line,true
			if failure := history_shape(p,line,r,h.allocator); failure != .None {return failure}
		}
		line := next.lines[i]
		sel,live := dv.selection(&line.view)
		if !live {return .Layout}
		if sel != r.selection && dv.generation(&line.view) == max(u64) {return .Overflow}
		next.widest = max(next.widest,tx.line_metrics(&line.line).advance)
	}
	return
}

@(private)
history_publish :: proc(h: ^History,p: ^History_Projection) {
	old,next := &p.pages[p.active],&p.pages[1-p.active]
	j := 0
	for line,i in next.lines[:next.count] {
		if !next.owned[i] {
			for j < old.count && old.lines[j] != line {j += 1}
			assert(j < old.count)
			old.owned[j],next.owned[i] = false,true
			j += 1
		}
		e := dv.set_selection(&line.view,next.rows[i].selection)
		assert(e == .None)
	}
	p.active = 1-p.active
	page_release(old,h.allocator)
}
