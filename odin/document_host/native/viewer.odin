#+build darwin
package document_host_native

import "base:runtime"
import NS "core:sys/darwin/Foundation"
import dh ".."
import sp "../../silent_policy"
import rp "../../rich_paint"
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

Viewer_Result :: struct {
	window: win.Result,
	ok, safe: bool,
}

@(private)
Viewer :: struct {
	h: dh.Host,
	strokes: Lasso_Sink,
	preview: rp.Media_Provider,
	lasso_copy: dh.Copy_Sink,
	s: Surface,
	tp: text.Painter,
	w: ^win.Window,
	client: rawptr,
	timer: ^NS.Timer,
	block: ^NS.Block,
	ctx: runtime.Context,
	paint, attached, closed, failed: bool,
	driver: Unattended_Driver,
	unattended: bool, // busy retries use the Gekko service, never a timer
	life: sp.Life,
}

// Main-thread, synchronous read-only document. The host owns a copy of
// the source. With retain_lasso and a copy sink, Option-drag selects text
// until a new selection or Escape. Only a copy command writes to the sink.
// An unsettled frame pins that copy and its presentation.
run_viewer :: proc(source: dv.Text_Source, config: win.Config, sink: dh.Copy_Sink = {}, strokes: Lasso_Sink = {}, retain_lasso := false, previews: []dh.Preview = nil, provider: rp.Media_Provider = {}, driver: Unattended_Driver = {}) -> (out: Viewer_Result) {
	out.safe = true
	// Reject conflicting flags before any AppKit work or allocation. Flags are never rewritten.
	if !sp.admitted(viewer_admission(config,driver)) {
		out.window.failure = .Bad_Config
		return
	}
	a,err := new(Viewer)
	if err != nil {return}
	defer if out.safe {free(a)}
	if dh.host_init(&a.h,{sink=sink}) != .None {return}
	defer if out.safe {dh.host_destroy(&a.h)}
	if len(previews) > 0 && provider.draw == nil {return}
	a.preview = provider
	if dh.bind_previews(&a.h,source,previews).err != .None {return}
	cfg := config
	cfg.key_mode,cfg.installer = .Text_Client,client_installer
	a.ctx = context
	a.strokes = strokes
	a.driver = driver
	a.unattended = cfg.unattended
	if retain_lasso {a.lasso_copy = sink}
	hooks := win.Hooks{init=viewer_init,draw=viewer_draw,quiesce=viewer_quiesce,close=viewer_close,
	                   pointer=viewer_pointer,scroll=viewer_scroll,focus=viewer_focus,
	                   resize=viewer_resize}
	if cfg.unattended {hooks.unattended_service = viewer_service}
	out.window = win.run(cfg,hooks,a)
	out.safe = !a.attached && !a.paint
	out.ok = out.safe && a.closed && !a.failed && win.result_ok(out.window)
	return
}

@(private)
viewer_init :: proc(w:^win.Window,user:rawptr,n:win.Native,r:^gpu.Renderer) -> bool {
	a := (^Viewer)(user)
	a.w = w
	if text.painter_init(&a.tp,r) != .None {return false}
	a.paint = true
	if surface_init(&a.s,&a.h) != .None {return false}
	a.attached = true
	a.s.preview = a.preview
	if a.preview.draw != nil {a.s.fit = true}
	a.s.lasso_sink = a.strokes
	a.s.lasso_copy = a.lasso_copy
	if surface_attach(&a.s,r,&a.tp) != .None {return false}
	if client_attach(rawptr(n.view),&a.s) != .None {return false}
	a.client = rawptr(n.view)
	a.s.display_window = w
	if a.unattended {return true} // retries are observed by viewer_service
	a.block = NS.Block_createLocalWithParam(a,viewer_retry)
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
viewer_draw :: proc(w:^win.Window,user:rawptr,f:win.Frame) -> bool {
	a := (^Viewer)(user)
	if a.s.draw.sequence != 0 {
		snap := win.gpu_snapshot(w)
		err := surface_poll_window(&a.s,snap)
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
	if !viewer_metrics(a,m) {return false}
	if _,err := surface_prepare_published(&a.s); err != .None {return false}
	again := viewer_retry_stroke(&a.s)
	_,status := surface_encode_published(&a.s,window_target(f),{0.97,0.97,0.96,1},f.sequence)
	if again && status == .None {win.request_display(w)}
	return status == .None
}

// Finish input while host state is live, even when a submitted Metal frame
// has not completed yet. Release the frame and painter only from close.
@(private)
viewer_quiesce :: proc(user:rawptr,reason:win.Reason) {
	a := (^Viewer)(user)
	viewer_event(a,.Quiesce,{}) // disable delivery before input is cancelled
	if a.timer != nil {a.timer->invalidate();a.timer->release();a.timer = nil}
	if a.attached {
		a.s.display_window = nil
		cancel_lasso(&a.s)
	}
}

@(private)
viewer_close :: proc(w:^win.Window,user:rawptr,n:win.Native,reason:win.Reason) {
	a := (^Viewer)(user)
	a.closed = true
	viewer_event(a,.Stop,{})
	if a.block != nil {a.block->release()}
	if a.client != nil {client_detach(a.client)}
	if a.attached {
		if a.s.draw.sequence != 0 && surface_poll_window(&a.s,win.gpu_snapshot(w)) != .None {a.failed = true}
		if a.s.draw.sequence != 0 || surface_destroy(&a.s) != .None {return}
		a.attached = false
	}
	if a.paint {text.painter_destroy(&a.tp);a.paint = false}
}

@(private)
viewer_metrics :: proc(a: ^Viewer, m: win.Metrics) -> bool {
	s := &a.s
	if s.width != i32(m.width) || s.height != i32(m.height) || s.scale != f32(m.scale) {
		cancel_lasso(s)
	}
	return surface_resize(s,i32(m.width),i32(m.height),f32(m.scale)) == .None
}

@(private)
viewer_resize :: proc(w:^win.Window,user:rawptr,m:win.Metrics) {
	a := (^Viewer)(user)
	if a.attached && !viewer_metrics(a,m) {
		a.failed = true
		viewer_event(a,.Fail,{})
		win.request_close(w)
	}
}

@(private)
viewer_focus :: proc(w:^win.Window,user:rawptr,active:bool) {
	a := (^Viewer)(user)
	result := dh.dispatch(&a.h,dh.Focus(active))
	deliver_lasso(&a.s,result.event)
	win.request_display(w)
}

@(private)
viewer_scroll :: proc(w:^win.Window,user:rawptr,e:win.Scroll) {
	a := (^Viewer)(user)
	delta := f32(-e.dy) * (1 if e.precise else 40)
	if surface_scroll(&a.s,delta) == .None {win.request_display(w)}
}

@(private)
viewer_pointer :: proc(w:^win.Window,user:rawptr,e:win.Pointer) {
	a := (^Viewer)(user)
	phase: dh.Pointer_Phase
	#partial switch e.kind {
	case .Down: phase = .Down
	case .Drag: phase = .Drag
	case .Up: phase = .Up
	case: return
	}
	if viewer_stroke(&a.s,e) {win.request_display(w);return}
	result := surface_pointer(&a.s,phase,e.x,e.y,.Shift in e.modifiers)
	if result.redraw || result.selection_changed || result.needs_layout {win.request_display(w)}
}
