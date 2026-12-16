#+test
#+build darwin
package terminal_view

import "core:testing"
import term ".."
import "../../hop"

@(test)
parity_hop_metrics_and_selection :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t,&g) {return}
	defer rig_close(t,&g)
	term.session_key(&g.s,"escape",false)
	v := &g.v
	for i in 0 ..< 5 {
		if _,ok := render(t,&g,LW,LH,1); !ok {return}
		if !testing.expect_value(t,view_hop_start(v,.Word),Hop_Outcome.Started) {return}
		m := v.m
		m.revision += 1
		// A repeated notification with the same effective geometry is harmless.
		if !testing.expect(t,view_resize(v,m) && view_hop_check(v)) {return}
		digit := hop.session_code(&v.hop,0)[0]
		switch i {
		case 0,1:
			if i == 0 {m.pixel_w *= 2} else {m.pixel_h *= 2}
			testing.expect(t,view_resize(v,m))
		case 2:
			// Change just the anchor, then let a new owner claim the same head.
			sel := term.session_selection(&g.s)
			anchor := uint(0) if sel.anchor != 0 else uint(1)
			testing.expect(t,term.session_select(&g.s,anchor,sel.head).owner_cancelled)
			testing.expect(t,term.session_begin_owner(&g.s,.Hop))
		case 3:
			v.first += 1
		case 4:
			v.end -= 1
		}
		before := term.session_selection(&g.s)
		outcome := view_hop_feed(v,digit)
		testing.expectf(t,outcome == .Cancelled || outcome == .Refused,"stale snapshot %d accepted",i)
		testing.expect_value(t,term.session_selection(&g.s),before)
		testing.expect(t,!v.hop_active && term.session_owner(&g.s) == .Ordinary)
		view_clamp(v)
	}
}
