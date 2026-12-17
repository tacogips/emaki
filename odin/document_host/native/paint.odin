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
	params := rp.Panel_Params {
		bounds      = bounds,
		clip        = bounds,
		composition = rp.Color{0.2, 0.2, 0.9, 1},
		cursor      = rp.Color{0, 0, 0, 1},
		content_key = view.inputs.content_key,
		font_key    = view.inputs.font_key,
	}
	panel, perr := rp.prepare_panel(painter, frame, view, &params)
	if perr != .None {
		return {}, perr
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
	if e := rp.encode_panel(painter, panel, enc); e != .None {
		return {}, e
	}
	owned = false
	return frame, .None
}
