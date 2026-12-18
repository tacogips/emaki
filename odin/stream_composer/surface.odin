#+build darwin
package stream_composer

import "base:intrinsics"
import "base:runtime"
import NS "core:sys/darwin/Foundation"
import gpu "../../vendor/gekko/gpu"
import win "../../vendor/gekko/window"
import ui "../../vendor/gekko/ui"
import scene "../editor_scene"
import mv "../metalview"
import re "../rich_editor"
import rp "../rich_paint"
import policy "./decisions"

Frame_Ticket :: distinct u64

@(private)
last_ticket: u64

@(private)
Code_View :: struct {
	scene: ui.Window,
	view: mv.View,
	id: ui.ID,
	focused: bool,
}

@(private)
Surface :: struct {
	history: History_Painter,
	rich: rp.Painter,
	slot: Pending,
}

@(private)
Pending :: struct {
	ticket: Frame_Ticket,
	sequence: u32,
	bundle: ^Bundle,
	block: ^NS.Block,
	status: u32, // only field written by the completion thread
	code: mv.Frame_Token,
	rich: rp.Frame_Handle,
	generation: u64,
	rich_open: bool,
}

@(private)
reserve_ticket :: proc() -> Frame_Ticket {
	for {
		old := intrinsics.atomic_load(&last_ticket)
		if old == max(u64) {return 0}
		if _,ok := intrinsics.atomic_compare_exchange_strong(&last_ticket,old,old+1); ok {
			return Frame_Ticket(old+1)
		}
	}
}

@(private)
completion :: proc "c" (user: rawptr,command: ^gpu.Command) {
	context = runtime.default_context()
	slot := (^Pending)(user)
	value: u32 = 1 if gpu.completed(command) else 2
	intrinsics.atomic_store_explicit(&slot.status,value,.Release)
}

@(private)
attach_view :: proc(s: ^Owner,b: ^Bundle,surface: ^Surface) -> Error {
	if surface == nil || s.options.mode == .Rich {return .None}
	cv,e := new(Code_View,s.a)
	if e != nil {return .Allocation}
	ui.window_init(&cv.scene,s.maps)
	id,valid := ui.window_allocate_id(&cv.scene)
	if !valid || mv.init(&cv.view,&b.code,&cv.scene,id,surface.history.renderer,
	                     mv.style_default(),s.options.family,{},s.a) != .None {
		ui.window_close(&cv.scene)
		free(cv,s.a)
		return .Paint
	}
	cv.id,b.view = id,cv
	return .None
}

@(private)
detach_view :: proc(s: ^Owner,b: ^Bundle) {
	if b.view == nil {return}
	mv.destroy(&b.view.view)
	ui.window_close(&b.view.scene)
	free(b.view,s.a)
	b.view = nil
}

// Borrow the renderer until detach_renderer. Native window ownership stays
// with the host. The attachment is independent of editor resets.
attach_renderer :: proc(c: ^Composer,r: ^gpu.Renderer) -> Error {
	s,e := access(c,true)
	if e != .None {return e}
	defer s.phase = .Idle
	if s.surface != nil {return .Busy}
	if !gpu.ready(r) {return .Invalid}
	p,err := new(Surface,s.a)
	if err != nil {return .Allocation}
	defer if s.surface == nil {free(p,s.a)}
	if pe := paint_init(&p.history,r,s.a); pe != .None {return pe}
	defer if s.surface == nil {paint_destroy(&p.history,&s.transcript)}
	if s.options.mode == .Rich {
		if rp.painter_init(&p.rich,r,&p.history.text,s.a) != .None {return .Paint}
	} else if ve := attach_view(s,s.input,p); ve != .None {return ve}
	s.surface = p
	return .None
}

detach_renderer :: proc(c: ^Composer) -> Error {
	s,e := access(c,true)
	if e != .None {return e}
	defer s.phase = .Idle
	p := s.surface
	if p == nil {return .None}
	if s.host.window != nil || p.slot.ticket != 0 || p.history.reserved {return .Busy}
	cancel_capture(s)
	if s.options.mode == .Rich {
		if rp.painter_destroy(&p.rich) != .None {return .Paint}
	} else {detach_view(s,s.input)}
	if pe := paint_destroy(&p.history,&s.transcript); pe != .None {return pe}
	free(p,s.a)
	s.surface = nil
	return .None
}

@(private)
frame_visible :: proc(s: ^Owner) -> bool {
	clip := s.transcript.view.clip
	return s.usable || (clip.width > 0 && clip.height > 0)
}

@(private)
scene_rect :: proc(b: gpu.Rect) -> ui.Rect {
	return {f32(b.x),f32(b.y),f32(b.width),f32(b.height)}
}

@(private)
input_params :: proc(s: ^Owner) -> mv.Prepare_Params {
	v := s.viewport
	m := v.metrics
	return {logical={m.width,m.height},pixels={m.pixel_w,m.pixel_h},
	                            bounds=scene_rect(v.bounds),viewport=scene_rect(v.clip)}
}

@(private)
prepare_input :: proc(s: ^Owner) -> Error {
	cv := s.input.view
	if cv == nil {
		if !s.usable {return .None}
		return panel_error(re.layout(&s.input.panel))
	}
	v := s.viewport
	if !v.focused && cv.focused {
		mv.deactivate(&cv.view)
		cv.focused = false
	}
	if !s.usable {return .None}
	if v.focused && !cv.focused {mv.activate(&cv.view)}
	params := input_params(s)
	if mv.prepare(&cv.view,params) != .None {return .Layout}
	if v.focused && !cv.focused {
		fx := ui.request_focus(&cv.scene,cv.id)
		scene.adapter_deliver(&cv.view.adapter,&s.input.code,
			{user=&cv.view.ctx,hit=mv.shaper_hit,measure=mv.shaper_measure},&cv.scene,fx)
		cv.focused = true
		if mv.prepare(&cv.view,params) != .None {return .Layout}
	}
	return .None
}

@(private)
encode_input :: proc(s: ^Owner,f: win.Frame) -> Error {
	p := s.surface
	k := &p.slot
	b := s.input
	if !s.usable {
		if custom_configured(s) {
			if ve := set_bundle_visible(s,b,false); ve != .None {return ve}
		}
		enc := gpu.begin_clear(f.renderer,f.command_buffer,f.pass,p.history.pixels,{1,1,1,1})
		if enc == nil {return .Paint}
		gpu.end_overlay(enc)
	} else if s.options.mode == .Code {
		token,e := mv.encode(&b.view.view,f.command_buffer,f.pass,gpu.color_target(f.pass))
		if e != .None {return .Paint}
		k.code = token
	} else {
		media := s.options.media
		if custom_configured(s) {
			if re_err := report_custom(s,b); re_err != .None {return re_err}
			media = {user=s,draw=custom_media_draw}
		}
		frame,gen,e := re.encode_frame(&b.panel,&p.rich,f.command_buffer,f.pass,p.history.logical,media)
		if e != .None {return panel_error(e)}
		k.rich,k.generation,k.rich_open = frame,gen,true
	}
	return .None
}

// After encoding, a fresh input may replace the pinned bundle many times.
// Only the bundle named by this slot survives until retirement.
@(private)
release_pending :: proc(s: ^Owner,executed,success,notify: bool) -> (err: Error) {
	p := s.surface
	k := &p.slot
	b := k.bundle
	if k.code.serial != 0 {mv.frame_complete(&b.view.view,k.code,success)}
	if k.rich_open {
		if executed {
			token,e := rp.submit(&p.rich,k.rich)
			if e != .None || rp.complete(&p.rich,token) != .None {err = .Paint}
		} else if rp.abort(&p.rich,k.rich) != .None {err = .Paint}
		ack := re.frame_finished(&b.panel,k.generation,success && err == .None)
		if ack != .None && ack != .Stale {err = panel_error(ack)}
	}
	paint_release(&p.history)
	if notify && s.options.release_frame != nil {s.options.release_frame(s.options.user,k.sequence,executed)}
	if k.block != nil {k.block->release()}
	k^ = {}
	if b != s.input {drop_bundle(s,b)}
	return
}

// The host must discard the entire uncommitted buffer on an encoding error.
// Busy is returned before any commands are encoded. Successful frames begin
// with a clear, so call this before any other content on the target.
encode_frame :: proc(c: ^Composer,f: win.Frame) -> (ticket: Frame_Ticket,err: Error) {
	s,e := access(c,true)
	if e != .None {return 0,e}
	defer s.phase = .Idle
	p := s.surface
	if p == nil {return 0,.Closed}
	if p.slot.ticket != 0 {return 0,.Busy}
	if f.sequence == 0 || f.renderer != p.history.renderer || f.pass == nil ||
	   f.metrics != s.viewport.metrics || !win.metrics_valid(f.metrics) {return 0,.Invalid}
	size := [2]int{f.metrics.pixel_w,f.metrics.pixel_h}
	if gpu.check_overlay(f.renderer,f.command_buffer,gpu.color_target(f.pass),size) != .None {return 0,.Invalid}
	if !frame_visible(s) {return 0,.Busy}
	id := reserve_ticket()
	if id == 0 {return 0,.Overflow}
	if pe := paint_prepare(&p.history,&s.transcript,f.metrics); pe != .None {return 0,pe}
	k := &p.slot
	k.ticket,k.sequence,k.bundle = id,f.sequence,s.input
	attempted := false
	defer if err != .None {release_pending(s,false,false,attempted)}
	if ve := prepare_input(s); ve != .None {return 0,ve}
	k.block = NS.Block_createLocalWithParam(k,completion)
	if k.block == nil {return 0,.Allocation}
	attempted = true
	if ie := encode_input(s,f); ie != .None {return 0,ie}
	if he := paint_encode(&p.history,f); he != .None {return 0,he}
	if !gpu.on_complete(f.command_buffer,k.block) {return 0,.Native}
	return id,.None
}

// Only the owner thread retires resources. A missing completion alone never
// implies abandonment. A discard receipt requires a definitely unsubmitted buffer.
@(private)
retirement_decision :: proc(discard: bool, status: u32) -> policy.Release {
	return policy.retire(true,true,discard,false,status != 0 && !discard)
}

@(private)
reconcile :: proc(c: ^Composer,id: Frame_Ticket,discard: bool) -> Error {
	s,e := access(c,true)
	if e != .None {return e}
	defer s.phase = .Idle
	if s.surface == nil {return .Closed}
	k := &s.surface.slot
	if k.ticket == 0 {return .Invalid if discard else .None}
	if discard && (id == 0 || id != k.ticket) {return .Invalid}
	status := intrinsics.atomic_load_explicit(&k.status,.Acquire)
	// Disposing an unsubmitted command may invoke its completion handler with
	// failure. The host's discard receipt proves that callback is not evidence
	// of GPU submission; retire the open frame as abandoned in that case.
	switch retirement_decision(discard,status) {
	case .Hold: return .Busy
	case .Abandon: return release_pending(s,false,false,true)
	case .Complete:
		err := release_pending(s,true,status == 1,true)
		if status != 1 {return .Paint}
		return err
	}
	return .Invalid
}

service :: proc(c: ^Composer) -> Error {return reconcile(c,0,false)}

// Call only after the host has discarded the unsubmitted command buffer.
discard_frame :: proc(c: ^Composer,id: Frame_Ticket) -> Error {return reconcile(c,id,true)}
