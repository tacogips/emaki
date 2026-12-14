package main

import "core:fmt"
import "core:os"
import l "../../odin/rich_layout"
import d "../../odin/decor"
import h "../../odin/highlight"
import r "../../odin/rich"
import v "../port_values"

check :: v.check

num :: proc(s: ^v.Stream) -> uint {
	return uint(v.take(s))
}

real :: proc(s: ^v.Stream) -> f32 {
	return transmute(f32)u32(num(s))
}

text :: proc(s: ^v.Stream) -> string {
	n := num(s)
	result := string(s.data[:n])
	s.data = s.data[n:]
	return result
}

list :: proc(s: ^v.Stream) -> []uint {
	values := make([]uint, num(s), context.temp_allocator)
	for &value in values {value = num(s)}
	return values
}

rect :: proc(s: ^v.Stream, r: l.IRect) {
	check(s, r.x)
	check(s, r.y)
	check(s, r.w)
	check(s, r.h)
}

ime :: proc(s: ^v.Stream, row: l.Ime_Row) {
	rect(s, row.rect)
	check(s, len(row.stops))
	for stop in row.stops {
		check(s, stop.offset)
		check(s, stop.x)
	}
	check(s, len(row.glyphs))
	for glyph in row.glyphs {
		check(s, glyph.bytes.from)
		check(s, glyph.bytes.to)
		check(s, glyph.x0)
		check(s, glyph.x1)
	}
}

sample :: proc(s: ^v.Stream) {
	a := context.temp_allocator
	defer free_all(a)
	src := text(s)
	anchors := make([]l.Anchor, num(s), a)
	for &anchor in anchors {
		anchor.id = v.take(s)
		anchor.pos = num(s)
	}
	parts, err := l.segment_paragraph(src, {0, uint(len(src))}, anchors, a)
	assert(err == .None)
	check(s, len(parts))
	markers := make([dynamic]l.R, 0, len(parts), a)
	for part in parts {
		check(s, part.id)
		check(s, part.bytes.from)
		check(s, part.bytes.to)
		assert((part.kind == .Block) == (part.id != 0))
		if part.kind == .Block {append(&markers, part.bytes)}
	}
	for i in 0 ..= len(src) {
		o := l.caret_owner(uint(i), markers[:])
		check(s, 2*o.index + uint(o.kind))
	}
	for _, k in markers {
		row, e := l.marker_ime_row({-3,7,32,19}, uint(k), markers[:], 1.5, a)
		assert(e == .None)
		ime(s, row)
	}
	ex, ex_err := l.expand_tabs(src, a)
	assert(ex_err == .None && ex.text == text(s))
	for i in 0 ..= len(src)+1 {
		check(s, l.display(ex, uint(i)))
		offset, ok := l.display_exact(ex, uint(i))
		check(s, offset if ok else max(uint))
	}
	for i in 0 ..= len(ex.text)+1 {check(s, l.source(ex, uint(i)))}
	stops := make([]l.Stop, num(s), a)
	for &stop in stops {
		stop.offset = num(s)
		stop.x = real(s)
	}
	gaps := list(s)
	break_after := make([]uint, len(gaps), a)
	for g,i in gaps {break_after[i] = g+1}
	wraps, wrap_err := l.wrap_breaks(stops, break_after, 27.25, a)
	assert(wrap_err == .None)
	check(s, len(wraps))
	for p in wraps {check(s,p)}
	m, me := l.justify_row_with_spacing(stops,gaps,real(s),a)
	j, je := l.justify_row(stops,gaps,stops[len(stops)-1].x,155.25,true,a)
	assert(me == .None && je == .None)
	for stop in stops {
		for mapping in ([2]l.Row_X_Map{m,j}) {
			check(s,l.x_for_byte(mapping,stop.offset))
			check(s,l.byte_for_x(mapping,stop.x))
		}
	}
	input := l.Row_Input{
		source=src, expanded=ex, display_range={0,uint(len(ex.text))},
		gaps=gaps, line_start=13, origin_x=-2.75, row_y=4.75,
		row_height=17.875, row_width=160, last_row=true,
	}
	input.selection = {num(s),num(s)}
	input.composition = {true,{num(s),num(s)}}
	input.caret = {true,num(s)}
	input.boundaries = list(s)
	input.marker_edges = list(s)
	row, re := l.build_row_geometry(input,m,a)
	assert(re == .None)
	ime(s,row.ime)
	view: l.IRect
	view.x = i32(num(s))
	view.y = i32(num(s))
	view.w = i32(num(s))
	view.h = i32(num(s))
	head := input.caret.value
	end := input.line_start + uint(len(src))
	ranges := [?]l.R{input.selection, input.composition.value, {head,head},
		{input.selection.to,input.selection.from}, {input.line_start,end}}
	for bytes in ranges {
		bounds, hit := l.ime_bounds([]l.Ime_Row{row.ime}, view, bytes)
		check(s,hit)
		if hit {rect(s,bounds)}
	}
	raw := l.Visual_Row{line=3,bytes={input.line_start,end},rect=row.ime.rect,runs=row.runs}
	clipped, ce := l.clip_rows([]l.Visual_Row{raw},view,a)
	assert(ce == .None)
	check(s,len(clipped))
	for line in clipped {
		rect(s,line.rect)
		check(s,len(line.runs))
		for run in line.runs {
			check(s,run.bytes.from)
			check(s,run.bytes.to)
			rect(s,run.rect)
			check(s,run.composing)
		}
	}
	check(s,len(row.piece_xs))
	for p in row.piece_xs {
		check(s,p.offset)
		check(s,p.x)
	}
	check(s,len(row.runs))
	for r in row.runs {
		check(s,r.bytes.from)
		check(s,r.bytes.to)
		rect(s,r.rect)
		check(s,r.composing)
	}
	check(s,row.selection.present)
	if row.selection.present {
		for x in row.selection.value {check(s,x)}
	}
	check(s,row.caret_x.present)
	if row.caret_x.present {check(s,row.caret_x.value)}
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	s := v.Stream{data=data}
	for i in 0..<1024 {
		s.index = i
		sample(&s)
	}
	for body in ([]string{"ab","a\tb","a日b","a😀b","e\u0301\t字"}) {
		span_cases(&s,body)
	}
	assert(len(s.data) == 0)
	fmt.println("Matched 1024 Rust rich rows including markers, tab boundaries, wrapping, caret and IME geometry")
}

span_cases :: proc(s: ^v.Stream, body: string) {
	a := context.temp_allocator
	ex, err := l.expand_tabs(body, a)
	assert(err == .None)
	for lo in 0..=uint(len(body)+1) {
		for hi in 0..=uint(len(body)+1) {
			s.index += 1
			for styles in ([3]l.Styles{
				{tokens=[]h.Line_Token{{from=lo,to=hi}}},
				{marks=[]d.Mark{{from=lo+7,to=hi+7}}},
				{spans=[]r.Rich_Span{{from=lo+7,to=hi+7}}},
			}) {
				runs, re := l.colored_runs(ex,7,styles,a)
				assert(re == .None)
				check(s,len(runs))
				for run in runs {check(s,run.len)}
			}
			sizes := []l.Size_Range{{{0,uint(len(body))},18},{{lo,hi},510}}
			fragments, fe := l.size_fragments(body,sizes,16,a)
			check(s,int(fe == .None))
			if fe == .None {
				check(s,len(fragments))
				for frag in fragments {
					check(s,frag.bytes.from)
					check(s,frag.bytes.to)
					check(s,frag.size)
				}
			}
		}
	}
}
