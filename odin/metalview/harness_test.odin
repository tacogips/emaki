#+build darwin
#+test
package metalview

// Shared fixtures for the view and GPU tests: a real engine, ui.Window, Metal renderer
// and View. No native window is created.

import "core:mem"
import "core:testing"
import "../editor"
import metal "../../vendor/gekko/metal"
import ui "../../vendor/gekko/ui"

// Keep at a stable address: the view holds pointers into it.
Harness :: struct {
	eng:      editor.Engine,
	scene:    ui.Window,
	renderer: metal.Renderer,
	view:     View,
	up:       bool,
}

// A 1x/2x parameter set for a logical size with the editor filling the target.
params_for :: proc(lw, lh: f64, scale: int) -> Prepare_Params {
	return Prepare_Params {
		logical = {lw, lh},
		pixels = {int(lw) * scale, int(lh) * scale},
		viewport = ui.Rect{0, 0, f32(lw), f32(lh)},
		bounds = ui.Rect{0, 0, f32(lw), f32(lh)},
	}
}

harness_init :: proc(
	t: ^testing.T,
	h: ^Harness,
	src: string,
	limits: Limits = {},
	allocator := context.allocator,
	config: editor.Config = {},
	eng_allocator: mem.Allocator = {}, // engine-owned state (lexer, lazy palette); default context
) -> bool {
	h^ = {}
	cfg := config
	if cfg == {} {
		cfg = editor.config_default()
	}
	ea := eng_allocator
	if ea.procedure == nil {
		ea = context.allocator
	}
	// The heightmap traps on allocation failure, so it always uses the context allocator.
	if !testing.expect_value(t, editor.engine_init(&h.eng, src, cfg, ea, context.allocator), editor.Error.None) {
		return false
	}
	ui.window_init(&h.scene)
	if rerr := metal.renderer_init(&h.renderer); !testing.expectf(t, rerr == "", "renderer_init: %s", rerr) {
		if len(rerr) > 0 {
			delete(rerr)
		}
		ui.window_close(&h.scene)
		editor.engine_destroy(&h.eng)
		return false
	}
	id, idok := ui.window_allocate_id(&h.scene)
	testing.expect(t, idok)
	err := init(&h.view, &h.eng, &h.scene, id, &h.renderer, style_default(), "", limits, allocator)
	if !testing.expectf(t, err == .None, "init: %v %s", err, view_detail(&h.view)) {
		metal.renderer_destroy(&h.renderer)
		ui.window_close(&h.scene)
		editor.engine_destroy(&h.eng)
		return false
	}
	h.up = true
	return true
}

harness_destroy :: proc(h: ^Harness) {
	if !h.up {
		return
	}
	destroy(&h.view)
	ui.window_close(&h.scene)
	editor.engine_destroy(&h.eng)
	metal.renderer_destroy(&h.renderer)
	h^ = {}
}

// ---- failing allocator ----------------------------------------------------------

// Delegates to `inner` until `countdown` allocations were served; then every
// allocation fails. A negative countdown never fails.
Failing :: struct {
	inner:     mem.Allocator,
	countdown: int,
	failures:  int,
}

failing_allocator :: proc(f: ^Failing) -> mem.Allocator {
	return mem.Allocator{procedure = failing_proc, data = f}
}

@(private = "file")
failing_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.countdown == 0 {
			f.failures += 1
			return nil, .Out_Of_Memory
		}
		if f.countdown > 0 {
			f.countdown -= 1
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---- small helpers ------------------------------------------------------------------

close_to :: proc(a, b, tol: f64) -> bool {
	return abs(a - b) <= tol
}
