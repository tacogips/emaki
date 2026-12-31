#+build darwin
package rich_layout_integration

import "core:testing"
import NS "core:sys/darwin/Foundation"
import r "../../odin/rich"
import dec "../../odin/decor"
import h "../../odin/highlight"
import l "../../odin/rich_layout"
import c "../../odin/rich_commands"

@(test)
tab_span_precedence :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	body :: "猫\tX"
	a := context.allocator
	w: l.Workspace
	if !testing.expect_value(t,l.workspace_init(&w,a),l.Error.None) {return}
	defer l.workspace_destroy(&w)
	palette: dec.Palette
	if !testing.expect_value(t,dec.palette_init(&palette),dec.Error.None) {return}
	defer dec.palette_destroy(&palette)
	palette.text = {0,0,0,1}
	if !testing.expect_value(t,dec.palette_set_token(&palette,"keyword",{0,1,1,1}),dec.Error.None) {return}
	tabs, te := l.expand_tabs(body,a)
	if !testing.expect_value(t,te,l.Error.None) {return}
	defer l.expanded_destroy(&tabs,a)
	testing.expect_value(t,tabs.text,"猫   X")
	if !testing.expect_value(t,len(tabs.boundaries),4) {return}
	for b,i in ([4]l.Boundary{{0,0},{3,3},{4,6},{5,7}}) {testing.expect_value(t,tabs.boundaries[i],b)}
	ends := [3]uint{3,6,7}
	sources := [3]l.R{{0,3},{3,4},{4,5}}
	colors := [2]l.Color{{1,1,0,1},{0.5,0,0,1}}
	lengths := [3]uint{3,3,1}
	for mode in 0 ..< 3 {
		spans := [2]r.Rich_Span{
			{from=0,to=4,bold={true,true},underline={true,true}},
			{from=3,to=4,bold={true,false},underline={true,false},color={true,{0,1,0,1}},highlight={true,{1,1,0,1}}},
		}
		if mode == 1 {
			spans[0].bold = {}
			spans[0].underline = {}
		}
		marks := [1]dec.Mark{{from=0,to=4,style={
			color=dec.Rgba{0,0,1,0.5},opacity=f32(0.5),weight=dec.Font_Weight.Bold,
			underline=dec.Underline{color={1,0,1,1},thickness=2},background=dec.Rgba{0.5,0,0,1},
		}}}
		tokens := [1]h.Line_Token{{from=0,to=5,tag="keyword"}}
		formats := [1]dec.Resolved_Line_Format{{line=0,style={opacity=f32(0.5)}}}
		if mode != 2 {formats[0].style.color = dec.Rgba{1,0,0,1}}
		pre_spans, pre_marks, pre_tokens, pre_formats := spans, marks, tokens, formats
		opt := options_for(600)
		opt.font.weight = 400
		opt.font.italic = false
		opt.inputs.wrap = false
		opt.inputs.content_key = u64(mode+1)
		opt.palette = &palette
		opt.tokens = [][]h.Line_Token{tokens[:]}
		opt.marks = marks[:]
		opt.formats = formats[:]
		store: r.Rich_Store
		r.store_init(&store)
		defer r.store_destroy(&store)
		if !testing.expect_value(t,r.store_restore(&store,body,spans[:],nil,nil),r.Error.None) {return}
		editor: c.Rich_Commands
		if !testing.expect_value(t,c.init(&editor,body,&store),c.Error.None) {return}
		defer c.destroy(&editor)
		owned_before: [2]r.Rich_Span
		if !testing.expect_value(t,len(c.spans(&editor)),2) {return}
		copy(owned_before[:],c.spans(&editor))
		p: l.Plan
		defer l.plan_destroy(&p)
		if !testing.expect_value(t,l.build_commands(&p,&w,&editor,opt),l.Error.None) {return}
		v := l.view(&p)
		if !testing.expect_value(t,len(v.rows),1) {return}
		row := v.rows[0]
		want := [3]l.Style{
			{weight=700,color={0,0,1,0.125},underline={true,{{0,0,1,0.25},1}}},
			{weight=400,color={0,1,0,0.5}},
			{weight=400,color={1,0,0,0.5}},
		}
		if mode == 1 {want[0].underline = {true,{{1,0,1,1},2}}}
		if mode == 2 {want[2].color = {0,1,1,0.5}}
		covered, ink: [7]bool
		for piece in row.pieces {
			k := 0 if piece.display.from<3 else (1 if piece.display.from<6 else 2)
			if k == 1 {
				testing.expect_value(t,piece.style.weight,f32(400))
				testing.expect(t,!piece.style.underline.present)
			}
			testing.expect_value(t,piece.style,want[k])
			if !testing.expect(t,piece.display.from < piece.display.to && piece.display.to <= ends[k]) {return}
			for i in piece.display.from ..< piece.display.to {covered[i]=true}
			for g in piece.glyphs {
				testing.expect_value(t,g.bytes,sources[k])
				if !testing.expect(t,g.display.from>=piece.display.from && g.display.to<=piece.display.to) {return}
				for i in g.display.from ..< g.display.to {ink[i]=true}
			}
		}
		for value,i in covered {testing.expect(t,value && ink[i])}
		if !testing.expect_value(t,l.background_count(v),2) {return}
		stops: [5]f32
		found: [5]bool
		for pos in row.positions {
			if !pos.secondary && pos.offset<=4 {
				stops[pos.offset],found[pos.offset] = pos.x,true
			}
		}
		testing.expect(t,found[0] && found[3] && found[4])
		for i in 0 ..< l.background_count(v) {
			bg := l.background(v, i)
			x := stops[3] if i==0 else stops[0]
			testing.expect_value(t,bg.color,colors[i])
			testing.expect(t,bg.rect.w>0 && abs(bg.rect.x-x)<1e-4 && abs(bg.rect.w-(stops[4]-x))<1e-4)
			testing.expect(t,abs(bg.rect.y-l.row_top(v, 0))<1e-4 && abs(bg.rect.h-row.height)<1e-4)
		}
		runs, err := l.colored_runs(tabs,0,{{weight=400,color=opt.foreground},&palette,formats[0].style,tokens[:],marks[:],spans[:]},a)
		defer l.free_slice(runs,a)
		if !testing.expect_value(t,err,l.Error.None) || !testing.expect_value(t,len(runs),3) {return}
		for run,i in runs {
			testing.expect_value(t,run.len,lengths[i])
			testing.expect_value(t,run.style,want[i])
		}
		owned_after := c.spans(&editor)
		if !testing.expect_value(t,len(owned_after),2) {return}
		for span,i in owned_after {testing.expect_value(t,span,owned_before[i])}
		testing.expect_value(t,spans,pre_spans)
		testing.expect_value(t,marks,pre_marks)
		testing.expect_value(t,formats,pre_formats)
		testing.expect_value(t,tokens,pre_tokens)
	}
}

// Rust colored_runs fell back to palette.text. The reviewed Odin contract falls
// back to the base color the caller passes in Options.foreground, so the two
// agree exactly when the caller passes palette.text.
@(test)
palette_text_and_base_fallback_at_build_boundary :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	a := context.allocator
	w: l.Workspace
	if !testing.expect_value(t,l.workspace_init(&w,a),l.Error.None) {return}
	defer l.workspace_destroy(&w)
	palette: dec.Palette
	if !testing.expect_value(t,dec.palette_init(&palette),dec.Error.None) {return}
	defer dec.palette_destroy(&palette)
	palette.text = {0,0,1,1}
	if !testing.expect_value(t,dec.palette_set_token(&palette,"keyword",{0,1,1,1}),dec.Error.None) {return}
	for mode in 0 ..< 2 {
		body :: "ab cd"
		tokens := [1]h.Line_Token{{from=0,to=2,tag="keyword"}}
		opt := options_for(600)
		opt.inputs.wrap = false
		opt.inputs.content_key = u64(mode+10)
		opt.palette = &palette
		opt.foreground = {1,0,0,1} if mode == 0 else palette.text
		opt.tokens = [][]h.Line_Token{tokens[:]}
		store: r.Rich_Store
		r.store_init(&store)
		defer r.store_destroy(&store)
		if !testing.expect_value(t,r.store_restore(&store,body,nil,nil,nil),r.Error.None) {return}
		editor: c.Rich_Commands
		if !testing.expect_value(t,c.init(&editor,body,&store),c.Error.None) {return}
		defer c.destroy(&editor)
		p: l.Plan
		defer l.plan_destroy(&p)
		if !testing.expect_value(t,l.build_commands(&p,&w,&editor,opt),l.Error.None) {return}
		v := l.view(&p)
		if !testing.expect_value(t,len(v.rows),1) {return}
		saw_token, saw_plain := false, false
		for piece in v.rows[0].pieces {
			if piece.display.from < 2 {
				saw_token = true
				testing.expect_value(t,piece.style.color,l.Color{0,1,1,1})
			} else {
				saw_plain = true
				testing.expect_value(t,piece.style.color,opt.foreground)
			}
		}
		testing.expect(t,saw_token && saw_plain)
	}
}

// A nil palette and a tag the palette does not know both leave the base color
// the caller passed. A span color still wins over the token color at the same
// build call, and the text outside the token keeps the base color.
@(test)
base_fallback_for_nil_palette_unknown_tag_and_span_color :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	a := context.allocator
	w: l.Workspace
	if !testing.expect_value(t,l.workspace_init(&w,a),l.Error.None) {return}
	defer l.workspace_destroy(&w)
	palette: dec.Palette
	if !testing.expect_value(t,dec.palette_init(&palette),dec.Error.None) {return}
	defer dec.palette_destroy(&palette)
	palette.text = {0,0,1,1}
	if !testing.expect_value(t,dec.palette_set_token(&palette,"keyword",{0,1,1,1}),dec.Error.None) {return}
	base := l.Color{1,0,0,1}
	for mode in 0 ..< 3 {
		body :: "ab cd"
		tag := "keyword"
		if mode == 1 {tag = "no-such-token"}
		tokens := [1]h.Line_Token{{from=0,to=2,tag=tag}}
		spans := [1]r.Rich_Span{{from=0,to=2,color={true,{0,1,0,1}}}}
		opt := options_for(600)
		opt.inputs.wrap = false
		opt.inputs.content_key = u64(mode+20)
		opt.foreground = base
		opt.tokens = [][]h.Line_Token{tokens[:]}
		if mode != 0 {opt.palette = &palette}
		store: r.Rich_Store
		r.store_init(&store)
		defer r.store_destroy(&store)
		keep: []r.Rich_Span
		if mode == 2 {keep = spans[:]}
		if !testing.expect_value(t,r.store_restore(&store,body,keep,nil,nil),r.Error.None) {return}
		editor: c.Rich_Commands
		if !testing.expect_value(t,c.init(&editor,body,&store),c.Error.None) {return}
		defer c.destroy(&editor)
		p: l.Plan
		defer l.plan_destroy(&p)
		if !testing.expect_value(t,l.build_commands(&p,&w,&editor,opt),l.Error.None) {return}
		v := l.view(&p)
		if !testing.expect_value(t,len(v.rows),1) {return}
		want := base
		if mode == 2 {want = l.Color{0,1,0,1}}
		saw_head, saw_tail := false, false
		for piece in v.rows[0].pieces {
			if piece.display.from < 2 {
				saw_head = true
				testing.expect_value(t,piece.style.color,want)
			} else {
				saw_tail = true
				testing.expect_value(t,piece.style.color,base)
			}
		}
		testing.expect(t,saw_head && saw_tail)
	}
}
