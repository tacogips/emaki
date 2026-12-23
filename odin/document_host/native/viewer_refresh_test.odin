#+build darwin
#+test
package document_host_native

// A refused replacement must leave the live viewer exactly as it was. The run is
// hidden and unattended. A wrapping allocator refuses one real allocation of the
// candidate during its second prepare, after the old logical position was read.
// The map allocator is the unwrapped one and stays reliable. Every old value is
// read back through the public Host queries before any redraw or repair.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"

import dh ".."
import dv "../../document_view"
import "../../lasso"
import "../../rich"
import "../../stream"
import vsrc "../../viewer_source"
import win "../../../vendor/gekko/window"

REFUSAL_LINES :: 80
REFUSAL_TURNS :: 4000
REFUSAL_SCROLL :: f32(300)
REFUSAL_SELECTED :: u64(12)
REFUSAL_CLAMPING_HEIGHT :: f32(100000) // taller than the document, so the top clamps to zero
REFUSAL_SHRINK :: f32(40) // a smaller viewport that leaves the offset unchanged
REFUSAL_TOLERANCE :: f32(0.01)

Refusal_Alloc :: struct {
	inner:      runtime.Allocator,
	armed:      bool,
	candidate:  ^Bundle, // the staged pair, recognised by its allocation size
	injections: int,
	published:  bool, // phase at injection: the candidate had published its first frame at the top
}

refusal_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Refusal_Alloc)(data)
	grows := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	if f.armed && grows && f.candidate != nil && f.candidate.s.has_stamp {
		f.armed = false
		f.injections += 1
		f.published = f.candidate.s.warm_scroll == 0
		return nil, .Out_Of_Memory
	}
	bytes, err := f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
	if f.armed && f.candidate == nil && mode == .Alloc && size == size_of(Bundle) && err == nil {
		f.candidate = (^Bundle)(raw_data(bytes))
	}
	return bytes, err
}

Refusal_Kept :: struct {
	stamp:      dh.Stamp,
	revision:   u64,
	targets:    []lasso.Target,
	block_id:   u64,
	block:      string,
	snapshot:   dh.Snapshot,
	selected:   dh.Range16,
	client:     NS._NSRange,
	viewport:   f32,
	top:        f32,
	version:    u64,
	correction: vsrc.Anchor,
	pending:    bool,
	serial:     u64,
}

Refusal_Probe :: struct {
	ctl:                                                   ^Viewer_Source,
	alloc:                                                 runtime.Allocator,
	refusal:                                               Refusal_Alloc,
	doc:                                                   string,
	mark:                                                  u32,
	turns, phase, copies:                                  int,
	last:                                                  string, // owned clone of the latest copy
	stopped, exhausted:                                    bool,
	published, refused, injected_in_second_prepare:        bool,
	frame_kept, block_kept, state_kept, client_kept:       bool,
	copy_kept, retried:                                    bool,
	rich_kept, stream_kept:                                bool,
	reflow_refused, reflow_kept, reflow_returned:          int,
	clamped_top:                                           f32,
	reflow_retried:                                        bool,
}

refusal_copy :: proc(user: rawptr, text: string) -> bool {
	p := (^Refusal_Probe)(user)
	p.copies += 1
	delete(p.last, p.alloc)
	p.last = strings.clone(text, p.alloc)
	return true
}

refusal_update :: proc(p: ^Refusal_Probe, version: u64) -> Viewer_Update {
	return {version = version, source = {text = p.doc, language = .Markdown}}
}

// One replacement with exactly one refused candidate allocation.
refusal_attempt_update :: proc(p: ^Refusal_Probe, update: Viewer_Update) -> (Replace_Outcome, u64) {
	p.refusal.candidate, p.refusal.published, p.refusal.armed = nil, false, true
	out, committed := replace_source(p.ctl, update)
	p.refusal.armed, p.refusal.candidate = false, nil
	return out, committed
}

refusal_attempt :: proc(p: ^Refusal_Probe, version: u64) -> (Replace_Outcome, u64) {
	return refusal_attempt_update(p, refusal_update(p, version))
}

// The same late refusal for a typed source. It must reach the second prepare,
// keep the old publication readable and leave the version unconsumed.
refusal_typed_kept :: proc(p: ^Refusal_Probe, a: ^Viewer, k: ^Refusal_Kept, typed: Typed_Source) -> bool {
	injections := p.refusal.injections
	out, version := refusal_attempt_update(p, {version = 2, typed = typed})
	if out != .Out_Of_Memory || version != 1 || p.refusal.injections != injections + 1 {return false}
	kept, still := dh.frame(&a.act.h, k.stamp)
	if !still || kept.revision != k.revision || !slice.equal(kept.targets, k.targets) {return false}
	block, bok := dh.block_text(&a.act.h, k.stamp, k.block_id)
	return bok && block == k.block && refusal_state_same(a, k)
}

// Rich and Stream sources over the same document. Both are only borrowed.
refusal_typed :: proc(p: ^Refusal_Probe, a: ^Viewer, k: ^Refusal_Kept) {
	store: rich.Rich_Store
	rich.store_init(&store, p.alloc)
	defer rich.store_destroy(&store)
	if rich.store_restore(&store, p.doc, nil, nil, nil) == .None {
		p.rich_kept = refusal_typed_kept(p, a, k, dv.Rich_Source{text = p.doc, store = &store})
	}
	s: stream.Stream
	stream.stream_init(&s, p.alloc)
	defer stream.stream_destroy(&s)
	if _, ok, err := stream.stream_submit_text(&s, p.doc); ok && err == .None {
		p.stream_kept = refusal_typed_kept(p, a, k, &s)
	}
}

refusal_state_same :: proc(a: ^Viewer, k: ^Refusal_Kept) -> bool {
	h := &a.act.h
	snap, sok := dh.snapshot(h)
	selected, serr := dh.selection16(h)
	viewport, vok := dh.viewport_height(h)
	top, tok := dh.scroll_top(h)
	return sok && vok && tok && serr == .None &&
	       snap.kind == k.snapshot.kind && snap.source_epoch == k.snapshot.source_epoch &&
	       snap.generation == k.snapshot.generation && snap.selection == k.snapshot.selection &&
	       snap.focused == k.snapshot.focused && snap.mode == k.snapshot.mode &&
	       selected == k.selected && viewport == k.viewport && top == k.top &&
	       a.src.version == k.version && a.src.anchor == k.correction &&
	       a.src.pending == k.pending && a.src.serial == k.serial
}

// The published case: no viewer or model correction is outstanding.
refusal_published :: proc(p: ^Refusal_Probe, a: ^Viewer, view: ^NS.Object) -> bool {
	h := &a.act.h
	k: Refusal_Kept
	defer {
		delete(k.targets, p.alloc)
		delete(k.block, p.alloc)
	}
	k.stamp = a.act.s.stamp
	frame, fok := dh.frame(h, k.stamp)
	if !fok || a.src.pending {return false} // wait for the draw that publishes the selection
	k.revision = frame.revision
	k.targets = slice.clone(frame.targets, p.alloc)
	for target in k.targets {
		if target.kind != .Text {continue}
		block, bok := dh.block_text(h, k.stamp, target.id)
		if bok {
			k.block_id, k.block = target.id, strings.clone(block, p.alloc)
			break
		}
	}
	k.snapshot, _ = dh.snapshot(h)
	k.selected, _ = dh.selection16(h)
	k.client = intrinsics.objc_send(NS._NSRange, view, "selectedRange")
	k.viewport, _ = dh.viewport_height(h)
	k.top, _ = dh.scroll_top(h)
	k.version, k.correction, k.pending, k.serial = a.src.version, a.src.anchor, a.src.pending, a.src.serial
	p.published = len(k.targets) > 0 && k.block != "" && k.selected.length == REFUSAL_SELECTED && k.top > 0 && k.snapshot.focused

	out, version := refusal_attempt(p, 2)
	p.refused = out == .Out_Of_Memory && version == 1
	p.injected_in_second_prepare = p.refusal.injections == 1 && p.refusal.published

	kept, still := dh.frame(h, k.stamp)
	p.frame_kept = still && kept.revision == k.revision && slice.equal(kept.targets, k.targets)
	block, bok := dh.block_text(h, k.stamp, k.block_id)
	p.block_kept = bok && block == k.block
	p.state_kept = refusal_state_same(a, &k)
	client := intrinsics.objc_send(NS._NSRange, view, "selectedRange")
	p.client_kept = client.location == k.client.location && client.length == k.client.length
	want, wok := dh.selected_text(h)
	before := p.copies
	intrinsics.objc_send(nil, view, "copy:", rawptr(nil))
	p.copy_kept = wok && p.copies == before + 1 && p.last == want

	refusal_typed(p, a, &k)

	retry, committed := replace_source(p.ctl, refusal_update(p, 2))
	p.retried = retry == .Committed && committed == 2
	return true
}

// The reflow case: the model itself holds a correction when staging is refused.
refusal_reflow :: proc(p: ^Refusal_Probe, a: ^Viewer) {
	h := &a.act.h
	height := f32(a.act.s.height)
	original, _ := dh.scroll_top(h)
	for resized, i in ([]f32{REFUSAL_CLAMPING_HEIGHT, height - REFUSAL_SHRINK}) {
		if dh.set_viewport(h, resized) != .None {return}
		waiting, pending := dh.pending_anchor(h)
		top, _ := dh.scroll_top(h)
		if i == 0 {p.clamped_top = top}
		before, _ := dh.snapshot(h)
		out, version := refusal_attempt(p, 3)
		if pending && out == .Out_Of_Memory && version == 2 {p.reflow_refused += 1}
		after, _ := dh.snapshot(h)
		still, held := dh.pending_anchor(h)
		now, _ := dh.scroll_top(h)
		if held && still == waiting && after.generation == before.generation && now == top {p.reflow_kept += 1}
		if dh.set_viewport(h, height) != .None {return}
		back, _ := dh.scroll_top(h)
		line, lok := dh.line(h, waiting.line)
		if lok && abs(back - original) < REFUSAL_TOLERANCE && abs(back - line.top - waiting.offset) < REFUSAL_TOLERANCE {
			p.reflow_returned += 1
		}
	}
	out, version := replace_source(p.ctl, refusal_update(p, 3))
	staged, _ := dh.scroll_top(&a.act.h)
	p.reflow_retried = out == .Committed && version == 3 && abs(staged - original) < REFUSAL_TOLERANCE
}

refusal_drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Refusal_Probe)(user)
	NS.scoped_autoreleasepool()
	if p.stopped {return}
	p.turns += 1
	if p.turns > REFUSAL_TURNS {
		p.exhausted, p.stopped = true, true
		win.request_close(w)
		return
	}
	snap := win.gpu_snapshot(w)
	if snap.finished == 0 || (p.phase > 0 && snap.finished <= p.mark) {return}
	a := control_owner(p.ctl)
	view := (^NS.Object)(win.native_view(w))
	if a == nil || view == nil || snap.failed != 0 {
		p.stopped = true
		win.request_close(w)
		return
	}
	p.mark = snap.finished
	switch p.phase {
	case 0: // scroll into the wrapped document and select inside the top line
		h := &a.act.h
		dh.dispatch(h, dh.Focus(true))
		dh.scroll_to(h, REFUSAL_SCROLL)
		count, _ := dh.line_count(h)
		for i in 0 ..< count {
			line, ok := dh.line(h, i)
			if ok && line.top >= REFUSAL_SCROLL {
				dh.set_selection16(h, {location = u64(line.range.from), length = REFUSAL_SELECTED}, false)
				break
			}
		}
		p.phase += 1
	case 1:
		if refusal_published(p, a, view) {p.phase += 1}
	case 2:
		if !a.src.pending {
			refusal_reflow(p, a)
			p.phase += 1
		}
	case:
		p.stopped = true
		win.request_close(w)
		return
	}
	win.request_display(w)
}

@(test)
refusal_keeps_published_scroll_state :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	defer free_all(context.temp_allocator)
	b: strings.Builder
	strings.builder_init(&b)
	defer strings.builder_destroy(&b)
	filler, _ := strings.repeat("wrap ", 40, context.temp_allocator)
	for i in 0 ..< REFUSAL_LINES {fmt.sbprintf(&b, "row%02d %s\n", i, filler)}

	ctl: Viewer_Source
	p := Refusal_Probe{ctl = &ctl, alloc = context.allocator, doc = strings.to_string(b)}
	p.refusal.inner = context.allocator
	defer delete(p.last, p.alloc)
	r: Viewer_Result
	{
		context.allocator = {procedure = refusal_alloc_proc, data = &p.refusal}
		r = run_viewer_refreshable(&ctl, refusal_update(&p, 1), {title = "Emaki refusal check", width = 640, height = 420, unattended = true},
			{&p, refusal_copy}, driver = {&p, refusal_drive}, map_allocator = p.refusal.inner)
	}
	testing.expect(t, r.ok && r.safe)
	testing.expect(t, !p.exhausted)
	testing.expect_value(t, p.phase, 3)
	testing.expect_value(t, p.published, true)
	testing.expect_value(t, p.refused, true)
	testing.expect_value(t, p.injected_in_second_prepare, true)
	testing.expect_value(t, p.frame_kept, true)
	testing.expect_value(t, p.block_kept, true)
	testing.expect_value(t, p.state_kept, true)
	testing.expect_value(t, p.client_kept, true)
	testing.expect_value(t, p.copy_kept, true)
	testing.expect_value(t, p.rich_kept, true)
	testing.expect_value(t, p.stream_kept, true)
	testing.expect_value(t, p.retried, true)
	testing.expect_value(t, p.clamped_top, f32(0))
	testing.expect_value(t, p.reflow_refused, 2)
	testing.expect_value(t, p.reflow_kept, 2)
	testing.expect_value(t, p.reflow_returned, 2)
	testing.expect_value(t, p.reflow_retried, true)
}
