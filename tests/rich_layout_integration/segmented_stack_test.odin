#+build darwin
package rich_layout_integration

import "core:testing"
import NS "core:sys/darwin/Foundation"
import r "../../odin/rich"
import l "../../odin/rich_layout"

@(test)
segmented_stack :: proc(test: ^testing.T) {
	text := "A\uFFFCB\uFFFCC"
	anchors := []l.Anchor{{2,5},{7,1},{9,1},{10,2},{11,max(uint)},{12,4}}
	segments, err := l.segment_paragraph(text, {0,uint(len(text))}, anchors, context.allocator)
	defer l.free_slice(segments, context.allocator)
	if !testing.expect_value(test, err, l.Error.None) {return}
	if !testing.expect_value(test, len(segments), 5) {return}
	expected := [5]l.Segment{{.Text,{0,1},0},{.Block,{1,4},7},{.Text,{4,5},0},{.Block,{5,8},2},{.Text,{8,9},0}}
	for segment, i in segments {testing.expect_value(test, segment, expected[i])}
	adjacent := "\uFFFC\uFFFC"
	adjacent_anchors := []l.Anchor{{7,0},{9,0},{2,3}}
	adjacent_segments, adjacent_err := l.segment_paragraph(adjacent, {0,uint(len(adjacent))}, adjacent_anchors, context.allocator)
	defer l.free_slice(adjacent_segments, context.allocator)
	if !testing.expect_value(test, adjacent_err, l.Error.None) {return}
	if testing.expect_value(test, len(adjacent_segments), 2) {
		testing.expect_value(test, adjacent_segments[0], l.Segment{.Block,{0,3},7})
		testing.expect_value(test, adjacent_segments[1], l.Segment{.Block,{3,6},2})
	}
	invalid_text := "A😀Z"
	invalid_anchors := []l.Anchor{{1,0},{2,1},{3,2},{4,max(uint)}}
	for i in 0 ..< len(invalid_anchors) {
		invalid_segments, invalid_err := l.segment_paragraph(invalid_text, {0,uint(len(invalid_text))}, invalid_anchors[i:i+1], context.allocator)
		defer l.free_slice(invalid_segments, context.allocator)
		if !testing.expect_value(test, invalid_err, l.Error.None) {return}
		if testing.expect_value(test, len(invalid_segments), 1) {
			testing.expect_value(test, invalid_segments[0], l.Segment{.Text,{0,uint(len(invalid_text))},0})
		}
	}
	middle_text := "A\uFFFCB"
	middle_anchors := []l.Anchor{{3,0},{7,1},{9,1},{4,2},{5,max(uint)}}
	middle, middle_err := l.segment_paragraph(middle_text, {0,uint(len(middle_text))}, middle_anchors, context.allocator)
	defer l.free_slice(middle, context.allocator)
	if !testing.expect_value(test, middle_err, l.Error.None) {return}
	if !testing.expect_value(test, len(middle), 3) {return}
	expected_middle := [3]l.Segment{{.Text,{0,1},0},{.Block,{1,4},7},{.Text,{4,5},0}}
	expected_y := [3]f32{5,17,36}
	stack := l.Paragraph_Stack{5,0}
	for segment, i in middle {
		testing.expect_value(test, segment, expected_middle[i])
		testing.expect_value(test, l.stack_y(stack), expected_y[i])
		if segment.kind == .Block {
			next, box := l.push_block(stack, 10, 80, 19)
			testing.expect_value(test, box, l.IRect{10,17,80,19})
			stack = next
		} else {
			stack = l.push_text(stack, 12)
		}
	}
	testing.expect_value(test, stack.height, f32(43))

	// Invalid paragraph ranges and malformed UTF-8 must be rejected before
	// segmentation can publish any borrowed or allocated result.
	for bad in ([3]l.R{{2,1},{0,uint(len(text))+1},{max(uint),max(uint)}}) {
		rejected, reject_err := l.segment_paragraph(text, bad, anchors, context.allocator)
		testing.expect_value(test, reject_err, l.Error.Invalid_Data)
		testing.expect_value(test, len(rejected), 0)
		l.free_slice(rejected, context.allocator)
	}
	malformed_bytes := []u8{0xff}
	malformed := string(malformed_bytes)
	rejected, reject_err := l.segment_paragraph(malformed, {0,1}, nil, context.allocator)
	testing.expect_value(test, reject_err, l.Error.Invalid_Utf8)
	testing.expect_value(test, len(rejected), 0)
	l.free_slice(rejected, context.allocator)
	native_duplicate_anchor_stack(test)
}

@(private)
native_duplicate_anchor_stack :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	elements := []r.Rich_Element{
		{id=3, pos=0, display=.Block, media=r.Image{"a", "b"}, metrics={width=80,height=19}},
		{id=7, pos=1, display=.Block, media=r.Image{"a", "b"}, metrics={width=80,height=19}},
		{id=9, pos=1, display=.Block, media=r.Image{"a", "b"}, metrics={width=80,height=29}},
		{id=4, pos=2, display=.Block, media=r.Image{"a", "b"}, metrics={width=80,height=19}},
	}
	options := options_for(80)
	options.inputs.viewport = {10,5,80,100}
	options.inputs.wrap = false
	options.font.line_height = 12
	if !testing.expect_value(test, l.build(&p, &w, {text="A\uFFFCB", elements=elements}, options), l.Error.None) {return}
	result := l.view(&p)
	if !testing.expect_value(test, len(result.media), 1) {return}
	testing.expect_value(test, result.media[0].id, u64(7))
	testing.expect_value(test, result.media[0].rect, l.IRect{10,17,80,19})
	if testing.expect_value(test, len(result.raw_media), 1) {
		testing.expect_value(test, result.raw_media[0].id, u64(7))
		testing.expect_value(test, result.raw_media[0].rect, l.IRect{10,17,80,19})
	}
	if testing.expect_value(test, l.line_count(result), 1) {testing.expect_value(test, l.line_height(result, 0), f32(43))}
	if testing.expect_value(test, len(result.rows), 3) {
		ranges := [3]l.R{{0,1},{1,4},{4,5}}
		ys := [3]f32{5,17,36}
		for row, i in result.rows {
			testing.expect_value(test, row.segment, ranges[i])
			testing.expect_value(test, l.row_top(result, i), ys[i])
		}
		for index in ([2]int{0,2}) {
			row := result.rows[index]
			count := 0
			for piece in row.pieces {
				for glyph in piece.glyphs {
					testing.expect_value(test, glyph.bytes, ranges[index])
					count += 1
				}
			}
			testing.expect(test, count>0)
			primary: [2]l.Position
			n := 0
			for pos in row.positions {
				if pos.secondary {continue}
				if !testing.expect(test,n<2) {return}
				primary[n] = pos
				n += 1
			}
			if !testing.expect_value(test,n,2) {return}
			x0, x1 := primary[0].x, primary[1].x
			if !testing.expect(test,x0>=10 && x0<x1 && x1<=90) {return}
			for pos,i in primary {
				byte, unit := ranges[index].from+uint(i), uint(index+i)
				testing.expect_value(test,pos.offset,byte)
				testing.expect_value(test,pos.units,unit)
				x := x0+(x1-x0)*(0.25+0.5*f32(i))
				hit, ok := l.hit_test(&p,result.inputs,{x,l.row_top(result, index)+6})
				testing.expect(test,ok && !hit.media.present)
				testing.expect_value(test,hit.row,uint(index))
				testing.expect_value(test,hit.position.offset,byte)
				testing.expect_value(test,hit.position.units,unit)
			}
		}
		block, ok := l.hit_test(&p,result.inputs,{11,20})
		testing.expect(test,ok && block.row==1 && block.media.present && block.media.value==7)
	}
	unsorted := []r.Rich_Element{
		{id=2,pos=5,display=.Block,media=r.Image{"a","b"},metrics={width=80,height=19}},
		elements[1], elements[2], elements[3],
		{id=11,pos=max(uint),display=.Block,media=r.Image{"a","b"},metrics={width=80,height=19}},
		{id=12,pos=4,display=.Block,media=r.Image{"a","b"},metrics={width=80,height=19}},
	}
	unsorted[3].id = 10
	options.inputs.content_key += 1
	if !testing.expect_value(test,l.build(&p,&w,{text="A\uFFFCB\uFFFCC",elements=unsorted},options),l.Error.None) {return}
	large := l.view(&p)
	if !testing.expect(test,len(large.rows)==5 && len(large.media)==2) {return}
	testing.expect_value(test,large.media[0].id,u64(7))
	testing.expect_value(test,large.media[1].id,u64(2))
	for interval,i in ([5]l.R{{0,1},{1,4},{4,5},{5,8},{8,9}}) {
		testing.expect_value(test,large.rows[i].segment,interval)
	}
}
