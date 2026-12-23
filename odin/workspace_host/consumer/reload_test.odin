#+test
#+build darwin
package main

// Live replacement of the workspace Document pane through reload_document, on
// offscreen frames with real key input.

import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import doc_host "emaki:document_host"
import native_doc "emaki:document_host/native"
import dv "emaki:document_view"
import "emaki:rich"
import rp "emaki:rich_paint"
import "emaki:stream"
import host "emaki:workspace_host"
import sw "emaki:strip_window"
import gt "../../../vendor/gekko/gputest"

RELOAD_PANE :: 1
RELOAD_RIGHT :: 124
RELOAD_FEED :: [2]string{"intro", "x needle 日😀y"}
RELOAD_GROWN :: [2]string{"intro needle grown", "x needle 日😀y"}

// One Stream update whose producer is destroyed before this returns.
reload_feed :: proc(t: ^testing.T, s: ^Stage, version: u64, entries: []string) -> (native_doc.Replace_Outcome, u64) {
	feed: stream.Stream
	stream.stream_init(&feed)
	defer stream.stream_destroy(&feed)
	for content in entries {
		_, ok, err := stream.stream_submit_text(&feed, content)
		testing.expect(t, ok && err == .None)
	}
	return host.reload_document(&s.ws, s.ws.dec_keys[RELOAD_PANE], {version = version, typed = &feed})
}

reload_commit :: proc(t: ^testing.T, s: ^Stage, version: u64, entries: []string, loc := #caller_location) {
	outcome, committed := reload_feed(t, s, version, entries)
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Committed, loc = loc)
	testing.expect_value(t, committed, version, loc = loc)
}

reload_expect :: proc(t: ^testing.T, b: ^host.Pane_Box, anchor, head: uint, hits: []uint, width: uint, loc := #caller_location) {
	sel, _ := doc_host.selection_bytes(&b.doc_host)
	testing.expect(t, sel.anchor == anchor && sel.head == head, "selection", loc = loc)
	count, _ := doc_host.mark_count(&b.doc_host, .Search)
	if !testing.expect_value(t, count, uint(len(hits)), loc = loc) {return}
	for from, i in hits {
		mark, ok := doc_host.mark_at(&b.doc_host, .Search, uint(i))
		testing.expect(t, ok && mark.from == from && mark.to == from + width, "search mark", loc = loc)
	}
}

// Selects 14 characters from byte 2, across both entries, with the arrow keys.
reload_select :: proc(t: ^testing.T, s: ^Stage) {
	for i in 0 ..< 16 {
		s.now += 100
		ev := sw.Key_In{code = RELOAD_RIGHT}
		if i >= 2 {ev.mods = {.Shift}}
		testing.expect(t, sw.host_key(&s.app.host, ev, s.now))
	}
}

reload_stage :: proc(t: ^testing.T) -> (s: ^Stage, ok: bool) {
	specs, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	return stage_open(t, specs[:], 1)
}

@(test)
reload_keeps_selection_and_search_of_surviving_entries :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := reload_stage(t)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, RELOAD_PANE)
	base, grown := RELOAD_FEED, RELOAD_GROWN

	reload_commit(t, s, 1, base[:])
	stage_refresh(t, s)
	_, result := doc_host.search(&b.doc_host, "needle")
	testing.expect_value(t, result.err, doc_host.Error.None)
	reload_select(t, s)
	reload_expect(t, b, 2, 18, {8}, 6)
	before := stage_frame(t, s)
	defer delete(before)

	// An identical snapshot paints the same selection and marks.
	reload_commit(t, s, 2, base[:])
	reload_expect(t, b, 2, 18, {8}, 6)
	same := stage_frame(t, s)
	defer delete(same)
	testing.expect(t, string(before) == string(same), "the retained frame changed")

	// The second entry moves. State is resolved before any draw.
	reload_commit(t, s, 3, grown[:])
	reload_expect(t, b, 2, 31, {6, 21}, 6)
	picked, _ := doc_host.selected_text(&b.doc_host)
	testing.expect_value(t, picked, "tro needle grown\nx needle 日")
	span, span_err := doc_host.selection16(&b.doc_host)
	testing.expect(t, span_err == .None && span.location == 2 && span.length == 27)
	moved := stage_frame(t, s)
	defer delete(moved)
	testing.expect(t, string(before) != string(moved), "the moved entry was not painted")

	// The head entry disappears. Its return does not revive the selection.
	reload_commit(t, s, 4, {"intro needle"})
	stage_refresh(t, s)
	reload_expect(t, b, 0, 0, {6}, 6)
	reload_commit(t, s, 5, base[:])
	stage_refresh(t, s)
	reload_expect(t, b, 0, 0, {8}, 6)

	// The query outlives an empty feed.
	reload_commit(t, s, 6, {})
	stage_refresh(t, s)
	reload_expect(t, b, 0, 0, {}, 6)
	reload_commit(t, s, 7, base[:])
	stage_refresh(t, s)
	reload_expect(t, b, 0, 0, {8}, 6)
}

// Rejects the one allocation of the armed size, which is the staged copy of the
// search query.
Reload_Trip :: struct {
	backing: runtime.Allocator,
	size:    int,
	hits:    int,
}

reload_trip :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	trip := (^Reload_Trip)(data)
	if (mode == .Alloc || mode == .Alloc_Non_Zeroed) && size == trip.size && alignment == 1 {
		trip.hits += 1
		return nil, .Out_Of_Memory
	}
	return trip.backing.procedure(trip.backing.data, mode, size, alignment, old, old_size, loc)
}

RELOAD_QUERY :: "needle needle needle needle needle ne" // 37 bytes
RELOAD_LONG :: [2]string{"intro", "x needle needle needle needle needle needle y"}

@(test)
reload_refusals_leave_the_pane_and_version_untouched :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := reload_stage(t)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, RELOAD_PANE)
	key := s.ws.dec_keys[RELOAD_PANE]
	long := RELOAD_LONG

	reload_commit(t, s, 1, long[:])
	stage_refresh(t, s)
	_, result := doc_host.search(&b.doc_host, RELOAD_QUERY)
	testing.expect_value(t, result.err, doc_host.Error.None)
	reload_select(t, s)
	before := stage_frame(t, s)
	defer delete(before)
	shown := b.shown

	unchanged :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box, shown: rawptr, before: []u8, loc := #caller_location) {
		testing.expect(t, rawptr(b.shown) == shown && b.doc_reload.version == 1, "presentation replaced", loc = loc)
		reload_expect(t, b, 2, 16, {8}, 37, loc = loc)
		now := stage_frame(t, s)
		defer delete(now)
		testing.expect(t, string(before) == string(now), "frame changed", loc = loc)
	}

	Refused :: struct {
		update: native_doc.Viewer_Update,
		want:   native_doc.Replace_Outcome,
	}
	refused := [?]Refused{
		{{version = 1, source = {text = "again"}}, .Duplicate},
		{{version = 0, source = {text = "older"}}, .Stale},
		{{version = 2, source = {text = "\xff"}}, .Invalid_Source},
		{{version = 2, source = {text = "media"}, provider = rp.routing_provider()}, .Unsupported},
	}
	for c in refused {
		outcome, version := host.reload_document(&s.ws, key, c.update)
		testing.expect_value(t, outcome, c.want)
		testing.expect_value(t, version, u64(1))
		unchanged(t, s, b, shown, before)
	}

	next := native_doc.Viewer_Update{version = 2, source = {text = "replacement"}}
	outcome, _ := host.reload_document(nil, key, next)
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Bad_Control)
	outcome, _ = host.reload_document(&s.ws, s.ws.dec_keys[0], next)
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Bad_Control)

	// A drawn frame that has not completed still reads the presentation.
	held := -1
	sw.host_damage(&s.app.host)
	s.now += 100
	s.seq += 1
	_, captured := capture(&s.ws, &s.f, s.m, s.seq, s.now, hold = &held)
	if testing.expect(t, captured && held >= 0) {
		outcome, _ = host.reload_document(&s.ws, key, next)
		testing.expect_value(t, outcome, native_doc.Replace_Outcome.Busy)
		testing.expect(t, sw.host_complete(&s.app.host, held, s.app.host.slots[held].inc, true) == .Done)
	}
	unchanged(t, s, b, shown, before)

	// An allocation failure after the staged bind discards the staged pair.
	trip := Reload_Trip{backing = b.allocator, size = len(RELOAD_QUERY)}
	b.allocator = {reload_trip, &trip}
	outcome, _ = reload_feed(t, s, 2, long[:])
	b.allocator = trip.backing
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Out_Of_Memory)
	testing.expect_value(t, trip.hits, 1)
	unchanged(t, s, b, shown, before)

	// The refused version was not consumed.
	reload_commit(t, s, 2, long[:])
	reload_expect(t, b, 2, 16, {8}, 37)
}

RELOAD_ROWS :: 100

// A feed of count short entries. Only the first one grows, by head lines.
reload_rows :: proc(count, head: int) -> []string {
	rows := make([]string, count, context.temp_allocator)
	for &row, i in rows {row = fmt.tprintf("row %d", i)}
	rows[0] = strings.concatenate({"row 0", strings.repeat("\nmore", head, context.temp_allocator)}, context.temp_allocator)
	return rows
}

// The entry line at the top of the viewport and the distance below its start.
reload_top :: proc(t: ^testing.T, b: ^host.Pane_Box) -> (id: u64, rel: uint, below: f32) {
	top, _ := doc_host.scroll_top(&b.doc_host)
	count, _ := doc_host.line_count(&b.doc_host)
	found: uint
	for i in 0 ..< count {
		l, ok := doc_host.line(&b.doc_host, i)
		if !ok || l.top > top {break}
		found, below = i, top - l.top
	}
	entry, at, ok := doc_host.entry_at_line(&b.doc_host, found)
	testing.expect(t, ok, "no entry at the top")
	return entry, at, below
}

reload_expect_top :: proc(t: ^testing.T, b: ^host.Pane_Box, id: u64, rel: uint, below: f32, loc := #caller_location) {
	got_id, got_rel, got_below := reload_top(t, b)
	testing.expect(t, got_id == id && got_rel == rel, "another line is at the top", loc = loc)
	testing.expect(t, abs(got_below - below) < 0.5, "the offset within the line moved", loc = loc)
}

reload_at_bottom :: proc(b: ^host.Pane_Box) -> bool {
	top, _ := doc_host.scroll_top(&b.doc_host)
	total, _ := doc_host.total_height(&b.doc_host)
	view, _ := doc_host.viewport_height(&b.doc_host)
	return top > 0 && abs(top - (total - view)) < 0.5
}

reload_resize :: proc(s: ^Stage, height: int) {
	s.m.height, s.m.pixel_h = f64(height), height * int(s.m.scale)
	s.m.revision += 1
	s.now += 100
	sw.host_resize(&s.app.host, sw.metrics_in(s.m), s.now)
}

reload_wheel :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box, dy: f64) {
	s.now += 100
	at := [2]f64{b.body.x + b.body.w / 2, b.body.y + b.body.h / 2}
	testing.expect(t, sw.host_wheel(&s.app.host, {pos = at, dy = dy, precise = true}, s.now))
}

@(test)
reload_keeps_the_top_entry_and_the_bottom_across_resize :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, ok := reload_stage(t)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, RELOAD_PANE)

	reload_commit(t, s, 1, reload_rows(RELOAD_ROWS, 0))
	stage_refresh(t, s)
	line, lok := doc_host.line(&b.doc_host, 40)
	if !testing.expect(t, lok) {return}
	testing.expect_value(t, doc_host.scroll_to(&b.doc_host, line.top + 3), doc_host.Error.None)
	stage_refresh(t, s)
	testing.expect(t, !b.doc_reload.pending)
	id, rel, below := reload_top(t, b)

	// An earlier entry grows twice before any draw, then the window shrinks.
	reload_commit(t, s, 2, reload_rows(RELOAD_ROWS, 3))
	reload_expect_top(t, b, id, rel, below)
	reload_commit(t, s, 3, reload_rows(RELOAD_ROWS, 7))
	reload_expect_top(t, b, id, rel, below)
	testing.expect(t, b.doc_reload.pending)
	reload_resize(s, STAGE_HEIGHT - 120)
	stage_refresh(t, s)
	reload_expect_top(t, b, id, rel, below)
	testing.expect(t, !b.doc_reload.pending, "the drawn correction was kept")

	// An explicit scroll cancels a correction that was never drawn.
	reload_commit(t, s, 4, reload_rows(RELOAD_ROWS, 2))
	before, _ := doc_host.scroll_top(&b.doc_host)
	reload_wheel(t, s, b, -40)
	scrolled, _ := doc_host.scroll_top(&b.doc_host)
	testing.expect(t, !b.doc_reload.pending && scrolled > before)
	stage_refresh(t, s)
	drawn, _ := doc_host.scroll_top(&b.doc_host)
	testing.expect_value(t, drawn, scrolled)

	// The bottom stays pinned as the feed grows and the window resizes.
	reload_wheel(t, s, b, -100000)
	stage_refresh(t, s)
	testing.expect(t, reload_at_bottom(b))
	reload_commit(t, s, 5, reload_rows(RELOAD_ROWS + 10, 2))
	testing.expect(t, reload_at_bottom(b))
	reload_commit(t, s, 6, reload_rows(RELOAD_ROWS + 20, 2))
	reload_resize(s, STAGE_HEIGHT)
	stage_refresh(t, s)
	testing.expect(t, reload_at_bottom(b))
	testing.expect(t, !b.doc_reload.pending)
}

// Calls reload_document again from the first allocation of an outer reload.
Reload_Reentry :: struct {
	backing: runtime.Allocator,
	ws:      ^host.Workspace,
	key:     u64,
	calls:   int,
	outcome: native_doc.Replace_Outcome,
}

reload_reenter :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	r := (^Reload_Reentry)(data)
	if mode == .Alloc && r.calls == 0 {
		r.calls = 1
		r.outcome, _ = host.reload_document(r.ws, r.key, {version = 9, source = {text = "nested"}})
	}
	return r.backing.procedure(r.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
reload_refuses_bad_updates_and_busy_callers :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	// The committed presentation keeps this allocator until the stage closes.
	reentry: Reload_Reentry
	s, ok := reload_stage(t)
	if !ok {return}
	defer stage_close(t, s)
	b := stage_focus(t, s, RELOAD_PANE)
	key := s.ws.dec_keys[RELOAD_PANE]
	base := RELOAD_FEED

	reload_commit(t, s, 1, base[:])
	stage_refresh(t, s)
	shown := b.shown
	next := native_doc.Viewer_Update{version = 2, source = {text = "replacement"}}

	feed: stream.Stream
	stream.stream_init(&feed)
	defer stream.stream_destroy(&feed)
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	body := "intro\n\uFFFC\ntail\n"
	items := []rich.Rich_Element{{id = 7, pos = 6, display = .Block, media = rich.Image{src = "i"}, metrics = {width = 40, height = 20}}}
	_ = rich.store_restore(&store, body, nil, nil, items)
	if !testing.expect(t, store.ready && len(rich.elements(&store)) == 1) {return}
	previews := [1]doc_host.Preview{}

	Refused :: struct {
		update: native_doc.Viewer_Update,
		want:   native_doc.Replace_Outcome,
	}
	refused := [?]Refused{
		{{version = 2, typed = (^stream.Stream)(nil)}, .Invalid_Source},
		{{version = 2, source = {text = "both"}, typed = &feed}, .Invalid_Source},
		{{version = 2, source = {text = "media"}, previews = previews[:]}, .Missing_Provider},
		{{version = 2, typed = dv.Rich_Source{text = body, store = &store}}, .Unsupported},
	}
	for c in refused {
		outcome, version := host.reload_document(&s.ws, key, c.update)
		testing.expect_value(t, outcome, c.want)
		testing.expect_value(t, version, u64(1))
		testing.expect(t, b.shown == shown)
	}

	// Inside a frame scope, as a draw callback would be.
	{
		target := sw.target_of(sw.metrics_in(s.m))
		color: gt.Color
		if !testing.expect(t, gt.make_color(&s.f, &color, target.pixels, .Private) == .Ok) {return}
		defer gt.release_color(&color)
		k: gt.Command
		if !testing.expect(t, gt.begin(&s.f, &k, &color, target.pixels) == .Ok) {return}
		defer gt.discard(&k)
		pass, status := gt.pass(&k, .Clear)
		if !testing.expect(t, status == .Ok && host.workspace_metrics(&s.ws, s.m)) {return}
		s.seq += 1
		if !testing.expect(t, host.frame_begin(&s.ws, gt.handle(&k), pass, s.app.renderer, &s.app.tp, target, s.m, -1, s.seq)) {return}
		outcome, _ := host.reload_document(&s.ws, key, next)
		host.frame_end(&s.ws)
		testing.expect_value(t, outcome, native_doc.Replace_Outcome.Blocked)
	}

	// A held pointer selection blocks until the release.
	at := [2]f64{b.body.x + 20, b.body.y + 8}
	lasso_pointer_at(s, .Down, at, 1)
	testing.expect(t, b.doc_drag)
	outcome, version := host.reload_document(&s.ws, key, next)
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Blocked)
	testing.expect(t, version == 1 && b.shown == shown)
	lasso_pointer_at(s, .Up, at, 1)

	// A nested call is refused while the outer one commits.
	reentry = {backing = b.allocator, ws = &s.ws, key = key}
	b.allocator = {reload_reenter, &reentry}
	outcome, version = host.reload_document(&s.ws, key, next)
	b.allocator = reentry.backing
	testing.expect_value(t, reentry.calls, 1)
	testing.expect_value(t, reentry.outcome, native_doc.Replace_Outcome.Nested)
	testing.expect_value(t, outcome, native_doc.Replace_Outcome.Committed)
	testing.expect_value(t, version, u64(2))
	stage_refresh(t, s)
}
