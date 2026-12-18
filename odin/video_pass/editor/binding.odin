#+build darwin
package video_pass_editor

import gpu "../../../vendor/gekko/gpu"
import pb "../../../vendor/gekko/pixel_buffer"
import vp "../"
import re "../../rich_editor"
import rp "../../rich_paint"

// layout is the confirmed geometry generation; damage is the panel
// generation this frame covers. They are distinct: a damage-only Show
// advance (followed by a layout rebuild at the new generation in the
// current panel, or preserved built geometry after the host merge)
// reuses confirmed placements stamped with the older layout while
// validating freshness and publication against damage alone.
@(private)
prepare :: proc(panel: rawptr, painter: ^rp.Painter, frame: rp.Frame_Handle, layout, damage: u64) -> (rp.Panel_Handle, rp.Error) {
	p := (^re.Panel)(panel)
	if p == nil || p.busy != 0 {return {}, .Busy}
	if layout == 0 || layout > damage {return {}, .Stale}
	before := re.state(p)
	if !before.current || before.generation != damage {return {}, .Stale}
	handle, err := re.prepare(p, painter, frame, rp.routing_provider())
	if err != .None {
		switch err {
		case .Busy: return {}, .Busy
		case .Allocation: return {}, .Out_Of_Memory
		case .Overflow: return {}, .Overflow
		case .GPU: return {}, .Metal
		case .Stale: return {}, .Stale
		case .Closed: return {}, .Not_Ready
		case .Invalid: return {}, .Bad_Input
		case .None: return {}, .Callback
		case .Clipboard, .Command, .Layout, .Native, .Paint:
			return {}, .Callback
		}
		return {}, .Callback
	}
	after := re.state(p)
	if !after.current || after.generation != damage || p.busy != 0 {return {}, .Stale}
	p.busy += 1
	return handle, .None
}

@(private)
leave :: proc(panel: rawptr) {
	p := (^re.Panel)(panel)
	p.busy -= 1
}

@(private)
current :: proc(user: rawptr, panel: rawptr, host, layout, damage: u64) -> bool {
	p := (^re.Panel)(panel)
	s := re.state(p)
	// Freshness is damage against the live panel generation; layout only
	// bounds the confirmed geometry (layout <= damage). Never compare
	// damage to the geometry version.
	return s.current && s.generation == damage && layout != 0 && layout <= damage
}

binding :: proc(p: ^re.Panel, host, layout, damage: u64, hooks: vp.Hooks) -> vp.Authority {
	return {host, layout, damage, p, hooks.user, current, hooks.resolve}
}

// The parent supplies layout (generation at which media placements were
// confirmed) and damage (generation this frame covers) separately; a
// damage-only advance reuses the confirmed layout. The core checks the
// main thread before prepare touches the editor.
encode :: proc(c: ^vp.Composer, p: ^re.Panel, cmd: ^gpu.Command, pass: ^gpu.Pass, logical: [2]f64,
               options: pb.Pass_Options, layout, damage: u64, hooks: vp.Hooks) -> vp.Report {
	return vp.encode_frame(c, p, cmd, pass, logical, options, layout, damage, prepare, leave, hooks)
}
