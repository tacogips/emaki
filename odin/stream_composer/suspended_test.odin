#+build darwin
#+test
package stream_composer

import "core:testing"
import gpu "../../vendor/gekko/gpu"

@(test)
hidden_history_keeps_logical_row_across_earlier_appends :: proc(t: ^testing.T) {
	s := new(Transcript)
	defer free(s)
	transcript_init(s,"",13,context.allocator,context.allocator)
	defer transcript_destroy(s)
	viewport := gpu.Rect{0,0,140,40}
	testing.expect_value(t,transcript_apply(s,viewport),Error.None)
	a,ea := transcript_start(s)
	b,eb := transcript_start(s)
	testing.expect(t,ea == .None && eb == .None)
	ok,e := transcript_chunk(s,b,"a\nb\nc\nd\ne",false)
	testing.expect(t,ok && e == .None)
	testing.expect_value(t,transcript_apply(s,viewport,wheel={dy=35.75,precise=true}),Error.None)
	for hidden in ([2]gpu.Rect{{0,0,12,40},{0,0,140,0}}) {
		testing.expect_value(t,transcript_apply(s,hidden),Error.None)
		for _ in 0..<2 {
			ok,e = transcript_chunk(s,a,"前\n",false)
			testing.expect(t,ok && e == .None && len(s.view.rows) == 0 && !s.view.following)
		}
		testing.expect_value(t,transcript_apply(s,viewport),Error.None)
		testing.expect_value(t,s.view.anchor,Position{b,2})
		testing.expect_value(t,s.view.residual,4.25)
	}
}
