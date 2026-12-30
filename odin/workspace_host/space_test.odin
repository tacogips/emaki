#+build darwin
#+test
package emaki_workspace_host

import "core:testing"
import strip "../strip"
import sw "../strip_window"
import dec "./decision"
import win "../../vendor/gekko/window"

@(test)
space_release_follows_original_arm :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	specs := [?]Pane_Spec{{kind=.Diagram,title="Graph",width=strip.proportion(1,2),diagram_ops=#load("consumer/flowchart.json",string)}}
	if !testing.expect_value(t,init(&ws,{},specs[:]),Error.None) {return}
	defer testing.expect_value(t,destroy(&ws),Error.None)
	ws.app, app.cfg.user = &app,&ws
	b := ws.boxes[0]
	b.host_id = 7
	pane_visibility(7,b,.Active)
	pane_focus(7,b,true)
	pane_layout_cb(7,b,{bounds={0,0,640,480},clip={0,0,640,480},visible=true,tier=.Active,focused=true})
	down := sw.Key_Event{code=49}
	up := win.Key{kind=.Up,key_code=49,modifiers={.Shift}}
	if !testing.expect(t,pane_event(7,b,down).handled && b.graph.ctrl.space_held) {return}
	first := b.space.serial
	down.is_repeat = true
	testing.expect(t,!pane_event(7,b,down).handled && b.space.serial == first)
	down.is_repeat = false
	a := dec.Authority{key=ws.dec_keys[0],token=17,interval=1,kind=6}
	ws.st.callback_borrow = a
	testing.expect(t,workspace_key(nil,&app,up) && workspace_key(nil,&app,up))
	testing.expect(t,b.space.pending == first && b.graph.ctrl.space_held)
	stale := a
	stale.interval += 1
	unwind_callback(b,1,stale)
	testing.expect(t,b.space.pending == first && b.graph.ctrl.space_held)
	unwind_callback(b,1,a)
	testing.expect(t,b.space.pending == 0 && !b.graph.ctrl.space_held && !workspace_key(nil,&app,up))
	_ = diagram_pointer(b,{phase=.Down,window={b.body.x+12,b.body.y+12}})
	testing.expect(t,b.graph.ctrl.drag.kind != .Pan)
	canvas_cancel(b)
	testing.expect(t,pane_event(7,b,down).handled)
	app.host.busy = true
	testing.expect(t,workspace_key(nil,&app,up) && b.graph.ctrl.space_held)
	pane_focus(7,b,false)
	testing.expect(t,!b.graph.ctrl.space_held && b.space.pending == 0)
	app.host.busy = false
	pane_focus(7,b,true)
	testing.expect(t,pane_event(7,b,down).handled && b.space.serial > first)
	b.space.pending = first
	service_space(&ws)
	testing.expect(t,b.graph.ctrl.space_held && b.space.pending == 0)
	testing.expect(t,workspace_key(nil,&app,up) && !b.graph.ctrl.space_held)
	testing.expect(t,!workspace_key(nil,&app,up) && !ws.failed)
}
