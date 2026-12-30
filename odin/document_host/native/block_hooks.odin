#+build darwin
package document_host_native

// Block hooks let one owner draw every rich element of a Surface without the embedder
// writing callbacks. The Surface only borrows them: it calls begin before each encode,
// press on a primary press, turn from the viewer and detach exactly once. This package
// knows nothing of the owner.

import NS "core:sys/darwin/Foundation"
import win "../../../vendor/gekko/window"

// All calls are synchronous on the main thread. user outlives the Surface's detach.
Block_Pan :: enum u8 {Begin, Move, End, Cancel}

Block_Hooks :: struct {
	user:      rawptr,
	providers: Providers, // providers.user is ignored; user above is installed
	begin:     proc(user: rawptr, s: ^Surface), // before each encode, no draw outstanding
	detach:    proc(user: rawptr, s: ^Surface), // GPU objects of s must be released now; last call for s
	press:     proc(user: rawptr, s: ^Surface, x, y: f64) -> bool, // true consumes the press
	pan: proc(user: rawptr, s: ^Surface, phase: Block_Pan, x, y: f64) -> bool,
	pinch: proc(user: rawptr, s: ^Surface, x, y, change: f64) -> bool,
	turn:      proc(user: rawptr) -> (redraw, again: bool),
}

// .Bad_Input when s is not ready or is attached, a hook is nil, or s already has hooks,
// a provider or a preview provider. Call it between surface_init and surface_attach.
surface_set_blocks :: proc(s: ^Surface, hooks: Block_Hooks) -> Error {
	if s == nil || !s.ready || s.attached || hooks.begin == nil || hooks.detach == nil ||
	   hooks.press == nil || hooks.turn == nil {
		return .Bad_Input
	}
	p := s.providers
	if s.blocks.begin != nil || s.preview.draw != nil || p.image != nil || p.video != nil ||
	   p.canvas != nil || p.custom != nil {
		return .Bad_Input
	}
	s.blocks = hooks
	s.providers = hooks.providers
	s.providers.user = hooks.user
	return .None
}

@(private)
surface_begin_blocks :: proc(s: ^Surface) {
	if s.blocks.begin != nil && s.draw.sequence == 0 {s.blocks.begin(s.blocks.user, s)}
}

// The last call for s. Afterwards the Surface holds no pointer to the owner.
@(private)
surface_detach_blocks :: proc(s: ^Surface) {
	hooks := s.blocks
	if hooks.detach == nil {return}
	s.blocks = {}
	s.providers = {}
	hooks.detach(hooks.user, s)
}

// The viewer wakes the owner with one one-shot timer while turn asks for more.
@(private)
viewer_blocks_arm :: proc(a: ^Viewer) {
	if a.unattended || a.blocks_timer != nil || a.blocks_block == nil {return}
	a.blocks_timer = NS.Timer.scheduledTimerWithTimeInterval_repeats_block(0.008, false, auto_cast a.blocks_block)
	if a.blocks_timer != nil {a.blocks_timer->retain()}
}

@(private)
viewer_blocks_turn :: proc(a: ^Viewer) -> (again: bool) {
	if a.blocks.turn == nil || !a.attached || a.closed {return false}
	redraw: bool
	redraw, again = a.blocks.turn(a.blocks.user)
	if redraw {win.request_display(a.w)}
	return
}

@(private)
viewer_blocks_fired :: proc "c" (user: rawptr, timer: ^NS.Timer) {
	a := (^Viewer)(user)
	context = a.ctx
	if timer != a.blocks_timer {return}
	a.blocks_timer = nil
	timer->release()
	viewer_work(a, true)
	defer viewer_work(a, false)
	if viewer_blocks_turn(a) {viewer_blocks_arm(a)}
}

@(private)
viewer_blocks_stop :: proc(a: ^Viewer) {
	if a.blocks_timer == nil {return}
	a.blocks_timer->invalidate()
	a.blocks_timer->release()
	a.blocks_timer = nil
}

// These coordinates use the same window-space points as surface_pointer.
surface_pan :: proc(s: ^Surface, phase: Block_Pan, x, y: f64) -> bool {
	return s != nil && s.ready && s.blocks.pan != nil && s.blocks.pan(s.blocks.user, s, phase, x, y)
}

surface_pinch :: proc(s: ^Surface, x, y, change: f64) -> bool {
	return s != nil && s.ready && s.blocks.pinch != nil && s.blocks.pinch(s.blocks.user, s, x, y, change)
}
