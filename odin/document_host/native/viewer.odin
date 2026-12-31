#+build darwin
package document_host_native

import cf "../../caret_follow"
import "base:runtime"
import "core:math"
import NS "core:sys/darwin/Foundation"
import dh ".."
import sp "../../silent_policy"
import vsrc "../../viewer_source"
import mv "../../markup_view"
import "../../lasso"
import rp "../../rich_paint"
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

Viewer_Result :: struct {
	window: win.Result,
	ok, safe: bool,
	place: Maybe(Place),
	pane_width: f64,
}

// One bound Host and Surface pair. The Surface refers to itself and to the
// Host, so a bundle never moves. Replacement stages a second heap bundle.
@(private)
Bundle :: struct {
	h: dh.Host,
	s: Surface,
	m: mv.View, // projection of a Djot source, borrowed by s
	heap: bool,
}

@(private)
Viewer :: struct {
	follow: cf.Follow,
	options: Viewer_Options, // lifetime: the application owns everything borrowed by options
	plain: bool,
	view: rawptr, // lifetime: the window owns the native view through close
	chrome: Chrome,
	chrome_input: Chrome_Input,
	ink_wish: Maybe(Ink),
	strip_wish, pane_width_wish, first_width: f64,
	pane_shown_wish: bool,
	at, want, hover: Viewer_Focus,
	lent, handing_over, active, acting, unsafe_focus: bool,
	capture: Capture,
	drag_old, drag_grab: f64,
	place, place_wish: Maybe(Place),
	place_top: f32,
	place_due: bool,
	drew_areas: bit_set[Viewer_Focus],

	b0: Bundle, // the initial pair, stationary for the whole run
	act: ^Bundle, // the pair every hook uses
	sink: dh.Copy_Sink,
	strokes: Lasso_Sink,
	preview: rp.Media_Provider,
	lasso_copy: dh.Copy_Sink,
	tp: text.Painter,
	r: ^gpu.Renderer,
	w: ^win.Window,
	client: Client,
	timer: ^NS.Timer,
	block: ^NS.Block,
	ctx: runtime.Context,
	map_alloc: runtime.Allocator,
	paint, attached, closed, failed: bool,
	driver: Unattended_Driver,
	unattended: bool, // busy retries use the Gekko service, never a timer
	life: sp.Life,
	src: vsrc.State, // version and pending logical scroll correction
	ctl: ^Viewer_Source, // nil for run_viewer
	run_id: u64,
	measured: bool, // a frame has measured the document at positive metrics
	retired: ^Bundle, // an old pair whose release failed; never reused
	user_copy: dh.Copy_Sink, // the caller's sinks behind the guarded wrappers
	user_strokes: Lasso_Sink,
	blocks: Block_Hooks, // zero: none
	blocks_timer: ^NS.Timer,
	blocks_block: ^NS.Block,
}

@(private)
viewer_copy_sink :: proc(user: rawptr, body: string) -> bool {
	a := (^Viewer)(user)
	viewer_work(a,true)
	defer viewer_work(a,false)
	return a.user_copy.write(a.user_copy.user,body)
}

@(private)
viewer_stroke_sink :: proc(user: rawptr, e: lasso.Event) {
	a := (^Viewer)(user)
	viewer_work(a,true)
	defer viewer_work(a,false)
	a.user_strokes.receive(a.user_strokes.user,e)
}

// Main-thread, synchronous read-only document. The host owns a copy of
// the source. With retain_lasso and a copy sink, Option-drag selects text
// until a new selection or Escape. Only a copy command writes to the sink.
// An unsettled frame pins that copy and its presentation.
run_viewer :: proc(source: dv.Text_Source, config: win.Config, sink: dh.Copy_Sink = {}, strokes: Lasso_Sink = {}, retain_lasso := false, previews: []dh.Preview = nil, provider: rp.Media_Provider = {}, driver: Unattended_Driver = {}) -> Viewer_Result {
	return viewer_run(nil, {source = source, previews = previews, provider = provider}, config, {sink = sink, strokes = strokes, retain_lasso = retain_lasso, driver = driver}, true)
}

@(private)
viewer_run :: proc(control: ^Viewer_Source, initial: Viewer_Update, config: win.Config, o: Viewer_Options, plain: bool) -> (out: Viewer_Result) {
	out.safe = true
	// Reject conflicting flags before any AppKit work or allocation. Flags are never rewritten.
	if !sp.admitted(viewer_admission(config,o.driver)) || (!plain && !viewer_options_valid(o)) {
		out.window.failure = .Bad_Config
		return
	}
	// Block hooks own every element; a preview provider would compete with them.
	if o.blocks != {} && initial.provider.draw != nil {
		out.window.failure = .Bad_Config
		return
	}
	// A control serves exactly one run. Reuse is refused before any allocation.
	if control != nil && (control.self != nil || control.owner != nil || control.run != 0) {
		out.window.failure = .Bad_Config
		return
	}
	a,err := new(Viewer)
	if err != nil {return}
	defer if out.safe {viewer_release(a);free(a)}
	a.act = &a.b0
	a.options, a.plain = o, plain
	a.ink_wish, a.place_wish = o.ink, o.place
	a.strip_wish, a.pane_shown_wish = o.strip.height, o.pane.shown
	a.first_width = o.pane.width if o.pane.width > 0 else 300
	a.chrome_input = {
		pane_min = o.pane.min if o.pane.min > 0 else 220,
		pane_max = o.pane.max if o.pane.max > 0 else 520,
		content_min = o.pane.content_min if o.pane.content_min > 0 else 240,
	}
	a.first_width = clamp(a.first_width, a.chrome_input.pane_min, a.chrome_input.pane_max)
	a.pane_width_wish = a.first_width
	defer if control != nil {viewer_revoke(a)}
	// A refreshable run guards every user sink so a callback cannot replace the source.
	sink, strokes := o.sink, o.strokes
	if control != nil {
		a.user_copy, a.user_strokes = o.sink, o.strokes
		if sink.write != nil {sink = {user = a, write = viewer_copy_sink}}
		if strokes.receive != nil {strokes = {user = a, receive = viewer_stroke_sink}}
	}
	if dh.host_init(&a.act.h,{allocator=context.allocator,map_allocator=o.map_allocator,sink=sink}) != .None {return}
	if _, ok := update_admissible(initial); !ok {return}
	a.preview = initial.provider
	if bind_update(&a.act.h,initial,&a.act.m) != .None {return}
	cfg := config
	cfg.key_mode,cfg.installer = .Text_Client,client_installer
	a.ctx = context
	a.sink = sink
	a.map_alloc = o.map_allocator
	a.strokes = strokes
	a.driver = o.driver
	a.blocks = o.blocks
	a.unattended = cfg.unattended
	a.src = vsrc.start(initial.version)
	if control != nil {
		a.ctl = control
		a.run_id = next_run_id()
	}
	if o.retain_lasso {a.lasso_copy = sink}
	hooks := win.Hooks{init=viewer_init,draw=viewer_draw,disposition=viewer_disposition,quiesce=viewer_quiesce,close=viewer_close,
	                   pointer=viewer_pointer,scroll=viewer_scroll,focus=viewer_focus,
                       button=viewer_button,pinch=viewer_pinch,
	                   resize=viewer_resize}
	if cfg.unattended {hooks.unattended_service = viewer_service}
	out.window = win.run(cfg,hooks,a)
	out.safe = !a.attached && !a.paint && a.retired == nil && a.client.view == nil && !a.lent && !a.unsafe_focus
	if !a.plain {out.place, out.pane_width = a.place, a.pane_width_wish}
	out.ok = out.safe && a.closed && !a.failed && win.result_ok(out.window)
	return
}

// Destroy the active Host. A replaced initial pair was destroyed at commit.
@(private)
viewer_release :: proc(a: ^Viewer) {
	if a.act != nil {
		dh.host_destroy(&a.act.h)
		mv.destroy(&a.act.m)
		if a.act.heap {
			act := a.act
			a.act = &a.b0
			free(act,a.ctx.allocator)
		}
	}
	dh.host_destroy(&a.b0.h)
	mv.destroy(&a.b0.m)
}

@(private)
viewer_init :: proc(w:^win.Window,user:rawptr,n:win.Native,r:^gpu.Renderer) -> bool {
	a := (^Viewer)(user)
	a.w = w
	a.view = rawptr(n.view)
	a.r = r
	if text.painter_init(&a.tp,r) != .None {return false}
	a.paint = true
	if surface_init(&a.act.s,&a.act.h) != .None {return false}
	a.attached = true
	if a.act.m.ready && surface_set_markup(&a.act.s,&a.act.m) != .None {return false}
	a.act.s.preview = a.preview
	if a.preview.draw != nil {a.act.s.fit = true}
	a.act.s.lasso_sink = a.strokes
	a.act.s.lasso_copy = a.lasso_copy
	a.act.s.action_label = a.options.action.label
	a.act.s.retain_pick = a.options.retain_lasso && a.options.action.receive != nil
	if a.blocks.begin != nil {
		if surface_set_blocks(&a.act.s,a.blocks) != .None {return false}
		a.act.s.fit = true
	}
	if surface_attach(&a.act.s,r,&a.tp) != .None {return false}
	if client_attach(&a.client,rawptr(n.view),&a.act.s) != .None {return false}
	if !a.plain {viewer_client_gate(a)}
	a.act.s.display_window = w
	viewer_bind_control(a)
	if a.unattended {return true} // retries are observed by viewer_service
	a.block = NS.Block_createLocalWithParam(a,viewer_retry)
	if a.blocks.turn != nil {
		a.blocks_block = NS.Block_createLocalWithParam(a,viewer_blocks_fired)
		if a.blocks_block == nil {return false}
	}
	return a.block != nil
}

// Only arm a wake-up if a new draw actually overlapped the preceding one.
// An idle document needs no polling.
@(private)
viewer_retry :: proc "c" (user:rawptr,timer:^NS.Timer) {
	a := (^Viewer)(user)
	context = a.ctx
	if timer != a.timer {return}
	a.timer = nil
	timer->release()
	win.request_display(a.w)
}

@(private)
viewer_work :: proc(a: ^Viewer, begin: bool) {
	e := vsrc.Event.Work_Begin if begin else vsrc.Event.Work_End
	a.src,_,_ = vsrc.step(a.src, e)
}

@(private)
viewer_draw :: proc(w:^win.Window,user:rawptr,f:win.Frame) -> bool {
	a := (^Viewer)(user)
	viewer_work(a,true)
	defer viewer_work(a,false)
	if a.act.s.draw.sequence != 0 {
		snap := win.gpu_snapshot(w)
		err := surface_poll_window(&a.act.s,snap)
		if err == .Busy {
			if a.unattended {
				viewer_event(a,.Busy_Draw,{}) // one pending retry; the service wakes it on completion
				return win.defer_frame(w)
			}
			if a.timer == nil {
				a.timer = NS.Timer.scheduledTimerWithTimeInterval_repeats_block(0.008,false,auto_cast a.block)
				if a.timer == nil {return false}
				a.timer->retain()
			}
			return win.defer_frame(w)
		}
		if err != .None || snap.failed != 0 {return false}
	}
	m := f.metrics
	if !a.plain {
		if ink, set := a.ink_wish.?; set {
			a.ink_wish = nil
			if surface_set_ink(&a.act.s, ink) != .None {return false}
		}
		if _, wished := a.place_wish.?; wished {a.src,_,_ = vsrc.step(a.src, .Scroll)}
	}
	if !a.plain && a.measured && !a.src.pending {
		top, ok := dh.scroll_top(&a.act.h)
		if ok && top != a.place_top {
			if _, err := surface_prepare_published(&a.act.s); err != .None {return false}
			viewer_take_place(a)
		}
	}
	if !viewer_metrics(a,m) {return false}
	if !a.plain {
		viewer_apply_focus(a)
		if a.failed {return false}
	}
	serial := a.src.serial
	// A replaced source keeps its original logical position until a stable draw.
	if a.src.pending && !apply_anchor(&a.act.s, a.src.anchor) {return false}
	if _,err := surface_prepare_published(&a.act.s); err != .None {return false}
	a.measured = true
	if !a.plain && !viewer_apply_place(a) {return false}
	again := viewer_retry_stroke(&a.act.s)
	frame: Panel_Frame
	if !a.plain && (a.chrome.strip.height > 0 || a.chrome.divider.width > 0) {
		r := a.chrome.content
		frame = {origin = {r.x, r.y}, clip = r, has_clip = true}
	}
	clear := gpu.Clear_Color{0.97, 0.97, 0.96, 1}
	if a.act.s.has_ink {
		ink := a.act.s.ink.background
		clear = {f64(ink[0]), f64(ink[1]), f64(ink[2]), f64(ink[3])}
	}
	dst := window_target(f)
	_,status := surface_encode_published(&a.act.s, dst, clear, f.sequence, frame)
	if status == .None && !a.plain && !viewer_draw_areas(a, dst) {return false}
	if status == .None && a.src.pending {
		a.src,_,_ = vsrc.step(a.src,.Publish,{serial=serial,current=true})
	}
	if status == .None && !a.plain && !a.src.pending {viewer_take_place(a)}
	if again && status == .None {win.request_display(w)}
	viewer_blocks_arm(a)
	return status == .None
}

// Finish input while host state is live, even when a submitted Metal frame
// has not completed yet. Release the frame and painter only from close.
@(private)
viewer_quiesce :: proc(user:rawptr,reason:win.Reason) {
	a := (^Viewer)(user)
	a.src,_,_ = vsrc.step(a.src,.Quiesce) // revoke replacement before any other effect
	viewer_event(a,.Quiesce,{}) // disable delivery before input is cancelled
	if a.timer != nil {a.timer->invalidate();a.timer->release();a.timer = nil}
	viewer_blocks_stop(a)
	if !a.plain && a.attached {
		viewer_cancel_divider(a)
		a.want = .Document
		if a.at != .Document || a.lent || a.client.pending {
			if !viewer_apply_focus(a, true) {a.unsafe_focus, a.failed = true, true}
		}
	}
	if a.attached {
		a.act.s.display_window = nil
		cancel_lasso(&a.act.s)
	}
}

@(private)
viewer_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	// lifetime: run_viewer_with owns the viewer through the last disposition.
	a := (^Viewer)(user)
	if !committed || a == nil || a.closed || a.failed || a.handing_over {return}
	if !a.lent {a.follow = {}; return}
	_ = cf.presented(&a.follow, a.view)
}

@(private)
viewer_close :: proc(w:^win.Window,user:rawptr,n:win.Native,reason:win.Reason) {
	a := (^Viewer)(user)
	a.closed = true
	a.follow = {}
	a.src,_,_ = vsrc.step(a.src,.Close)
	viewer_event(a,.Stop,{})
	if a.block != nil {a.block->release()}
	viewer_blocks_stop(a)
	if a.blocks_block != nil {a.blocks_block->release();a.blocks_block = nil}
	if a.unsafe_focus || a.lent {return}
	// A detach refused here means a frame below may still use the surface and painter.
	if !client_detach(&a.client) {a.failed = true;return}
	if a.attached {
		if a.act.s.draw.sequence != 0 && surface_poll_window(&a.act.s,win.gpu_snapshot(w)) != .None {a.failed = true}
		if a.act.s.draw.sequence != 0 || surface_destroy(&a.act.s) != .None {return}
		a.attached = false
	}
	if a.retired != nil {return}
	if a.drew_areas != {} {viewer_release_areas(a)}
	if a.paint {text.painter_destroy(&a.tp);a.paint = false}
}

@(private)
viewer_metrics :: proc(a: ^Viewer, m: win.Metrics) -> bool {
	s := &a.act.s
	width, height := m.width, m.height
	if !a.plain {
		i := a.chrome_input
		i.width, i.height, i.strip = m.width, m.height, a.strip_wish
		i.pane_shown, i.pane = a.pane_shown_wish, a.pane_width_wish
		a.chrome_input = i
		a.chrome = chrome_layout(i)
		if a.capture == .Divider && a.chrome.divider.width == 0 {viewer_cancel_divider(a)}
		width, height = a.chrome.content.width, a.chrome.content.height
		a.client.origin = {a.chrome.content.x, a.chrome.content.y}
		if f64(s.width) != math.floor(width) || f64(s.height) != math.floor(height) {a.place_due = true}
	}
	if !(width >= 0 && width <= f64(max(i32)) && height >= 0 && height <= f64(max(i32))) {return false}
	if s.width != i32(width) || s.height != i32(height) || s.scale != f32(m.scale) {
		cancel_lasso(s)
		a.src,_,_ = vsrc.step(a.src,.Resize)
	}
	return surface_resize(s,i32(width),i32(height),f32(m.scale)) == .None
}

@(private)
viewer_resize :: proc(w:^win.Window,user:rawptr,m:win.Metrics) {
	a := (^Viewer)(user)
	_ = surface_pan(&a.act.s, .Cancel, 0, 0)
	if !a.plain {
		viewer_cancel_divider(a)
		win.request_display(w)
		return
	}
	if a.attached && !viewer_metrics(a,m) {
		a.failed = true
		viewer_event(a,.Fail,{})
		a.src,_,_ = vsrc.step(a.src,.Fail)
		win.request_close(w)
	}
}

@(private)
viewer_focus :: proc(w:^win.Window,user:rawptr,active:bool) {
	a := (^Viewer)(user)
	viewer_work(a,true)
	defer viewer_work(a,false)
	a.active = active
	if !active {_ = surface_pan(&a.act.s, .Cancel, 0, 0)}
	if !a.plain && !active {viewer_cancel_divider(a)}
	if a.plain || a.at == .Document {viewer_document_focus(a, active)}
	win.request_display(w)
}

@(private)
viewer_document_focus :: proc(a: ^Viewer, active: bool) {
	result := dh.dispatch(&a.act.h,dh.Focus(active))
	deliver_lasso(&a.act.s,result.event)
}

@(private)
viewer_scroll :: proc(w:^win.Window,user:rawptr,e:win.Scroll) {
	a := (^Viewer)(user)
	if !a.plain {
		viewer_work(a,true)
		defer viewer_work(a,false)
		if viewer_route_scroll(a, e) {return}
	}
	delta := f32(-e.dy) * (1 if e.precise else 40)
	if surface_scroll(&a.act.s,delta) == .None {
		a.src,_,_ = vsrc.step(a.src,.Scroll) // an explicit scroll cancels a pending correction
		win.request_display(w)
	}
}

@(private)
viewer_pointer :: proc(w:^win.Window,user:rawptr,e:win.Pointer) {
	a := (^Viewer)(user)
	viewer_work(a,true)
	defer viewer_work(a,false)
	if e.kind == .Down {_ = surface_pan(&a.act.s, .Cancel, 0, 0)}
	if !a.plain {viewer_route_pointer(a, e); return}
	viewer_document_pointer(a, e)
}

@(private)
viewer_document_pointer :: proc(a: ^Viewer, e: win.Pointer) {
	w := a.w
	phase: dh.Pointer_Phase
	#partial switch e.kind {
	case .Down: phase = .Down
	case .Drag: phase = .Drag
	case .Up: phase = .Up
	case: return
	}
	if viewer_stroke(&a.act.s,e) {win.request_display(w);return}
	result := surface_pointer(&a.act.s,phase,e.x,e.y,.Shift in e.modifiers)
	if result.redraw || result.selection_changed || result.needs_layout {win.request_display(w)}
	viewer_blocks_arm(a)
}
