#+build darwin
package main

// A host supplies its own playback session, renderer and command lifecycle.
// This package deliberately depends on neither the fixture generator nor gputest.
import "base:runtime"
import mp "../../media_playback"
import vs ".."
import gpu "../../../vendor/gekko/gpu"
import pb "../../../vendor/gekko/pixel_buffer"

open_bridge :: proc(b: ^vs.Bridge, s: ^mp.Session, renderer: ^gpu.Renderer, allocator: runtime.Allocator) -> pb.Status {
	return vs.init(b, s, renderer, 2, allocator)
}

draw :: proc(b: ^vs.Bridge, command: ^gpu.Command, target: ^gpu.Target) -> vs.Result {
	return vs.encode(b, command, target)
}

// The host calls discarded only after its command has been discarded, or
// polls after submission until the receipt can be retired.
retire :: proc(b: ^vs.Bridge, receipt: vs.Receipt, submitted: bool) -> (status: pb.Status, publish: bool) {
	if !submitted {return vs.discarded(b, receipt), false}
	return vs.poll(b, receipt)
}

main :: proc() {}
