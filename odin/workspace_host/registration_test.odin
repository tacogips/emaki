#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import sw "../strip_window"
import dec "./decision"
import strip "../strip"
import drawing "../drawing"

@(test)
visibility_matches_decision :: proc(t: ^testing.T) {
	ws: Workspace
	specs := [1]Pane_Spec{{kind=.Draw,title="Draw",width=strip.proportion(1,2)}}
	if !testing.expect_value(t, init(&ws,{},specs[:]),Error.None) {return}
	defer testing.expect_value(t, destroy(&ws), Error.None)
	b := ws.boxes[0]
	b.host_id = 42
	app: sw.App
	ws.app = &app
	for tier,i in ([3]sw.Tier{.Active,.Overscan,.Offscreen}) {
		pane_visibility(42,b,tier)
		row := dec.pane_of(&ws.st,1)
		testing.expect_value(t,row.tier,2 if tier == .Active else 1 if tier == .Overscan else 0)
		reserve_fixture(&ws,0,u64(i+1))
		token := ticket_pin(b,0,true)
		testing.expect(t,(token != nil) == (tier != .Offscreen))
		if token != nil {
			testing.expect_value(t,ticket_observation(b,token),sw.Retirement.Discard)
			ticket_finish(b,token)
			testing.expect(t,ticket_pin(b,0,true) == nil)
		}
	}
	testing.expect_value(t,b.lease_debt,0)
}

@(test)
stroke_and_cancel :: proc(t: ^testing.T) {
	ws: Workspace
	specs := [1]Pane_Spec{{kind=.Draw,title="Draw",width=strip.proportion(1,2)}}
	if !testing.expect_value(t,init(&ws,{},specs[:]),Error.None) {return}
	defer testing.expect_value(t,destroy(&ws),Error.None)
	b := ws.boxes[0]
	b.host_id = 7
	pane_visibility(7,b,.Active)
	pane_layout_cb(7,b,{bounds={150,20,500,360},clip={210,20,440,360},visible=true,tier=.Active,focused=true})
	count := len(drawing.shapes(&b.doc))
	app: sw.App
	ws.app = &app
	for pass in 0 ..< 2 {
		app.host.child_cap = {active=true,id=7,button=.Left,token=u64(pass+1)}
		hidden := pane_event(7,b,sw.Pointer_Event{phase=.Down,window={170,90}})
		testing.expect(t,!hidden.handled && ws.st.held == 0)
		reply := pane_event(7,b,sw.Pointer_Event{phase=.Down,window={240,90}})
		testing.expect(t,reply.capture == .Acquire && ws.st.held == 1)
		_ = pane_event(7,b,sw.Pointer_Event{phase=.Move,window={310,145}})
		if pass == 0 {
			pane_visibility(7,b,.Offscreen)
			pane_visibility(7,b,.Active)
			_ = pane_event(7,b,sw.Pointer_Event{phase=.Up,window={340,180}})
			testing.expect(t,len(drawing.shapes(&b.doc)) == count && ws.st.held == 0)
		} else {
			_ = pane_event(7,b,sw.Pointer_Event{phase=.Up,window={340,180}})
			testing.expect(t,len(drawing.shapes(&b.doc)) == count+1 && ws.st.held == 0)
		}
	}
}
