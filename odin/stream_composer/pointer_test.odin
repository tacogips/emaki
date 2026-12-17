#+build darwin
#+test
package stream_composer

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../vendor/gekko/gputest"
import win "../../vendor/gekko/window"
import re "../rich_editor"

@(test)
capture_stays_in_original_pane_until_release_or_resize :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: gt.Fixture
	if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
	defer gt.destroy(&f)
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		if !testing.expect_value(t,init(&c,{mode=mode,initial="hello world"},context.allocator,context.allocator),Error.None) {return}
		defer destroy(&c)
		if !testing.expect_value(t,attach_renderer(&c,gt.renderer(&f)),Error.None) {return}
		defer detach_renderer(&c)
		m := win.Metrics{width=320,height=120,pixel_w=320,pixel_h=120,scale=1,revision=1}
		testing.expect_value(t,configure(&c,{0,0,320,120},{0,0,320,120},m,true).err,Error.None)
		for body in ([2]string{"abc","漢字"}) {
			id,e := start_stream(&c)
			testing.expect_value(t,e,Error.None)
			ok,ae := append_stream(&c,id,body)
			testing.expect(t,ok && ae == .None)
			done,fe := finish_stream(&c,id)
			testing.expect(t,done && fe == .None)
		}
		s,_ := access(&c)
		testing.expect(t,!pointer(&c,{kind=.Down,x=3,y=5}).handled)
		testing.expect(t,pointer(&c,{kind=.Down,x=12,y=5}).handled)
		testing.expect(t,pointer(&c,{kind=.Drag,x=300,y=110}).handled)
		testing.expect(t,pointer(&c,{kind=.Up,x=300,y=110}).handled)
		v := &s.transcript.view
		testing.expect(t,v.first == Position{0,0} && v.last == Position{1,6})
		testing.expect(t,!pointer(&c,{kind=.Drag,x=18,y=10}).handled)
		testing.expect(t,pointer(&c,{kind=.Down,x=300,y=25}).handled)
		testing.expect(t,pointer(&c,{kind=.Up,x=300,y=25}).handled)
		testing.expect(t,pointer(&c,{kind=.Down,x=12,y=5,modifiers={.Shift}}).handled)
		testing.expect(t,v.first == Position{1,6} && v.last == Position{0,0})
		testing.expect(t,pointer(&c,{kind=.Down,x=46,y=70}).handled)
		testing.expect(t,s.capture.active && s.pane == .Editor)
		if mode == .Rich {testing.expect(t,re.state(&s.input.panel).dragging)}
		testing.expect(t,pointer(&c,{kind=.Drag,x=400,y=10}).handled)
		testing.expect(t,pointer(&c,{kind=.Up,x=180,y=10}).handled)
		testing.expect(t,!s.capture.active && s.pane == .Editor)
		if mode == .Rich {testing.expect(t,!re.state(&s.input.panel).dragging)}
		testing.expect(t,pointer(&c,{kind=.Down,x=46,y=70}).handled)
		m.revision += 1
		testing.expect_value(t,configure(&c,{0,0,319,120},{0,0,319,120},m,true).err,Error.None)
		testing.expect(t,!s.capture.active && !pointer(&c,{kind=.Up,x=20,y=10}).handled)
		// A failed projection still leaves the prior focus transition visible.
		// Force the checked generation limit before selecting a different point.
		s.transcript.view.generation = max(u64)
		r := pointer(&c,{kind=.Down,x=12,y=5})
		testing.expect(t,r.err == .Overflow && r.redraw && s.pane == .History)
		if mode == .Code {
			// Losing the view after attachment forces a failure after focus moves.
			// Restore it before teardown so its resources remain owned.
			view := s.input.view
			s.input.view = nil
			r = pointer(&c,{kind=.Down,x=46,y=70})
			s.input.view = view
			testing.expect(t,r.err == .Closed && r.redraw && s.pane == .Editor)
		}
	}
}

@(test)
history_hit_position_rejects_overflow :: proc(t: ^testing.T) {
	p,ok := history_position(7,max(u64)-2,2)
	testing.expect(t,ok && p == (Position{7,max(u64)}))
	p,ok = history_position(7,max(u64)-2,3)
	testing.expect(t,!ok && p == (Position{}))
	// A detached Code composer has no renderer view. Focus must still be
	// reported when the subsequent pointer operation returns Closed.
	c: Composer
	if !testing.expect_value(t,init(&c,{mode=.Code},context.allocator,context.allocator),Error.None) {return}
	defer destroy(&c)
	m := win.Metrics{width=320,height=120,pixel_w=320,pixel_h=120,scale=1,revision=1}
	testing.expect_value(t,configure(&c,{0,0,320,120},{0,0,320,120},m,true).err,Error.None)
	testing.expect(t,pointer(&c,{kind=.Down,x=12,y=5}).handled)
	r := pointer(&c,{kind=.Down,x=46,y=70})
	s,_ := access(&c)
	testing.expect_value(t,r.err,Error.Closed)
	testing.expect(t,r.redraw)
	testing.expect_value(t,s.pane,Pane.Editor)
}
