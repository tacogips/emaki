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
import native "emaki:document_host/native"
import host "emaki:document_host"
import dv "emaki:document_view"
import "emaki:heightmap"
import "emaki:lasso"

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
	check(host.configure(&h, {width = 400, height = 200, scale = 1}) == .None, "configure")
	old_ticket, old_err := host.sample(&h)
	new_ticket, new_err := host.sample(&h)
	check(old_err == .None && new_err == .None && !host.ticket_current(&h, old_ticket) && host.ticket_current(&h, new_ticket), "superseded ticket")
	stops := []host.Stop{{byte = 0, x = 0}, {byte = 19, x = 100}, {byte = 20, x = 0}, {byte = 25, x = 50}}
	rows := []host.Row{{y = 0, h = 20, start = 0, end = 19, stops = stops[:2]}, {y = 20, h = 20, start = 20, end = 25, stops = stops[2:]}}
	check(host.stage_rows(&h, old_ticket, rows) == .Obsolete, "stale rows rejected")
	check(host.stage_rows(&h, new_ticket, nil) == .Invalid_Data, "invalid rows rejected")
	check(host.stage_rows(&h, new_ticket, rows) == .None, "rows staged")
	updates := []heightmap.Text_Update{{line = 0, height = 20}, {line = 1, height = 20}}
	resample, measure_err := host.measure(&h, new_ticket, updates, false)
	check(measure_err == .None && resample && !host.ticket_current(&h, new_ticket), "measurement requires resample")
	next_ticket, next_err := host.sample(&h)
	check(next_err == .None, "resample")
	_, stale_err := host.measure(&h, new_ticket, updates, true)
	check(stale_err == .Obsolete, "stale measurement rejected")
	resample, measure_err = host.measure(&h, next_ticket, updates, true)
	check(measure_err == .None && !resample, "measure staged rows")
	at, hit_err := host.hit(&h, 100, 5)
	check(hit_err == .None && at == 19, "stable rows active")
	runs := []dv.Run{{from = 0, to = 19, box = lasso.Box{0, 0, 100, 20}}, {from = 20, to = 25, box = lasso.Box{0, 20, 50, 40}}}
	visible := []dv.Layout_Row{{line = 0, from = 0, to = 19, box = lasso.Box{0, 0, 100, 20}, runs = runs[:1]}, {line = 1, from = 20, to = 25, box = lasso.Box{0, 20, 50, 40}, runs = runs[1:]}}
	stamp, publish_err := host.publish(&h, next_ticket, {viewport = {0, 0, 400, 200}, rows = visible})
	frame, frame_ok := host.frame(&h, stamp)
	check(publish_err == .None && frame_ok && len(frame.targets) == 2, "published frame")
	block, block_ok := host.block_text(&h, stamp, 0)
	check(block_ok && block == "こんにちは😀", "published block text")
	_, stale_publish := host.publish(&h, new_ticket, {viewport = {0, 0, 400, 200}, rows = visible})
	check(stale_publish == .Obsolete, "stale publication rejected")
	check(host.invalidate(&h) == .None && !host.ticket_current(&h, next_ticket), "invalidate ticket")
	_, block_ok = host.block_text(&h, stamp, 0)
	check(!block_ok, "retired block text")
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

	// Native consumer surface (no renderer attached in this headless run):
	// init/resize/fit/destroy exercise the native package linkage.
	{
		surf: native.Surface
		check(native.surface_init(&surf, &h) == native.Error.None, "native surface init")
		check(native.surface_resize(&surf, 400, 200, 1) == native.Error.None, "native surface resize")
		native.surface_set_fit(&surf, true)
		_, stats_ok := native.surface_stats(&surf)
		check(stats_ok, "native stats callable")
		check(native.surface_destroy(&surf) == native.Error.None, "native surface destroy")
	}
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
