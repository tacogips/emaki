#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:time"
import dh "emaki:document_host"
import re "emaki:rich_editor"
import di "emaki:diagram_input"
import NS "core:sys/darwin/Foundation"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"
import sc "emaki:sprite_cache"
import sw "emaki:strip_window"
import host "emaki:workspace_host"

// What one offscreen case acquires, in order.
Case_Resource :: enum {Fixture, App, Painter, Host, Book, Scans}

when ODIN_TEST {
	// Counts the releases of one case and can turn a step that succeeded into a failure.
	Case_Probe :: struct {
		fail:                      bit_set[Case_Resource],
		acquired, released, fired: [Case_Resource]int,
		// Full-size frames read back, and case bodies that returned success.
		captured, completed:       int,
	}
	@(thread_local)
	case_probe: ^Case_Probe
}

case_acquired :: proc(r: Case_Resource) {
	when ODIN_TEST {
		if case_probe != nil {case_probe.acquired[r] += 1}
	}
}

// Records one release and returns whether it succeeded.
case_released :: proc(r: Case_Resource, ok: bool) -> bool {
	when ODIN_TEST {
		if case_probe != nil {
			case_probe.released[r] += 1
			if r in case_probe.fail {
				case_probe.fired[r] += 1
				return false
			}
		}
	}
	return ok
}

capture :: proc(ws: ^host.Workspace, f: ^gt.Fixture, m: win.Metrics, seq: u32, now: u64, hold: ^int = nil) -> (pixels: []u8, ok: bool) {
	NS.scoped_autoreleasepool()
	app := ws.app
	h := &app.host
	target := sw.target_of(sw.metrics_in(m))
	size := target.pixels
	color: gt.Color
	if gt.make_color(f,&color,size,.Private) != .Ok {return nil, false}
	defer gt.release_color(&color)
	k: gt.Command
	if gt.begin(f,&k,&color,size) != .Ok {return nil, false}
	committed := false
	defer {
		if committed {gt.close(&k)} else {gt.discard(&k)}
	}
	pass, status := gt.pass(&k,.Clear)
	if status != .Ok || !host.workspace_metrics(ws,m) {return nil, false}
	cmd := gt.handle(&k)
	if !host.frame_begin(ws,cmd,pass,app.renderer,&app.tp,target,m,-1,seq) {return nil, false}
	defer host.frame_end(ws)
	attempt,idx := sw.host_begin_attempt(h,now,seq,sw.metrics_in(m))
	if attempt != .Go {fmt.eprintfln("frame %d attempt %v",seq,attempt); return nil, false}
	ws.frame.slot = idx
	// Intermediate animation frames still run the complete GPU lifecycle.
	// Only the settled frame needs a full-size CPU readback.
	sample := !h.anim && hold == nil
	if !sw.host_encode_slot(h,idx,app.renderer,&app.tp,cmd,pass,target) ||
	   (sample && gt.stage_bgra(&k,size) != .Ok) || !sw.host_encoded(h,idx) {
		sw.host_encode_failed(h,idx,now)
		sw.host_end_attempt(h,now)
		fmt.eprintfln("frame %d encoding failed",seq)
		return nil, false
	}
	inc := h.slots[idx].inc
	sw.host_end_attempt(h,now)
	if gt.commit(&k) != .Ok {sw.host_reconcile(h,seq-1);return nil, false}
	committed = true
	started := time.tick_now()
	st := gt.poll(&k)
	for st == .Pending {
		if time.tick_since(started) >= 5*time.Second {
			// A pending command still borrows stack-owned resources. End
			// the isolated test process without unwinding their defers.
			fmt.eprintfln("workspace GPU timeout at frame %d, slot %d",seq,idx)
			os.exit(1)
		}
		time.sleep(100*time.Microsecond)
		st = gt.poll(&k)
	}
	sw.host_reconcile(h,seq)
	// Hold only the terminal observation. The GPU has already finished.
	if hold != nil && st == .Ok {
		hold^ = idx
		return nil, true
	}
	if sw.host_complete(h,idx,inc,st == .Ok) != .Done || st != .Ok {return nil, false}
	if !sample {return nil, true}
	px, result := gt.take_bgra(&k)
	if result != .Ok {return nil, false}
	when ODIN_TEST {
		if case_probe != nil && len(px) > 0 && len(px) == m.pixel_w*m.pixel_h*4 {case_probe.captured += 1}
	}
	return px, true
}

sample_body :: proc(b: ^host.Pane_Box, px: []u8, m: win.Metrics) -> bool {
	if !check_regions(b,region_frame(px,int(m.width),int(m.scale),b.spec_index)) {return false}
	r := b.body_clip
	scale := int(m.scale)
	lo := [2]int{int(r.x)+2,int(r.y)+2}*scale
	hi := [2]int{int(r.x+r.w)-2,int(r.y+r.h)-2}*scale
	if lo.x < 0 || lo.y < 0 || hi.x > m.pixel_w || hi.y > m.pixel_h || hi.x <= lo.x || hi.y <= lo.y {return false}
	dark,bright := 0,0
	for y in lo.y ..< hi.y {
		for x in lo.x ..< hi.x {
			o := (y*m.pixel_w+x)*4
			if px[o+3] != 255 {return false}
			if px[o+1] > 160 {bright += 1}
			if px[o+1] < 115 {dark += 1}
		}
	}
	fmt.eprintfln("pane=%v scale=%d dark=%d bright=%d",b.kind,scale,dark,bright)
	if b.kind == .Diagram {return bright > 20} // connector and shape coverage checked by diagram_regions
	if b.kind == .Code && b.ws.specs[b.spec_index].code_text == "" {return dark > 20}
	return dark > 20 && bright > 20
}

offscreen :: proc(specs: []host.Pane_Spec, title := "") -> bool {
	for width in ([2]int{520,980}) {
		for scale in 1..=2 {
			instance: host.Workspace
			if host.init(&instance,{requested_title=title},specs) != .None {return false}
			ok := offscreen_case(&instance,width,scale)
			if host.destroy(&instance) != .None || !ok {return false}
		}
	}
	return true
}

// What a case holds. The Fixture and the App must not move while GPU work can refer to them.
Case_Held :: struct {
	fixture:       gt.Fixture,
	fixture_live:  bool,
	app:           ^sw.App,
	painter_live:  bool,
	host_live:     bool,
}

// The part of a case that runs on the attached workspace.
Case_Body :: proc(ws: ^host.Workspace, f: ^gt.Fixture, width, scale: int, now: u64) -> bool

// Runs one case and releases what it acquired on every path. A teardown failure fails the case,
// and it does not stop the releases that follow.
offscreen_case :: proc(ws: ^host.Workspace, width, scale: int, body: Case_Body = case_journey) -> bool {
	NS.scoped_autoreleasepool()
	held: Case_Held
	ran := case_run(ws, &held, width, scale, body)
	released := case_release(ws, &held)
	return ran && released
}

case_run :: proc(ws: ^host.Workspace, held: ^Case_Held, width, scale: int, body: Case_Body) -> bool {
	if gt.init(&held.fixture) != .Ok {return false}
	held.fixture_live = true
	case_acquired(.Fixture)
	app, aerr := new(sw.App)
	if aerr != nil {return false}
	held.app = app
	case_acquired(.App)
	app.renderer = gt.renderer(&held.fixture)
	if text.painter_init(&app.tp,app.renderer) != .None {return false}
	held.painter_live = true
	case_acquired(.Painter)
	app.sprites = sc.Native{painter=&app.tp, allocator=context.allocator}
	h := &app.host
	if sw.host_init(h,{text=sc.native_backend(&app.sprites)},host.strip_config()) != .Ok {return false}
	held.host_live = true
	case_acquired(.Host)
	now := u64(1)
	err := host.attach(ws,app,now)
	// A failed attach can leave a book open, which the release closes.
	if ws.book.live {case_acquired(.Book)}
	if ws.scans.live {case_acquired(.Scans)}
	if err != .None {fmt.eprintln("attach failed", err, ws.boxes[0].host_id);return false}
	sw.host_focus(h,true,now)
	ran := body(ws,&held.fixture,width,scale,now)
	when ODIN_TEST {
		if case_probe != nil && ran {case_probe.completed += 1}
	}
	return ran
}

// Newest first: host, books, painter, App, fixture.
case_release :: proc(ws: ^host.Workspace, held: ^Case_Held) -> bool {
	ok := true
	app_free := true
	if held.host_live {
		h := &held.app.host
		sw.host_close(h)
		destroyed := sw.host_destroy(h)
		// A host that could not be destroyed may still be referred to: keep its App.
		app_free = destroyed
		if !case_released(.Host, destroyed && ws.destroys == ws.nboxes) {ok = false}
		// Both books are closed, whatever the first one answers.
		if ws.book.live && !case_released(.Book, host.book_close(&ws.book)) {ok = false}
		if ws.scans.live && !case_released(.Scans, host.book_close(&ws.scans)) {ok = false}
		ws.attached, ws.app = false,nil
	}
	if held.painter_live && app_free {
		text.painter_destroy(&held.app.tp)
		case_released(.Painter, true)
	}
	if held.app != nil && app_free {
		free(held.app)
		case_released(.App, true)
	}
	if held.fixture_live && !case_released(.Fixture, gt.destroy(&held.fixture) == .Ok) {ok = false}
	return ok
}

case_journey :: proc(ws: ^host.Workspace, f: ^gt.Fixture, width, scale: int, start: u64) -> bool {
	h := &ws.app.host
	now := start
	seq := u32(0)
	{
		m := win.Metrics{width=f64(width),height=640,pixel_w=width*scale,pixel_h=640*scale,scale=f64(scale),revision=u64(scale)}
		sw.host_resize(h,sw.metrics_in(m),now)
		if ws.scans.live {
			// Frame time and sequence only move forward, so a PDF reader that follows the
			// Scans pane continues from the clock the Scans steps ended on.
			at, nth, scans_ok := scans_pixels(ws,f,m)
			if !scans_ok {return false}
			if !ws.book.live {return true}
			return book_pixels(ws,f,m,at,nth)
		}
		if ws.book.live {return book_pixels(ws,f,m)}
		for b,i in ws.boxes[:ws.nboxes] {
			if host.focus(ws,ws.dec_keys[i],now) != .None {return false}
			px: []u8
			for _ in 0 ..< 90 {
				now += 100
				seq += 1
				frame_ok: bool
				px, frame_ok = capture(ws,f,m,seq,now)
				if !frame_ok {return false}
				if px != nil {break}
			}
			defer delete(px)
			if len(px) != m.pixel_w*m.pixel_h*4 || !b.focused || !sample_body(b,px,m) {
				fmt.eprintfln("failed pane=%v focused=%v body=%v",b.kind,b.focused,b.body_clip)
				return false
			}
			if !exercise(ws,i,now) || !verify_edit(ws,f,b,m,&seq,&now,region_frame(px,width,scale,i)) {
				fmt.eprintfln("failed interaction %v",b.kind)
				return false
			}
		}
	}
	return !ws.failed && !h.failed && h.lc.created == h.lc.released
}

verify_edit :: proc(ws: ^host.Workspace, f: ^gt.Fixture, b: ^host.Pane_Box, m: win.Metrics, seq: ^u32, now: ^u64, before: Region_Frame) -> bool {
	h := &ws.app.host
	above := band(b.kind,before.span)
	at := [2]f64{f64(before.left+30),f64(64+above)}
	// exercise has already undone the Rich insertion and fit the diagram.
	// Repeat those changes so the edited frames are observable before undo.
	if b.kind == .Rich {
		if !sw.host_key(h,{code=7,text="x"},now^) || re.state(&b.panel).content.text == ws.specs[b.spec_index].rich_text {return false}
	}
	if b.kind == .Diagram {
		cam := di.controller_camera(&b.graph.ctrl)
		if !sw.host_wheel(h,{pos=at,dy=24,precise=true},now^) || di.controller_camera(&b.graph.ctrl).zoom == cam.zoom {return false}
	}
	now^ += 100
	seq^ += 1
	px,ok := capture(ws,f,m,seq^,now^)
	defer delete(px)
	if !ok || len(px) != len(before.px) {return false}
	edited := before
	edited.px = px
	if !frame_guards(edited) {return false}
	switch b.kind {
	case .Reader, .Catalog, .Scans, .Stream: return false
	case .Code:
		return changed_region(before,px,3,48,before.span-6,50,8)
	case .Document:
		if !changed_region(before,px,8,48,180,80,250) {return false}
		top,valid := dh.scroll_top(&b.doc_host)
		if !valid || !sw.host_wheel(h,{pos=at,dy=-64,precise=true},now^) {return false}
		next,present := dh.scroll_top(&b.doc_host)
		if !present || next <= top {return false}
		now^ += 100
		seq^ += 1
		scrolled,drawn := capture(ws,f,m,seq^,now^)
		defer delete(scrolled)
		if !drawn || len(scrolled) != len(px) {return false}
		after_scroll := edited
		after_scroll.px = scrolled
		return frame_guards(after_scroll) && changed_region(edited,scrolled,8,150,260,220,100)
	case .Rich:
		return changed_region(before,px,3,48,240,65,10) &&
		       sw.host_key(h,{code=6,text="z",mods={.Command}},now^) &&
		       re.state(&b.panel).content.text == ws.specs[b.spec_index].rich_text
	case .Draw:
		return changed_region(before,px,30,62+above,92,56,28)
	case .Diagram:
		return changed_region(before,px,12,240+above/2,before.span-24,210,100) &&
		       sw.host_key(h,{code=3,text="f"},now^)
	}
	return false
}
