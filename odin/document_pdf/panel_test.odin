#+build darwin
#+test
package document_pdf

// Native tests of the mounted PDF panel through the real production Panel: private PDF
// files on disk, the Host, its native Surface and pdf_embed composed over an offscreen
// Gekko device. Every check reads pixels of the final host target back. Expected colors
// come from the generated files, not from the code under test.

import "base:runtime"
import "core:testing"
import "core:time"
import dh "../document_host"
import page "../page"
import pc "../pdf_cache"
import pe "../pdf_embed"

// slot_box is the displayed slot of the first entry, ready or not, in device pixels.
slot_box :: proc(r: ^Rig, scale: int) -> (x0, y0, x1, y1: int, ok: bool) {
	for e in r.panel.entries {
		v := e.shown.visible
		if !irect_empty(v) {
			return int(v.x0) * scale, int(v.y0) * scale, int(v.x1) * scale, int(v.y1) * scale, true
		}
	}
	return 0, 0, 0, 0, false
}

init_rig :: proc(t: ^testing.T, r: ^Rig, l: Layout) -> bool {
	if !rig_init(t, r, l) {
		rig_destroy(t, r)
		return false
	}
	return true
}

@(test)
panel_draws_real_pdf_beside_text_at_1x_and_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		r: Rig
		if !init_rig(t, &r, Layout{width = 240, height = 640, scale = f32(scale)}) {
			return
		}
		defer rig_destroy(t, &r)
		if !testing.expect(t, write_pdf(&r, "a.pdf", RED_PX)) {
			return
		}
		testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
		before := generation(&r.panel)
		img, displayed, ok := shoot(t, &r, WIDE, scale)
		if !ok || !testing.expect(t, displayed, "the first current frame is displayed") {
			return
		}
		testing.expect_value(t, generation(&r.panel), before)
		testing.expect(t, has_frame(&r.panel), "a displayed frame enables input")
		x0, y0, x1, y1, found := slot_box(&r, scale)
		if !testing.expect(t, found, "the slot is placed") {
			return
		}
		cx, cy, _ := shown_center(&r, scale)
		testing.expect(t, px_near(px_at(img, cx, cy), RED_PX), "the PDF page color is composited at the slot center")
		area := (x1 - x0) * (y1 - y0)
		testing.expect(t, count_color(img, RED_PX, x0, y0, x1, y1) > area / 8, "the PDF fills a large part of its slot")
		// Text ink above and below, the page text inside, and guards just outside the slot.
		testing.expect(t, ink_count(img, 0, 0, img.w, y0) > 0, "document text above the slot")
		testing.expect(t, ink_count(img, 0, y1, img.w, img.h) > 0, "document text below the slot")
		band := (y1 - y0) / 3
		nonred := 0
		for y in y0 ..< y0 + band {
			for x in x0 ..< x1 {
				c := px_at(img, x, y)
				if !px_near(c, RED_PX) && !px_near(c, CLEAR_PX, 2) {
					nonred += 1
				}
			}
		}
		testing.expect(t, nonred >= 10, "the page text ink is visible")
		testing.expect_value(t, count_color(img, RED_PX, 0, y1, img.w, y1 + 1), 0)
		testing.expect_value(t, count_color(img, RED_PX, 0, y0 - 1, img.w, y0), 0)
		testing.expect_value(t, r.panel.stats.displayed, 1)
		testing.expect_value(t, displayed_slots(&r.panel), 1)
	}
}

@(test)
panel_origin_and_pane_clip_place_the_pdf_and_guard_its_edges :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		r: Rig
		l := Layout{width = 240, height = 640, scale = f32(scale), origin = {20, 30}, pane = Irect{20, 30, 140, 400}}
		if !init_rig(t, &r, l) {
			return
		}
		defer rig_destroy(t, &r)
		write_pdf(&r, "a.pdf", RED_PX)
		testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
		size := [2]int{300, 700}
		img, displayed, ok := shoot(t, &r, size, scale)
		if !ok || !testing.expect(t, displayed) {
			return
		}
		x0, y0, x1, y1, found := slot_box(&r, scale)
		if !testing.expect(t, found, "the slot survives the pane clip") {
			return
		}
		testing.expect(t, x0 >= 20 * scale && x1 <= 140 * scale && y0 >= 30 * scale && y1 <= 400 * scale, "the visible slot is inside the pane")
		// The page is fitted inside its slot, so probe the center of the painted part of the
		// page, which is the fitted content cut by the clip, not the slot's letterbox.
		snap, serr := pe.snapshot(&r.panel.embeds, r.panel.entries[0].token)
		testing.expect_value(t, serr, pe.Error.None)
		pv := snap.visible_rect
		testing.expect(t, pv.w > 0 && pv.h > 0, "part of the page is inside the pane")
		cx := int(f64(pv.x + pv.w / 2) * f64(scale))
		cy := int(f64(pv.y + pv.h / 2) * f64(scale))
		testing.expect(t, px_near(px_at(img, cx, cy), RED_PX), "the PDF is drawn at the translated place")
		testing.expect_value(t, count_color(img, RED_PX, 140 * scale, 0, img.w, img.h), 0)
		testing.expect_value(t, count_color(img, RED_PX, 0, 400 * scale, img.w, img.h), 0)
		testing.expect_value(t, ink_count(img, 0, 0, 20 * scale, img.h), 0)
		testing.expect_value(t, ink_count(img, 0, 0, img.w, 30 * scale), 0)
		testing.expect(t, ink_count(img, 20 * scale, 30 * scale, 140 * scale, y0) > 0, "document text sits at the origin inside the pane")
		// The input hit uses the same translation: a point in the slot hits, one left of the
		// origin does not.
		cxl, cyl := f64(cx) / f64(scale), f64(cy) / f64(scale)
		testing.expect(t, hit(&r.panel, cxl, cyl) != nil, "pointer hit at the translated slot")
		testing.expect(t, hit(&r.panel, 5, cyl) == nil, "no hit left of the origin")
	}
}

count_whole :: proc(img: Image, rgb: [3]int) -> int {
	return count_color(img, rgb, 0, 0, img.w, img.h)
}

@(test)
panel_edit_delete_undo_and_changed_bytes_replace_pixels :: proc(t: ^testing.T) {
	r: Rig
	if !init_rig(t, &r, Layout{width = 240, height = 640, scale = 1}) {
		return
	}
	defer rig_destroy(t, &r)
	write_pdf(&r, "a.pdf", RED_PX)
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	g0 := generation(&r.panel)
	img, displayed, ok := shoot(t, &r, WIDE, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	testing.expect(t, count_whole(img, RED_PX) > 1000 && count_whole(img, BLUE_PX) == 0, "red page shown")
	// Same path, changed bytes: a fresh generation, no old pixel survives.
	write_pdf(&r, "a.pdf", BLUE_PX)
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	g1 := generation(&r.panel)
	testing.expect(t, g1 > g0, "a replacement advances the generation")
	testing.expect(t, !has_frame(&r.panel), "no displayed frame survives a replacement")
	img, displayed, ok = shoot(t, &r, WIDE, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	testing.expect_value(t, count_whole(img, RED_PX), 0)
	testing.expect(t, count_whole(img, BLUE_PX) > 1000, "the changed bytes are shown")
	testing.expect_value(t, r.acquired, 2)
	// Deletion of the directive.
	testing.expect_value(t, replace(&r.panel, "intro line\n\noutro line\n"), Error.None)
	g2 := generation(&r.panel)
	testing.expect(t, g2 > g1)
	img, displayed, ok = shoot(t, &r, WIDE, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	testing.expect_value(t, count_whole(img, RED_PX) + count_whole(img, BLUE_PX), 0)
	testing.expect_value(t, displayed_slots(&r.panel), 0)
	testing.expect(t, ink_count(img, 0, 0, img.w, img.h) > 0, "the text remains")
	// Undo restores the earlier text with the earlier file contents and a fresh generation.
	write_pdf(&r, "a.pdf", RED_PX)
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	testing.expect(t, generation(&r.panel) > g2, "undo is a fresh snapshot, not a revived generation")
	img, displayed, ok = shoot(t, &r, WIDE, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	testing.expect(t, count_whole(img, RED_PX) > 1000 && count_whole(img, BLUE_PX) == 0, "the restored page is shown")
	// A rejected staging keeps the old pair: invalid UTF-8 never reaches the Host.
	bad := "ok \xff"
	testing.expect_value(t, replace(&r.panel, bad), Error.Invalid)
	img, displayed, ok = shoot(t, &r, WIDE, 1)
	testing.expect(t, ok && displayed && count_whole(img, RED_PX) > 1000, "the old document is still drawable")
}

@(test)
panel_invalid_resources_fall_back_and_recover :: proc(t: ^testing.T) {
	r: Rig
	if !init_rig(t, &r, Layout{width = 240, height = 1400, scale = 1}) {
		return
	}
	defer rig_destroy(t, &r)
	tall := [2]int{240, 1400}
	// Missing file: the clipped placeholder, no PDF and no capture.
	testing.expect_value(t, replace(&r.panel, "x\n\n![[missing.pdf#page=1]]\n\ny\n"), Error.None)
	img, displayed, ok := shoot(t, &r, tall, 1)
	if !ok || !testing.expect(t, displayed, "a fallback frame is still a current frame") {
		return
	}
	x0, y0, x1, y1, found := slot_box(&r, 1)
	if !testing.expect(t, found) {
		return
	}
	testing.expect(t, count_color(img, PLACEHOLDER_PX, x0, y0, x1, y1) > (x1 - x0) * (y1 - y0) / 2, "placeholder fills the slot")
	testing.expect_value(t, displayed_slots(&r.panel), 0)
	pr := pointer(&r.panel, .Down, f64((x0 + x1) / 2), f64((y0 + y1) / 2))
	testing.expect(t, pr.capture == Capture_Id{} && pr.selection == nil, "the placeholder has no PDF hit")
	testing.expect_value(t, r.acquired, 0)
	// Corrupt bytes and a page past the end.
	rig_write(&r, "bad.pdf", transmute([]u8)string("this is not a pdf"))
	testing.expect_value(t, replace(&r.panel, "x\n\n![[bad.pdf#page=1]]\n\ny\n"), Error.None)
	img, displayed, ok = shoot(t, &r, tall, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	x0, y0, x1, y1, _ = slot_box(&r, 1)
	testing.expect(t, count_color(img, PLACEHOLDER_PX, x0, y0, x1, y1) > 100, "a corrupt file draws the placeholder")
	write_pdf(&r, "a.pdf", RED_PX)
	testing.expect_value(t, replace(&r.panel, "x\n\n![[a.pdf#page=9]]\n\ny\n"), Error.None)
	img, displayed, ok = shoot(t, &r, tall, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	x0, y0, x1, y1, _ = slot_box(&r, 1)
	testing.expect(t, count_color(img, PLACEHOLDER_PX, x0, y0, x1, y1) > 100, "an out of range page draws the placeholder")
	testing.expect_value(t, count_whole(img, RED_PX), 0)
	// Second slot fails while the first draws: one valid page and one corrupt file.
	testing.expect_value(t, replace(&r.panel, "x\n\n![[a.pdf#page=1]]\n\nmiddle\n\n![[bad.pdf#page=1]]\n\ny\n"), Error.None)
	img, displayed, ok = shoot(t, &r, tall, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	testing.expect(t, count_whole(img, RED_PX) > 1000, "the first slot still draws its page")
	testing.expect(t, count_whole(img, PLACEHOLDER_PX) > 100, "the second slot draws the placeholder")
	// Recovery: the missing file appears and the same directive now draws its page.
	write_pdf(&r, "missing.pdf", YELLOW_PX)
	testing.expect_value(t, replace(&r.panel, "x\n\n![[missing.pdf#page=1]]\n\ny\n"), Error.None)
	img, displayed, ok = shoot(t, &r, tall, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	testing.expect(t, count_whole(img, YELLOW_PX) > 1000 && count_whole(img, PLACEHOLDER_PX) == 0, "recovery draws the page")
}

@(test)
panel_refuses_stale_frames_and_input_after_invalidation :: proc(t: ^testing.T) {
	r: Rig
	if !init_rig(t, &r, Layout{width = 240, height = 640, scale = 1}) {
		return
	}
	defer rig_destroy(t, &r)
	write_pdf(&r, "a.pdf", RED_PX)
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	// A frame drawn before a replacement is refused at submit.
	run, err := run_begin(t, &r, WIDE, 1)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	_, displayed, ok := run_finish(t, &r, run)
	testing.expect(t, !ok && !displayed, "a stale frame is refused")
	testing.expect_value(t, r.panel.stats.refused_stale, 1)
	testing.expect(t, !has_frame(&r.panel))
	pr := pointer(&r.panel, .Down, 100, 100)
	testing.expect(t, pr.err == .No_Frame && !pr.consumed, "no current frame means no PDF input")
	// A frame whose completion is delayed across a change never becomes the displayed one.
	run, err = run_begin(t, &r, WIDE, 1)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	hook :: proc(user: rawptr) {
		rig := (^Rig)(user)
		replace(&rig.panel, PAGE_MD)
	}
	_, displayed, ok = run_finish(t, &r, run, hook, &r)
	testing.expect(t, ok && !displayed, "completion after a change is not displayed")
	testing.expect(t, !has_frame(&r.panel))
	// The next draw is current again.
	_, displayed, ok = shoot(t, &r, WIDE, 1)
	testing.expect(t, ok && displayed && has_frame(&r.panel))
	// A gesture is cancelled by a configure and its late up is refused, even after a new down.
	tok := r.panel.entries[0].token
	testing.expect_value(t, pe.set_tool(&r.panel.embeds, tok, .Text_Drag), pe.Error.None)
	cx, cy, _ := shown_center(&r, 1)
	down := pointer(&r.panel, .Down, f64(cx), f64(cy))
	testing.expect(t, down.consumed && down.capture != Capture_Id{}, "a down on the PDF starts a gesture")
	testing.expect_value(t, configure(&r.panel, Layout{width = 240, height = 640, scale = 1}), Error.None)
	late := pointer(&r.panel, .Up, f64(cx), f64(cy), false, down.capture)
	testing.expect(t, !late.consumed && late.err != .None && late.selection == nil, "a late up after invalidation is refused")
	_, displayed, ok = shoot(t, &r, WIDE, 1)
	testing.expect(t, ok && displayed)
	testing.expect_value(t, pe.set_tool(&r.panel.embeds, r.panel.entries[0].token, .Text_Drag), pe.Error.None)
	second := pointer(&r.panel, .Down, f64(cx), f64(cy))
	testing.expect(t, second.consumed && second.capture != down.capture, "a new gesture has its own capture")
	stale := pointer(&r.panel, .Up, f64(cx), f64(cy), false, down.capture)
	testing.expect(t, !stale.consumed && stale.err == .Stale, "the old capture is refused after another down")
	end := pointer(&r.panel, .Up, f64(cx), f64(cy), false, second.capture)
	testing.expect(t, end.err == .None, "the current capture ends normally")
	if sel, has := end.selection.?; has {
		page.selection_destroy(&sel)
	}
}

@(test)
panel_pointer_selection_carries_identity_and_text_handoff :: proc(t: ^testing.T) {
	r: Rig
	if !init_rig(t, &r, Layout{width = 240, height = 640, scale = 1}) {
		return
	}
	defer rig_destroy(t, &r)
	write_pdf(&r, "a.pdf", RED_PX, "ALPHA")
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	_, displayed, ok := shoot(t, &r, WIDE, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	e := r.panel.entries[0]
	testing.expect_value(t, pe.set_tool(&r.panel.embeds, e.token, .Text_Drag), pe.Error.None)
	snap, serr := pe.snapshot(&r.panel.embeds, e.token)
	testing.expect_value(t, serr, pe.Error.None)
	c := snap.content
	at :: proc(c: pe.Rect, fx, fy: f32) -> (f64, f64) {
		return f64(c.x + fx * c.w), f64(c.y + fy * c.h)
	}
	x0, y0 := at(c, 0.05, 0.05)
	x1, y1 := at(c, 0.95, 0.22)
	down := pointer(&r.panel, .Down, x0, y0)
	testing.expect(t, down.consumed && down.capture != Capture_Id{}, "the down is consumed by the embed")
	mid := pointer(&r.panel, .Drag, (x0 + x1) / 2, (y0 + y1) / 2, false, down.capture)
	testing.expect(t, mid.consumed || mid.err == .None)
	// The up lands outside the slot: the gesture still ends on its own capture.
	up := pointer(&r.panel, .Up, x1, y1, false, down.capture)
	testing.expect_value(t, up.err, Error.None)
	sel, has := up.selection.?
	if !testing.expect(t, has, "the gesture transfers an owned selection once") {
		return
	}
	defer page.selection_destroy(&sel)
	testing.expect(t, len(sel.text) > 0 && contains(sel.text, "ALPHA"), "the extracted text comes from the real PDF")
	id, has_id := sel.embed_id.?
	testing.expect(t, has_id && id == e.id, "the selection carries the element id")
	testing.expect_value(t, sel.abs_page, u32(0))
	testing.expect(t, sel.source_rev != 0, "the selection carries the source identity")
	// Edge misses and text handoff: a down on the document text goes to the Surface.
	miss := pointer(&r.panel, .Down, 2, 2)
	testing.expect(t, miss.capture == Capture_Id{} && miss.selection == nil, "text is not a PDF hit")
	testing.expect_value(t, miss.host.err, dh.Error.None)
	testing.expect(t, miss.consumed, "the text received the down")
	// The selection change invalidated the frame, so more input waits for the redraw.
	after := pointer(&r.panel, .Up, 2, 2)
	testing.expect(t, after.err == .No_Frame, "input waits for a fresh frame after a selection change")
}

contains :: proc(s, sub: string) -> bool {
	for i in 0 ..= len(s) - len(sub) {
		if s[i:i + len(sub)] == sub {
			return true
		}
	}
	return false
}

@(test)
panel_hide_show_release_and_close_retire_resources :: proc(t: ^testing.T) {
	r: Rig
	if !init_rig(t, &r, Layout{width = 240, height = 640, scale = 1}) {
		return
	}
	defer rig_destroy(t, &r)
	write_pdf(&r, "a.pdf", RED_PX)
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	img, displayed, ok := shoot(t, &r, WIDE, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	testing.expect(t, count_whole(img, RED_PX) > 1000)
	g := generation(&r.panel)
	testing.expect_value(t, set_visible(&r.panel, false), Error.None)
	testing.expect(t, !has_frame(&r.panel) && generation(&r.panel) > g, "hide invalidates at once")
	hidden := pointer(&r.panel, .Down, 100, 100)
	testing.expect(t, !hidden.consumed && hidden.err != .None, "a hidden panel takes no PDF input")
	_, derr := draw(&r.panel, {}, {})
	testing.expect_value(t, derr, Error.Hidden)
	testing.expect_value(t, set_visible(&r.panel, true), Error.None)
	testing.expect(t, !has_frame(&r.panel), "show needs a fresh draw")
	img, displayed, ok = shoot(t, &r, WIDE, 1)
	testing.expect(t, ok && displayed && count_whole(img, RED_PX) > 1000, "show then draw displays the PDF again")
	// Release in flight: close is busy while a frame is outstanding and retains every owner.
	run, err := run_begin(t, &r, WIDE, 1)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	testing.expect_value(t, close(&r.panel), Error.Busy)
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.Closed)
	run_abandon(t, &r, run)
	rig_wait_idle(t, &r)
	testing.expect_value(t, close(&r.panel), Error.None)
	testing.expect_value(t, close(&r.panel), Error.None) // idempotent
	testing.expect_value(t, r.acquired, r.dropped)
	testing.expect(t, r.acquired >= 1, "the lease was actually acquired")
	// A closed panel is inert and a cleared host redraw is a different panel.
	pr := pointer(&r.panel, .Down, 1, 1)
	testing.expect_value(t, pr.err, Error.Closed)
}

@(test)
panel_book_navigation_wheel_and_bounded_readiness :: proc(t: ^testing.T) {
	r: Rig
	if !init_rig(t, &r, Layout{width = 240, height = 640, scale = 1}) {
		return
	}
	defer rig_destroy(t, &r)
	write_pdf(&r, "b.pdf", RED_PX, "BOOK")
	testing.expect_value(t, replace(&r.panel, "intro\n\n![[b.pdf#pages=1-3]]\n\nend\n"), Error.None)
	wait_for :: proc(t: ^testing.T, r: ^Rig, rgb: [3]int, other: [3]int) -> (Image, bool) {
		start := time.tick_now()
		for time.duration_seconds(time.tick_since(start)) < 20 {
			img, displayed, ok := shoot(t, r, WIDE, 1)
			if !ok {
				return {}, false
			}
			if displayed && count_whole(img, rgb) > 1000 && count_whole(img, other) == 0 {
				return img, true
			}
			time.sleep(5 * time.Millisecond)
		}
		return {}, false
	}
	if _, ok := wait_for(t, &r, RED_PX, GREEN_PX); !testing.expect(t, ok, "the book first page appears within the bounded wait") {
		return
	}
	testing.expect_value(t, r.panel.entries[0].kind, "pdf-book")
	// Navigation: choosing the second page replaces the first on screen.
	testing.expect_value(t, choose_page(&r.panel, r.panel.entries[0].id, 1), Error.None)
	if _, ok := wait_for(t, &r, GREEN_PX, RED_PX); !testing.expect(t, ok, "page two replaces page one") {
		return
	}
	// A wheel over the book bubbles to the document pan when the book cannot scroll.
	cx, cy, _ := shown_center(&r, 1)
	wr := wheel(&r.panel, f64(cx), f64(cy), 10)
	testing.expect(t, wr.err == .None, "the wheel is routed")
	testing.expect(t, !wr.consumed || wr.redraw, "a consumed pan or scroll asks for a redraw")
	// Release during loading: close right after a replacement drains and balances.
	testing.expect_value(t, replace(&r.panel, "x\n\n![[b.pdf#pages=2-3]]\n\ny\n"), Error.None)
	run, err := run_begin(t, &r, WIDE, 1)
	if testing.expect_value(t, err, Error.None) {
		run_abandon(t, &r, run)
	}
}

@(test)
panel_upload_failure_falls_back_then_recovers_without_leaks :: proc(t: ^testing.T) {
	r: Rig
	if !init_rig(t, &r, Layout{width = 240, height = 640, scale = 1}) {
		return
	}
	defer rig_destroy(t, &r)
	write_pdf(&r, "a.pdf", RED_PX)
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	img, displayed, ok := shoot(t, &r, WIDE, 1)
	if !ok || !testing.expect(t, displayed) || !testing.expect(t, count_whole(img, RED_PX) > 1000) {
		return
	}
	uploads := r.panel.embeds.gstats.uploads
	testing.expect_value(t, pe.gpu_inject(&r.panel.embeds, pe.Gpu_Inject{fail_upload_at = uploads + 1}), pe.Error.None)
	img, displayed, ok = shoot(t, &r, WIDE, 1)
	if !ok || !testing.expect(t, displayed, "a failed upload still yields a current frame") {
		return
	}
	testing.expect_value(t, r.panel.embeds.gstats.upload_failures, 1)
	testing.expect_value(t, count_whole(img, RED_PX), 0)
	testing.expect(t, count_whole(img, PLACEHOLDER_PX) > 1000, "the placeholder replaces the failed upload")
	img, displayed, ok = shoot(t, &r, WIDE, 1)
	testing.expect(t, ok && displayed && count_whole(img, RED_PX) > 1000, "the next draw recovers")
	panel_render_failures_keep_their_class(t, &r)
}

// A current page job that fails to render reaches the panel's caller with its own class. A
// close that meets the failure is Busy and keeps every owner; the next one succeeds.
panel_render_failures_keep_their_class :: proc(t: ^testing.T, r: ^Rig) {
	published, tres := page.cancel_token_create(context.allocator)
	if !testing.expect_value(t, tres, page.Resource_Error.None) {
		return
	}
	// Deferred first, so it runs after the consumer release has drained the render worker.
	defer page.cancel_token_release(&published)
	// lifetime: this frame owns script and the token cell. The worker borrows both until
	// the release of the only consumer returns.
	script := Script_Source{published = published}
	id, res := pc.cache_register(&r.cache, page.Page_Source{state = &script, table = &script_table})
	if !testing.expect_value(t, res, page.Resource_Error.None) {
		return
	}
	defer pc.cache_release_consumer(&r.cache, id)
	for want, pg in ([?]Error{.Overflow, .Out_Of_Memory}) {
		key := pc.Cache_Key{source_id = SCRIPT_ID, page = u32(pg), width_px = 100}
		if !testing.expect_value(t, pc.cache_request(&r.cache, id, {key}), page.Resource_Error.None) {
			return
		}
		left, err := poll(&r.panel)
		for start := time.tick_now(); err == .None && time.duration_seconds(time.tick_since(start)) < 60; {
			time.sleep(500 * time.Microsecond)
			left, err = poll(&r.panel)
		}
		if !testing.expect_value(t, err, want) {
			return
		}
		testing.expect_value(t, left, 0)
		testing.expect(t, pc.inspect(pc.cache_core(&r.cache), key).lookup != .Pending, "the failed job is retired")
		left, err = poll(&r.panel)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, left, 0)
	}
	// The one worker renders in page order and publishes a result before it starts the next
	// page, so the failure of page 2 waits for a poll once page 3 has started.
	keys := []pc.Cache_Key{{source_id = SCRIPT_ID, page = 2, width_px = 100}, {source_id = SCRIPT_ID, page = 3, width_px = 100}}
	if !testing.expect_value(t, pc.cache_request(&r.cache, id, keys), page.Resource_Error.None) {
		return
	}
	for start := time.tick_now(); !page.cancel_token_is_cancelled(published); {
		if time.duration_seconds(time.tick_since(start)) >= 60 {
			testing.expect(t, false, "the render worker did not reach page 3")
			return
		}
		time.sleep(500 * time.Microsecond)
	}
	acquired := r.acquired
	testing.expect_value(t, close(&r.panel), Error.Busy)
	testing.expect_value(t, r.acquired, acquired)
	testing.expect(t, r.panel.self != nil, "a busy close keeps the panel")
	testing.expect_value(t, close(&r.panel), Error.None)
}

SCRIPT_ID :: u64(0x5C819)

// Read by the render worker and never written after registration.
Script_Source :: struct {
	published: page.Cancel_Token, // borrowed; page 3 signals it
}

script_table := page.Page_Source_Table {
	source_id  = proc(raw: rawptr) -> u64 {return SCRIPT_ID},
	page_count = proc(raw: rawptr) -> u32 {return 4},
	page_meta  = proc(raw: rawptr, pg: u32) -> (page.Page_Meta, bool) {return {width = 400, height = 300}, true},
	render     = proc(raw: rawptr, pg, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
		switch pg {
		case 0, 2:
			return {}, {}, .Overflow
		case 1:
			return {}, {}, .Out_Of_Memory
		}
		page.cancel_token_cancel((^Script_Source)(raw).published)
		return {}, {}, .None
	},
}

@(test)
panel_scale_resize_and_pan_invalidate_and_redraw_pixels :: proc(t: ^testing.T) {
	r: Rig
	if !init_rig(t, &r, Layout{width = 240, height = 200, scale = 1}) {
		return
	}
	defer rig_destroy(t, &r)
	write_pdf(&r, "a.pdf", RED_PX)
	testing.expect_value(t, replace(&r.panel, PAGE_MD), Error.None)
	small := [2]int{240, 200}
	img, displayed, ok := shoot(t, &r, small, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	_, y0, _, _, found := slot_box(&r, 1)
	if !testing.expect(t, found, "the slot is placed before panning") {
		return
	}
	// Pan: a wheel over plain document text invalidates and the next frame moves the slot.
	g := generation(&r.panel)
	wr := wheel(&r.panel, 5, 5, 40)
	testing.expect(t, wr.err == .None && wr.consumed && wr.redraw, "the document pan is consumed with a redraw")
	testing.expect(t, generation(&r.panel) > g, "a pan advances the generation")
	testing.expect(t, !has_frame(&r.panel), "no displayed frame survives a pan")
	testing.expect(t, pointer(&r.panel, .Down, 100, 100).err == .No_Frame, "input waits for the panned frame")
	img, displayed, ok = shoot(t, &r, small, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	y0p: int
	_, y0p, _, _, found = slot_box(&r, 1)
	testing.expect(t, found && y0p < y0, "the slot moved up with the pan")
	testing.expect(t, count_whole(img, RED_PX) > 500, "the PDF is still composited after the pan")
	// Scale change: the same document at 2x is a fresh generation and 2x pixels.
	g = generation(&r.panel)
	testing.expect_value(t, configure(&r.panel, Layout{width = 240, height = 200, scale = 2}), Error.None)
	testing.expect(t, generation(&r.panel) > g && !has_frame(&r.panel), "a scale change invalidates")
	img, displayed, ok = shoot(t, &r, small, 2)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	testing.expect_value(t, img.w, 480)
	testing.expect(t, count_whole(img, RED_PX) > 2000, "the PDF is drawn at the new scale")
	testing.expect(t, has_frame(&r.panel), "the redraw is current")
	// A narrower layout shrinks the slot in the next frame.
	_, _, wx1, _, _ := slot_box(&r, 1)
	testing.expect_value(t, configure(&r.panel, Layout{width = 120, height = 200, scale = 1}), Error.None)
	_, displayed, ok = shoot(t, &r, {120, 200}, 1)
	if !ok || !testing.expect(t, displayed) {
		return
	}
	nx1: int
	_, _, nx1, _, found = slot_box(&r, 1)
	testing.expect(t, found && nx1 <= 120 && nx1 < wx1, "the slot follows the narrower layout")
}
