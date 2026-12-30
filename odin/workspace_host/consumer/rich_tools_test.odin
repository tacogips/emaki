#+test
#+build darwin
package main

// The opted-in Rich pane on offscreen frames: toolbar clicks through the strip host,
// pictures and placeholders, PDF pages, movies and quotes from the Reader. Expected
// labels, colours and history growth are stated here, never read back from a first run.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import host "emaki:workspace_host"
import wv "emaki:workspace_host/video"
import mp "emaki:media_playback"
import sw "emaki:strip_window"
import page "emaki:page"
import pdf "emaki:pdf_source"
import pf "emaki:page_images/fixtures"
import rd "emaki:pdf_reader"
import re "emaki:rich_editor"
import rc "emaki:rich_commands"
import rich "emaki:rich"
import rp "emaki:rich_paint"
import rt "emaki:rich_tools"
import widgets "emaki:widgets"
import demo "./demo"

RICH_PANE :: 2
READER_PANE :: 5
RICH_LINE :: "Field notes"

@(private = "file")
Probe :: struct {
	path:   string, // answered by the chooser
	begins: int,
	labels: [dynamic]string,
}

@(private = "file")
probe_begin :: proc(user: rawptr, media: rt.Media) -> (u64, bool) {
	p := (^Probe)(user)
	p.begins += 1
	return u64(p.begins), true
}

@(private = "file")
probe_poll :: proc(user: rawptr, request: u64, out: []u8) -> (rt.Choice, int) {
	p := (^Probe)(user)
	return .Chosen, copy(out, p.path)
}

@(private = "file")
probe_cancel :: proc(user: rawptr, request: u64) {}

@(private = "file")
probe_labeled :: proc(user: rawptr, id: u64, label: string) {
	p := (^Probe)(user)
	for seen in p.labels {
		if seen == label {return}
	}
	append(&p.labels, strings.clone(label))
}

@(private = "file")
probe_destroy :: proc(p: ^Probe) {
	for label in p.labels {delete(label)}
	delete(p.labels)
}

@(private = "file")
seen :: proc(p: ^Probe, label: string) -> bool {
	for l in p.labels {
		if l == label {return true}
	}
	return false
}

@(private = "file")
rich_config :: proc(p: ^Probe, base: host.Config = {}) -> host.Config {
	cfg := base
	cfg.rich_editing = true
	cfg.rich_chooser = {user = p, begin = probe_begin, poll = probe_poll, cancel = probe_cancel}
	// No private board: a stage never touches the shared pasteboard.
	cfg.clipboard = re.Clipboard{}
	return cfg
}

@(private = "file")
rich_stage :: proc(t: ^testing.T, p: ^Probe, scale: int, text := RICH_LINE, base: host.Config = {}) -> (s: ^Stage, b: ^host.Pane_Box, ok: bool) {
	specs, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return}
	specs[RICH_PANE].rich_text = text
	s, ok = stage_open(t, specs[:], scale, rich_config(p, base))
	if !ok {return}
	b = stage_focus(t, s, RICH_PANE)
	if !testing.expect(t, b.kit != nil, "no rich kit") {
		stage_close(t, s)
		return s, b, false
	}
	b.kit.blocks.config.labeled = probe_labeled
	b.kit.blocks.config.label_user = p
	return
}

@(private = "file")
history :: proc(b: ^host.Pane_Box) -> int {
	return re.state(&b.panel).history.undo
}

@(private = "file")
body_text :: proc(b: ^host.Pane_Box) -> string {
	return re.state(&b.panel).content.text
}

// Presses one toolbar button through the strip pointer route.
@(private = "file")
click_tool :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box, action: rt.Action, token: u64) {
	state := rt.state(&b.kit.tools)
	for i in 0 ..< widgets.box_count(state) {
		box, _ := widgets.box(state, i)
		if box.action != widgets.Action(action) {continue}
		at := [2]f64{f64(box.rect.left + box.rect.width / 2), f64(box.rect.top + box.rect.height / 2)}
		testing.expect(t, box.visible && at.y < b.body.y, "button outside the strip")
		lasso_pointer_at(s, .Down, at, token)
		lasso_pointer_at(s, .Up, at, token)
		stage_refresh(t, s)
		return
	}
	testing.expectf(t, false, "no button for %v", action)
}

// The service turns a window would run, until choices and pictures are applied.
@(private = "file")
settle :: proc(t: ^testing.T, s: ^Stage, b: ^host.Pane_Box) {
	for _ in 0 ..< 1000 {
		host.rich_tools_service(&s.ws)
		if !rt.pending(&b.kit.tools) && !re.blocks_pending(&b.panel) {return}
		time.sleep(5 * time.Millisecond)
	}
	testing.expect(t, false, "choice or picture still pending")
}

@(private = "file")
scratch_path :: proc(name: string) -> string {
	dir, _ := os.temp_directory(context.temp_allocator)
	return fmt.tprintf("%s/emaki-rich-%d-%s", strings.trim_right(dir, "/"), os.get_pid(), name)
}

// Left half red, right half blue. Either channel order gives the same two tests.
@(private = "file")
two_colour_png :: proc(t: ^testing.T, path: string) -> bool {
	W, H :: 64, 32
	pixels: [W * H * 4]u8
	for i in 0 ..< W * H {
		if i % W < W / 2 {pixels[4 * i] = 255} else {pixels[4 * i + 2] = 255}
		pixels[4 * i + 3] = 255
	}
	data := pf.png(W, H, 6, pixels[:])
	defer delete(data)
	return testing.expect(t, os.write_entire_file(path, data) == nil)
}

@(private = "file")
colours :: proc(px: []u8) -> (first, third: int) {
	for o := 0; o + 3 < len(px); o += 4 {
		c0, g, c2 := px[o], px[o + 1], px[o + 2]
		if g > 40 {continue}
		if c0 > 215 && c2 < 40 {first += 1}
		if c2 > 215 && c0 < 40 {third += 1}
	}
	return
}

@(private = "file")
toolbar_journey :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	p := Probe{path = scratch_path(fmt.tprintf("two-%d.png", scale))}
	defer probe_destroy(&p)
	if !two_colour_png(t, p.path) {return}
	defer os.remove(p.path)
	s, b, ok := rich_stage(t, &p, scale)
	if !ok {return}
	defer stage_close(t, s)
	stage_refresh(t, s)
	testing.expect_value(t, widgets.box_count(rt.state(&b.kit.tools)), 10)

	start := history(b)
	click_tool(t, s, b, .Center, 11)
	testing.expect_value(t, history(b), start + 1)

	click_tool(t, s, b, .Image, 12)
	testing.expect_value(t, p.begins, 1)
	settle(t, s, b)
	testing.expect_value(t, history(b), start + 2)

	click_tool(t, s, b, .Drawing, 13)
	testing.expect_value(t, history(b), start + 3)
	images, canvases := 0, 0
	for el in re.state(&b.panel).content.elements {
		#partial switch m in el.media {
		case rich.Image:
			images += 1
			testing.expect_value(t, m.src, p.path)
		case rich.Canvas:
			canvases += 1
		}
	}
	testing.expect_value(t, images, 1)
	testing.expect_value(t, canvases, 1)

	px := stage_frame(t, s)
	defer delete(px)
	first, third := colours(px)
	testing.expectf(t, first > 100 && third > 100, "picture colours %d and %d", first, third)
	testing.expect(t, !s.ws.failed)
}

@(test)
rich_toolbar_at_1x :: proc(t: ^testing.T) {
	toolbar_journey(t, 1)
}

@(test)
rich_toolbar_at_2x :: proc(t: ^testing.T) {
	toolbar_journey(t, 2)
}

@(test)
rich_missing_image_label :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Probe
	defer probe_destroy(&p)
	s, b, ok := rich_stage(t, &p, 1)
	if !ok {return}
	defer stage_close(t, s)
	r := re.edit(&b.panel, {kind = .Insert_Element, media = rich.Image{src = "/nonexistent/emaki/gone.png", alt = "gone.png"}})
	testing.expect(t, r.err == .None && r.changed)
	stage_refresh(t, s)
	settle(t, s, b)
	stage_refresh(t, s)
	testing.expectf(t, seen(&p, "Image unavailable: gone.png\nfile not found"), "labels %q", p.labels[:])
	testing.expect(t, !s.ws.failed)
}

@(test)
rich_drawing_in_flight_close :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Probe
	defer probe_destroy(&p)
	s, b, ok := rich_stage(t, &p, 1)
	if !ok {return}
	testing.expect_value(t, re.insert_drawing(&b.panel, "Drawing").err, re.Error.None)
	// Both strip slots carry a frame that recorded the drawing.
	stage_refresh(t, s)
	stage_refresh(t, s)
	held: [2]int
	for &slot in held {
		s.now += 100
		s.seq += 1
		sw.host_damage(&s.app.host)
		px, done := capture(&s.ws, &s.f, s.m, s.seq, s.now, &slot)
		testing.expect(t, done && px == nil)
	}
	testing.expect_value(t, b.lease_debt, 2)
	testing.expect_value(t, re.close_blocks(&b.panel), re.Error.Busy)
	// The window closes while the frames are unobserved. Their completions release the
	// drawing, and only then can the pane go.
	h := &s.app.host
	sw.host_close(h)
	for slot in held {testing.expect_value(t, sw.host_complete(h, slot, h.slots[slot].inc, true), sw.Complete_Result.Done)}
	stage_close(t, s)
}

@(test)
rich_pdf_pages :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	doc, open_err, resource := demo.open()
	if !testing.expect(t, open_err == .None && resource == .None) {return}
	defer pdf.close(&doc)
	p: Probe
	defer probe_destroy(&p)
	s, b, ok := rich_stage(t, &p, 1, demo.RICH, consumer_config("", "", &doc, page.Page_Source{}))
	if !ok {return}
	defer stage_close(t, s)

	first: u64
	for el in re.state(&b.panel).content.elements {
		first = el.id
		break
	}
	ink := 0
	for _ in 0 ..< 40 {
		px := stage_frame(t, s)
		defer delete(px)
		view, seen_view := re.view(&b.panel)
		if !testing.expect(t, seen_view && len(px) > 0) {return}
		bounds := b.panel.vp.bounds
		ink = 0
		for placed in view.media {
			if placed.id != first {continue}
			slot := rp.irect_to_rect(placed.rect, {bounds.x, bounds.y})
			for y in int(slot.y) + 2 ..< min(int(slot.y + slot.height) - 2, int(bounds.y + bounds.height)) {
				for x in int(slot.x) + 2 ..< min(int(slot.x + slot.width) - 2, int(bounds.x + bounds.width)) {
					if px[(y * s.m.pixel_w + x) * 4 + 1] < 100 {ink += 1}
				}
			}
		}
		if ink > 20 && seen(&p, "PDF page unavailable") {break}
		time.sleep(20 * time.Millisecond)
	}
	testing.expectf(t, ink > 20, "page 1 ink %d", ink)
	testing.expectf(t, seen(&p, "PDF page unavailable"), "labels %q", p.labels[:])
}

@(private = "file")
movies :: proc(t: ^testing.T, b: ^host.Pane_Box, path: string) -> (n: int) {
	for el in re.state(&b.panel).content.elements {
		if video, ok := el.media.(rich.Video); ok {
			testing.expect_value(t, video.src, path)
			n += 1
		}
	}
	return
}

// Light pixels, which on a movie slot only words make, in a box of a frame at scale 1.
@(private = "file")
light_pixels :: proc(s: ^Stage, px: []u8, x, y, w, h: f64) -> (n: int) {
	for yy in max(int(y), 0) ..< min(int(y + h), s.m.pixel_h) {
		for xx in max(int(x), 0) ..< min(int(x + w), s.m.pixel_w) {
			at := (yy * s.m.pixel_w + xx) * 4
			if at + 2 < len(px) && px[at] > 150 && px[at + 1] > 150 && px[at + 2] > 150 {n += 1}
		}
	}
	return
}

@(test)
rich_movie_mounts_on_insert :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p := Probe{path = "/nonexistent/emaki/missing.mov"}
	defer probe_destroy(&p)
	s, b, ok := rich_stage(t, &p, 1)
	if !ok {return}
	defer stage_close(t, s)
	stage_refresh(t, s)
	testing.expect(t, host.video_mounted(&s.ws) == nil)
	start := history(b)

	click_tool(t, s, b, .Video, 21)
	settle(t, s, b)
	testing.expect(t, host.video_mounted(&s.ws) != nil)
	testing.expect_value(t, history(b), start + 1)

	applied, err := rc.undo(&b.panel.cmds)
	testing.expect(t, applied && err == .None)
	stage_refresh(t, s)
	testing.expect_value(t, movies(t, b, p.path), 0)
	applied, err = rc.redo(&b.panel.cmds)
	testing.expect(t, applied && err == .None)
	for _ in 0 ..< 3 {
		host.rich_tools_service(&s.ws)
		stage_refresh(t, s)
	}
	testing.expect(t, host.video_mounted(&s.ws) != nil)
	testing.expect_value(t, movies(t, b, p.path), 1)
	testing.expect_value(t, history(b), start + 1)

	for _ in 0 ..< 200 {
		if m := host.video_mounted(&s.ws); m != nil && wv.failed(m) {break}
		host.video_service(&s.ws)
		stage_refresh(t, s)
		time.sleep(10 * time.Millisecond)
	}
	m := host.video_mounted(&s.ws)
	if !testing.expect(t, m != nil && wv.failed(m), "the missing movie fails") {return}
	found := false
	for &resident in m.host.residents {
		if resident.key.id != m.element {continue}
		found = true
		testing.expectf(t, resident.key.state == .Failed, "resident state %v", resident.key.state)
		testing.expect_value(t, resident.failure, mp.Error.Path)
		testing.expect_value(t, resident.key.src, p.path)
		// The host draws one text: the name above the reason, both above the control strip.
		frame := stage_frame(t, s)
		defer delete(frame)
		clip := resident.request.clip
		bottom := clip.y + clip.height - 20
		reason := light_pixels(s, frame, clip.x, bottom - 18, clip.width, 18)
		name := light_pixels(s, frame, clip.x, bottom - 36, clip.width, 18)
		testing.expectf(t, reason > 20, "reason row: %d", reason)
		testing.expectf(t, name > 20, "name row: %d", name)
		testing.expect_value(t, light_pixels(s, frame, clip.x, clip.y, clip.width, bottom - 36 - clip.y), 0)
	}
	testing.expect(t, found, "the mounted movie has a resident")
	testing.expectf(t, len(p.labels) == 0, "labels %q", p.labels[:])
}

// ---------------------------------------------------------------------------
// Quotes

@(private = "file")
Desk :: struct {
	s:      ^Stage,
	rich:   ^host.Pane_Box,
	doc:    pdf.Source,
	probe:  Probe,
}

// Rich beside a Reader and Catalog pair, and a Scans pane over the same text pages.
@(private = "file")
desk_open :: proc(t: ^testing.T, d: ^Desk) -> bool {
	open_err: pdf.Open_Error
	resource: page.Resource_Error
	d.doc, open_err, resource = demo.open()
	if !testing.expect(t, open_err == .None && resource == .None) {return false}
	base, err := pane_inputs({}, nil)
	if !testing.expect(t, err == .None) {return false}
	specs: [8]host.Pane_Spec
	copy(specs[:], base[:])
	specs[RICH_PANE].rich_text = RICH_LINE
	specs[5] = {kind = .Reader, title = "Reader", width = base[0].width}
	specs[6] = {kind = .Catalog, title = "Catalog", width = base[0].width}
	specs[7] = {kind = .Scans, title = "Scans", width = base[0].width}
	cfg := rich_config(&d.probe, consumer_config("", "", &d.doc, pdf.page_source(d.doc)))
	cfg.embeds = {}
	ok: bool
	d.s, ok = stage_open(t, specs[:], 1, cfg)
	if !ok {return false}
	d.rich = d.s.ws.boxes[RICH_PANE]
	return true
}

@(private = "file")
desk_close :: proc(t: ^testing.T, d: ^Desk) {
	if d.s != nil {stage_close(t, d.s)}
	probe_destroy(&d.probe)
	pdf.close(&d.doc)
}

// A lasso around the visible page of a reading pane.
@(private = "file")
select_page :: proc(t: ^testing.T, d: ^Desk, index: int, token: u64) -> ^host.Pane_Box {
	b := stage_focus(t, d.s, index)
	book := &d.s.ws.book if index == READER_PANE else &d.s.ws.scans
	testing.expect(t, host.book_choose(book, rd.Tool.Lasso))
	stage_refresh(t, d.s)
	lo := [2]f64{b.body.x + 6, b.body.y + 6}
	hi := [2]f64{b.body.x + b.body.w - 6, b.body.y + b.body.h - 6}
	lasso_pointer_at(d.s, .Down, lo, token)
	for at in ([4][2]f64{{hi.x, lo.y}, {hi.x, hi.y}, {lo.x, hi.y}, lo}) {
		lasso_pointer_at(d.s, .Move, at, token)
	}
	lasso_pointer_at(d.s, .Up, lo, token)
	stage_refresh(t, d.s)
	return b
}

@(private = "file")
quoted :: proc(d: ^Desk) -> string {
	return fmt.tprintf("> %s\n", d.s.ws.book.selection.selection.text)
}

@(test)
reader_quote_focuses_rich :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	d: Desk
	defer desk_close(t, &d)
	if !desk_open(t, &d) {return}
	before := strings.clone(body_text(d.rich), context.temp_allocator)
	start := history(d.rich)
	reader := select_page(t, &d, READER_PANE, 31)
	if !testing.expect(t, len(d.s.ws.book.selection.selection.text) > 0, "nothing selected") {return}
	quote := quoted(&d)
	testing.expect(t, reader.focused)

	host.rich_tools_service(&d.s.ws)
	stage_refresh(t, d.s)
	testing.expect_value(t, len(body_text(d.rich)), len(before) + len(quote))
	testing.expect(t, strings.contains(body_text(d.rich), quote))
	testing.expect(t, d.rich.focused && !reader.focused)
	testing.expect_value(t, history(d.rich), start + 1)
	applied, err := rc.undo(&d.rich.panel.cmds)
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, body_text(d.rich), before)

	// A click that only clears the selection adds nothing.
	b := stage_focus(t, d.s, READER_PANE)
	testing.expect(t, host.book_choose(&d.s.ws.book, rd.Tool.Browse))
	stage_refresh(t, d.s)
	middle := [2]f64{b.body.x + b.body.w / 2, b.body.y + b.body.h / 2}
	lasso_pointer_at(d.s, .Down, middle, 32)
	lasso_pointer_at(d.s, .Up, middle, 32)
	testing.expect_value(t, d.s.ws.quote, "")
}

@(test)
reader_quote_waits_for_composition :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	d: Desk
	defer desk_close(t, &d)
	if !desk_open(t, &d) {return}
	_ = select_page(t, &d, READER_PANE, 41)
	if !testing.expect(t, len(d.s.ws.quote) > 0, "no pending quote") {return}
	quote := strings.clone(d.s.ws.quote, context.temp_allocator)

	_ = stage_focus(t, d.s, RICH_PANE)
	_ = re.dispatch(&d.rich.panel, {kind = .Mark, text = "にほん"})
	testing.expect(t, re.composing(&d.rich.panel))
	before := strings.clone(body_text(d.rich), context.temp_allocator)
	host.rich_tools_service(&d.s.ws)
	testing.expect_value(t, body_text(d.rich), before)
	testing.expect_value(t, d.s.ws.quote, quote)

	_ = re.dispatch(&d.rich.panel, {kind = .Commit, text = "にほん"})
	host.rich_tools_service(&d.s.ws)
	host.rich_tools_service(&d.s.ws)
	testing.expect_value(t, strings.count(body_text(d.rich), quote), 1)
	testing.expect_value(t, d.s.ws.quote, "")
}

@(test)
scans_do_not_quote :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	d: Desk
	defer desk_close(t, &d)
	if !desk_open(t, &d) {return}
	before := strings.clone(body_text(d.rich), context.temp_allocator)
	_ = select_page(t, &d, 7, 51)
	testing.expect(t, len(d.s.ws.scans.selection.selection.text) > 0, "the scans pages gave no selection")
	testing.expect_value(t, d.s.ws.quote, "")
	host.rich_tools_service(&d.s.ws)
	testing.expect_value(t, body_text(d.rich), before)
}
