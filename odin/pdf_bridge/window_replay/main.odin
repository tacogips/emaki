package main

import "core:fmt"
import "core:os"
import pdf ".."
import re "../../rich_editor"
import q "../../../vendor/raven/quint-odin"

State :: struct {
	f: re.Frames,
	s: pdf.Window_Sources,
	captured: u64,
	ack, wake: bool,
}

act :: proc(x:^State,row:q.Row) -> bool {
	k,_ := row["op"].(string)
	x.ack,x.wake = false,false
	f := &x.f
	switch k {
	case "init": x^ = {f={single=true},s={bound=true,requested=1}}
	case "during","keys","revision":
		if re.frames_occupied(f) == 0 {
			idx,ok := re.frames_reserve(f)
			if !ok {return false}
			epoch := x.s.requested
			ticket := re.Layer_Ticket{revision=1,epoch=epoch}
			if !pdf.ticket_current(&x.s,epoch,1,ticket,true) {return false}
			if k == "during" && pdf.request_source_replacement(&x.s) != .None {return false}
			rev: u64 = 2 if k == "revision" else 1
			if pdf.ticket_current(&x.s,epoch,rev,ticket,k != "keys") {return false}
			re.frames_cancel(f,idx)
			retry := re.frames_retry_stale(f)
			if retry == f.failed {return false}
		}
	case "halt": return f.failed
	case "draw":
		if i,ok := re.frames_reserve(f); ok {
			x.captured = x.s.requested
			return i == 0 && re.frames_encoded(f,i,1,x.captured)
		}
	case "request": return pdf.request_source_replacement(&x.s) == .None
	case "submit": _,_ = re.frames_reconcile(f,1)
	case "abandon": _,_ = re.frames_reconcile(f,0)
	case "late":
		if re.frames_complete(f,0,0) != .Ignored {return false}
	case "complete":
		inc := f.slots[0].inc
		if re.frames_confirm(f,0,inc) {
			if re.frames_complete(f,0,inc) != .Done {return false}
			x.ack = pdf.source_current(&x.s,x.captured,x.captured)
			if !x.ack {f.deferred = true}
		}
	case "tick": x.wake = re.display_wake(f,true,true,false)
	case: return false
	}
	return true
}

matches :: proc(x:^State,row:q.Row) -> bool {
	f := &x.f
	phase := u64(0)
	switch f.slots[0].state {
	case .Free:
	case .Reserved: return false
	case .Encoded: phase = 1
	case .Submitted: phase = 2
	}
	for key,i in ([5]string{"phase","wanted","captured","pins","released"}) {
		n,ok := q.integer(row[key])
		if !ok || n < 0 || u64(n) != ([5]u64{phase,x.s.requested,x.captured,f.created,f.released})[i] {return false}
	}
	for key,i in ([5]string{"ack","deferred","wake","spent","stopped"}) {
		v,ok := row[key].(bool)
		if !ok || v != ([5]bool{x.ack,f.deferred,x.wake,f.stale_retry_used,f.failed})[i] {return false}
	}
	return re.frames_drained(f) == (phase == 0) && re.frames_occupied(f) <= 1
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	m := q.Model(State){selector="op",matches=matches}
	m.actions = make(type_of(m.actions))
	defer delete(m.actions)
	for k in ([12]string{"init","halt","during","keys","revision","draw","request","submit","abandon","complete","tick","late"}) {m.actions[k] = act}
	for file in os.args[1:] {
		x: State
		if !q.replay(m,&x,file) {os.exit(1)}
	}
	fmt.println("Replayed",len(os.args)-1,"traces")
}
