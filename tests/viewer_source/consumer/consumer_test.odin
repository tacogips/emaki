#+build darwin
#+test
package viewer_source_consumer

// An external consumer of both viewer entries and the policy, compiled through the
// emaki collection exactly as another package would. It checks that the public
// surface stays usable and that run_viewer keeps its exact signature. The policy
// calls mirror the vectors asserted in odin/viewer_source and ViewerSource.lean.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"
import dh "emaki:document_host"
import native "emaki:document_host/native"
import dv "emaki:document_view"
import "emaki:rich"
import rp "emaki:rich_paint"
import "emaki:stream"
import vs "emaki:viewer_source"
import gpu "../../../vendor/gekko/gpu"
import win "../../../vendor/gekko/window"

// The existing entry keeps its signature, defaults and result.
legacy: proc(dv.Text_Source, win.Config, dh.Copy_Sink, native.Lasso_Sink, bool, []dh.Preview, rp.Media_Provider, native.Unattended_Driver) -> native.Viewer_Result = native.run_viewer

refreshable: proc(^native.Viewer_Source, native.Viewer_Update, win.Config, dh.Copy_Sink, native.Lasso_Sink, bool, native.Unattended_Driver, runtime.Allocator) -> native.Viewer_Result = native.run_viewer_refreshable

@(test)
public_entries_are_linked :: proc(t: ^testing.T) {
	testing.expect(t, legacy != nil && refreshable != nil)
	// Misuse is refused before any native work.
	r := native.run_viewer_refreshable(nil, {}, {})
	testing.expect(t, !r.ok && r.safe && r.window.failure == .Bad_Config)
	out, version := native.replace_source(nil, {})
	testing.expect_value(t, out, native.Replace_Outcome.Bad_Control)
	testing.expect_value(t, version, u64(0))
	unbound: native.Viewer_Source
	out, _ = native.replace_source(&unbound, {})
	testing.expect_value(t, out, native.Replace_Outcome.Bad_Control)
}

@(test)
policy_is_reachable_without_platform_state :: proc(t: ^testing.T) {
	s, fx, _ := vs.step(vs.start(1), .Attach)
	testing.expect_value(t, fx, vs.Effect.None)
	s, fx, _ = vs.step(s, .Begin, {version = 3, metrics_ok = true})
	testing.expect_value(t, fx, vs.Effect.Proceed)
	s, fx, _ = vs.step(s, .Commit, {version = 3, anchor = {line = 2, offset = 7}})
	testing.expect_value(t, fx, vs.Effect.Request_Display)
	testing.expect_value(t, s.anchor, vs.Anchor{line = 2, offset = 7})
}

// ---- typed replacement through the public entry --------------------------------
// The run is hidden and unattended. Every expected string comes from the fixtures
// below. Rows are read by selecting the visible row and copying it to a local sink.

TYPED_TURNS :: 4000
TYPED_SCROLL_UP :: i32(300) // the chain starts at the bottom, so move up into entry two
TYPED_BOTTOM_SCROLL :: i32(-10_000_000)
TYPED_MARKER_ID :: u64(7)
TYPED_MARKER_WIDTH :: 40
TYPED_MARKER_HEIGHT :: 20
TYPED_RICH :: "intro\n￼\ntail rich\n"
TYPED_MARKER_AT :: uint(6)

Typed_Probe :: struct {
	ctl:                              ^native.Viewer_Source,
	alloc:                            runtime.Allocator,
	mark:                             u32,
	turns, phase:                     int,
	last, kept:                       string, // owned clones
	bottom_row:                       string, // top row before the scroll up, owned clone
	scrolled_up:                      bool,
	stopped, exhausted:               bool,
	draws, draws_at_refusal:          int,
	marker_sized:                     bool,
	queue_from_draw:                  bool,
	queued:                           native.Replace_Outcome,
	// Every flag starts false, so a skipped phase fails the test.
	startup_read, refused_kept:       bool,
	chain_committed, chain_read:      bool,
	entry_grown, entry_returned:      bool,
	selection_followed:               bool,
	selection_dropped:                bool,
	resized, resize_kept:             bool,
	retry_committed, selection_reset: bool,
	bottom_kept, text_again:          bool,
}

typed_copy :: proc(user: rawptr, text: string) -> bool {
	p := (^Typed_Probe)(user)
	delete(p.last, p.alloc)
	p.last = strings.clone(text, p.alloc)
	return true
}

typed_draw :: proc(user: rawptr, enc: ^gpu.Encoder, media: ^rp.Media_Draw) -> bool {
	p := (^Typed_Probe)(user)
	p.draws += 1
	p.marker_sized = media.id == TYPED_MARKER_ID && media.slot.width == TYPED_MARKER_WIDTH && media.slot.height == TYPED_MARKER_HEIGHT
	if p.queue_from_draw {
		// A producer inside drawing work is refused and queues its own retry.
		p.queue_from_draw = false
		p.queued, _ = native.replace_source(p.ctl, {version = 9, source = {text = "from draw", language = .Markdown}})
	}
	return true
}

typed_mouse :: proc(v: ^NS.Object, num: NS.Integer, kind: AK.EventType, x, y: f64) {
	ev := AK.Event.mouseEventWithType(kind, {x, y}, {}, 0, num, nil, 0, 1, 1)
	#partial switch kind {
	case .LeftMouseDown: intrinsics.objc_send(nil, v, "mouseDown:", ev)
	case .LeftMouseUp: intrinsics.objc_send(nil, v, "mouseUp:", ev)
	case: intrinsics.objc_send(nil, v, "mouseDragged:", ev)
	}
}

// Copies the current selection without changing it. Empty when nothing is selected.
typed_selected :: proc(p: ^Typed_Probe, view: ^NS.Object) -> string {
	delete(p.last, p.alloc)
	p.last = ""
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	return p.last
}

// Selects the visible row at height y and returns its copied text.
typed_row :: proc(p: ^Typed_Probe, view: ^NS.Object, num: NS.Integer, y: f64) -> string {
	delete(p.last, p.alloc)
	p.last = ""
	right := f64((^AK.View)(view)->bounds().size.width) - 1
	typed_mouse(view, num, .LeftMouseDown, 1, y)
	typed_mouse(view, num, .LeftMouseDragged, right, y)
	typed_mouse(view, num, .LeftMouseUp, right, y)
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	return p.last
}

typed_top_row :: proc(p: ^Typed_Probe, view: ^NS.Object, num: NS.Integer) -> string {
	return typed_row(p, view, num, f64((^AK.View)(view)->bounds().size.height) - 10)
}

// The client text starts with want, which must be ASCII.
typed_starts :: proc(view: ^NS.Object, want: string) -> bool {
	sub := intrinsics.objc_send(^NS.Object, view, "attributedSubstringForProposedRange:actualRange:",
		NS._NSRange{0, NS.UInteger(len(want))}, (^NS._NSRange)(nil))
	if sub == nil {return false}
	str := intrinsics.objc_send(^NS.Object, sub, "string")
	chars := intrinsics.objc_send(cstring, str, "UTF8String")
	return chars != nil && string(chars) == want
}

typed_lines :: proc(prefix: string, count: int, tail := "word") -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for i in 0 ..< count {
		if i > 0 {strings.write_byte(&b, '\n')}
		fmt.sbprintf(&b, "%s%02d %s", prefix, i, tail)
	}
	return strings.to_string(b)
}

// Entry ids depend only on submission order, so a rebuilt stream keeps identity.
// The stream is destroyed after the call, which is all the borrow allows.
typed_stream :: proc(p: ^Typed_Probe, version: u64, first, second: string) -> bool {
	s: stream.Stream
	stream.stream_init(&s)
	defer stream.stream_destroy(&s)
	_, ok, err := stream.stream_submit_text(&s, first)
	if !ok || err != .None {return false}
	if second != "" {
		_, ok, err = stream.stream_submit_text(&s, second)
		if !ok || err != .None {return false}
	}
	out, committed := native.replace_source(p.ctl, {version = version, typed = &s})
	return out == .Committed && committed == version
}

// The caller destroys the store once the call that borrows the update returns.
typed_rich_update :: proc(p: ^Typed_Probe, version: u64, store: ^rich.Rich_Store, body: string) -> native.Viewer_Update {
	rich.store_init(store)
	items := []rich.Rich_Element{{id = TYPED_MARKER_ID, pos = TYPED_MARKER_AT, display = .Block, media = rich.Image{src = "i"},
		metrics = {width = TYPED_MARKER_WIDTH, height = TYPED_MARKER_HEIGHT}}}
	_ = rich.store_restore(store, body, nil, nil, items)
	return {version = version, typed = dv.Rich_Source{text = body, store = store}, provider = {p, typed_draw}}
}

typed_rich :: proc(p: ^Typed_Probe, version: u64) -> bool {
	body := transmute([]u8)strings.clone(TYPED_RICH, context.temp_allocator)
	store: rich.Rich_Store
	out, committed := native.replace_source(p.ctl, typed_rich_update(p, version, &store, string(body)))
	rich.store_destroy(&store)
	for &c in body {c = 'Z'}
	return out == .Committed && committed == version
}

typed_text :: proc(p: ^Typed_Probe, version: u64) -> bool {
	body := transmute([]u8)strings.clone(typed_lines("T", 30), context.temp_allocator)
	out, committed := native.replace_source(p.ctl, {version = version, source = {text = string(body), language = .Markdown}})
	for &c in body {c = 'Z'}
	return out == .Committed && committed == version
}

typed_refused :: proc(p: ^Typed_Probe) -> bool {
	store, unready: rich.Rich_Store
	good := typed_rich_update(p, 2, &store, TYPED_RICH)
	defer rich.store_destroy(&store)
	with_text, with_previews, nil_stream, not_ready, nil_store := good, good, good, good, good
	with_text.source = {text = "conflict", language = .Markdown}
	with_previews.previews = {{from = 0, to = 1, width = 10, height = 10}}
	nil_stream.typed = (^stream.Stream)(nil)
	not_ready.typed = dv.Rich_Source{text = TYPED_RICH, store = &unready}
	nil_store.typed = dv.Rich_Source{text = TYPED_RICH}
	for u in ([]native.Viewer_Update{with_text, with_previews, nil_stream, not_ready, nil_store}) {
		out, committed := native.replace_source(p.ctl, u)
		if out != .Invalid_Source || committed != 1 {return false}
	}
	return true
}

typed_drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Typed_Probe)(user)
	NS.scoped_autoreleasepool()
	if p.stopped {return}
	p.turns += 1
	if p.turns > TYPED_TURNS {
		p.exhausted, p.stopped = true, true
		win.request_close(w)
		return
	}
	snap := win.gpu_snapshot(w)
	if snap.finished == 0 || (p.phase > 0 && snap.finished <= p.mark) {return}
	view := (^NS.Object)(win.native_view(w))
	number, _ := win.native_window_number(w)
	n := NS.Integer(number)
	if view == nil || snap.failed != 0 {
		p.stopped = true
		win.request_close(w)
		return
	}
	p.mark = snap.finished
	second := typed_lines("two", 80)
	switch p.phase {
	case 0: // typed startup, then refused updates keep it
		p.startup_read = typed_starts(view, "intro") && p.draws > 0 && p.marker_sized
		p.refused_kept = typed_refused(p) && typed_starts(view, "intro")
		p.draws_at_refusal = p.draws
	case 1: // the provider is still borrowed, then newer updates before any draw
		p.refused_kept = p.refused_kept && p.draws > p.draws_at_refusal
		text := typed_text(p, 2) && typed_starts(view, "T00")
		duplicate, _ := native.replace_source(p.ctl, {version = 2, source = {text = "dup", language = .Markdown}})
		rich_ok := typed_rich(p, 3) && typed_starts(view, "intro")
		stream_ok := typed_stream(p, 4, typed_lines("one", 3), second)
		p.chain_committed = text && duplicate == .Duplicate && rich_ok && stream_ok
		p.chain_read = typed_starts(view, "one00")
	case 2:
		p.bottom_row = strings.clone(typed_top_row(p, view, n), p.alloc)
		_, p.scrolled_up = win.send_synthetic_scroll(w, TYPED_SCROLL_UP, 0)
	case 3: // entry one grows above the visible line of entry two
		p.kept = strings.clone(typed_top_row(p, view, n), p.alloc)
		// Kept rows prove an anchor only when the view has left the pinned bottom.
		p.scrolled_up = p.scrolled_up && strings.has_prefix(p.bottom_row, "two") && p.kept < p.bottom_row
		grown := typed_stream(p, 5, typed_lines("one", 12), second)
		// The selection follows entry two before any new pointer input.
		p.selection_followed = grown && typed_selected(p, view) == p.kept
		p.entry_grown = strings.has_prefix(p.kept, "two") && grown && typed_top_row(p, view, n) == p.kept
	case 4: // entry two is removed and restored before a draw
		p.entry_grown = p.entry_grown && typed_top_row(p, view, n) == p.kept
		absent := typed_stream(p, 6, typed_lines("one", 3), "")
		restored := typed_stream(p, 7, typed_lines("one", 6), second)
		// The selection of the removed entry is not revived with it.
		p.selection_dropped = absent && restored && typed_selected(p, view) == ""
		p.entry_returned = absent && restored && typed_top_row(p, view, n) == p.kept
	case 5:
		p.entry_returned = p.entry_returned && typed_top_row(p, view, n) == p.kept
		p.resized = win.resize_content_by(w, -80, 0)
	case 6:
		p.resize_kept = typed_top_row(p, view, n) == p.kept
		p.queue_from_draw = true
		p.resize_kept = p.resize_kept && typed_rich(p, 8)
	case 7: // the producer replays its queued version without incrementing it
		p.retry_committed = p.queued == .Blocked && typed_stream(p, 9, typed_lines("one", 3), second)
		cleared := intrinsics.objc_send(NS._NSRange, view, "selectedRange")
		p.selection_reset = cleared.length == 0
	case 8:
		win.send_synthetic_scroll(w, TYPED_BOTTOM_SCROLL, 0)
	case 9: // bottom stays pinned when the replacement wraps
		before := typed_row(p, view, n, 5) == "two79 word"
		long, _ := strings.repeat("wrap ", 40, context.temp_allocator)
		wrapped := strings.concatenate({typed_lines("two", 79, long), "\nend"}, context.temp_allocator)
		p.bottom_kept = before && typed_stream(p, 10, typed_lines("one", 3), wrapped)
	case 10:
		p.bottom_kept = p.bottom_kept && typed_row(p, view, n, 5) == "end"
		p.text_again = typed_text(p, 11) && typed_starts(view, "T00")
	case:
		p.stopped = true
		win.request_close(w)
		return
	}
	p.phase += 1
	win.request_display(w)
}

@(test)
typed_sources_replace_through_the_public_entry :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	ctl: native.Viewer_Source
	p := Typed_Probe{ctl = &ctl, alloc = context.allocator}
	defer {
		delete(p.last, p.alloc)
		delete(p.kept, p.alloc)
		delete(p.bottom_row, p.alloc)
	}
	store: rich.Rich_Store
	initial := typed_rich_update(&p, 1, &store, TYPED_RICH)
	defer rich.store_destroy(&store)
	r := native.run_viewer_refreshable(&ctl, initial, {title = "Emaki typed source check", width = 640, height = 420, unattended = true},
		{&p, typed_copy}, driver = {&p, typed_drive})
	testing.expect(t, r.ok && r.safe)
	testing.expect(t, !p.exhausted)
	testing.expect_value(t, p.phase, 11)
	testing.expect_value(t, p.startup_read, true)
	testing.expect_value(t, p.refused_kept, true)
	testing.expect_value(t, p.chain_committed, true)
	testing.expect_value(t, p.chain_read, true)
	testing.expect_value(t, p.scrolled_up, true)
	testing.expect_value(t, p.entry_grown, true)
	testing.expect_value(t, p.entry_returned, true)
	testing.expect_value(t, p.selection_followed, true)
	testing.expect_value(t, p.selection_dropped, true)
	testing.expect_value(t, p.resized, true)
	testing.expect_value(t, p.resize_kept, true)
	testing.expect_value(t, p.queued, native.Replace_Outcome.Blocked)
	testing.expect_value(t, p.retry_committed, true)
	testing.expect_value(t, p.selection_reset, true)
	testing.expect_value(t, p.bottom_kept, true)
	testing.expect_value(t, p.text_again, true)
}
