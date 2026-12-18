#+build darwin
#+test
package stream_composer

import "base:runtime"
import "core:testing"
import stream "../stream"
import gpu "../../vendor/gekko/gpu"
import win "../../vendor/gekko/window"

Probe :: struct {
	t: ^testing.T,
	c: ^Composer,
	events: int,
	saved: Event,
	copy: stream.Stream,
}

observe_submit :: proc(user: rawptr,ev: Event) {
	p := (^Probe)(user)
	t,c := p.t,p.c
	p.events += 1
	d,de := draft(c)
	testing.expect(t,de == .None && d.focused && d.text == "" && d.undo == 0 && d.redo == 0)
	n,e := history_count(c)
	testing.expect(t,e == .None && n == 1 && ev.id == 0)
	v,ok,ve := history_by_id(c,ev.id)
	testing.expect(t,ok && ve == .None && v.content == ev.text && v.role == .User && !v.streaming)
	testing.expect(t,raw_data(v.content) != raw_data(ev.text))
	_,busy := start_stream(c)
	testing.expect_value(t,busy,Error.Busy)
	testing.expect_value(t,destroy(c),Error.Busy)
	testing.expect_value(t,key(c,"enter",{.Command}).err,Error.Busy)
	testing.expect_value(t,insert_text(c,"nested").err,Error.Busy)
	testing.expect_value(t,snapshot(c,&p.copy,context.allocator),Error.None)
	p.saved,e = clone_event(ev,context.allocator)
	testing.expect_value(t,e,Error.None)
}

layout_test :: proc(c: ^Composer,active := true,width := 320.0) -> Result {
	box := gpu.Rect{0,0,width,100.5}
	m := win.Metrics{width=320,height=100.5,scale=2,pixel_w=640,pixel_h=201,revision=1}
	return configure(c,box,box,m,active)
}

@(test)
test_whitespace_submission_is_preserved :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		testing.expect_value(t,init(&c,{mode=mode},context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		testing.expect(t,insert_text(&c," \t").changed)
		r := key(&c,"enter",{.Command})
		testing.expect(t,r.submitted && r.err == .None, "whitespace submission must succeed")
		if r.submitted {
			entry,found,err := history_by_id(&c,r.id)
			testing.expect(t,found && err == .None && entry.content == " \t")
		}
	}
}

@(test)
test_unknown_stream_id_is_inert :: proc(t: ^testing.T) {
 c: Composer
 testing.expect_value(t,init(&c,{mode=.Code},context.allocator,context.allocator),Error.None)
 defer destroy(&c)
 id, err := start_stream(&c)
 testing.expect(t,err == .None && id == 0)
 ok, append_err := append_stream(&c,99,"wrong")
 testing.expect(t,!ok && append_err == .None, "unknown stream ID must remain inert")
 entry, found, read_err := history_by_id(&c,id)
 testing.expect(t,found && read_err == .None && entry.content == "" && entry.streaming)
}

@(test)
test_finished_stream_is_inert :: proc(t: ^testing.T) {
	c: Composer
	testing.expect_value(t,init(&c,{mode=.Code},context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	id, err := start_stream(&c)
	testing.expect(t,err == .None)
	ok, finish_err := finish_stream(&c,id)
	testing.expect(t,ok && finish_err == .None)
	ok, finish_err = finish_stream(&c,id)
	testing.expect(t,!ok && finish_err == .None, "finished stream must remain inert")
}

@(test)
public_composer_submits_once_and_exposes_only_committed_state :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		p := Probe{t=t,c=&c}
		o := Options{mode=mode,sink=observe_submit,user=&p}
		testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c,false).err,Error.None)
		testing.expect(t,!insert_text(&c,"ignored").handled)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		v,e := history_view(&c)
		testing.expect(t,e == .None && v.viewport.height == 50)
		text :: "日\x00本\r\n🙂 "
		r := insert_text(&c,text)
		testing.expect(t,r.changed && r.err == .None)
		before,be := draft(&c)
		testing.expect(t,be == .None && before.text == text && before.undo == 1)
		if mode == .Code {r = key(&c,"Return",{.Command,.Shift})}
		else {r = rich_event(&c,{kind=.Key,key="enter",mods={.Command}})}
		testing.expect(t,r.err == .None && r.submitted && r.id == 0 && p.events == 1)
		if !r.submitted {continue}
		defer destroy_event(&p.saved,context.allocator)
		defer stream.stream_destroy(&p.copy)
		testing.expect(t,!key(&c,"z",{.Command}).changed)
		testing.expect(t,!key(&c,"enter",{.Command}).submitted && p.events == 1)
		a,ae := start_stream(&c)
		b,be2 := start_stream(&c)
		testing.expect(t,ae == .None && be2 == .None && a == 1 && b == 2)
		for id in ([3]u64{a,b,a}) {
			ok,err := append_stream(&c,id,"応答")
			testing.expect(t,ok && err == .None)
		}
		ok,err := finish_stream(&c,a)
		testing.expect(t,ok && err == .None)
		answer,found,read := history_at(&c,1)
		testing.expect(t,found && read == .None && answer.content == "応答応答" && !answer.streaming)
		testing.expect_value(t,destroy(&c),Error.None)
		testing.expect_value(t,p.saved.text,text)
		entry,exists := stream.stream_entry_at(&p.copy,0)
		testing.expect(t,exists && entry.content == text && stream.stream_count(&p.copy) == 1)
		_,closed := next_id(&c)
		testing.expect_value(t,closed,Error.Closed)
	}
}

@(test)
submit_failure_preserves_draft_undo_and_projection_for_retry :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		passed := false
		for limit in 0..<128 {
			f := Fail_Allocator{backing=context.allocator,fail_at=max(int)}
			a := runtime.Allocator{procedure=fail_alloc,data=&f}
			c: Composer
			testing.expect_value(t,init(&c,{mode=mode},a,context.allocator),Error.None)
			defer destroy(&c)
			testing.expect_value(t,layout_test(&c).err,Error.None)
			testing.expect(t,insert_text(&c,"送信\nretry").changed)
			before,_ := draft(&c)
			view,_ := history_view(&c)
			f.fail_at = f.calls+limit
			r := key(&c,"enter",{.Command})
			if r.submitted {
				testing.expect(t,limit > 4 && r.id == 0 && r.err == .None)
				passed = true
				break
			}
			after,_ := draft(&c)
			current,_ := history_view(&c)
			id,_ := next_id(&c)
			testing.expect_value(t,r.err,Error.Allocation)
			testing.expect(t,before == after && after.text == "送信\nretry" && id == 0 && current.generation == view.generation)
			f.fail_at = max(int)
			retry := key(&c,"enter",{.Command})
			testing.expect(t,retry.submitted && retry.id == 0 && retry.err == .None)
		}
		testing.expect(t,passed)
	}
}

// A fractional pane with less than one text pixel must not admit submission.
@(test)
fractional_gutter_suspends_submission :: proc(t: ^testing.T) {
	c: Composer
	o := Options{mode=.Code,initial="送る"}
	testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None)
	defer destroy(&c)
	testing.expect_value(t,layout_test(&c,true,40.5).err,Error.None)
	testing.expect(t,!key(&c,"enter",{.Command}).submitted, "fractional gutter must suspend submission")
}

@(test)
detached_panes_route_focus_and_wheel_independently :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		o := Options{mode=mode,initial="送る"}
		if mode == .Rich {
			o.style.font = {size=16,line_height=20,weight=400}
			o.style.gutter.enabled = true
		}
		testing.expect_value(t,init(&c,o,context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		// At 2x scale 40.5 points survives pixel alignment, but Rich's
		// integer text area still has zero width. Both engines must suspend.
		for w in ([3]f64{39,40,40.5}) {
			testing.expect_value(t,layout_test(&c,true,w).err,Error.None)
			testing.expect(t,!key(&c,"enter",{.Command}).submitted)
			d,_ := draft(&c)
			testing.expect(t,!d.focused && d.text == "送る")
		}
		testing.expect_value(t,layout_test(&c,true,41).err,Error.None)
		d,_ := draft(&c)
		testing.expect(t,d.focused)
		testing.expect(t,pointer(&c,{kind=.Down,x=15,y=10}).handled)
		d,_ = draft(&c)
		testing.expect(t,!d.focused && d.text == "送る")
		testing.expect(t,!insert_text(&c,"bad").changed && !key(&c,"enter",{.Command}).submitted)
		testing.expect_value(t,focus(&c,.Editor).err,Error.None)
		id,_ := start_stream(&c)
		ok,e := append_stream(&c,id,"0\n1\n2\n3\n4\n5")
		testing.expect(t,ok && e == .None)
		v,_ := history_view(&c)
		testing.expect(t,v.following)
		r := scroll(&c,{x=20,y=49.99,dy=7.25,precise=true})
		testing.expect(t,r.handled && r.err == .None)
		locked,_ := history_view(&c)
		testing.expect(t,!locked.following && locked.residual == 2.75)
		testing.expect_value(t,focus(&c,.History).err,Error.None)
		testing.expect(t,!insert_text(&c,"bad").changed && !key(&c,"enter",{.Command}).submitted)
		testing.expect_value(t,focus(&c,.Editor).err,Error.None)
		r = key(&c,"enter",{.Command})
		testing.expect(t,r.submitted && r.id == 1)
		after,_ := history_view(&c)
		testing.expect(t,!after.following && after.anchor == locked.anchor && after.residual == locked.residual)
	}
}

@(test)
init_and_reset_own_font_names_and_unwind_allocation_errors :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		reached := false
		for limit in 0..<96 {
			c: Composer
			f := Fail_Allocator{backing=context.allocator,fail_at=limit}
			a := runtime.Allocator{procedure=fail_alloc,data=&f}
			bytes := [3]u8{'A','B','C'}
			o := Options{mode=mode,family=string(bytes[:]),initial="draft"}
			if mode == .Rich {
				o.style.font = {size=16,line_height=20,weight=400,family={kind=.Named,name=o.family}}
			}
			err := init(&c,o,a,context.allocator)
			if err != .None {
				testing.expect(t,err == .Allocation && c.state == nil)
				continue
			}
			defer destroy(&c)
			f.fail_at = max(int)
			bytes[0] = 'X'
			s,_ := access(&c)
			testing.expect_value(t,s.options.family,"ABC")
			if mode == .Rich {testing.expect_value(t,s.options.style.font.family.name,"ABC")}
			reached = true
			break
		}
		testing.expect(t,reached)
	}
}

// Owner-level ID exhaustion: at next_id == max(u64) submit and start must
// refuse with Overflow while preserving draft, history and next_id.
@(test)
owner_id_exhaustion_preserves_draft_and_history :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		testing.expect_value(t,init(&c,{mode=mode},context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		testing.expect(t,insert_text(&c,"keep me").changed)
		s,_ := access(&c)
		s.transcript.history.store.next_id = max(u64)
		r := key(&c,"enter",{.Command})
		testing.expect(t,r.handled && !r.submitted)
		testing.expect_value(t,r.err,Error.Overflow)
		d,_ := draft(&c)
		testing.expect_value(t,d.text,"keep me")
		nid,ne2 := next_id(&c)
		n,_ := history_count(&c)
		testing.expect(t,ne2 == .None && nid == max(u64) && n == 0)
		_,se := start_stream(&c)
		testing.expect_value(t,se,Error.Overflow)
		d2,_ := draft(&c)
		testing.expect_value(t,d2.text,"keep me")
	}
	// History staging refuses issuance at exhaustion independently.
	h: History
	history_init(&h,context.allocator)
	defer history_destroy(&h)
	h.store.next_id = max(u64)
	u := History_Update{kind=.Start}
	testing.expect_value(t,history_stage(&h,&u),Error.Overflow)
	v := History_Update{kind=.Submit,chunk="x"}
	testing.expect_value(t,history_stage(&h,&v),Error.Overflow)
}

// Two concurrent Composer instances (Rust parity): each issues ID 0
// independently, drafts and streams never cross.
@(test)
empty_submit_is_unchanged_and_states_are_independent :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		a,b: Composer
		testing.expect_value(t,init(&a,{mode=mode},context.allocator,context.allocator),Error.None)
		defer destroy(&a)
		testing.expect_value(t,init(&b,{mode=mode},context.allocator,context.allocator),Error.None)
		defer destroy(&b)
		testing.expect_value(t,layout_test(&a).err,Error.None)
		testing.expect_value(t,layout_test(&b).err,Error.None)
		// Empty submit is a handled no-op on both.
		ra := key(&a,"enter",{.Command})
		rb := key(&b,"enter",{.Command})
		testing.expect(t,ra.handled && !ra.submitted && ra.err == .None)
		testing.expect(t,rb.handled && !rb.submitted && rb.err == .None)
		testing.expect(t,insert_text(&a,"only a").changed)
		testing.expect(t,insert_text(&b,"only b").changed)
		sa := key(&a,"enter",{.Command})
		sb := key(&b,"enter",{.Command})
		testing.expect(t,sa.submitted && sa.id == 0 && sa.err == .None)
		testing.expect(t,sb.submitted && sb.id == 0 && sb.err == .None)
		ea,_,_ := history_by_id(&a,0)
		eb,_,_ := history_by_id(&b,0)
		testing.expect_value(t,ea.content,"only a")
		testing.expect_value(t,eb.content,"only b")
		ida,_ := start_stream(&a)
		testing.expect_value(t,ida,u64(1))
		ok,_ := append_stream(&a,ida,"reply a")
		testing.expect(t,ok)
		na,_ := history_count(&a)
		nb,_ := history_count(&b)
		testing.expect(t,na == 2 && nb == 1)
		// Destroying a leaves b fully usable.
		testing.expect_value(t,destroy(&a),Error.None)
		testing.expect(t,insert_text(&b,"still here").changed)
		s2 := key(&b,"enter",{.Command})
		testing.expect(t,s2.submitted && s2.id == 1)
	}
}

@(test)
insert_accepts_borrowed_draft_as_input :: proc(t: ^testing.T) {
	for mode in ([2]Mode{.Code,.Rich}) {
		c: Composer
		testing.expect_value(t,init(&c,Options{mode=mode,initial="漢🙂"},context.allocator,context.allocator),Error.None)
		defer destroy(&c)
		testing.expect_value(t,layout_test(&c).err,Error.None)
		before,e := draft(&c)
		testing.expect_value(t,e,Error.None)
		r := insert_text(&c,before.text)
		testing.expect(t,r.err == .None && r.changed)
		after,ae := draft(&c)
		testing.expect(t,ae == .None && after.text == "漢🙂漢🙂")
	}
}
