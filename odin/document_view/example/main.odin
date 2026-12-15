package main

// External consumer of the public document_view API. It uses only exported
// procedures through the emaki collection:
//
//   odin run odin/document_view/example -collection:emaki=odin -vet
//
// Walk-through: submit Japanese text to a real stream, start a response and
// append by ID, bind the stream, refresh after growth, search, select, publish
// the layout consumer's rows and media, lasso them, then switch to a rich
// store and repeat with a media target. A tracking allocator proves the
// whole run leaves nothing behind.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import dv "emaki:document_view"
import "emaki:lasso"
import "emaki:rich"
import "emaki:stream"

failures := 0

check :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		failures += 1
		fmt.eprintfln("example: FAILED %s (line %d)", what, loc.line)
	}
}

live_for :: proc(v: ^dv.View, text_revision, serial: u64) -> dv.Live {
	sel, _ := dv.selection(v)
	top, _ := dv.scroll_top(v)
	return dv.Live {
		lifetime_id = 1,
		text_revision = text_revision,
		pass_serial = serial,
		generation = dv.generation(v),
		scroll_y = top,
		viewport = lasso.Box{0, 0, 400, 400},
		wrap = true,
		wrap_width = 400,
		selection = sel,
	}
}

// lasso_all drags a polygon around the whole surface and returns the event.
lasso_all :: proc(v: ^dv.View, live: dv.Live) -> lasso.Event {
	_, serr := dv.start(v, lasso.Point{-10, -10}, live)
	check(serr == .None, "start")
	check(dv.move(v, lasso.Point{500, -10}) == .None, "move 1")
	check(dv.move(v, lasso.Point{500, 500}) == .None, "move 2")
	ev, rerr := dv.release(v, lasso.Point{-10, 500}, live)
	check(rerr == .None, "release")
	return ev
}

run :: proc() {
	// 1. A real producer: dense IDs, append by ID, no deletion.
	st: stream.Stream
	stream.stream_init(&st)
	defer stream.stream_destroy(&st)
	_, ok, serr := stream.stream_submit_text(&st, "こんにちは\n世界")
	check(ok && serr == .None, "submit")
	sid, aerr := stream.stream_start_stream(&st)
	check(aerr == .None, "start response")

	v: dv.View
	check(dv.init(&v) == .None, "init")
	defer dv.destroy(&v)
	_, err := dv.set_source(&v, &st)
	check(err == .None, "bind stream")

	// 2. The producer grows; project once per dirty batch.
	applied, _ := stream.stream_append_by_id(&st, sid, "答え")
	check(applied, "append")
	check(dv.refresh_stream(&v, &st, 1) == .None, "refresh")
	body, _ := dv.text(&v)
	check(body == "こんにちは\n世界\n答え", "joined text")
	last, _ := dv.last_line(&v, sid)
	check(last == 2, "last line of the response")

	// 3. Search and directed selection.
	hits, _ := dv.search(&v, "世界")
	check(hits == 1, "one hit")
	check(dv.set_selection(&v, {anchor = 16, head = 22}) == .None, "select")
	picked, _ := dv.selected_text(&v)
	check(picked == "世界", "selected text")
	_, _, merr := dv.measure(&v, dv.generation(&v), nil, true)
	check(merr == .None, "measure")

	// 4. Publish the text surface's rows (bytes are absolute) and lasso them.
	live := live_for(&v, 1, 1)
	r0 := [1]dv.Run{{0, 15, {0, 0, 150, 20}, false}}
	r1 := [1]dv.Run{{16, 22, {0, 20, 60, 40}, false}}
	r2 := [1]dv.Run{{23, 29, {0, 40, 60, 60}, false}}
	rows := [3]dv.Layout_Row {
		{line = 0, from = 0, to = 15, box = {0, 0, 150, 20}, runs = r0[:]},
		{line = 1, from = 16, to = 22, box = {0, 20, 60, 40}, runs = r1[:]},
		{line = 2, from = 23, to = 29, box = {0, 40, 60, 60}, runs = r2[:]},
	}
	rev, perr := dv.publish(&v, live, dv.Pass{live = live, rows = rows[:]})
	check(perr == .None && rev == 1, "publish")
	ev := lasso_all(&v, live)
	check(ev.kind == .Emitted, "emitted")
	check(strings.contains(ev.selection.text, "世界"), "copied 世界")
	check(strings.contains(ev.selection.text, "答え"), "copied 答え")
	lasso.selection_destroy(&ev.selection)

	// 5. Switch to a live rich store with a media target.
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	_, _ = rich.add_span(&store, rich.Rich_Span{from = 0, to = 6, bold = {true, true}}, 11)
	_, err = dv.set_source(&v, dv.Rich_Source{text = "強調 text", store = &store})
	check(err == .None, "bind rich")
	marks, _ := dv.mark_count(&v, .Rich)
	check(marks == 1, "one rich mark")
	live2 := live_for(&v, 2, 2)
	runs := [1]dv.Run{{0, 11, {0, 0, 100, 20}, false}}
	prow := [1]dv.Layout_Row{{line = 0, from = 0, to = 11, box = {0, 0, 100, 20}, runs = runs[:]}}
	media := [1]dv.Media{{id = 5, box = {10, 30, 90, 80}}}
	_, perr = dv.publish(&v, live2, dv.Pass{live = live2, rows = prow[:], media = media[:]})
	check(perr == .None, "publish rich")
	ev = lasso_all(&v, live2)
	check(ev.kind == .Emitted, "rich emitted")
	check(len(ev.selection.media) == 1 && ev.selection.media[0] == 5, "media copied")
	check(strings.contains(ev.selection.text, "強調"), "rich text copied")
	lasso.selection_destroy(&ev.selection)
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
