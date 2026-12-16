#+test
#+build darwin
package main

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import "../../../vendor/gekko/ime"
import q "../../../vendor/raven/quint-odin"
import term ".."
import tv "../view"

PH_Input :: struct {fixture:int, op:string, arg:int}
PH_Frame :: struct {
	phase, kind, serial, tail, pos, rev, depth, stamp, disp: int,
	deliveries, dispatch, refused, released, retries, applied, retired: int,
	a, b, c, focus, normal, marked, dirty, held: bool,
}
PH_Expected :: struct {prev, frame: PH_Frame}
PH_State :: struct {
	h: Host,
	f: Fail_Alloc,
	ids: [3]int,
	disp: int,
	up, started: bool,
	last: PH_Frame,
}
PH_TAILS := [?]string{"","x","日","😺","cd a","x語"}

ph_action :: proc(row: q.Record, a: mem.Allocator) -> (r: PH_Input, err: q.Decode_Error) {
	q.require_exact_fields(row, {"fixture","op","arg","prev","frame"}) or_return
	r.fixture = q.expect_int(q.field_value(row,"fixture"),int) or_return
	r.op = q.expect_string(q.field_value(row,"op")) or_return
	r.arg = q.expect_int(q.field_value(row,"arg"),int) or_return
	return
}

ph_record :: proc(value: q.Value) -> (r: PH_Frame, err: q.Decode_Error) {
	row := q.expect_record(value) or_return
	q.require_exact_fields(row, {"phase","kind","serial","tail","pos","rev","depth","stamp","disp","deliveries","dispatch","refused","released","retries","applied","retired","a","b","c","focus","normal","marked","dirty","held"}) or_return
	r.phase = q.expect_int(q.field_value(row,"phase"),int) or_return
	r.kind = q.expect_int(q.field_value(row,"kind"),int) or_return
	r.serial = q.expect_int(q.field_value(row,"serial"),int) or_return
	r.tail = q.expect_int(q.field_value(row,"tail"),int) or_return
	r.pos = q.expect_int(q.field_value(row,"pos"),int) or_return
	r.rev = q.expect_int(q.field_value(row,"rev"),int) or_return
	r.depth = q.expect_int(q.field_value(row,"depth"),int) or_return
	r.stamp = q.expect_int(q.field_value(row,"stamp"),int) or_return
	r.disp = q.expect_int(q.field_value(row,"disp"),int) or_return
	r.deliveries = q.expect_int(q.field_value(row,"deliveries"),int) or_return
	r.dispatch = q.expect_int(q.field_value(row,"dispatch"),int) or_return
	r.refused = q.expect_int(q.field_value(row,"refused"),int) or_return
	r.released = q.expect_int(q.field_value(row,"released"),int) or_return
	r.retries = q.expect_int(q.field_value(row,"retries"),int) or_return
	r.applied = q.expect_int(q.field_value(row,"applied"),int) or_return
	r.retired = q.expect_int(q.field_value(row,"retired"),int) or_return
	r.a = q.expect_bool(q.field_value(row,"a")) or_return
	r.b = q.expect_bool(q.field_value(row,"b")) or_return
	r.c = q.expect_bool(q.field_value(row,"c")) or_return
	r.focus = q.expect_bool(q.field_value(row,"focus")) or_return
	r.normal = q.expect_bool(q.field_value(row,"normal")) or_return
	r.marked = q.expect_bool(q.field_value(row,"marked")) or_return
	r.dirty = q.expect_bool(q.field_value(row,"dirty")) or_return
	r.held = q.expect_bool(q.field_value(row,"held")) or_return
	return
}

ph_decode :: proc(row: q.Record, a: mem.Allocator) -> (r: PH_Expected, err: q.Decode_Error) {
	r.prev = ph_record(q.field_value(row,"prev")) or_return
	r.frame = ph_record(q.field_value(row,"frame")) or_return
	return
}

ph_init :: proc(s: ^PH_State, a: PH_Input) -> bool {
	if a.op != "init" || a.fixture < 1 || a.fixture > 2 || a.arg < 0 || a.arg > 4 {return false}
	s.disp = -1
	h := &s.h
	s.up = host_init(h,.Smoke,"/a","/",u64(a.fixture),fail_alloc_make(&s.f,context.allocator))
	if !s.up {return false}
	host_use_fake(h,respond_ok)
	host_focus(h,true)
	if a.arg != 0 {
		_,err := term.session_insert_text(&h.sess,PH_TAILS[a.arg])
		if err != .None {return false}
	}
	if !tv.view_proj_start(&h.view) {return false}
	h.up += {.Proj}
	if !tv.view_measure(&h.view) || !tv.view_resize(&h.view,
		{width=360,height=120,pixel_w=360,pixel_h=120,scale=1,revision=1}) {return false}
	host_after(h)
	return true
}

ph_cleanup :: proc(s: ^PH_State) {
	if s.up {
		for s.h.in_native > 0 {text_done(&s.h)}
		host_teardown(&s.h)
	}
}

ph_step :: proc(s: ^PH_State, a: PH_Input) -> bool {
	h := &s.h
	v := &h.view
	s.disp = -1
	if a.fixture != int(term.session_generation(&h.sess)) {return false}
	if a.op != "type" && a.op != "key" && a.op != "refuse" && a.arg != 0 {return false}
	if h.closed && a.op != "idle" && a.op != "leave" {return false}
	switch a.op {
	case "key","refuse":
		if a.arg < 0 || a.arg > 15 {return false}
		t,id := a.arg/4,a.arg%4
		ev := Key_Input{key_code=KEY_RETURN,timestamp=f64(t)}
		if t == 3 {ev.timestamp = math.nan_f64()}
		if id != 0 {ev.identity = &s.ids[id-1]}
		if a.op == "refuse" {h.fake.reject = .Busy}
		s.disp = int(host_key_input(h,ev))
		h.fake.reject = .Accepted
	case "type":
		if a.arg < 1 || a.arg > 4 {return false}
		_,err := term.session_insert_text(&h.sess,PH_TAILS[a.arg])
		if err != .None {return false}
		host_after(h)
	case "mark":
		if ime.mark_text(tv.view_ime_session(v),"日",{1,0},ime.MISSING) != .None {return false}
	case "commit":
		if ime.insert_text(tv.view_ime_session(v),"語",ime.MISSING) != .None {return false}
		tv.view_proj_flush(v)
	case "reset":
		if ime.cancel(tv.view_ime_session(v)) != .None {return false}
		tv.view_proj_flush(v)
	case "deferReset": tv.view_proj_cancel(v)
	case "flush": tv.view_proj_flush(v)
	case "esc":
		if host_key_input(h,{key_code=KEY_ESCAPE}) != .Consumed {return false}
	case "focus","blur": host_focus(h,a.op == "focus")
	case "enter":
		if h.in_native >= 2 {return false}
		h.in_native += 1
	case "leave":
		if h.in_native == 0 {return false}
		text_done(h)
	case "pointer":
		res := tv.view_pointer(v,{kind=.Down,x=30,y=60})
		if !res.handled || v.drag {return false}
	case "wheel": tv.view_scroll(v,{precise=true,dy=23})
	case "hold":
		arm(&s.f,1)
		host_service(h)
		if !s.f.failed {return false}
		arm(&s.f,0)
	case "service": host_service(h)
	case "cancel":
		stop,changed := term.session_cancel(&h.sess)
		if !changed {return false}
		host_forward_stop(h,stop)
	case "close": host_close(h)
	case "idle":
		if !h.closed {return false}
		host_service(h)
		host_close(h)
	case: return false
	}
	return !h.failed
}

ph_compare :: proc(s: ^PH_State, expected: PH_Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	h := &s.h
	x := &h.sess
	stats := h.stats
	kind,serial := term.session_live(x)
	sel := term.session_selection(x)
	got := PH_Frame{
		phase=int(term.session_phase(x)),kind=int(kind),serial=int(serial),
		tail= -1,pos=int(sel.head)-int(term.session_prompt_start(x)),rev=int(term.session_revision(x)),
		depth=int(h.in_native),stamp=int(h.last_ts) if h.have_event else -1,disp=s.disp,
		deliveries=stats.deliveries,dispatch=stats.dispatched,refused=stats.rejected_starts,
		released=stats.releases,retries=stats.retries,applied=stats.applied,retired=stats.retired,
		focus=term.session_focused(x),normal=term.session_vim_snapshot(x).mode == .Normal,
		marked=h.view.proj.composing,dirty=h.view.proj.dirty,held=h.has_held,
	}
	for text,i in PH_TAILS {
		if term.session_input(x) == text {got.tail = i}
	}
	for id in h.event_ids[:h.event_count] {
		got.a ||= id == &s.ids[0]
		got.b ||= id == &s.ids[1]
		got.c ||= id == &s.ids[2]
	}
	c :: q.check_field
	want := expected.frame
	c(diffs,"mode",true,got.normal || term.session_vim_snapshot(x).mode == .Insert)
	c(diffs,"anchor",sel.head,sel.anchor)
	c(diffs,"owner",term.Owner.Composing if want.marked else term.Owner.Ordinary,term.session_owner(x))
	c(diffs,"spent",int(want.a)+int(want.b)+int(want.c),int(h.event_count))
	c(diffs,"starts",want.dispatch-want.refused,int(h.fake.starts))
	c(diffs,"fake releases",want.released,int(h.fake.releases))
	c(diffs,"deferred",want.phase == 3 && want.depth > 0,h.detach_pending)
	c(diffs,"view",want.phase != 3 || want.depth > 0,.View in h.up)
	c(diffs,"closed",want.phase == 3,h.closed)
	if h.has_held {
		c(diffs,"generation",term.session_generation(x),h.held.generation)
		c(diffs,"held serial",serial,h.held.serial)
		c(diffs,"held kind",kind,h.held.kind)
	}
	c(diffs,"prev",expected.prev,s.last if s.started else got)
	c(diffs,"phase",want.phase,got.phase)
	c(diffs,"kind",want.kind,got.kind)
	c(diffs,"serial",want.serial,got.serial)
	c(diffs,"tail",want.tail,got.tail)
	c(diffs,"pos",want.pos,got.pos)
	c(diffs,"rev",want.rev,got.rev)
	c(diffs,"depth",want.depth,got.depth)
	c(diffs,"stamp",want.stamp,got.stamp)
	c(diffs,"disp",want.disp,got.disp)
	c(diffs,"deliveries",want.deliveries,got.deliveries)
	c(diffs,"dispatch",want.dispatch,got.dispatch)
	c(diffs,"refused",want.refused,got.refused)
	c(diffs,"released",want.released,got.released)
	c(diffs,"retries",want.retries,got.retries)
	c(diffs,"applied",want.applied,got.applied)
	c(diffs,"retired",want.retired,got.retired)
	c(diffs,"a",want.a,got.a)
	c(diffs,"b",want.b,got.b)
	c(diffs,"c",want.c,got.c)
	c(diffs,"focus",want.focus,got.focus)
	c(diffs,"normal",want.normal,got.normal)
	c(diffs,"marked",want.marked,got.marked)
	c(diffs,"dirty",want.dirty,got.dirty)
	c(diffs,"held",want.held,got.held)
	s.last,s.started = got,true
	return len(diffs^) == 0
}

PH_DIRECTED := [?]string{"composingReturnTest","tiesTest","vimReturnTest","nestedBlurCloseTest",
	"markResetTest","commitTest","startRefusalTest","heldCancelTest"}

ph_replay :: proc(t: ^testing.T, path: string) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	tr: q.Trace
	derr, oerr := q.read_trace(&tr,path,context.allocator)
	if !testing.expectf(t,derr == nil && oerr == nil,"trace read %s: %v %v",path,derr,oerr) {return false}
	defer q.destroy_trace(&tr)
	meta, present := tr.meta.?
	source, found := q.record_get(meta,"source")
	domain, domain_error := q.expect_string(source)
	if !testing.expect(t,present && found && domain_error == nil && domain == "odin/terminal/parity/host.qnt",
	                   "wrong host trace domain") {return false}
	for name,i in ([]string{"arg","fixture","frame","op","prev"}) {
		if !testing.expect(t,i < len(tr.vars) && tr.vars[i] == name,"invalid host trace variables") {return false}
	}
	if !testing.expectf(t,len(tr.states) > 1 && len(tr.vars) == 5,"incomplete host trace %s",path) {return false}
	driver := q.Driver(PH_State,PH_Expected,PH_Input){
		name="terminal-host",decode_action=ph_action,decode_expected=ph_decode,
		apply_init=ph_init,apply_step=ph_step,compare=ph_compare,cleanup=ph_cleanup,
		action_name=proc(a: PH_Input) -> string {return a.op},
	}
	f: q.Failure
	ok := q.replay_trace(driver,&tr,path,&f)
	defer q.destroy_failure(&f)
	if !ok {
		q.print_failure(f,driver.name)
		testing.expectf(t,false,"failed %s step %d action %s",path,f.step,f.action_name)
	}
	return ok
}

@(test)
parity_host_replay :: proc(t: ^testing.T) {
	when #config(TERMINAL_PARITY_REPLAY,false) {
		ph_replay_directory(t)
	} else {
		s: PH_State
		defer ph_cleanup(&s)
		if !testing.expect(t,ph_init(&s,{1,"init",1})) {return}
		for op in ([]string{"mark","key","reset","key"}) {
			if !testing.expect(t,ph_step(&s,{1,op,5 if op=="key" else 0})) {return}
		}
		testing.expect_value(t,s.h.stats.deliveries,0)
	}
}

ph_replay_directory :: proc(t: ^testing.T) {
	dir := os.get_env_alloc("TERMINAL_PARITY_ITF",context.allocator)
	defer delete(dir)
	if !testing.expect(t,len(dir) > 0,"missing TERMINAL_PARITY_ITF") {return}
	info, err := os.lstat(dir,context.allocator)
	if !testing.expect(t,err == nil,"host trace directory unavailable") {return}
	defer os.file_info_delete(info,context.allocator)
	if !testing.expect(t,info.type == .Directory,"unsafe host trace directory") {return}
	file, open_err := os.open(dir)
	if !testing.expect(t,open_err == nil,"unreadable host trace directory") {return}
	defer os.close(file)
	files, read_err := os.read_directory(file,0,context.allocator)
	if !testing.expect(t,read_err == nil,"cannot enumerate host traces") {return}
	defer os.file_info_slice_delete(files,context.allocator)
	if !testing.expect(t,len(files) > 0,"empty host trace directory") {return}
	if !testing.expectf(t,len(files) == 108,"host trace count expected 108 actual %d",len(files)) {return}
	seen: [108]int
	for fi,i in files {
		match := -1
		for name,j in PH_DIRECTED {
			if fi.name == fmt.tprintf("%s.itf.json",name) {match = j}
		}
		for j in 0..<100 {
			if fi.name == fmt.tprintf("sample-%d.itf.json",20261216+j) {match = 8+j}
		}
		if !testing.expectf(t,match >= 0 && seen[match] == 0,"unexpected host trace %s",fi.name) {return}
		st, stat_err := os.lstat(fi.fullpath,context.temp_allocator)
		if !testing.expect(t,stat_err == nil && st.type == .Regular && st.size > 0,"invalid host trace file") {return}
		for prior in files[:i] {
			if !testing.expect(t,prior.inode != st.inode || prior.device != st.device,"duplicate host trace file") {return}
		}
		seen[match] = i+1
	}
	for index in seen {
		if !ph_replay(t,files[index-1].fullpath) {return}
	}
	fmt.println("terminal host replay passed directed=8 random=100")
}
