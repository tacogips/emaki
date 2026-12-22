#+build darwin
package document_host_native

import "base:intrinsics"
import gpu "../../../vendor/gekko/gpu"
import window "../../../vendor/gekko/window"
import rl "../../rich_layout"
import rp "../../rich_paint"

// One outstanding draw per owner. Keep this at a stable address and do not copy
// a live value. Only the sequence allocator is shared between owner threads.
Draw :: struct {
	sequence: u64,
	candidate: u32,
	painter: ^rp.Painter,
	frame: rp.Frame_Handle,
	committed: bool,
	token: rp.Token,
}

Terminal :: enum u8 {
	Unknown,
	Completed,
	Failed,
}

@(private)
draw_counter: u64

@(private)
reserve_sequence :: proc(counter: ^u64) -> u64 {
	for {
		old := intrinsics.atomic_load(counter)
		if old == max(u64) {
			return 0
		}
		if _, ok := intrinsics.atomic_compare_exchange_strong(counter, old, old+1); ok {
			return old+1
		}
	}
}

encode_draw :: proc(
	d: ^Draw, painter: ^rp.Painter, dst: Target, view: rl.View, clear: gpu.Clear_Color, candidate: u32 = 0,
) -> (u64, rp.Error) {
	return encode_draw_media(d, painter, dst, view, clear, candidate, {})
}

encode_draw_media :: proc(
	d: ^Draw, painter: ^rp.Painter, dst: Target, view: rl.View, clear: gpu.Clear_Color, candidate: u32, media: rp.Media_Provider,
) -> (u64, rp.Error) {
	return encode_draw_panels(d, painter, dst, []Panel_View{{view = view}}, clear, candidate, media)
}

encode_draw_panels :: proc(
	d: ^Draw, painter: ^rp.Painter, dst: Target, panels: []Panel_View, clear: gpu.Clear_Color, candidate: u32, media: rp.Media_Provider,
	overlay: Overlay_Proc = nil, overlay_user: rawptr = nil, overlay_preflight: Overlay_Preflight_Proc = nil,
	frame_clip: Panel_Frame = {},
) -> (u64, rp.Error) {
	if d == nil || painter == nil {
		return 0, .Bad_Input
	}
	if d.sequence != 0 {
		return 0, .Busy
	}
	seq := reserve_sequence(&draw_counter)
	if seq == 0 {
		return 0, .Overflow
	}
	frame, err := encode_document_panels(painter, dst, panels, clear, media, overlay, overlay_user, overlay_preflight, frame_clip)
	if err != .None {
		return 0, err
	}
	d^ = {sequence = seq, candidate = candidate, painter = painter, frame = frame}
	return seq, .None
}

abandoned :: proc(d: ^Draw, seq: u64) -> rp.Error {
	if d == nil || seq == 0 || seq != d.sequence {
		return .Stale
	}
	if d.committed {
		return .Wrong_Phase
	}
	err := rp.abort(d.painter, d.frame)
	if err == .None {
		d^ = {}
	}
	return err
}

submitted :: proc(d: ^Draw, seq: u64) -> rp.Error {
	if d == nil || seq == 0 || seq != d.sequence {
		return .Stale
	}
	if d.committed {
		return .Wrong_Phase
	}
	token, err := rp.submit(d.painter, d.frame)
	if err == .None {
		d.token, d.committed = token, true
	}
	return err
}

// The caller must observe a terminal GPU barrier before invoking settle.
// A failed command releases the same pins and still propagates a Metal error.
settle :: proc(d: ^Draw, seq: u64, status: Terminal) -> rp.Error {
	if d == nil || seq == 0 || seq != d.sequence {
		return .Stale
	}
	if !d.committed {
		return .Wrong_Phase
	}
	if status != .Completed && status != .Failed {
		return .Bad_Input
	}
	if err := rp.complete(d.painter, d.token); err != .None {
		return err
	}
	d^ = {}
	return .Metal if status == .Failed else .None
}

// Sample only outside the draw callback, after Gekko decided on commit.
// The window can discard a candidate without incrementing submitted.
poll_window :: proc(d: ^Draw, seq: u64, snap: window.Gpu_Snapshot) -> rp.Error {
	if d == nil || seq == 0 || seq != d.sequence {
		return .Stale
	}
	candidate := d.candidate
	if candidate == 0 || snap.submitted > candidate || snap.finished > snap.submitted {
		return .Bad_Input
	}
	if snap.submitted < candidate {
		if d.committed || candidate-1 != snap.submitted || snap.finished != snap.submitted {
			return .Busy
		}
		return abandoned(d, seq)
	}
	if !d.committed {
		if err := submitted(d, seq); err != .None {
			return err
		}
	}
	if snap.finished != snap.submitted || u64(snap.completed)+u64(snap.failed) != u64(snap.finished) {
		return .Busy
	}
	return settle(d, seq, .Failed if snap.failed > 0 else .Completed)
}
