#+build darwin
package editor_video

import re "../rich_editor"
import rp "../rich_paint"
import mp "../media_playback"
import gpu "../../vendor/gekko/gpu"

// A copy confers no authority by itself. Recheck it against the most
// recently completed capture before issuing independent region work.
Placement_Token :: struct {
	binding: Binding,
	serial, generation: u64,
	stamp: mp.Display_Stamp,
	request: rp.Media_Request,
}

@(private)
Capture :: struct {
	serial: u64,
	frame: rp.Frame_Handle,
	encoding, pending: bool,
}

@(private)
clear_tokens :: proc(h: ^Host) {
	for &s in h.residents {s.token = {}}
}

@(private)
stage :: proc(h: ^Host, index: int) {
	s := &h.residents[index]
	if !h.capture.encoding || s.key.state != .Live || s.layout == 0 {return}
	if _, visible := content_region(s.request); visible != .Visible {return}
	if !mp.display_current(&s.session, s.visual.stamp) {return}
	s.token = {
		binding = {h.lifetime,s.incarnation,s.key.id,s.layout,index},
		serial = h.capture.serial, generation = re.state(h.panel).generation,
		stamp = s.visual.stamp, request = s.request,
	}
}

@(private)
placement_current :: proc(h: ^Host, token: Placement_Token) -> bool {
	if token.serial == 0 || !current(h,token.binding) {return false}
	s := &h.residents[token.binding.slot]
	panel := re.state(h.panel)
	return panel.current && panel.generation == token.generation && s.request == token.request &&
	       s.visual.stamp == token.stamp && mp.display_current(&s.session,token.stamp)
}

@(private)
still_visible :: proc(h: ^Host, token: Placement_Token) -> bool {
	// A later capture revokes earlier placements even when the document,
	// geometry and decoded stamp happen to be identical. Pending captures
	// have not yet established a successful replacement placement.
	if h == nil || token.serial == 0 || h.capture.pending || h.capture.encoding || token.serial != h.capture.serial {return false}
	if !placement_current(h,token) {return false}
	s := &h.residents[token.binding.slot]
	if s.token != token {return false}
	return true
}

placement :: proc(h: ^Host, id: u64) -> (Placement_Token, bool) {
	if !available(h) || h.closing || h.capture.pending || h.capture.encoding {return {},false}
	for &s in h.residents {
		if s.key.id == id && still_visible(h,s.token) {return s.token,true}
	}
	return {},false
}

// The caller owns the command and must report its disposition even on
// abandonment. A successful encode alone cannot publish a placement.
encode_capture :: proc(h: ^Host, painter: ^rp.Painter, cmd: ^gpu.Command, pass: ^gpu.Pass,
                       logical: [2]f64, media: rp.Media_Provider = {}, clear := re.BACKGROUND) ->
                       (frame: rp.Frame_Handle, generation, serial: u64, err: re.Error) {
	if !available(h) || h.closing || h.capture.pending || h.panel.busy != 0 || h.ordered_bound {return {},0,0,.Busy}
	clear_tokens(h)
	if h.capture.serial == max(u64) {return {},0,0,.Overflow}
	h.capture = {serial = h.capture.serial+1, encoding = true}
	h.busy = true
	frame,generation,err = re.encode_frame(h.panel,painter,cmd,pass,logical,media,clear)
	h.busy = false
	h.capture.encoding = false
	if err != .None {
		clear_tokens(h)
		return
	}
	h.capture.frame = frame
	h.capture.pending = true
	serial = h.capture.serial
	return
}

// Call after abort, or after terminal command status and painter completion.
// Uncertain commands must remain pending. Never release on timeout.
finish_capture :: proc(h: ^Host, serial: u64, frame: rp.Frame_Handle, success: bool) -> re.Error {
	if !available(h) || h.panel.busy != 0 {return .Busy}
	if !h.capture.pending || h.capture.serial != serial || h.capture.frame != frame {return .Stale}
	h.capture.pending = false
	h.capture.frame = {}
	for &s in h.residents {
		if !success || s.token.serial != serial || !still_visible(h,s.token) {s.token = {}}
	}
	return .None
}
