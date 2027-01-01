#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import sw "../strip_window"
import strip "../strip"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"

Title_Probe :: struct {
	ws: ^Workspace,
	recorded, discarded, completed, encoded: int,
	title_saw_ticket, valid_discard: bool,
	rejected_serial: u64,
}

title_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (sw.Text_Made,bool) {
	p := (^Title_Probe)(user)
	f := p.ws.frame
	if text == "Title" && f.seq == 2 && f.valid && f.slot >= 0 {
		s := p.ws.boxes[0].slots[f.slot]
		p.title_saw_ticket = s.active && s.sequence == 2 && p.recorded > 0
		p.rejected_serial = s.serial
	}
	return test_text(user,text,size,rgba,scale)
}

title_probe :: proc(s: ^Ticket_Slot) -> ^Title_Probe {
	return (^Title_Probe)(s.box.ws.app.host.cache.backend.user)
}

title_encode :: proc(user: rawptr, _: ^gm.Encoder, _: ^gm.Texture, _: paths.Target) -> bool {
	title_probe((^Ticket_Slot)(user)).encoded += 1
	return true
}

title_retire :: proc(user: rawptr) {
	s := (^Ticket_Slot)(user)
	p := title_probe(s)
	out := ticket_observation(s.box,s)
	if out == .Discard {
		f := p.ws.frame
		p.valid_discard = f.valid && f.slot == s.phys && f.seq == 2 && s.serial == p.rejected_serial
		p.discarded += 1
	}
	if out == .Success {p.completed += 1}
	ticket_finish(s.box,s)
}

title_draw :: proc(_: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	b := (^Pane_Box)(user)
	if b.ws.frame.seq != 1 {
		if _,ok := sw.canvas_text(c,"Body",pl.clip.x,pl.clip.y,24,12,{1,1,1,1}); !ok {return .Failed}
	}
	s := ticket_pin(b,c.slot,true)
	if s == nil {return .Failed}
	status := custom_submit(b,c,{user=s,encode=title_encode,retire=title_retire})
	if status == .Ok {title_probe(s).recorded += 1}
	return status
}

@(test)
strip_title_busy_rollback :: proc(t: ^testing.T) {
	ws: Workspace
	app: sw.App
	specs := [1]Pane_Spec{{kind=.Draw,title="Title",width=strip.proportion(1,2)}}
	if !testing.expect_value(t,init(&ws,{},specs[:]),Error.None) {return}
	h := &app.host
	defer {
		for s,i in h.lc.slots {
			if s.state == .Submitted {_ = sw.host_complete(h,i,s.inc,true)}
		}
		drop_pointer_fixture(t,&ws,&app)
	}
	p := Title_Probe{ws=&ws}
	env := sw.Env{text={user=&p,make=title_make,destroy=test_drop_text}}
	cfg := strip_config()
	cfg.cache_bytes = 128
	if !testing.expect(t,sw.host_init(h,env,cfg) == .Ok) {return}
	m := sw.Metrics_In{width=960,height=600,scale=1,pixel_w=960,pixel_h=600,revision=1}
	sw.host_resize(h,m,0)
	if !testing.expect(t,attach(&ws,&app,0) == .None) {return}
	b := ws.boxes[0]
	h.recs[0].ops.draw = title_draw
	sw.host_focus(h,true,0)
	ws.have_metrics = true
	ws.frame = {valid=true,seq=1,slot=-1}
	a,i := sw.host_begin_attempt(h,1,1,m)
	if !testing.expect_value(t,a,sw.Attempt.Go) {return}
	first := i
	testing.expect(t,sw.host_encoded(h,i))
	sw.host_end_attempt(h,1)
	sw.host_reconcile(h,1)
	frame_end(&ws)
	testing.expect(t,h.hits_ok && ws.published && b.lease_debt == 1 && sw.tc_pin_count(&h.cache) == 1)
	// Force a different title cache key while keeping the old sprite pinned.
	m.scale,m.pixel_w,m.pixel_h,m.revision = 2,1920,1200,2
	sw.host_resize(h,m,2)
	before := h.lc
	ws.frame = {valid=true,seq=2,slot=-1,prior_frames=h.cnt.frames}
	a,i = sw.host_begin_attempt(h,2,2,m)
	frame_end(&ws)
	testing.expect_value(t,a,sw.Attempt.Defer)
	testing.expect(t,i == -1 && !h.busy && !h.hits_ok && !ws.published)
	testing.expect(t,p.title_saw_ticket && p.valid_discard && p.discarded == 1 && p.encoded == 0)
	testing.expect(t,h.lc.created == before.created && h.lc.ack == before.ack && h.cnt.completions == 0)
	testing.expect(t,sw.host_defer_frame(h))
	sw.host_tick(h, 140)
	testing.expect(t,h.lc.deferred && h.lc.wakes == 0 && h.lc.demand > h.lc.ack)
	testing.expect(t,h.lc.slots[first] == before.slots[first] && b.slots[first].active && b.lease_debt == 1)
	testing.expect(t,p.recorded == 2 && sw.tc_pin_count(&h.cache) == 1 && !ws.failed)
	_ = sw.host_complete(h,first,before.slots[first].inc+1,true)
	sw.host_tick(h, 140)
	testing.expect(t,h.lc.wakes == 0 && b.lease_debt == 1 && sw.tc_pin_count(&h.cache) == 1)
	testing.expect(t,sw.host_complete(h,first,before.slots[first].inc,true) == .Done)
	sw.host_tick(h, 140)
	sw.host_tick(h, 140)
	testing.expect(t,h.lc.wakes == 1 && p.completed == 1 && b.lease_debt == 0 && sw.tc_pin_count(&h.cache) == 0)
	ws.frame = {valid=true,seq=3,slot=-1,prior_frames=h.cnt.frames}
	retry,j := sw.host_begin_attempt(h,3,3,m)
	if !testing.expect_value(t,retry,sw.Attempt.Go) {return}
	testing.expect(t,b.slots[j].active && b.slots[j].serial != p.rejected_serial)
	testing.expect(t,sw.host_encoded(h,j))
	sw.host_end_attempt(h,3)
	sw.host_reconcile(h,3)
	frame_end(&ws)
	testing.expect(t,sw.host_complete(h,j,h.lc.slots[j].inc,true) == .Done)
	testing.expect(t,p.completed == 2 && p.discarded == 1 && h.hits_ok && ws.published && !ws.failed)
	testing.expect(t,b.lease_debt == 0 && sw.tc_pin_count(&h.cache) == 0)
}

import "core:mem"

// Count a successful cold composition first, then refuse each allocation
// in a new host so a warmed list or text cache cannot bypass the fault.
@(test)
cold_composition_failure_sweep :: proc(t: ^testing.T) {
	count := 0
	for n := 0; n <= count; n += 1 {
		ws: Workspace
		app: sw.App
		specs := [?]Pane_Spec{{kind=.Draw,title="Title",width=strip.proportion(1,2)}}
		if !testing.expect_value(t,init(&ws,{},specs[:]),Error.None) {return}
		f := Fault_Allocator{backing=context.allocator}
		a := mem.Allocator{procedure=fault_allocate,data=&f}
		p := Title_Probe{ws=&ws}
		h := &app.host
		env := sw.Env{text={user=&p,make=title_make,destroy=test_drop_text}}
		if !testing.expect_value(t,sw.host_init(h,env,strip_config(),a),sw.Host_Status.Ok) {return}
		defer drop_pointer_fixture(t,&ws,&app)
		m := sw.Metrics_In{width=960,height=600,scale=1,pixel_w=960,pixel_h=600,revision=1}
		sw.host_resize(h,m,0)
		if !testing.expect(t,attach(&ws,&app,0) == .None) {return}
		b := ws.boxes[0]
		h.recs[0].ops.draw = title_draw
		sw.host_focus(h,true,0)
		ws.have_metrics = true
		ws.frame = {valid=true,seq=2,slot=-1}
		f.calls,f.fail_at = 0,n
		attempt,idx := sw.host_begin_attempt(h,2,2,m)
		f.fail_at = 0
		if n == 0 {
			count = f.calls
			testing.expect(t,count > 0 && p.title_saw_ticket && p.recorded == 1)
			if !testing.expect_value(t,attempt,sw.Attempt.Go) {return}
			testing.expect(t,sw.host_encoded(h,idx))
			sw.host_end_attempt(h,2)
			sw.host_reconcile(h,2)
			testing.expect_value(t,sw.host_complete(h,idx,h.lc.slots[idx].inc,true),sw.Complete_Result.Done)
		} else {
			testing.expect(t,f.calls >= n)
			if !testing.expect(t, attempt == .Go || attempt == .Defer) {return}
			testing.expect(t, !h.failed && h.lc.created == 0)
			if attempt == .Go {
				testing.expect(t, sw.host_encoded(h, idx))
				sw.host_end_attempt(h, 2)
				sw.host_reconcile(h, 2)
				if h.lc.slots[idx].state == .Submitted {
					testing.expect_value(t, sw.host_complete(h, idx, h.lc.slots[idx].inc, true), sw.Complete_Result.Done)
				}
			} else {
				testing.expect(t, idx == -1 && !h.hits_ok)
			}
			frame_end(&ws)
			ws.frame = {valid=true,seq=3,slot=-1,prior_frames=h.cnt.frames}
			sw.host_tick(h, 102)
			a_retry, i_retry := sw.host_begin_attempt(h, 102, 3, m)
			if !testing.expect_value(t, a_retry, sw.Attempt.Go) {return}
			testing.expect(t, sw.host_encoded(h, i_retry))
			sw.host_end_attempt(h, 102)
			sw.host_reconcile(h, 3)
			if h.lc.slots[i_retry].state == .Submitted {
				testing.expect_value(t, sw.host_complete(h, i_retry, h.lc.slots[i_retry].inc, true), sw.Complete_Result.Done)
			}
		}
		frame_end(&ws)
		testing.expect(t,!h.busy && b.lease_debt == 0 && sw.lc_occupied(&h.lc) == 0)
		testing.expect(t,sw.tc_pin_count(&h.cache) == 0 && ws.published)
	}
}

title_broken :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (sw.Text_Made,bool) {
	made, ok := title_make(user,text,size,rgba,scale)
	if text == "Title" {return {},false}
	return made,ok
}

title_alone :: proc(t: ^testing.T, broken: bool) {
	ws: Workspace
	app: sw.App
	specs := [1]Pane_Spec{{kind=.Draw,title="Title",width=strip.proportion(1,2)}}
	if !testing.expect_value(t,init(&ws,{},specs[:]),Error.None) {return}
	h := &app.host
	defer drop_pointer_fixture(t,&ws,&app)
	p := Title_Probe{ws=&ws}
	env := sw.Env{text={user=&p,make=title_broken if broken else title_make,destroy=test_drop_text}}
	cfg := strip_config()
	cfg.cache_bytes = 128 if broken else 64
	if !testing.expect(t,sw.host_init(h,env,cfg) == .Ok) {return}
	m := sw.Metrics_In{width=960,height=600,scale=2,pixel_w=1920,pixel_h=1200,revision=1}
	sw.host_resize(h,m,0)
	if !testing.expect(t,attach(&ws,&app,0) == .None) {return}
	b := ws.boxes[0]
	h.recs[0].ops.draw = title_draw
	sw.host_focus(h,true,0)
	ws.have_metrics = true
	ws.frame = {valid=true,seq=2,slot=-1}
	a,i := sw.host_begin_attempt(h,2,2,m)
	if broken {
		frame_end(&ws)
		testing.expect_value(t,a,sw.Attempt.Defer)
		testing.expect(t,i == -1 && !h.busy && !h.hits_ok && !ws.published)
		testing.expect(t,p.title_saw_ticket && p.valid_discard && p.discarded == 1 && p.encoded == 0)
		sw.host_tick(h,101)
		testing.expect(t,!h.failed && h.lc.wakes == 0 && h.lc.deferred && b.lease_debt == 0)
		sw.host_tick(h,102)
		testing.expect(t,h.lc.wakes == 1 && !h.lc.deferred)
		testing.expect(t,p.recorded == 1 && sw.tc_pin_count(&h.cache) == 0)
		return
	}
	if !testing.expect_value(t,a,sw.Attempt.Go) {return}
	testing.expect(t,p.title_saw_ticket && p.recorded == 1 && p.discarded == 0)
	list := &h.slots[i].list
	testing.expect(t,len(list.draws) == 1 && len(list.pins) == 1 && len(list.customs) == 1)
	testing.expect(t,sw.tc_pin_count(&h.cache) == 1 && b.lease_debt == 1 && h.recs[0].drawn)
	testing.expect(t,sw.host_encoded(h,i))
	sw.host_end_attempt(h,2)
	sw.host_reconcile(h,2)
	frame_end(&ws)
	testing.expect(t,h.hits_ok && ws.published && !ws.failed && !h.failed && !h.lc.deferred)
	testing.expect(t,sw.host_complete(h,i,h.lc.slots[i].inc,true) == .Done)
	testing.expect(t,p.completed == 1 && p.discarded == 0 && b.lease_debt == 0 && sw.tc_pin_count(&h.cache) == 0)
}

@(test) title_alone_go :: proc(t: ^testing.T) {title_alone(t,false)}
@(test) title_alone_failed :: proc(t: ^testing.T) {title_alone(t,true)}
