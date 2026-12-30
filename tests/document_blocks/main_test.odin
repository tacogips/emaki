#+build darwin
#+test
package document_blocks_tests

// Blocks inside the real viewer. The run is unattended: the window is created but never
// ordered, shown, made key or activated, and the steps run from Gekko's service, one per
// completed frame.
//
// A hidden viewer offers no pixel readback. Canvas cases therefore read the copy Blocks
// paints from after a frame drew it; the pixels of that painting are checked on an
// offscreen Surface by document_blocks.canvas_document.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import blocks "../../odin/document_blocks"
import native "../../odin/document_host/native"
import dv "../../odin/document_view"
import d "../../odin/drawing"
import mp "../../odin/media_playback"
import fg "../../odin/media_playback/fixture_gen"
import f "../../odin/page_images/fixtures"
import rich "../../odin/rich"
import win "../../vendor/gekko/window"

TURN_BUDGET :: 4000
CANVAS :: 5

Case :: enum u8 {Shows, Replaces, Commit_Then_Refuse, Close_Decoding}

Probe :: struct {
	kind:           Case,
	b:              blocks.Blocks,
	ctl:            native.Viewer_Source,
	store:          rich.Rich_Store,
	turns, phase:   int,
	mark:           u32,
	ctx:            runtime.Context,
	// What was drawn.
	video, chart:   bool,
	// Results.
	outcomes:       [4]native.Replace_Outcome,
	colours:        [4][4]f32,
	counts:         [4]int,
	decoding:       bool,
	done, exhausted, not_inert: bool,
}

labeled :: proc(user: rawptr, id: u64, text: string) {
	p := (^Probe)(user)
	if text == "Video" {p.video = true}
	if text == "Unsupported element: chart" {p.chart = true}
}

// One canvas with a single filled rectangle of the given colour.
canvas :: proc(t: ^testing.T, c: ^d.Canvas_Doc, colour: [4]f32) -> bool {
	if !testing.expect_value(t, d.canvas_init(c, CANVAS, "Sketch"), d.Error.None) {return false}
	_, err := d.add_shape(c, d.Rect{{10, 10}, {30, 30}}, {present = true, value = colour})
	return testing.expect_value(t, err, d.Error.None)
}

RED :: [4]f32{1, 0, 0, 1}
GREEN :: [4]f32{0, 1, 0, 1}
BLUE :: [4]f32{0, 0, 1, 1}
YELLOW :: [4]f32{1, 1, 0, 1}
MAGENTA :: [4]f32{1, 0, 1, 1}

BODY :: "￼\n￼\n￼\n￼\nend"

// Image, video, canvas and an unregistered element.
document :: proc(t: ^testing.T, store: ^rich.Rich_Store) -> bool {
	media := [4]rich.Media_Kind {
		rich.Image{src = "cat.png", alt = "Cat"},
		rich.Video{src = "clip.mov"},
		rich.Canvas{canvas_id = CANVAS, title = "Sketch"},
		rich.Custom{kind = "chart"},
	}
	items: [4]rich.Rich_Element
	marker := len(rich.PLACEHOLDER) + 1
	for m, i in media {
		items[i] = {id = u64(i + 1), pos = uint(i * marker), display = .Block, media = m, metrics = {width = 120, height = 60}}
	}
	rich.store_init(store)
	return testing.expect_value(t, rich.store_restore(store, BODY, nil, nil, items[:]), rich.Error.None)
}

update :: proc(p: ^Probe, version: u64) -> native.Viewer_Update {
	return {version = version, typed = dv.Rich_Source{text = BODY, store = &p.store}}
}

// The fill of the first canvas Blocks holds, and its shape count.
held :: proc(p: ^Probe, k: int) {
	p.counts[k] = -1
	if len(p.b.current) != 1 || blocks.stats(&p.b).drawings == 0 {return}
	shapes := d.shapes(p.b.current[0])
	p.counts[k] = len(shapes)
	if len(shapes) > 0 {p.colours[k] = shapes[0].fill.value}
}

replace :: proc(t_ctx: ^Probe, version: u64, colour: [4]f32) -> native.Replace_Outcome {
	doc: [1]d.Canvas_Doc
	if d.canvas_init(&doc[0], CANVAS, "Sketch") != .None {return .Out_Of_Memory}
	defer d.canvas_destroy(&doc[0])
	_, _ = d.add_shape(&doc[0], d.Rect{{10, 10}, {30, 30}}, {present = true, value = colour})
	outcome, _ := blocks.replace_source(&t_ctx.ctl, &t_ctx.b, update(t_ctx, version), doc[:])
	return outcome
}

drive :: proc(user: rawptr, w: ^win.Window) {
	p := (^Probe)(user)
	context = p.ctx
	NS.scoped_autoreleasepool()
	if p.done {return}
	p.turns += 1
	finish :: proc(p: ^Probe, w: ^win.Window) {
		p.done = true
		win.request_close(w)
	}
	if p.turns > TURN_BUDGET {
		p.exhausted = true
		finish(p, w)
		return
	}
	snap := win.gpu_snapshot(w)
	state := win.unattended_window_state(w)
	if state.visible || state.key || state.main || !win.unattended_process_inert() {p.not_inert = true}
	// Every step follows a frame completed since the last one.
	if snap.finished == 0 || snap.finished <= p.mark || snap.finished != snap.submitted {
		win.request_display(w)
		return
	}
	p.mark = snap.finished
	s := blocks.stats(&p.b)
	switch p.kind {
	case .Shows:
		if p.video && p.chart && s.uploads >= 1 && s.drawings > 0 && s.live == 1 {
			p.counts[0] = 1
			finish(p, w)
		}
	case .Replaces:
		switch p.phase {
		case 0:
			held(p, 0)
			// A refused update: its text is not UTF-8.
			doc: [1]d.Canvas_Doc
			_ = d.canvas_init(&doc[0], CANVAS, "Sketch")
			_, _ = d.add_shape(&doc[0], d.Rect{{10, 10}, {30, 30}}, {present = true, value = BLUE})
			p.outcomes[0], _ = blocks.replace_source(&p.ctl, &p.b, {version = 2, source = {text = "ab\xff", language = .Markdown}}, doc[:])
			d.canvas_destroy(&doc[0])
		case 1:
			held(p, 1)
			p.outcomes[1] = replace(p, 2, GREEN)
		case 2:
			held(p, 2)
			finish(p, w)
		}
		p.phase += 1
	case .Commit_Then_Refuse:
		switch p.phase {
		case 0:
			p.outcomes[0] = replace(p, 2, GREEN)
			p.outcomes[1] = replace(p, 1, BLUE)
		case 1:
			held(p, 0)
			p.outcomes[2] = replace(p, 3, YELLOW)
			p.outcomes[3] = replace(p, 4, MAGENTA)
		case 2:
			held(p, 1)
			outcome, _ := blocks.replace_source(&p.ctl, &p.b, update(p, 5), nil)
			p.outcomes[0] = outcome if outcome != .Committed else p.outcomes[0]
		case 3:
			held(p, 2)
			finish(p, w)
		}
		p.phase += 1
	case .Close_Decoding:
		player := &p.b.players[0]
		if s.live == 1 && player.initialized && mp.snapshot(&player.session).phase == .Idle {
			_ = mp.seek_ms(&player.session, 500)
			p.decoding = mp.snapshot(&player.session).phase == .Decoding
			finish(p, w)
		}
	}
	if !p.done {win.request_display(w)}
}

clip :: proc(t: ^testing.T, path: string) -> bool {
	frames: [10]fg.Frame_Spec
	for &spec, i in frames {
		spec.pts_value = 100 * i64(i)
		spec.quad = {{150, 110, 110}, {110, 150, 110}, {110, 110, 150}, {170, 170, 170}}
	}
	f.remove_file(path)
	ok, why := fg.write_clip(path, {w = 100, h = 60, timescale = 1000, frames = frames[:], end_value = 1000})
	return testing.expectf(t, ok, "clip: %s", why)
}

// Open blocks, run the viewer with the case's steps, close. All through public calls.
run :: proc(t: ^testing.T, p: ^Probe, name: string) -> bool {
	exe, err := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, err == nil) {return false}
	dir := fmt.tprintf("%s.%d.%s", exe, os.get_pid(), name)
	if !os.is_dir(dir) && !testing.expect(t, f.make_dir(dir)) {return false}
	png := f.png(2, 1, 6, {255, 0, 0, 255, 0, 0, 255, 255}, allocator = context.temp_allocator)
	if !testing.expect(t, f.write_file(fmt.tprintf("%s/cat.png", dir), png)) {return false}
	if !clip(t, fmt.tprintf("%s/clip.mov", dir)) {return false}
	if !document(t, &p.store) {return false}
	doc: [1]d.Canvas_Doc
	if !canvas(t, &doc[0], RED) {return false}
	defer d.canvas_destroy(&doc[0])
	p.ctx = context
	config := blocks.Config{roots = {dir}, labeled = labeled, label_user = p, allocator = context.allocator}
	if !testing.expect_value(t, blocks.open(&p.b, config), blocks.Error.None) {return false}
	forbidden := win.unattended_forbidden_count()
	r := blocks.run_viewer(&p.ctl, &p.b, update(p, 1), doc[:],
		{title = "Emaki document blocks check", width = 320, height = 420, unattended = true}, driver = {p, drive})
	testing.expect(t, r.ok && r.safe, "a safe run")
	testing.expect_value(t, r.window.gpu.failed, u32(0))
	testing.expect_value(t, win.unattended_forbidden_count(), forbidden)
	testing.expect(t, p.done && !p.exhausted && !p.not_inert)
	closed := testing.expect_value(t, blocks.close(&p.b), blocks.Error.None)
	rich.store_destroy(&p.store)
	return closed
}

@(test)
viewer_shows_blocks :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p := new(Probe)
	defer free(p)
	p.kind = .Shows
	if !run(t, p, "shows") {return}
	testing.expect(t, p.counts[0] == 1, "image, video, canvas and element all drawn")
}

@(test)
viewer_replaces_canvases :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p := new(Probe)
	defer free(p)
	p.kind = .Replaces
	if !run(t, p, "replaces") {return}
	testing.expect(t, p.outcomes[0] != .Committed, "the bad update is refused")
	testing.expect_value(t, p.outcomes[1], native.Replace_Outcome.Committed)
	testing.expect(t, p.counts[0] == 1 && p.colours[0] == RED)
	testing.expectf(t, p.counts[1] == 1 && p.colours[1] == RED, "the old canvas stays: %v", p.colours[1])
	testing.expectf(t, p.counts[2] == 1 && p.colours[2] == GREEN, "the new canvas shows: %v", p.colours[2])
}

@(test)
commit_then_refuse :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p := new(Probe)
	defer free(p)
	p.kind = .Commit_Then_Refuse
	if !run(t, p, "commit") {return}
	testing.expect_value(t, p.outcomes[0], native.Replace_Outcome.Committed)
	testing.expect_value(t, p.outcomes[1], native.Replace_Outcome.Stale)
	testing.expect_value(t, p.outcomes[2], native.Replace_Outcome.Committed)
	testing.expect_value(t, p.outcomes[3], native.Replace_Outcome.Committed)
	testing.expectf(t, p.counts[0] == 1 && p.colours[0] == GREEN, "after commit then refusal: %v %v", p.counts[0], p.colours[0])
	testing.expectf(t, p.counts[1] == 1 && p.colours[1] == MAGENTA, "after two commits: %v", p.colours[1])
	testing.expect_value(t, p.counts[2], 0) // an empty canvas
}

@(test)
viewer_closes_while_decoding :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p := new(Probe)
	defer free(p)
	p.kind = .Close_Decoding
	if !run(t, p, "decoding") {return}
	testing.expect(t, p.decoding, "closed during a decode")
}
