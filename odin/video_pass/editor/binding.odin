#+build darwin
package video_pass_editor

import gpu "../../../vendor/gekko/gpu"
import pb "../../../vendor/gekko/pixel_buffer"
import vp "../"
import re "../../rich_editor"
import rp "../../rich_paint"

@(private)
prepare :: proc(panel: rawptr, painter: ^rp.Painter, frame: rp.Frame_Handle, layout: u64) -> (rp.Panel_Handle, rp.Error) {
	p := (^re.Panel)(panel)
	if p == nil || p.busy != 0 {return {}, .Busy}
	before := re.state(p)
	if !before.current || before.generation != layout {return {}, .Stale}
	handle, err := re.prepare(p, painter, frame, rp.routing_provider())
	if err != .None {return {}, .Callback}
	after := re.state(p)
	if !after.current || after.generation != layout || p.busy != 0 {return {}, .Stale}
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
	return s.current && s.generation == layout && layout == damage
}

binding :: proc(p: ^re.Panel, host, generation: u64, hooks: vp.Hooks) -> vp.Authority {
	return {host, generation, generation, p, hooks.user, current, hooks.resolve}
}

// The parent supplies the generation used to confirm all media placements.
// The core checks the main thread before prepare touches the editor.
encode :: proc(c: ^vp.Composer, p: ^re.Panel, cmd: ^gpu.Command, pass: ^gpu.Pass, logical: [2]f64,
               options: pb.Pass_Options, generation: u64, hooks: vp.Hooks) -> vp.Report {
	return vp.encode_frame(c, p, cmd, pass, logical, options, generation, generation, prepare, leave, hooks)
}
