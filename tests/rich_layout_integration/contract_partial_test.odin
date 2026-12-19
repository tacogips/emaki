#+build darwin
package rich_layout_integration

import "core:testing"
import l "../../odin/rich_layout"

@(test)
segmentation_and_stack_contract_partial :: proc(test: ^testing.T) {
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
 invalid_segments, invalid_err := l.segment_paragraph(invalid_text, {0,uint(len(invalid_text))}, invalid_anchors, context.allocator)
 defer l.free_slice(invalid_segments, context.allocator)
 if !testing.expect_value(test, invalid_err, l.Error.None) {return}
 if testing.expect_value(test, len(invalid_segments), 1) {
  testing.expect_value(test, invalid_segments[0], l.Segment{.Text,{0,uint(len(invalid_text))},0})
 }
 stack := l.Paragraph_Stack{5,0}
 testing.expect_value(test, l.stack_y(stack), f32(5))
 stack = l.push_text(stack, 12)
 testing.expect_value(test, l.stack_y(stack), f32(17))
 next, box := l.push_block(stack, 10, 80, 19)
 testing.expect_value(test, box, l.IRect{10,17,80,19})
 testing.expect_value(test, l.stack_y(next), f32(36))
 stack = l.push_text(next, 12)
 testing.expect_value(test, stack.height, f32(43))
}
