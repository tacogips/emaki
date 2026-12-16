#+build darwin
package main

// A host supplies its own playback session, renderer and command lifecycle.
// This package deliberately depends on neither the fixture generator nor gputest.
import "base:runtime"
import "core:fmt"
import "core:os"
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

// No stream should open before a renderer is ready.
probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	return {}, .Protocol
}

open :: proc(ctx: rawptr, path: string, info: mp.Info, slot: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	return {}, .Protocol
}

exercise :: proc() -> bool {
	s: mp.Session
	b: vs.Bridge
	r: gpu.Renderer
	if mp.session_init_manual(&s, {probe = probe, open = open}, {}, context.allocator) != .None {return false}
	ok := true
	// An unavailable device must roll back the binding so a retry is legal.
	for _ in 0 ..< 2 {
		if open_bridge(&b, &s, &r, context.allocator) != .Input {ok = false}
		result := draw(&b, nil, nil)
		if result.gpu != .Closed || vs.current(&b, result.receipt) {ok = false}
		for submitted in ([2]bool{false, true}) {
			st, publish := retire(&b, result.receipt, submitted)
			if st != .Closed || publish {ok = false}
		}
	}
	if vs.destroy(&b) != .Ok {ok = false}
	mp.dispose(&s)
	return mp.join_destroy(&s).kind == .OK && ok
}

main :: proc() {
	if !exercise() {os.exit(1)}
	fmt.println("PASS external consumer rollback and retry")
}
