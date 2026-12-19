#+build darwin
package rich_layout_integration

import "core:testing"
import NS "core:sys/darwin/Foundation"
import r "../../odin/rich"
import codec "../../odin/rich_codec"
import c "../../odin/rich_commands"
import l "../../odin/rich_layout"

@(test)
persisted_sizes_round_trip :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	body :: "ABCDE"
	raw := [5]r.Rich_Span{
		{from=0, to=1, font_size={true,0}},
		{from=1, to=2, font_size={true,800}},
		{from=2, to=3, font_size={true,14.5}},
		{from=3, to=4, font_size={true,24}},
		{from=4, to=5},
	}
	wire := raw
	store: r.Rich_Store
	r.store_init(&store)
	defer r.store_destroy(&store)
	if !testing.expect_value(t, r.store_restore(&store,body,raw[:],nil,nil), r.Error.None) {return}
	encoded: [2]codec.Encoded
	defer codec.encoded_destroy(&encoded[0])
	defer codec.encoded_destroy(&encoded[1])
	a := context.allocator
	w: l.Workspace
	if !testing.expect_value(t,l.workspace_init(&w,a),l.Error.None) {return}
	defer l.workspace_destroy(&w)
	expected := [5]f32{1,400,14.5,24,16}
	for pass in 0 ..< 3 {
		editor: c.Rich_Commands
		if pass == 0 {
			if !testing.expect_value(t,c.init(&editor,body,&store),c.Error.None) {return}
		} else {
			if !testing.expect_value(t,c.init(&editor,""),c.Error.None) {return}
		}
		defer c.destroy(&editor)
		if pass > 0 {
			result := c.load_json(&editor,codec.json(&encoded[pass-1]))
			if !testing.expect_value(t,result.code,codec.Error.None) {return}
		}
		spans := c.spans(&editor)
		if !testing.expect_value(t,len(spans),5) {return}
		wire_ok := true
		for span,i in spans {
			if !testing.expect_value(t,span,wire[i]) {wire_ok = false}
		}
		if !wire_ok {return}
		testing.expect_value(t,c.text(&editor),body)
		before: [5]r.Rich_Span
		copy(before[:],spans)
		tabs, te := l.expand_tabs(body,a)
		if !testing.expect_value(t,te,l.Error.None) {return}
		defer l.expanded_destroy(&tabs,a)
		sizes,se := l.size_ranges_for_segment(body,{0,5},tabs,spans,16,a)
		defer l.free_slice(sizes,a)
		if !testing.expect_value(t,se,l.Error.None) || !testing.expect_value(t,len(sizes),4) {return}
		fragments,fe := l.size_fragments(body,sizes,16,a)
		defer l.free_slice(fragments,a)
		if !testing.expect_value(t,fe,l.Error.None) || !testing.expect_value(t,len(fragments),5) {return}
		for size,i in expected {
			want := l.Size_Range{{uint(i),uint(i+1)},size}
			if i < 4 {testing.expect_value(t,sizes[i],want)}
			testing.expect_value(t,fragments[i],want)
		}
		opt := options_for(1600)
		opt.inputs.viewport = {0,0,1600,900}
		opt.inputs.wrap = false
		opt.inputs.content_key = u64(pass+1)
		opt.font.size = 16
		p: l.Plan
		defer l.plan_destroy(&p)
		if !testing.expect_value(t,l.build_commands(&p,&w,&editor,opt),l.Error.None) {return}
		v := l.view(&p)
		seen: [5]bool
		for row in v.rows {
			for piece in row.pieces {
				for glyph in piece.glyphs {
					if !testing.expect(t,int(glyph.face)<len(v.faces) && glyph.bytes.from < glyph.bytes.to && glyph.bytes.to <= 5) {return}
					for i in glyph.bytes.from ..< glyph.bytes.to {
						testing.expect_value(t,v.faces[glyph.face].size,expected[i])
						seen[i] = true
					}
				}
			}
		}
		for observed in seen {testing.expect(t,observed)}
		after := c.spans(&editor)
		if !testing.expect_value(t,len(after),5) {return}
		for span,i in after {testing.expect_value(t,span,before[i])}
		if pass < 2 {
			if !testing.expect_value(t,c.to_json(&editor,&encoded[pass]).code,codec.Error.None) {return}
		}
	}
	testing.expect_value(t,codec.json(&encoded[0]),codec.json(&encoded[1]))
}
