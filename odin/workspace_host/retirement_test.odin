#+build darwin
#+test
package emaki_workspace_host

import "core:testing"
import "core:mem"
import dec "./decision"
import strip "../strip"
import sw "../strip_window"
import ime "../../vendor/gekko/ime"
import re "../rich_editor"

@(test)
registered_release_orders :: proc(t: ^testing.T) {
	for frame_first in ([2]bool{false,true}) {
		ws: Workspace
		app: sw.App
		specs := [?]Pane_Spec{{kind=.Rich,title="Draft",width=strip.proportion(1,2),rich_text="文"}}
		f := Fault_Allocator{backing=context.allocator}
		a := mem.Allocator{procedure=fault_allocate,data=&f}
		if !testing.expect_value(t,init(&ws,{},specs[:],a),Error.None) {return}
		b := ws.boxes[0]
		// Watch the committed text allocation independently of the IME preview
		// and the box. Both must survive while either lease is outstanding.
		f.watch = b
		f.content = raw_data(re.state(&b.panel).content.text)
		testing.expect(t,f.content != nil)
		ws.app = &app
		b.registered, b.host_id = true, 42
		testing.expect_value(t,destroy(&ws),Error.Busy)
		if !testing.expect_value(t,re.bridge_init(&b.bridge,&b.panel,{},b.allocator),re.Error.None) {return}
		b.bridge_up = true
		b.panel.focused = true
		err, result := re.bridge_mark(&b.bridge,"に",ime.Range{1,0},ime.MISSING)
		testing.expect(t,err == .None && result.err == .None && b.panel.comp.active)
		ws.text_client.owner = b
		b.bridge.session.pins = 1
		pane_visibility(42,b,.Active)
		reserve_fixture(&ws,0,11)
		slot := ticket_pin(b,0,true)
		if !testing.expect(t,slot != nil) {return}
		ws.frame = {}
		app.host.lc.slots[0] = {}
		close(&ws)
		pane_destroy_cb(42,b)
		pane_destroy_cb(42,b)
		testing.expect(t,!ws.failed && ws.dec_storage[0].permitted && !ws.dec_storage[0].bridge_gone)
		testing.expect(t,ws.boxes[0] == b && ws.destroys == 0 && b.bridge_up)
		testing.expect_value(t,ticket_observation(b,slot),sw.Retirement.Pending)
		app.host.slots[0].retiring = .Discard
		app.host.slots[0].inc = 12
		testing.expect_value(t,ticket_observation(b,slot),sw.Retirement.Pending)
		app.host.slots[0].inc = 11
		if frame_first {
			ticket_finish(b,slot)
			testing.expect(t,b.lease_debt == 0 && ws.destroys == 0)
		}
		b.bridge.session.pins = 0
		b.bridge.in_delivery = true
		service_text_client(&ws)
		testing.expect(t,ws.boxes[0] == b && b.bridge_up && b.panel.comp.active)
		testing.expect(t,f.content_frees == 0 && f.box_frees == 0)
		b.bridge.in_delivery = false
		service_text_client(&ws)
		if !frame_first {
			// The commit replaced the watched text once. Watch its successor.
			testing.expect(t,f.content_frees == 1 && f.box_frees == 0)
			testing.expect_value(t,re.state(&b.panel).content.text,"に文")
			f.content, f.content_frees = raw_data(re.state(&b.panel).content.text), 0
			testing.expect(t,ws.destroys == 0 && !b.bridge_up && !b.panel.comp.active && b.lease_debt == 1)
			ticket_finish(b,slot)
		}
		service_text_client(&ws)
		testing.expect(t,ws.text_client.owner == nil && ws.boxes[0] == nil && ws.destroys == 1)
		testing.expect(t,!ws.failed && ws.dec_storage[0].freed && ws.dec_storage[0].retired == 1)
		testing.expect_value(t,destroy(&ws),Error.None)
		testing.expect_value(t,f.content_frees,1)
		testing.expect_value(t,f.retired_payloads,1)
		testing.expect_value(t,f.box_frees,1)
	}
}

@(test)
callback_borrow_defers_registered_release :: proc(t: ^testing.T) {
	ws: Workspace
	specs := [?]Pane_Spec{{kind=.Draw,title="Sketch",width=strip.proportion(1,2)}}
	if !testing.expect_value(t,init(&ws,{},specs[:]),Error.None) {return}
	b := ws.boxes[0]
	b.registered, b.host_id = true, 7
	a := dec.Authority{key=ws.dec_keys[0],token=19,interval=3,kind=6}
	ws.st.callback_borrow = a
	pane_destroy_cb(7,b)
	testing.expect(t,!ws.failed && ws.boxes[0] == b && ws.destroys == 0)
	stale := a
	stale.token += 1
	unwind_callback(b,1,stale)
	testing.expect(t,ws.boxes[0] == b && !ws.dec_storage[0].freed)
	unwind_callback(b,1,a)
	testing.expect(t,ws.boxes[0] == nil && ws.destroys == 1 && ws.dec_storage[0].freed)
	testing.expect_value(t,destroy(&ws),Error.None)
}
