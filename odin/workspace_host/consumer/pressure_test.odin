#+test
#+build darwin
package main

import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"
import sc "emaki:sprite_cache"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import dec "emaki:workspace_host/decision"

// Inject an extra outstanding decision ticket after the reservation. The
// first pane has already appended its real custom op. Restore only the
// artificial ticket, leaving the earlier submission and its GPU pins intact.
pressure_draw :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	b := (^host.Pane_Box)(user)
	ws := b.ws
	p := &ws.st.panes[b.spec_index]
	before := p^
	fx := dec.apply(&ws.st,.draw,ws.dec_keys[b.spec_index],1,max(u64)-1,0)
	if fx.pin == 0 {return .Failed}
	b.lease_debt += 1
	defer {
		b.lease_debt -= 1
		p^ = before
	}
	return host.pane_draw(id,user,pl,c)
}

@(test)
physical_capacity_and_ledger_pressure :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	specs, _ := pane_inputs({},nil)
	ws: host.Workspace
	if !testing.expect(t,host.init(&ws,{},specs[1:3]) == .None) {return}
	defer testing.expect(t,host.destroy(&ws) == .None)
	f: gt.Fixture
	if !testing.expect(t,gt.init(&f) == .Ok) {return}
	defer testing.expect(t,gt.destroy(&f) == .Ok)
	app := new(sw.App)
	defer free(app)
	app.cfg.user = &ws
	app.renderer = gt.renderer(&f)
	if !testing.expect(t,text.painter_init(&app.tp,app.renderer) == .None) {return}
	defer text.painter_destroy(&app.tp)
	app.sprites = {painter=&app.tp,allocator=context.allocator}
	h := &app.host
	if !testing.expect(t,sw.host_init(h,{user=app,close=host.schedule_close,text=sc.native_backend(&app.sprites)},host.strip_config()) == .Ok) {return}
	defer {
		sw.host_close(h)
		for slot,i in h.lc.slots {
			if slot.state == .Submitted {_ = sw.host_complete(h,i,slot.inc,true)}
		}
		testing.expect(t,sw.host_destroy(h) && ws.destroys == 2)
		ws.attached,ws.app = false,nil
	}
	if !testing.expect(t,host.attach(&ws,app,1) == .None) {return}
	sw.host_focus(h,true,1)
	m := win.Metrics{width=980,height=640,pixel_w=980,pixel_h=640,scale=1,revision=1}
	sw.host_resize(h,sw.metrics_in(m),1)
	indices: [2]int
	for i in 0..<2 {
		sw.host_damage(h)
		_,ok := capture(&ws,&f,m,u32(i+1),10+u64(i),&indices[i])
		if !testing.expect(t,ok && len(h.slots[indices[i]].list.customs) == 2) {return}
	}
	a,b := indices[0],indices[1]
	if !testing.expect(t,a != b && sw.lc_occupied(&h.lc)==2) {return}
	first,second := h.lc.slots[a],h.lc.slots[b]
	sw.host_damage(h)
	previous := h.cnt
	demand,ack,wakes := h.lc.demand,h.lc.ack,h.lc.wakes
	attempt,idx := sw.host_begin_attempt(h,12,3,sw.metrics_in(m))
	testing.expect(t,attempt == .Defer && idx == -1 && sw.host_defer_frame(h))
	sw.host_tick(h, 13)
	testing.expect(t,h.cnt.child_draws == previous.child_draws && h.cnt.frames == previous.frames &&
	               h.lc.slots[a] == first && h.lc.slots[b] == second && h.lc.deferred &&
	               h.lc.demand == demand && h.lc.ack == ack && h.lc.wakes == wakes)
	for i in 0..<2 {
		testing.expect(t,ws.boxes[i].lease_debt==2 && ws.st.panes[i].issued==2 && len(h.slots[i].list.customs)==2)
	}
	testing.expect(t,sw.host_complete(h,a,first.inc,true) == .Done)
	sw.host_tick(h, 13)
	sw.host_tick(h, 13)
	testing.expect(t,h.lc.wakes==wakes+1 && !h.lc.deferred)
	retry := -1
	_,ok := capture(&ws,&f,m,3,13,&retry)
	if !testing.expect(t,ok && retry==a && h.lc.slots[b]==second && h.lc.slots[a].inc!=first.inc) {return}
	for i in 0..<2 {
		testing.expect(t,ws.boxes[i].lease_debt==2 && ws.st.panes[i].issued==3 && ws.st.panes[i].retired==1)
	}
	testing.expect(t,sw.host_complete(h,a,h.lc.slots[a].inc,true) == .Done)
	h.recs[1].ops.draw = pressure_draw
	sw.host_damage(h)
	_,ok = capture(&ws,&f,m,4,14,&retry)
	diag := ws.render_fault
	testing.expect(t,ok && !ws.failed && !ws.closed && ws.first_err==.None && !h.failed && h.hits_ok)
	testing.expect(t,diag.key==ws.dec_keys[1] && diag.id==ws.boxes[1].host_id && diag.slot==a &&
	               diag.sequence==4 && diag.incarnation>second.inc && diag.occupancy==2)
	refusal := sw.host_last_refusal(h)
	testing.expect(t,refusal.pane==diag.id && refusal.stage==.Draw && sw.refusal_text(&refusal)=="no ticket")
	testing.expect(t,h.lc.slots[b]==second && h.lc.slots[a].state==.Submitted &&
	               h.slots[a].live && len(h.slots[a].list.customs)==1 && h.slots[a].block==nil)
	testing.expect(t,ws.st.panes[0].issued==4 && ws.st.panes[0].retired==2 && ws.boxes[0].lease_debt==2)
	testing.expect(t,sw.host_complete(h,a,h.lc.slots[a].inc,true)==.Done)
	testing.expect(t,ws.st.panes[0].retired==3 && ws.boxes[0].lease_debt==1)
	testing.expect(t,sw.host_complete(h,b,second.inc,true)==.Done)
	for i in 0..<2 {
		testing.expect(t,ws.boxes[i].lease_debt==0 && ws.st.panes[i].issued==ws.st.panes[i].retired)
	}
}
