#+build darwin
package rich_editor

import gm "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import rp "../rich_paint"

// A layer is owned by the host from entry into open until close, including
// partial initialization. Its media remains pinned until the only outstanding
// command has been abandoned or completed. Gekko owns command submission.
Layer_Ticket :: struct { revision, epoch: u64 }
Layer_Result :: struct {
	frame: rp.Frame_Handle,
	generation: u64,
	ticket: Layer_Ticket,
	err: Error,
	park: bool,
	debt: bool,
}
Window_Layer :: struct {
	user: rawptr,
	open: proc(rawptr,^Panel,^gm.Renderer) -> Error,
	encode: proc(rawptr,^Panel,^rp.Painter,^gm.Command,^gm.Pass,[2]f64,rp.Media_Provider) -> Layer_Result,
	current: proc(rawptr,^Panel,Layer_Ticket) -> bool,
	pending: proc(rawptr) -> bool,
	freeze: proc(rawptr),
	close: proc(rawptr) -> Error,
}

// On quarantine the caller must keep the panel, layer and backing alive.
run_layer_window :: proc(p: ^Panel, config: window.Config, client: Client, layer: Window_Layer) -> (result: window.Result, err: Error, quarantined: bool) {
	if layer.user == nil || layer.open == nil || layer.encode == nil || layer.current == nil ||
	   layer.close == nil || layer.freeze == nil {
		return window.Result{failure=.Bad_Config},.Invalid,false
	}
	result,err = run_window_impl(p,config,client,nil,nil,layer,&quarantined)
	return
}

@(private)
host_encode :: proc(h: ^Host, f: window.Frame, logical: [2]f64) -> Layer_Result {
	if h.reading != nil {return reading_encode(h, f, logical)}
	if .Layer in h.up {
		return h.layer.encode(h.layer.user,h.panel,&h.painter,f.command_buffer,f.pass,logical,h.client.media)
	}
	frame,gen,err := encode_frame(h.panel,&h.painter,f.command_buffer,f.pass,logical,h.client.media)
	if err == .None && h.chrome.encode != nil {
		pixels := [2]int{f.metrics.pixel_w,f.metrics.pixel_h}
		if !h.chrome.encode(h.chrome.user,f.command_buffer,f.pass,pixels,logical) {
			abort_slot(h,frame)
			return {err=.Paint}
		}
	}
	return {frame=frame,generation=gen,err=err}
}

// Keep a failed settlement distinct from the now-free bookkeeping slot.
@(private)
abort_slot :: proc(h: ^Host, frame: rp.Frame_Handle) {
	if rp.abort(&h.painter,frame) != .None {
		h.frame_debt = frame
		h.leaked = true
		fail(h,.Paint)
	} else {
		retire_block_frame(h.panel,frame)
	}
}
