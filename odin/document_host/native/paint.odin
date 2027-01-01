#+build darwin
package document_host_native

import gpu "../../../vendor/gekko/gpu"
import window "../../../vendor/gekko/window"
import rl "../../rich_layout"
import rp "../../rich_paint"

Target :: struct {
	renderer: ^gpu.Renderer,
	command:  ^gpu.Command,
	pass:     ^gpu.Pass,
	pixels:   [2]int,
	logical:  [2]f64,
}

window_target :: proc(f: window.Frame) -> Target {
	m := f.metrics
	return {f.renderer, f.command_buffer, f.pass, {m.pixel_w, m.pixel_h}, {m.width, m.height}}
}

// All descriptors and views are borrowed. Finish preflight before writing the
// clear, then preserve that clear in the rich painter's overlay pass. On error
// discard the command. On success abort if abandoned or submit after commit.
encode_document :: proc(
	painter: ^rp.Painter,
	dst: Target,
	view: rl.View,
	clear: gpu.Clear_Color,
) -> (rp.Frame_Handle, rp.Error) {
	return encode_document_media(painter, dst, view, clear, {})
}

// Panel_View is one prepared panel: a view plus its target-space origin.
Panel_View :: struct {
	view:   rl.View,
	origin: [2]f64,
	// lifetime: caller owns the metadata slices until encode returns.
	meta: rp.Paint_Meta,
}

// encode_document_media is encode_document with an explicit rich_paint media
// provider (the Surface's typed block dispatch). The provider context must
// outlive this call; encoding is synchronous.
encode_document_media :: proc(
	painter: ^rp.Painter,
	dst: Target,
	view: rl.View,
	clear: gpu.Clear_Color,
	media: rp.Media_Provider,
) -> (rp.Frame_Handle, rp.Error) {
	return encode_document_panels(painter, dst, []Panel_View{{view = view}}, clear, media)
}

// Panel_Frame places a whole published document in target space. The zero
// value is the identity frame with no ancestor clip and reproduces the
// previous output exactly. origin translates every panel. When has_clip is
// set, clip is the target-space pane and ancestor clip for every panel.
Panel_Frame :: struct {
	origin:   [2]f64,
	clip:     gpu.Rect,
	has_clip: bool,
	// An alpha of zero suppresses the caret. Ink set by surface_set_ink wins.
	caret: Maybe(rp.Color),
	// lifetime: caller owns swaps and the mark source until encode returns.
	swaps: []rp.Color_Swap,
	under: Line_Under,
}

Line_Under :: struct {
	// lifetime: caller owns user until encode returns.
	user: rawptr,
	// lifetime: caller owns the returned backgrounds until encode returns.
	marks: proc(user: rawptr, line: int, view: rl.View) -> []rl.Background,
}

Overlay_Proc :: #type proc(user: rawptr, enc: ^gpu.Encoder, target: ^gpu.Target, logical: [2]f64, pixels: [2]int) -> bool

// Overlay_Preflight_Proc uploads/pins overlay resources before any
// encoder opens. False refuses the frame with rp.Error.Limit.
Overlay_Preflight_Proc :: #type proc(user: rawptr) -> bool

// encode_document_panels prepares every panel before any encoder opens,
// then encodes them in order on the preserving overlay pass.
encode_document_panels :: proc(
	painter: ^rp.Painter,
	dst: Target,
	panels: []Panel_View,
	clear: gpu.Clear_Color,
	media: rp.Media_Provider,
	overlay: Overlay_Proc = nil,
	overlay_user: rawptr = nil,
	overlay_preflight: Overlay_Preflight_Proc = nil,
	frame_clip: Panel_Frame = {},
) -> (rp.Frame_Handle, rp.Error) {
	if len(panels) == 0 {
		return {}, .Bad_Input
	}
	target := gpu.color_target(dst.pass)
	if gpu.check_overlay(dst.renderer, dst.command, target, dst.pixels) != .None {
		return {}, .Bad_Input
	}
	pass := gpu.overlay_pass(target)
	if pass == nil {
		return {}, .Metal
	}
	frame, err := rp.begin_frame(painter, dst.command, pass, target, dst.logical, false)
	if err != .None {
		return {}, err
	}
	owned := true
	defer if owned {
		rp.abort(painter, frame)
	}
	bounds := gpu.Rect{0, 0, dst.logical.x, dst.logical.y}
	handles, alloc_err := make([]rp.Panel_Handle, len(panels), context.temp_allocator)
	if alloc_err != nil {return {}, .Out_Of_Memory}
	for pv, i in panels {
		params := rp.Panel_Params {
			origin      = pv.origin,
			bounds      = bounds,
			clip        = frame_clip.clip if frame_clip.has_clip else bounds,
			composition = rp.Color{0.2, 0.2, 0.9, 1},
			cursor      = frame_clip.caret.? or_else rp.Color{0, 0, 0, 1},
			content_key = pv.view.inputs.content_key,
			font_key    = pv.view.inputs.font_key,
			media       = media,
			meta        = pv.meta,
		}
		panel, perr := rp.prepare_panel(painter, frame, pv.view, &params)
		if perr != .None {
			return {}, perr
		}
		handles[i] = panel
	}
	// Preflight overlays (sprite uploads/pins/eviction) before any
	// encoder opens: a working set that cannot fit refuses here with
	// .Limit instead of failing mid-encoder after the clear.
	if overlay_preflight != nil && !overlay_preflight(overlay_user) {
		return {}, .Limit
	}
	base := gpu.begin_clear(dst.renderer, dst.command, dst.pass, dst.pixels, clear)
	if base == nil {
		return {}, .Metal
	}
	gpu.end_overlay(base)
	enc := gpu.begin_overlay(dst.command, pass)
	if enc == nil {
		return {}, .Metal
	}
	defer gpu.end_overlay(enc)
	for panel in handles {
		if e := rp.encode_panel(painter, panel, enc); e != .None {
			return {}, e
		}
	}
	if overlay != nil && !overlay(overlay_user, enc, target, dst.logical, dst.pixels) {
		return {}, .Metal
	}
	owned = false
	return frame, .None
}
