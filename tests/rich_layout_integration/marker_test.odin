#+build darwin
package rich_layout_integration

import "core:testing"
import NS "core:sys/darwin/Foundation"
import r "../../odin/rich"
import c "../../odin/rich_commands"
import l "../../odin/rich_layout"

@(test)
clipped_marker_ime :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	single :: "😀😀\uFFFCB"
	adjacent :: "😀😀\uFFFC\uFFFCB"
	testing.expect_value(t,c.utf16_range_to_bytes(single,{4,5}),l.R{8,11})
	testing.expect_value(t,c.bytes_range_to_utf16(single,{8,11}),c.UTF16_Range{4,5})
	elements := [2]r.Rich_Element{
		{id=7,pos=8,display=.Block,media=r.Image{"a","b"},metrics={width=300,height=100}},
		{id=9,pos=11,display=.Block,media=r.Image{"c","d"},metrics={width=300,height=100}},
	}
	w: l.Workspace
	if !testing.expect_value(t,l.workspace_init(&w,context.allocator),l.Error.None) {return}
	defer l.workspace_destroy(&w)
	for n, i in ([4]uint{8,8,11,11}) {
		p: l.Plan
		defer l.plan_destroy(&p)
		double := i == 3
		count := 2 if double else 1
		body := adjacent if double else single
		opt := options_for(300)
		opt.inputs.viewport = {0,0,300,300}
		if i == 0 {opt.inputs.viewport = {0,0,250,80}}
		opt.inputs.wrap = false
		opt.inputs.content_key = u64(i+1)
		opt.font.line_height = 20
		opt.cursor = .Bar
		if !testing.expect_value(t,l.build(&p,&w,{text=body,elements=elements[:count],selection={anchor=n,head=n}},opt),l.Error.None) {return}
		v := l.view(&p)
		live := v.inputs
		if !testing.expect(t,len(v.media)==count && len(v.raw_media)==count && len(v.rows)>=2) {return}
		testing.expect_value(t,v.media[0].id,u64(7))
		testing.expect_value(t,v.raw_media[0].id,u64(7))
		first := v.rows[1]
		testing.expect(t,first.block.present && first.block.value==7)
		if !testing.expect_value(t,len(first.ime.glyphs),1) {return}
		testing.expect_value(t,first.ime.glyphs[0].bytes,l.R{8,11})
		if i == 0 {
			testing.expect_value(t,v.raw_media[0].rect,l.IRect{0,20,250,100})
			testing.expect_value(t,v.media[0].rect,l.IRect{0,20,250,60})
			rect, ok := l.ime_bounds_window(&p,live,{4,5},{})
			testing.expect(t,ok)
			testing.expect_value(t,rect,l.Rect{0,20,250,60})
			continue
		}
		clipped, found := l.ime_bounds([]l.Ime_Row{{l.row_ime_rect(v, 1), first.ime.stops, first.ime.glyphs}},{0,0,250,80},{8,11})
		testing.expect(t,found)
		testing.expect_value(t,clipped,l.IRect{0,20,250,60})
		painted := 0
		for row, index in v.rows {
			caret := l.row_caret(v, index)
			if caret.present {
				painted += 1
				testing.expect(t,row.block.present && row.block.value == (9 if double else 7))
				testing.expect_value(t,caret.value.x,f32(298 if n==11 && !double else 0))
			}
			if !row.block.present {
				for stop in row.ime.stops {
					testing.expect(t,stop.offset!=8 && stop.offset!=11 && (!double || stop.offset!=14))
				}
			}
		}
		testing.expect_value(t,painted,1)
		if !testing.expect_value(t,len(first.ime.stops),1 if double else 2) {return}
		testing.expect_value(t,first.ime.stops[0],l.Ime_Stop{8,0})
		if double {
			if !testing.expect(t,len(v.rows)>=3 && len(v.rows[2].ime.stops)==2) {return}
			testing.expect_value(t,v.rows[2].ime.stops[0],l.Ime_Stop{11,0})
			testing.expect_value(t,v.rows[2].ime.stops[1],l.Ime_Stop{14,298})
			hit, ok := l.hit_test(&p,live,{270,60})
			testing.expect(t,ok && hit.media.present && hit.media.value==7)
			testing.expect_value(t,hit.position.offset,uint(11))
			testing.expect_value(t,hit.position.units,uint(5))
		} else {
			testing.expect_value(t,first.ime.stops[1],l.Ime_Stop{11,298})
		}
		origin := l.Point{11.25,9.5}
		for edge in 0 ..< 2 {
			unit := uint(4+edge+count-1)
			rect, ok := l.ime_bounds_window(&p,live,{unit,unit},origin)
			testing.expect(t,ok)
			testing.expect_value(t,rect,l.Rect{origin.x+298*f32(edge),origin.y+20+100*f32(count-1),0,100})
			back, valid := l.character_index_window(&p,live,{rect.x,rect.y+rect.h/2},origin)
			testing.expect(t,valid)
			testing.expect_value(t,back,unit)
		}
		stale := live
		stale.content_key += 1
		_, stale_hit := l.hit_test(&p,stale,{270,60})
		_, stale_bounds := l.ime_bounds_window(&p,stale,{5,5},origin)
		testing.expect(t,!stale_hit && !stale_bounds)
	}
}
