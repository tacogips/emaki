#+build darwin
#+test
package stream_composer

import "core:testing"
import "../stream"
import gpu "../../vendor/gekko/gpu"

@(test)
transcript_tracks_locked_anchor_across_earlier_stream_growth :: proc(t: ^testing.T) {
	s := new(Transcript)
	defer free(s)
	transcript_init(s,"",13,context.allocator,context.allocator)
	defer transcript_destroy(s)
	v := gpu.Rect{10,10,68,39.75}
	testing.expect_value(t,transcript_apply(s,v),Error.None)
	a,ea := transcript_start(s)
	b,eb := transcript_start(s)
	testing.expect(t,a == 0 && b == 1 && ea == .None && eb == .None)
	ok,e := transcript_chunk(s,b,"0\n12345678901234567890\n2\n3\n4\n5\n6\n7",false)
	testing.expect(t,ok && e == .None && s.view.following)
	testing.expect_value(t,transcript_apply(s,v,wheel={dy=95.5,precise=true}),Error.None)
	testing.expect(t,!s.view.following && s.view.anchor == Position{1,2} && s.view.residual == 4.75)
	testing.expect(t,s.view.max_x > 0 && len(s.view.rows) <= 5)
	anchor := s.view.anchor
	first := s.projection.pages[s.projection.active].lines[0]
	ok,e = transcript_chunk(s,a,"先頭\n変更\n",false)
	testing.expect(t,ok && e == .None && s.view.anchor == anchor && s.view.residual == 4.75)
	testing.expect(t,s.projection.pages[s.projection.active].lines[0] == first)
	testing.expect_value(t,transcript_apply(s,v,wheel={dy= -0.25,modifiers={.Shift}}),Error.None)
	testing.expect(t,s.view.scroll_x == 5 && s.view.anchor == anchor)
	ok,e = transcript_chunk(s,b,"",true)
	testing.expect(t,ok && e == .None)
	gen := s.view.generation
	for id in ([2]u64{b,max(u64)}) {
		ok,e = transcript_chunk(s,id,"ignored",false)
		testing.expect(t,!ok && e == .None)
		ok,e = transcript_chunk(s,id,"\xff",false)
		testing.expect(t,!ok && e == .Invalid)
		ok,e = transcript_chunk(s,id,"",true)
		testing.expect(t,!ok && e == .None)
	}
	testing.expect_value(t,s.view.generation,gen)
	testing.expect_value(t,transcript_apply(s,v,wheel={dy= -900}),Error.None)
	testing.expect(t,s.view.following && s.view.scroll_x == 0)
	full := History_Update{kind=.Submit,chunk="user\n最新"}
	testing.expect_value(t,transcript_apply(s,v,&full),Error.None)
	testing.expect(t,s.view.following && s.view.anchor.id == 2)
	testing.expect_value(t,s.view.rows[len(s.view.rows)-1].entry.content,"最新")
	testing.expect_value(t,stream.stream_next_id(&s.history.store),u64(3))
}

@(test)
transcript_scroll_preserves_precision_above_f64_integers :: proc(t: ^testing.T) {
	high :: u64(1)<<60
	pos,f := scroll_points(high+5,0.5,-1.75)
	testing.expect(t,pos == high+3 && f == 0.75)
	pos,f = scroll_points(0,0,-0.01)
	testing.expect(t,pos == 0 && f == 0)
	pos,f = scroll_points(max(u64)-1,0.5,-1.75)
	testing.expect(t,pos == max(u64)-3 && f == 0.75)
	pos,f = scroll_points(max(u64),0.5,1)
	testing.expect(t,pos == max(u64) && f == 0)
}
