#+build darwin
package main

// Public consumer of odin/document_pdf. It is not a test: it reaches the panel only through
// exported names, mounts a real PDF written to a private directory, composites it with the
// document text on an offscreen Gekko target, reads the final host pixels back at 1x and 2x,
// routes pointer input, edits the document, hides and releases it. It opens no window.

import "core:fmt"
import "core:os"
import dh "emaki:document_host"
import dp "emaki:document_pdf"
import page "emaki:page"
import support "../support"

MARKDOWN :: "intro line\n\n![[a.pdf#page=1]]\n\noutro line\n"
TALL :: [2]int{240, 640}

failures := 0

check :: proc(ok: bool, what: string, loc := #caller_location) {
	if !ok {
		failures += 1
		fmt.eprintfln("document_pdf consumer: FAILED %s (line %d)", what, loc.line)
	}
}

run :: proc() {
	for scale in 1 ..= 2 {
		r: support.Rig
		defer check(support.rig_destroy(&r), "balanced teardown")
		if !support.rig_init(&r, dp.Layout{width = 240, height = 640, scale = f32(scale)}) {
			check(false, "rig init")
			return
		}
		check(support.write_pdf(&r, "a.pdf", support.RED_PX, "ALPHA"), "write pdf")
		check(dp.replace(&r.panel, MARKDOWN) == .None, "replace")
		img, displayed, ok := support.shoot(&r, TALL, scale)
		check(ok && displayed, "the first frame is displayed")
		if !ok {
			return
		}
		check(dp.has_frame(&r.panel), "a current frame enables input")
		id, vis, ready, has := dp.displayed_slot(&r.panel, 0)
		check(has && ready, "one ready PDF slot")
		cx, cy := int(vis.x0 + vis.x1) / 2, int(vis.y0 + vis.y1) / 2
		check(support.px_near(support.px_at(img, cx * scale, cy * scale), support.RED_PX), "the PDF page color is in the host target")
		check(support.ink_count(img, 0, 0, img.w, int(vis.y0) * scale) > 0, "text above the slot")
		check(support.ink_count(img, 0, int(vis.y1) * scale, img.w, img.h) > 0, "text below the slot")

		// Text drag selection transfers the extracted text with identity.
		check(dp.set_tool(&r.panel, id, .Text_Drag) == .None, "set tool")
		// The page is fitted inside the slot, so aim at the bounds of the drawn page color.
		bx0, by0, bx1, by1 := max(int), max(int), min(int), min(int)
		for py in int(vis.y0) ..< int(vis.y1) {
			for px in int(vis.x0) ..< int(vis.x1) {
				if support.px_near(support.px_at(img, px * scale, py * scale), support.RED_PX) {
					bx0, by0, bx1, by1 = min(bx0, px), min(by0, py), max(bx1, px), max(by1, py)
				}
			}
		}
		check(bx1 > bx0 && by1 > by0, "the page color has bounds")
		w, h := f64(bx1 - bx0), f64(by1 - by0)
		down := dp.pointer(&r.panel, dh.Pointer_Phase.Down, f64(bx0) + 0.05 * w, f64(by0) + 0.05 * h)
		check(down.consumed && down.capture != (dp.Capture_Id{}), "down starts a gesture")
		up := dp.pointer(&r.panel, dh.Pointer_Phase.Up, f64(bx0) + 0.95 * w, f64(by0) + 0.22 * h, false, down.capture)
		if sel, has_sel := up.selection.?; has_sel {
			check(len(sel.text) > 0, "the extracted text is not empty")
			eid, has_id := sel.embed_id.?
			check(has_id && eid == id, "the selection carries the element id")
			page.selection_destroy(&sel)
		} else {
			check(false, "selection transferred")
		}

		// Edit: changed bytes at the same path replace every old pixel.
		check(support.write_pdf(&r, "a.pdf", support.BLUE_PX), "rewrite pdf")
		before := dp.generation(&r.panel)
		check(dp.replace(&r.panel, MARKDOWN) == .None, "replace again")
		check(dp.generation(&r.panel) > before && !dp.has_frame(&r.panel), "the replacement retires the frame")
		img, displayed, ok = support.shoot(&r, TALL, scale)
		check(ok && displayed, "the edited frame is displayed")
		check(support.count_whole(img, support.RED_PX) == 0 && support.count_whole(img, support.BLUE_PX) > 1000, "old color absent, new color present")

		// Wheel pans the document and invalidates the frame.
		wr := dp.wheel(&r.panel, f64(cx), f64(cy), 10)
		check(wr.err == .None, "wheel routed")

		// Hide, show and release.
		check(dp.set_visible(&r.panel, false) == .None && !dp.has_frame(&r.panel), "hide invalidates")
		check(dp.set_visible(&r.panel, true) == .None, "show")
		img, displayed, ok = support.shoot(&r, TALL, scale)
		check(ok && displayed, "show then draw displays again")
		check(support.idle(&r), "idle")
		check(dp.close(&r.panel) == .None, "close")
		check(r.acquired == r.dropped && r.acquired > 0, "every lease was dropped")
		fmt.printfln("document_pdf consumer: scale=%d ok", scale)
	}
}

main :: proc() {
	run()
	if failures == 0 {
		fmt.println("document_pdf consumer: ok")
	}
	os.exit(0 if failures == 0 else 1)
}
