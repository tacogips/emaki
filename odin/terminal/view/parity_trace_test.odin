#+test
#+build darwin
package terminal_view

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import gt "../../../vendor/gekko/gputest"
import "../../../vendor/gekko/ime"
import q "../../../vendor/raven/quint-odin"
import "../../hop"
import term ".."

PV_Input :: struct {
	fixture: int,
	op: string,
	arg: int,
}

PV_Frame :: struct {
	rows, height, top, head, scale, x: int,
	keys, live, pinned, made, freed, rejected: int,
	hop: int,
	follow, marked, closed: bool,
}

PV_Expected :: struct {prev, frame: PV_Frame}
PV_Image :: struct {id: int, pinned: bool}
PV_State :: struct {
	r: Rig,
	fixture: int,
	gpu, session, view, bad: bool,
	images: map[rawptr]PV_Image,
	made, freed, hop_out: int,
	prev, last: PV_Frame,
}

pv_action :: proc(row: q.Record, a: mem.Allocator) -> (r: PV_Input, err: q.Decode_Error) {
	q.require_exact_fields(row, {"fixture","op","arg","prev","frame"}) or_return
	r.fixture = q.expect_int(q.field_value(row,"fixture"),int) or_return
	r.op = q.expect_string(q.field_value(row,"op")) or_return
	r.arg = q.expect_int(q.field_value(row,"arg"),int) or_return
	return
}

pv_record :: proc(value: q.Value) -> (r: PV_Frame, err: q.Decode_Error) {
	row := q.expect_record(value) or_return
	q.require_exact_fields(row, {"rows","height","top","head","scale","x","keys","live","pinned",
	                             "made","freed","rejected","hop","follow","marked","closed"}) or_return
	r.rows = q.expect_int(q.field_value(row,"rows"),int) or_return
	r.height = q.expect_int(q.field_value(row,"height"),int) or_return
	r.top = q.expect_int(q.field_value(row,"top"),int) or_return
	r.head = q.expect_int(q.field_value(row,"head"),int) or_return
	r.scale = q.expect_int(q.field_value(row,"scale"),int) or_return
	r.x = q.expect_int(q.field_value(row,"x"),int) or_return
	r.keys = q.expect_int(q.field_value(row,"keys"),int) or_return
	r.live = q.expect_int(q.field_value(row,"live"),int) or_return
	r.pinned = q.expect_int(q.field_value(row,"pinned"),int) or_return
	r.made = q.expect_int(q.field_value(row,"made"),int) or_return
	r.freed = q.expect_int(q.field_value(row,"freed"),int) or_return
	r.rejected = q.expect_int(q.field_value(row,"rejected"),int) or_return
	r.hop = q.expect_int(q.field_value(row,"hop"),int) or_return
	r.follow = q.expect_bool(q.field_value(row,"follow")) or_return
	r.marked = q.expect_bool(q.field_value(row,"marked")) or_return
	r.closed = q.expect_bool(q.field_value(row,"closed")) or_return
	return
}

pv_decode :: proc(row: q.Record, a: mem.Allocator) -> (r: PV_Expected, err: q.Decode_Error) {
	r.prev = pv_record(q.field_value(row,"prev")) or_return
	r.frame = pv_record(q.field_value(row,"frame")) or_return
	return
}

pv_created :: proc(data, handle: rawptr) {
	s := (^PV_State)(data)
	if handle == nil || handle in s.images {s.bad = true; return}
	s.made += 1
	s.images[handle] = {s.made,false}
}

pv_retired :: proc(data, handle: rawptr) {
	s := (^PV_State)(data)
	if handle not_in s.images || s.images[handle].pinned {s.bad = true; return}
	s.images[handle] = {s.images[handle].id,true}
}

pv_released :: proc(data, handle: rawptr) {
	s := (^PV_State)(data)
	if handle not_in s.images {s.bad = true; return}
	delete_key(&s.images,handle)
	s.freed += 1
}

pv_close :: proc(s: ^PV_State) {
	if s.view {
		if !view_destroy(&s.r.v) {s.bad = true; return}
		s.view = false
	}
	if s.session {term.session_destroy(&s.r.s); s.session = false}
	if s.gpu {
		if gt.destroy(&s.r.gpu) != .Ok {s.bad = true}
		s.gpu = false
	}
	if len(s.images) != 0 || s.made != s.freed {s.bad = true}
}

pv_cleanup :: proc(s: ^PV_State) {
	pv_close(s)
	delete(s.images)
}

pv_resize :: proc(s: ^PV_State, h, scale: int) -> bool {
	v := &s.r.v
	w := 4201 if s.fixture == 4 else 400
	height := int(HEADER_H+2*PAD) + h*int(v.row_h)
	s.r.rev += 1
	return view_resize(v, {width=f64(w), height=f64(height), scale=f64(scale),
	                       pixel_w=w*scale, pixel_h=height*scale, revision=s.r.rev})
}

pv_draw :: proc(s: ^PV_State, oom := false) -> (ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	v, g := &s.r.v, &s.r.gpu
	view_collect(v,{settled=true})
	size := [2]int{v.m.pixel_w,v.m.pixel_h}
	color: gt.Color
	if gt.make_color(g,&color,size,.Private) != .Ok {return false}
	defer if gt.release_color(&color) != .Ok {ok = false}
	cmd: gt.Command
	if gt.begin(g,&cmd,&color,size) != .Ok {return false}
	submitted := false
	defer {
		if submitted {
			if gt.close(&cmd) != .Ok {ok = false}
		} else if gt.discard(&cmd) != .Ok {ok = false}
	}
	pass, status := gt.pass(&cmd,.Clear)
	if status != .Ok {return false}
	tmp := context.temp_allocator
	context.temp_allocator = runtime.nil_allocator() if oom else tmp
	done := view_encode(v,gt.handle(&cmd),pass,v.m.width,v.m.height)
	context.temp_allocator = tmp
	if !done {
		cause := Frame_Failure.Allocation if oom else Frame_Failure.Retained
		return v.failure == cause && len(v.quads) == 0 && len(v.draws) == 0
	}
	if oom || gt.commit(&cmd) != .Ok {return false}
	submitted = true
	if gt.wait(&cmd) != .Ok {return false}
	view_collect(v,{settled=true})
	return true
}

pv_clear :: proc(s: ^term.Session) -> bool {
	_, err := term.session_replace(s,term.session_prompt_start(s),uint(len(term.session_text(s))),"clear")
	if err != .None {return false}
	req, status, _ := term.session_submit(s,term.session_revision(s)+1)
	defer term.request_destroy(&req)
	return status == .Cleared
}

pv_append :: proc(s: ^term.Session, n: int) -> bool {
	req, st, _ := term.session_submit(s,term.session_revision(s)+1)
	defer term.request_destroy(&req)
	if st != .Dispatched {return false}
	body := strings.repeat("x\n",n,context.temp_allocator)
	status, _ := term.session_complete(s,{generation=req.generation,serial=req.serial,kind=req.kind,stdout=body})
	if status != .Applied {return false}
	_, err := term.session_insert_text(s,"x")
	return err == .None
}

pv_init :: proc(s: ^PV_State, a: PV_Input) -> bool {
	if a.op != "init" || a.arg != 0 || (a.fixture != 1 && a.fixture != 3 && a.fixture != 4 && a.fixture != 40) {return false}
	s.fixture = a.fixture
	s.images = make(map[rawptr]PV_Image)
	g := &s.r
	s.gpu = gt.init(&g.gpu) == .Ok
	if !s.gpu {return false}
	s.session = term.session_init(&g.s,{cwd="/a",generation=1}) == .None
	if !s.session {return false}
	term.session_set_focus(&g.s,true)
	if !pv_clear(&g.s) {return false}
	cmd := strings.repeat("x",3000,context.temp_allocator) if a.fixture == 4 else "x"
	term.session_insert_text(&g.s,cmd)
	if (a.fixture == 3 || a.fixture == 40) && !pv_append(&g.s,a.fixture-2) {return false}
	s.view = view_init(&g.v,&g.s)
	if !s.view || !view_attach_renderer(&g.v,gt.renderer(&g.gpu)) {return false}
	when TRACK_IMAGES {g.v.observer = {s,pv_created,pv_retired,pv_released}}
	view_sync(&g.v)
	return pv_resize(s,1 if a.fixture == 4 else 3,1)
}

pv_step :: proc(s: ^PV_State, a: PV_Input) -> bool {
	if s.fixture != a.fixture {return false}
	s.prev = s.last
	if !s.view {return a.op == "idle" && a.arg == 0}
	v, session := &s.r.v, &s.r.s
	switch a.op {
	case "draw": return a.arg == 0 && pv_draw(s)
	case "oom": return a.arg == 0 && pv_draw(s,true)
	case "release":
		view_collect(v,{settled=true})
		view_release_rows(v)
		view_collect(v,{settled=true})
	case "resize":
		return (a.arg == 0 || a.arg == 1 || a.arg == 3) && pv_resize(s,a.arg,int(v.scale.x))
	case "scale":
		if a.arg != 1 && a.arg != 2 {return false}
		if !pv_resize(s,int((v.m.height-HEADER_H-2*PAD)/v.row_h),a.arg) {return false}
		view_collect(v,{settled=true})
		return true
	case "wheel":
		if a.arg != 0 && a.arg != 16 && a.arg != 64 {return false}
		view_scroll(v,{precise=true,dy=v.scroll_y-f64(a.arg)*v.row_h})
		return true
	case "append","publish":
		if !pv_append(session,1) {return false}
		view_sync(v)
		if a.op == "publish" && !pv_draw(s) {return false}
	case "clear":
		if !pv_clear(session) {return false}
		term.session_insert_text(session,"x")
		view_sync(v)
	case "shift":
		if a.arg != 0 && a.arg != 1 {return false}
		view_scroll(v,{precise=true,dx=-32})
		v.retire_cap = a.arg
		defer v.retire_cap = 0
		return pv_draw(s)
	case "mark":
		if !view_proj_start(v) {return false}
		body := strings.repeat("日",60,context.temp_allocator)
		if ime.mark_text(view_ime_session(v),body,{60,0},ime.MISSING) != .None {return false}
		if !pv_draw(s) || v.scroll_x <= 0 {return false}
	case "hop":
		term.session_key(session,"escape",false)
		view_sync(v)
		#partial switch view_hop_start(v,.Line) {
		case .Empty: s.hop_out = -1
		case .Jumped: s.hop_out = 1
		case .Started: s.hop_out = int(view_hop_count(v))
		case: return false
		}
	case "close": pv_close(s)
	case: return false
	}
	return a.arg == 0
}

pv_compare :: proc(s: ^PV_State, expected: PV_Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	c :: q.check_field
	got := s.last
	want := expected.frame
	got.made, got.freed = s.made, s.freed
	got.live, got.pinned, got.keys = 0,0,0
	got.closed = !s.view
	got.follow, got.marked, got.hop = false,false,0
	for _,img in s.images {
		if img.pinned {got.pinned += 1} else {got.live += 1}
	}
	c(diffs,"image ownership",false,s.bad)
	if s.view {
		v := &s.r.v
		got.rows = int(view_rows(v))
		got.height = int((v.m.height-HEADER_H-2*PAD)/v.row_h)
		got.scale = int(v.scale.x)
		got.head = int(term.session_selection(v.s).head)
		got.top = int(math.round(v.scroll_y/v.row_h))
		got.follow = v.follow == .Bottom
		got.marked = v.proj.composing && view_proj_valid(v)
		got.rejected = int(v.stats.frames_rejected)
		got.hop = s.hop_out
		if got.marked {
			// The 60-scalar LTR mark ends at the shaped line advance.
			// Compare the actual offset relative to that measured endpoint.
			rect, valid := content_rect(v.m.width,v.m.height)
			entry, cached := v.cache[0]
			c(diffs,"mark layout",true,valid && cached)
			if valid && cached {
				offset := entry.line.metrics.advance + v.char_w - rect.w
				got.x = int(math.round(v.scroll_x-offset))
				c(diffs,"mark reveal",true,offset > 0 && abs(v.scroll_x-offset-f64(want.x)) <= 0.01)
			}
		} else {
			got.x = int(math.round(v.scroll_x))
			c(diffs,"horizontal scroll",true,abs(v.scroll_x-f64(want.x)) <= 0.01)
		}
		for _,img in s.images {
			c(diffs,"generation range",true,img.id > want.freed && img.id <= want.made)
			if img.pinned {c(diffs,"pinned prefix",want.freed+1,img.id)}
		}
		c(diffs,"scroll tolerance",true,abs(v.scroll_y-f64(want.top)*v.row_h) <= 0.01)
		c(diffs,"first",want.top if want.height > 0 else 0,int(v.first))
		c(diffs,"end",min(want.rows,want.top+want.height) if want.height > 0 else 0,int(v.end))
		c(diffs,"hop active",want.hop > 1,v.hop_active)
		if v.hop_active {
			for i in 0..<view_hop_count(v) {
				suffix := hop.session_suffix(&v.hop,i)
				c(diffs,"suffix length",1,len(suffix))
				if len(suffix) == 1 && int(i) < len(hop.DEFAULT_KEYS) {
					keys := hop.DEFAULT_KEYS; c(diffs,"suffix",int(keys[i]),int(suffix[0]))
				}
			}
		}
		for row,e in v.cache {
			if !e.sprite_ok {continue}
			got.keys += 1
			c(diffs,"current key",true,!e.invalid && e.scale == v.scale && row >= v.first && row < v.end)
			c(diffs,"prompt",int(row) == got.rows-1,e.prompt)
			if e.sprite.texture != nil {
				img, ok := s.images[rawptr(e.sprite.texture)]
				c(diffs,"generation",want.made-want.keys+1+int(row-v.first),img.id)
				c(diffs,"live",true,ok && !img.pinned)
			}
			for slot,i in e.strips {
				img, ok := s.images[rawptr(slot.sprite.texture)]
				c(diffs,"strip generation",want.made-len(e.strips)+1+i,img.id)
				c(diffs,"strip live",true,ok && !img.pinned)
			}
		}
	}
	if s.last.rows == 0 {s.prev = got}
	c(diffs,"prev",expected.prev,s.prev)
	c(diffs,"rows",want.rows,got.rows)
	c(diffs,"height",want.height,got.height)
	c(diffs,"top",want.top,got.top)
	c(diffs,"head",want.head,got.head)
	c(diffs,"scale",want.scale,got.scale)
	c(diffs,"x",want.x,got.x)
	c(diffs,"keys",want.keys,got.keys)
	c(diffs,"live",want.live,got.live)
	c(diffs,"pinned",want.pinned,got.pinned)
	c(diffs,"made",want.made,got.made)
	c(diffs,"freed",want.freed,got.freed)
	c(diffs,"rejected",want.rejected,got.rejected)
	c(diffs,"hop",want.hop,got.hop)
	c(diffs,"follow",want.follow,got.follow)
	c(diffs,"marked",want.marked,got.marked)
	c(diffs,"closed",want.closed,got.closed)
	s.last = got
	return len(diffs^) == 0
}

PV_DIRECTED := [?]string{"drainedCloseTest","followTest","markRevealTest","narrowScrollTest",
	"promptRoleTest","readerTest","retryTest","scaleReverseTest","stripRefusalTest","suspendedClearTest"}

pv_replay :: proc(t: ^testing.T, path: string) -> bool {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	tr: q.Trace
	derr, oerr := q.read_trace(&tr,path,context.allocator)
	if !testing.expectf(t,derr == nil && oerr == nil,"trace read %s: %v %v",path,derr,oerr) {return false}
	defer q.destroy_trace(&tr)
	meta, present := tr.meta.?
	source, found := q.record_get(meta,"source")
	domain, domain_error := q.expect_string(source)
	if !testing.expect(t,present && found && domain_error == nil && domain == "odin/terminal/parity/view.qnt",
	                   "wrong view trace domain") {return false}
	for name,i in ([]string{"arg","fixture","frame","op","prev"}) {
		if !testing.expect(t,i < len(tr.vars) && tr.vars[i] == name,"invalid view trace variables") {return false}
	}
	if !testing.expectf(t,len(tr.states) > 1 && len(tr.vars) == 5,"incomplete view trace %s",path) {return false}
	driver := q.Driver(PV_State,PV_Expected,PV_Input){
		name="terminal-view",decode_action=pv_action,decode_expected=pv_decode,
		apply_init=pv_init,apply_step=pv_step,compare=pv_compare,cleanup=pv_cleanup,
		action_name=proc(a: PV_Input) -> string {return a.op},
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
parity_view_replay :: proc(t: ^testing.T) {
	when !#config(TERMINAL_PARITY_REPLAY,false) {
		s: PV_State
		defer pv_cleanup(&s)
		if !testing.expect(t,pv_init(&s,{1,"init",0})) {return}
		if !testing.expect(t,pv_step(&s,{1,"draw",0})) {return}
		testing.expect(t,s.r.v.stats.frames_encoded == 1)
		pv_close(&s)
		testing.expect(t,!s.bad)
	} else {
		#assert(TRACK_IMAGES)
		pv_replay_directory(t)
	}
}

pv_replay_directory :: proc(t: ^testing.T) {
	dir := os.get_env_alloc("TERMINAL_PARITY_ITF",context.allocator)
	defer delete(dir)
	if !testing.expect(t,len(dir) > 0,"missing TERMINAL_PARITY_ITF") {return}
	info, err := os.lstat(dir,context.allocator)
	if !testing.expect(t,err == nil,"view trace directory unavailable") {return}
	defer os.file_info_delete(info,context.allocator)
	if !testing.expect(t,info.type == .Directory,"unsafe view trace directory") {return}
	file, open_err := os.open(dir)
	if !testing.expect(t,open_err == nil,"unreadable view trace directory") {return}
	defer os.close(file)
	files, read_err := os.read_directory(file,0,context.allocator)
	if !testing.expect(t,read_err == nil,"cannot enumerate view traces") {return}
	defer os.file_info_slice_delete(files,context.allocator)
	if !testing.expect(t,len(files) > 0,"empty view trace directory") {return}
	if !testing.expectf(t,len(files) == 110,"view trace count expected 110 actual %d",len(files)) {return}
	seen: [110]int
	for fi,i in files {
		match := -1
		for name,j in PV_DIRECTED {
			if fi.name == fmt.tprintf("%s.itf.json",name) {match = j}
		}
		for j in 0..<100 {
			if fi.name == fmt.tprintf("sample-%d.itf.json",20261216+j) {match = 10+j}
		}
		if !testing.expectf(t,match >= 0 && seen[match] == 0,"unexpected view trace %s",fi.name) {return}
		st, stat_err := os.lstat(fi.fullpath,context.temp_allocator)
		if !testing.expect(t,stat_err == nil && st.type == .Regular && st.size > 0,"invalid view trace file") {return}
		for prior in files[:i] {
			if !testing.expect(t,prior.inode != st.inode || prior.device != st.device,"duplicate view trace file") {return}
		}
		seen[match] = i+1
	}
	for index in seen {
		if !pv_replay(t,files[index-1].fullpath) {return}
	}
	fmt.println("terminal view replay passed directed=10 random=100")
}
