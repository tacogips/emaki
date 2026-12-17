package main

import "base:runtime"
import "core:os"
import "core:strings"
import ime "../../../vendor/gekko/ime"
import sc "emaki:stream_composer"
import policy "emaki:stream_composer/decisions"
import q "../../../vendor/raven/quint-odin"

Rig :: struct {
	c: sc.Composer,
	backing: runtime.Allocator,
	fault,epoch: int,
	tripped,bad: bool,
	events: Log,
	redo,clip: Payload,
}
State :: struct {
	rigs: [2]Rig,
	actual: Expected,
}

inject :: proc(data: rawptr,mode: runtime.Allocator_Mode,size,alignment: int,
               old: rawptr,old_size: int,loc := #caller_location) -> ([]byte,runtime.Allocator_Error) {
	r := (^Rig)(data)
	#partial switch mode {
	case .Alloc,.Alloc_Non_Zeroed,.Resize,.Resize_Non_Zeroed:
		// Phase 2 is inside stream_submit_composer, after the internal draft write.
		if r.fault == 1 || (r.fault == 2 && loc.procedure == "entry_new" &&
		    strings.has_suffix(loc.file_path,"/stream/stream.odin")) {
			r.tripped = true
		}
		if r.tripped {return nil,.Out_Of_Memory}
	}
	return r.backing.procedure(r.backing.data,mode,size,alignment,old,old_size,loc)
}

capture :: proc(text: string) -> Payload {
	p := Payload{n=len(text)}
	copy(p.data[:],transmute([]u8)text)
	return p
}

clip_write :: proc(user: rawptr,text: string) -> bool {
	r := (^Rig)(user)
	if len(text) > len(r.clip.data) {r.bad = true;return false}
	r.clip = capture(text)
	return true
}

notify :: proc(user: rawptr,event: sc.Event) {
	r := (^Rig)(user)
	v,ok,e := sc.history_by_id(&r.c,event.id)
	d,de := sc.draft(&r.c)
	_,busy := sc.start_stream(&r.c)
	if !ok || e != .None || de != .None || d.text != "" || d.undo != 0 || d.redo != 0 ||
	   v.content != event.text || v.role != .User || busy != .Busy || r.events.n >= 4 {
		r.bad = true
		return
	}
	r.events.items[r.events.n] = {id=event.id,user=true,body=capture(event.text)}
	r.events.n += 1
}

open_owner :: proc(r: ^Rig,i: int) -> bool {
	r.backing = context.allocator
	o := sc.Options{mode=.Rich if i == 1 else .Code,user=r,sink=notify,clipboard={user=r,write=clip_write}}
	if sc.init(&r.c,o,{procedure=inject,data=r},context.allocator) != .None {return false}
	r.epoch += 1
	h := 101 if i == 0 else 100
	upper,_ := policy.split(u32(h))
	result := sc.configure(&r.c,{0,0,180,f64(h)},{0,0,180,f64(h)},
		{width=180,height=f64(h),scale=1,pixel_w=180,pixel_h=h,revision=1},true)
	v,e := sc.history_view(&r.c)
	return result.err == .None && e == .None && v.viewport.height == f64(upper) && int(upper) == h/2
}

observe :: proc(st: ^State) -> bool {
	for &r,i in st.rigs {
		d,e := sc.draft(&r.c)
		s := View{rich=i == 1,opened=e == .None,epoch=r.epoch,events=r.events,redo=r.redo,clip=r.clip}
		if r.bad {return false}
		if e == .Closed {
			_,closed := sc.next_id(&r.c)
			if closed != .Closed {return false}
		} else {
			if e != .None || d.selection.anchor != uint(len(d.text)) ||
			   d.selection.head != d.selection.anchor || d.undo != int(len(d.text)>0 && !(s.rich && d.marked)) ||
			   d.redo != int(r.redo.n>0) {return false}
			s.focus,s.draft,s.marked = d.focused,capture(d.text),d.marked
			hv,he := sc.history_view(&r.c)
			if he != .None {return false}
			s.sel_on = hv.selected
			s.first = {int(hv.first.id),int(hv.first.offset)}
			s.last = {int(hv.last.id),int(hv.last.offset)}
			n,ne := sc.history_count(&r.c)
			id,ie := sc.next_id(&r.c)
			if ne != .None || ie != .None || n>4 || id != u64(n) {return false}
			s.entries.n = int(n)
			for j in 0..<n {
				v,ok,ve := sc.history_at(&r.c,j)
				if !ok || ve != .None || v.id != u64(j) || (v.role != .User && v.role != .Assistant) {return false}
				s.entries.items[j] = {v.id,v.role == .User,v.streaming,capture(v.content)}
			}
		}
		st.actual.owners[i] = s
	}
	return true
}

apply_init :: proc(st: ^State,a: Action) -> bool {
	if a != (Action{op="init"}) {return false}
	for &r,i in st.rigs {if !open_owner(&r,i) {return false}}
	if !observe(st) {return false}
	st.actual.prev = st.actual.owners
	st.actual.outcome.receipt = -1
	return true
}

apply_step :: proc(st: ^State,a: Action) -> bool {
	if a.who < 0 || a.who > 1 || a.token < 0 || a.token > 4 || a.fault < 0 || a.fault > 2 ||
	   a.target < 0 || (a.target > 4 && a.target != 99) {return false}
	if a.fault != 0 && a.op != "submit" || a.token != 0 && a.op != "insert" && a.op != "append" ||
	   a.target != 0 && a.op != "append" && a.op != "finish" && a.op != "select" && a.op != "selectrev" {return false}
	r := &st.rigs[a.who]
	st.actual.prev = st.actual.owners
	st.actual.steps += 1
	pre := st.actual.prev[a.who]
	out := Outcome{receipt= -1}
	texts := [?]string{""," ","漢","\x00\r\na","🙂"}
	err: sc.Error
	res: sc.Result
	switch a.op {
	case "open":
		if pre.opened || !open_owner(r,a.who) {return false}
		out.changed = true
	case "close":
		if sc.destroy(&r.c) != .None {return false}
		r.events,r.redo,r.clip = {},{},{}
		out.changed = pre.opened
	case "start":
		id,e := sc.start_stream(&r.c)
		err = e
		if e == .None {out.changed,out.receipt = true,int(id)}
	case "append": out.changed,err = sc.append_stream(&r.c,u64(a.target),texts[a.token])
	case "finish": out.changed,err = sc.finish_stream(&r.c,u64(a.target))
	case "mark","unmark":
		if a.op == "mark" {res = sc.deliver(&r.c,.Mark,"漢",{1,0},ime.MISSING)}
		else {res = sc.deliver(&r.c,.Unmark,"",ime.MISSING,ime.MISSING)}
		out.changed,err = res.changed,res.err
	case "select","selectrev":
		if pre.marked {return false}
		if !pre.opened {
			err = sc.select_history(&r.c,{u64(a.target),0},{u64(a.target),0}).err
		} else if a.target >= pre.entries.n {
			err = sc.select_history(&r.c,{u64(a.target),0},{u64(a.target),0}).err
			if err != .Invalid {return false}
			err = .None
		} else {
			v,ok,ve := sc.history_at(&r.c,uint(a.target))
			if !ok || ve != .None {return false}
			length := u64(len(v.content))
			fres := sc.focus(&r.c,.History)
			if fres.err != .None {return false}
			f,l := sc.Position{u64(a.target),0},sc.Position{u64(a.target),length}
			if a.op == "selectrev" {f,l = l,f}
			res = sc.select_history(&r.c,f,l)
			out.changed,err = fres.redraw || res.changed,res.err
		}
	case "selectall":
		if pre.marked {return false}
		if !pre.opened {
			err = sc.key(&r.c,"a",{.Command}).err
		} else if pre.entries.n == 0 {
			if !pre.focus {
				res = sc.key(&r.c,"a",{.Command})
				if res.err != .None || res.changed {return false}
			}
		} else {
			fres := sc.focus(&r.c,.History)
			if fres.err != .None {return false}
			res = sc.key(&r.c,"a",{.Command})
			out.changed,err = fres.redraw || res.changed,res.err
		}
	case "copy":
		if !pre.opened {
			err = sc.key(&r.c,"c",{.Command}).err
		} else if !pre.focus {
			res = sc.key(&r.c,"c",{.Command})
			out.changed,err = false,res.err
			if res.changed {return false}
		}
	case "focus":
		res = sc.focus(&r.c,.History if pre.focus else .Editor)
		out.changed,err = res.redraw,res.err
	case "insert","undo","redo","submit","hostkey":
		switch a.op {
		case "insert": res = sc.insert_text(&r.c,texts[a.token])
		case "hostkey": res = sc.key(&r.c,"q",{.Command})
		case "undo": res = sc.key(&r.c,"z",{.Command})
		case "redo": res = sc.key(&r.c,"z",{.Command,.Shift})
		case "submit":
			r.fault = a.fault
			res = sc.key(&r.c,"enter",{.Command})
			out.failed = r.tripped
			r.fault,r.tripped = 0,false
			if res.submitted {out.receipt = int(res.id)}
		}
		err,out.changed = res.err,res.changed
		if res.changed {r.redo = pre.draft if a.op == "undo" else Payload{}}
	case: return false
	}
	if out.failed {
		if err != .Allocation {return false}
	} else if err != .None && (err != .Closed || pre.opened) {return false}
	st.actual.outcome = out
	return observe(st)
}

compare :: proc(st: ^State,e: Expected,diffs: ^[dynamic]q.Field_Diff) -> bool {
	s := &st.actual
	if !q.check_field(diffs,"steps",e.steps,s.steps) || !q.check_field(diffs,"outcome",e.outcome,s.outcome) {return false}
	for i in 0..<2 {
		if !q.check_field(diffs,"prev",e.prev[i],s.prev[i]) {return false}
		a,b := e.owners[i],s.owners[i]
		if !q.check_field(diffs,"draft",a.draft,b.draft) || !q.check_field(diffs,"focus",a.focus,b.focus) ||
		   !q.check_field(diffs,"events.count",a.events.n,b.events.n) ||
		   !q.check_field(diffs,"entries.count",a.entries.n,b.entries.n) ||
		   !q.check_field(diffs,"owner",a,b) {return false}
	}
	return true
}
cleanup :: proc(st: ^State) {
	for &r in st.rigs {sc.destroy(&r.c)}
}
action_name :: proc(a: Action) -> string {return a.op}
main :: proc() {
	driver := q.Driver(State,Expected,Action){
		name="stream_composer",decode_action=decode_action,decode_expected=decode_expected,
		apply_init=apply_init,apply_step=apply_step,compare=compare,cleanup=cleanup,action_name=action_name,
	}
	os.exit(q.run_cli(driver))
}
