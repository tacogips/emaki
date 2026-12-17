package main

// External consumer of the public document_host API through the emaki collection:
//
//   odin run odin/document_host/example -collection:emaki=odin -vet
//
// It binds Japanese text, selects by UTF-16 range, copies into a recording sink (never the
// system clipboard), proves edit attempts are inert, drives read-only Vim and replaces the
// source. A tracking allocator proves the run leaves nothing behind.

import "core:fmt"
import "core:mem"
import "core:os"
import host "emaki:document_host"
import dv "emaki:document_view"

failures := 0

check :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		failures += 1
		fmt.eprintfln("example: FAILED %s (line %d)", what, loc.line)
	}
}

Sink :: struct {
	copies: int,
	last:   [128]u8,
	n:      int,
}

write :: proc(user: rawptr, text: string) -> bool {
	s := (^Sink)(user)
	s.copies += 1
	s.n = copy(s.last[:], text)
	return true
}

run :: proc() {
	sink: Sink
	h: host.Host
	check(host.host_init(&h, host.Config{sink = {&sink, write}}) == .None, "init")
	defer host.host_destroy(&h)

	check(host.bind(&h, dv.Text_Source{text = "こんにちは😀\nWorld"}).err == .None, "bind")
	check(host.dispatch(&h, host.Focus(true)).err == .None, "focus")

	n, _ := host.length16(&h)
	check(n == 5 + 2 + 1 + 5, "UTF-16 length")
	check(host.set_selection16(&h, {2, 3}, false).selection_changed, "platform selection")
	picked, _ := host.selected_text(&h)
	check(picked == "にちは", "selected text")
	check(host.dispatch(&h, host.Key_Input{rune = 'c', cmd = true}).copied, "copy")
	check(sink.copies == 1 && string(sink.last[:sink.n]) == "にちは", "recorded payload")

	body, _ := host.text(&h)
	for kind in host.Edit_Kind {
		check(host.dispatch(&h, kind).err == .Read_Only, "edit denied")
	}
	check(host.dispatch(&h, host.Key_Input{rune = 'd'}).err == .Read_Only, "operator denied")
	after, _ := host.text(&h)
	check(after == body && sink.copies == 1, "document and clipboard untouched")

	host.dispatch(&h, host.Key_Input{special = .Escape})
	host.dispatch(&h, host.Key_Input{rune = 'G'})
	snap, _ := host.snapshot(&h)
	check(snap.selection.head == uint(len(body)), "G reaches the end")

	epoch := snap.source_epoch
	check(host.bind(&h, dv.Text_Source{text = "second"}).err == .None, "replace")
	snap, _ = host.snapshot(&h)
	check(snap.source_epoch == epoch + 1, "epoch advanced")
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	run()
	leaks := len(track.allocation_map)
	bad := len(track.bad_free_array)
	mem.tracking_allocator_destroy(&track)
	if failures == 0 {
		fmt.println("example: ok")
	}
	fmt.printfln("example: leaks=%d bad_frees=%d", leaks, bad)
	if failures != 0 || leaks != 0 || bad != 0 {
		os.exit(1)
	}
}
