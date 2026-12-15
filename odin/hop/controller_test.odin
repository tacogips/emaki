#+build darwin
#+test
package hop

// Editor integration and Metal overlay tests: an actual editor.Engine and
// metalview.View drive the controller, and the overlay is verified against pixels
// read back from a real offscreen Metal target at 1x and 2x.

import "core:math"
import "core:mem"
import "core:testing"
import "../document"
import "../editor"
import mv "../metalview"
import text "../../vendor/gekko/text"

// Badge boxes (target points) predicted independently from the document, a fresh
// display map, text.caret_at on the view's own row line, the row band and a freshly
// shaped suffix. Also checks Target.x against the independent caret.
predict_boxes :: proc(t: ^testing.T, h: ^Harness) -> (boxes: [dynamic]Box, ok: bool) {
	view := &h.view
	content := mv.committed_content(view)
	scroll := editor.engine_scroll_top(&h.eng)
	doc := editor.engine_doc(&h.eng)
	st := h.ctl.style
	for i in 0 ..< session_count(&h.ctl.s) {
		tg, _ := session_target(&h.ctl.s, i)
		suffix := session_suffix(&h.ctl.s, i)
		line := document.document_line_text(doc, tg.row)
		rng := document.document_line_range(doc, tg.row)
		has_lf := tg.row + 1 < document.document_line_count(doc)
		dmap: mv.Display_Map
		if !testing.expect_value(t, mv.display_map_init(&dmap, line, has_lf), mv.Display_Error.None) {
			return boxes, false
		}
		defer mv.display_map_destroy(&dmap)
		ln := mv.row_line(view, tg.row)
		if !testing.expect(t, ln != nil, "resident row line") {
			return boxes, false
		}
		caret, cerr := text.caret_at(ln, mv.display_of_source(&dmap, int(tg.byte - rng.from)))
		testing.expect_value(t, cerr, text.Error.None)
		testing.expectf(t, abs(f64(tg.x) - caret.x) < 0.01, "Target.x %v vs independent caret %v", tg.x, caret.x)

		label := rune_string(suffix)
		sl: text.Line
		if !testing.expect_value(
			t,
			text.line_init(&sl, label, mv.view_family(view), mv.view_font_size(view)),
			text.Error.None,
		) {
			return boxes, false
		}
		defer text.line_destroy(&sl)
		top, hgt := mv.row_band(&h.eng.hm, content.top, scroll, tg.row)
		bw := sl.metrics.advance + 2 * f64(st.pad_x)
		bh := min(f64(hgt), sl.metrics.height + 2 * f64(st.pad_y))
		append(
			&boxes,
			Box{x = f64(content.left) + caret.x, y = f64(top) + (f64(hgt) - bh) / 2, w = bw, h = bh},
		)
	}
	free_all(context.temp_allocator)
	return boxes, true
}

box_pixels :: proc(b: Box, scale: int, grow: int) -> (x0, y0, x1, y1: int) {
	s := f64(scale)
	return int(math.floor(b.x * s)) - grow,
		int(math.floor(b.y * s)) - grow,
		int(math.ceil((b.x + b.w) * s)) + grow,
		int(math.ceil((b.y + b.h) * s)) + grow
}

boxes_overlap :: proc(a, b: Box) -> bool {
	return a.x < b.x + b.w && b.x < a.x + a.w && a.y < b.y + b.h && b.y < a.y + a.h
}

// Compares an overlay frame with the base frame of the same state: unchanged pixels
// outside every predicted badge, a filled badge at each unobstructed predicted box and
// real glyph ink inside it. Returns the number of boxes whose fill was verified.
check_overlay :: proc(
	t: ^testing.T,
	h: ^Harness,
	p: mv.Prepare_Params,
	base, hop_img: Image,
	scale: int,
) -> int {
	boxes, ok := predict_boxes(t, h)
	defer delete(boxes)
	if !ok {
		return 0
	}
	if len(boxes) == 0 {
		testing.expect(t, images_equal(base, hop_img), "no labels: frame equals the base")
		return 0
	}
	if !testing.expect(t, base.w == hop_img.w && base.h == hop_img.h, "same extent") {
		return 0
	}
	// unchanged outside every predicted region
	differs := 0
	for y in 0 ..< base.h {
		for x in 0 ..< base.w {
			if px(base, x, y) == px(hop_img, x, y) {
				continue
			}
			inside := false
			for b in boxes {
				x0, y0, x1, y1 := box_pixels(b, scale, 2)
				if x >= x0 && x < x1 && y >= y0 && y < y1 {
					inside = true
					break
				}
			}
			if !inside {
				testing.expectf(t, false, "pixel (%d,%d) changed outside every badge", x, y)
				return 0
			}
			differs += 1
		}
	}
	testing.expect(t, differs > 0, "the overlay changed pixels")

	clip, clip_ok := visible_clip(&h.view, p)
	testing.expect(t, clip_ok)
	fill := style_default().fill
	want := [4]int{c8(fill[0]), c8(fill[1]), c8(fill[2]), 255}
	verified := 0
	for b, i in boxes {
		inside := b.x >= f64(clip.left) && b.y >= f64(clip.top) && b.x + b.w <= f64(clip.left + clip.width) &&
			b.y + b.h <= f64(clip.top + clip.height)
		clear_of_others := true
		for o, j in boxes {
			if i != j && boxes_overlap(b, o) {
				clear_of_others = false
			}
		}
		if !inside || !clear_of_others {
			continue
		}
		x0, y0, x1, y1 := box_pixels(b, scale, 0)
		got := px(hop_img, x0 + 1, (y0 + y1) / 2)
		if !testing.expectf(t, near(got, want), "badge %d fill: got %v want %v", i, got, want) {
			continue
		}
		ink := 0
		for y in y0 ..< y1 {
			for x in x0 + 2 * scale ..< x1 - 2 * scale {
				c := px(hop_img, x, y)
				if c[0] < 150 && c[1] < 150 { // black ink over the yellow fill
					ink += 1
				}
			}
		}
		testing.expectf(t, ink > 0, "badge %d has glyph ink", i)
		verified += 1
	}
	return verified
}

@(test)
test_overlay_readback_narrowing_and_cancel_1x_2x :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		if !harness_init(t, &h, "alpha beta gamma\ndelta epsilon zeta\neta theta iota", "abc") {return}
		defer harness_destroy(&h)
		p := params_for(220, 100, scale)
		if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}

		base, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&base)

		out, err := controller_start(&h.ctl, .Word, p)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, out.handled && out.redraw, "start is handled and requests a redraw")
		testing.expect_value(t, controller_phase(&h.ctl), Phase.Choosing)
		testing.expect_value(t, session_count(&h.ctl.s), uint(8))
		full, ok2 := render(t, &h, p)
		if !ok2 {return}
		defer image_destroy(&full)
		verified := check_overlay(t, &h, p, base, full, scale)
		testing.expectf(t, verified >= 3, "at least three badges verified at %dx, got %d", scale, verified)

		// narrow by one key: only the three labels sharing the prefix remain, as suffixes
		out, err = controller_feed(&h.ctl, 'a', p)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, out.handled, "narrowing is consumed")
		testing.expect_value(t, out.result.kind, Result_Kind.Pending)
		testing.expect_value(t, session_count(&h.ctl.s), uint(3))
		narrow, ok3 := render(t, &h, p)
		if !ok3 {return}
		defer image_destroy(&narrow)
		check_overlay(t, &h, p, base, narrow, scale)
		testing.expect(t, !images_equal(full, narrow), "narrowing changes the frame")

		// cancel restores the base frame
		out = controller_cancel(&h.ctl)
		testing.expect(t, out.handled && out.redraw)
		testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)
		restored, ok4 := render(t, &h, p)
		if !ok4 {return}
		defer image_destroy(&restored)
		testing.expect(t, images_equal(base, restored), "base restored after cancellation")
		// repeated cancel is harmless and unhandled
		out = controller_cancel(&h.ctl)
		testing.expect(t, !out.handled && !out.redraw)
	}
}

@(test)
test_overlay_clipping_offset_bounds_tabs_and_partial_rows :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		h: Harness
		src := "\tone two three four five six seven\n\tsix seven eight nine ten eleven\n\talpha beta gamma delta\nlast one two"
		if !harness_init(t, &h, src, "abc") {return}
		defer harness_destroy(&h)
		editor.engine_set_viewport_height(&h.eng, 60) // scroll range = total height - 60
		editor.engine_scroll_to(&h.eng, 10) // partial top row
		testing.expect_value(t, editor.engine_scroll_top(&h.eng), f32(10))
		p := params_for(160, 80, scale)
		p.bounds = {20, 10, 120, 60} // gutter x 20..60, content x 60..140, y 10..70
		if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
		base, ok := render(t, &h, p)
		if !ok {return}
		defer image_destroy(&base)
		out, err := controller_start(&h.ctl, .Word, p)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, out.handled)
		if controller_phase(&h.ctl) != .Choosing {
			testing.expectf(t, false, "expected labels, got %v", controller_phase(&h.ctl))
			return
		}
		clip, clip_ok := visible_clip(&h.view, p)
		testing.expect(t, clip_ok)
		content := mv.committed_content(&h.view)
		first_row := false
		for i in 0 ..< session_count(&h.ctl.s) {
			tg, _ := session_target(&h.ctl.s, i)
			ax := content.left + tg.x
			testing.expectf(t, ax >= clip.left && ax < clip.left + clip.width, "anchor x %v inside the horizontal clip", ax)
			top, hgt := mv.row_band(&h.eng.hm, content.top, editor.engine_scroll_top(&h.eng), tg.row)
			testing.expect(t, top + hgt > clip.top && top < clip.top + clip.height, "row band intersects the clip")
			if tg.row == 0 {
				first_row = true
				testing.expect(t, top < clip.top, "row 0 is only partially visible")
			}
		}
		testing.expect(t, first_row, "the partially visible top row yields targets")
		img, ok2 := render(t, &h, p)
		if !ok2 {return}
		defer image_destroy(&img)
		check_overlay(t, &h, p, base, img, scale)
		// nothing outside the editor bounds changed
		s := scale
		bad := 0
		for y in 0 ..< img.h {
			for x in 0 ..< img.w {
				inb := x >= 20 * s && x < 140 * s && y >= 10 * s && y < 70 * s
				if !inb && px(img, x, y) != px(base, x, y) {
					bad += 1
				}
			}
		}
		testing.expect_value(t, bad, 0)
		controller_cancel(&h.ctl)
	}
}

@(test)
test_selection_collapses_on_jump_without_edit_or_history :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha beta gamma", "abc") {return}
	defer harness_destroy(&h)
	p := params_for(220, 60, 1)
	if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
	rev := editor.engine_revision(&h.eng)
	dirty := editor.engine_is_dirty(&h.eng)
	editor.engine_set_selection(&h.eng, document.selection_make(0, 5)) // a real range

	out, err := controller_start(&h.ctl, .Word, p)
	testing.expect_value(t, err, Error.None)
	// word starts 0, 6, 11 (the head 5 is not a start) -> labels a, b, c
	testing.expect_value(t, session_phase(&h.ctl.s), Phase.Choosing)
	testing.expect_value(t, session_count(&h.ctl.s), uint(3))
	testing.expect(t, out.handled)
	testing.expect(t, !out.selection_changed, "no move before the label completes")
	out, err = controller_feed(&h.ctl, 'b', p)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, out.result.kind, Result_Kind.Jump)
	testing.expect(t, out.selection_changed && out.handled && out.redraw)
	sel := editor.engine_selection(&h.eng)
	testing.expect_value(t, sel.anchor, sel.head)
	testing.expect_value(t, sel.head, out.result.byte)
	testing.expect_value(t, editor.engine_revision(&h.eng), rev)
	testing.expect_value(t, editor.engine_is_dirty(&h.eng), dirty)
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)

	// an immediate singleton jumps without ever showing labels
	h2: Harness
	if !harness_init(t, &h2, "xy ab", "abc") {return}
	defer harness_destroy(&h2)
	p2 := params_for(160, 60, 1)
	if !testing.expect_value(t, mv.prepare(&h2.view, p2), mv.Error.None) {return}
	out, err = controller_start(&h2.ctl, .Word, p2)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, out.result.kind, Result_Kind.Jump)
	testing.expect_value(t, out.result.byte, uint(3))
	testing.expect(t, out.selection_changed)
	testing.expect_value(t, editor.engine_selection(&h2.eng).head, uint(3))

	// Char: waits for its query (no labels), then jumps on a single match
	h3: Harness
	if !harness_init(t, &h3, "a b c d e f", "abc") {return}
	defer harness_destroy(&h3)
	p3 := params_for(200, 60, 1)
	if !testing.expect_value(t, mv.prepare(&h3.view, p3), mv.Error.None) {return}
	base, ok := render(t, &h3, p3)
	if !ok {return}
	defer image_destroy(&base)
	out, err = controller_start(&h3.ctl, .Char, p3)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, controller_phase(&h3.ctl), Phase.Await_Query)
	testing.expect(t, !out.redraw && !out.selection_changed, "awaiting a query draws nothing")
	waiting, ok2 := render(t, &h3, p3)
	if !ok2 {return}
	defer image_destroy(&waiting)
	testing.expect(t, images_equal(base, waiting), "no labels while awaiting the query")
	out, err = controller_feed(&h3.ctl, 'e', p3)
	testing.expect_value(t, out.result.kind, Result_Kind.Jump)
	testing.expect_value(t, editor.engine_selection(&h3.eng).head, uint(8))

	// Escape: cancels without moving the selection
	_, err = controller_start(&h3.ctl, .Word, p3)
	testing.expect_value(t, err, Error.None)
	before := editor.engine_selection(&h3.eng)
	out = controller_cancel(&h3.ctl)
	testing.expect(t, out.handled && out.redraw)
	testing.expect_value(t, editor.engine_selection(&h3.eng), before)
	// idle input is left unhandled
	out, err = controller_feed(&h3.ctl, 'a', p3)
	testing.expect(t, !out.handled)
	testing.expect_value(t, err, Error.None)
}

@(test)
test_edits_scroll_resize_and_invalid_input_invalidate_the_session :: proc(t: ^testing.T) {
	Case :: enum {
		Edit,
		Undo,
		Redo,
		Equal_Replacement,
		Scroll,
		Resize,
		Invalid_Scalar,
	}
	for c in Case {
		h: Harness
		// eight rows (160 points) in a 100 point viewport so that scrolling is possible
		many := "alpha beta gamma delta\nepsilon zeta eta theta\niota kappa\nlambda mu nu\nxi omicron pi\nrho sigma tau\nupsilon phi chi\npsi omega"
		if !harness_init(t, &h, many, "abc") {return}
		defer harness_destroy(&h)
		editor.engine_set_viewport_height(&h.eng, 100)
		p := params_for(220, 100, 1)
		if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
		// history for undo/redo cases
		if c == .Undo || c == .Redo {
			editor.engine_set_selection(&h.eng, document.selection_cursor(0))
			_, ierr := editor.engine_insert_text(&h.eng, "q ")
			testing.expect_value(t, ierr, editor.Error.None)
			if c == .Redo {
				_, uerr := editor.engine_undo(&h.eng)
				testing.expect_value(t, uerr, editor.Error.None)
			}
			testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None)
		}
		_, err := controller_start(&h.ctl, .Word, p)
		testing.expect_value(t, err, Error.None)
		if !testing.expect_value(t, controller_phase(&h.ctl), Phase.Choosing) {return}
		sel_before := editor.engine_selection(&h.eng)
		rev_before := editor.engine_revision(&h.eng)
		pp := p
		switch c {
		case .Edit:
			_, ierr := editor.engine_insert_text(&h.eng, "zz ")
			testing.expect_value(t, ierr, editor.Error.None)
		case .Undo:
			_, uerr := editor.engine_undo(&h.eng)
			testing.expect_value(t, uerr, editor.Error.None)
		case .Redo:
			_, rerr := editor.engine_redo(&h.eng)
			testing.expect_value(t, rerr, editor.Error.None)
		case .Equal_Replacement:
			same := editor.engine_text(&h.eng)
			cp := make([]u8, len(same))
			defer delete(cp)
			copy(cp, same)
			testing.expect_value(t, editor.engine_set_doc(&h.eng, string(cp)), editor.Error.None)
		case .Scroll:
			editor.engine_scroll_by(&h.eng, 20)
		case .Resize:
			pp = params_for(260, 100, 1)
		case .Invalid_Scalar:
		}
		if c != .Invalid_Scalar && c != .Scroll && c != .Resize {
			testing.expect(t, editor.engine_revision(&h.eng) != rev_before, "the revision changed")
		}
		if c != .Invalid_Scalar {
			testing.expect_value(t, mv.prepare(&h.view, pp), mv.Error.None)
		}
		sel_now := editor.engine_selection(&h.eng)
		out, ferr := controller_feed(&h.ctl, 'a' if c != .Invalid_Scalar else rune(0xDFFF), pp)
		testing.expect_value(t, ferr, Error.None)
		testing.expect(t, out.handled, "the key is consumed")
		testing.expect_value(t, out.result.kind, Result_Kind.Cancel)
		if c == .Invalid_Scalar {
			testing.expect_value(t, out.result.reason, Cancel_Reason.Invalid_Input)
		} else {
			testing.expect_value(t, out.result.reason, Cancel_Reason.Stale)
		}
		testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h.eng), sel_now) // no jump from a stale session
		if c == .Invalid_Scalar {
			testing.expect_value(t, sel_now, sel_before)
		}
	}
}

// After an edit, a still-active session never draws: the frame equals a fresh editor
// built from the edited text.
@(test)
test_stale_session_never_draws_and_matches_a_fresh_base :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "alpha beta gamma delta epsilon", "abc") {return}
	defer harness_destroy(&h)
	p := params_for(240, 60, 2)
	if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
	_, err := controller_start(&h.ctl, .Word, p)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Choosing)
	_, ierr := editor.engine_insert_text(&h.eng, "ZZ ")
	testing.expect_value(t, ierr, editor.Error.None)
	if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
	// the host did not feed or sync: encode itself drops the stale session
	stale, ok := render(t, &h, p)
	if !ok {return}
	defer image_destroy(&stale)
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)

	h2: Harness
	if !harness_init(t, &h2, editor.engine_text(&h.eng), "abc") {return}
	defer harness_destroy(&h2)
	editor.engine_set_selection(&h2.eng, editor.engine_selection(&h.eng))
	if !testing.expect_value(t, mv.prepare(&h2.view, p), mv.Error.None) {return}
	fresh, ok2 := render(t, &h2, p)
	if !ok2 {return}
	defer image_destroy(&fresh)
	testing.expect(t, images_equal(stale, fresh), "frame equals a fresh edited base")
}

@(test)
test_reprepare_with_identical_placement_keeps_the_session :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "a b c d e f g h", "abc") {return}
	defer harness_destroy(&h)
	p := params_for(200, 60, 1)
	if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {return}
	_, err := controller_start(&h.ctl, .Word, p)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Choosing)
	testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None)
	testing.expect(t, !controller_stale(&h.ctl, p), "identical placement is not stale")
	out, ferr := controller_feed(&h.ctl, 'a', p)
	testing.expect_value(t, ferr, Error.None)
	testing.expect_value(t, out.result.kind, Result_Kind.Pending)
	// an explicit host invalidation or blur cancels
	testing.expect(t, !controller_sync(&h.ctl, p))
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Choosing)
	out = controller_cancel(&h.ctl)
	testing.expect(t, out.handled)
}

@(test)
test_start_requires_fresh_geometry_and_ownership_rules :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "a b c", "abc") {return}
	defer harness_destroy(&h)
	p := params_for(120, 60, 1)
	// no prepare yet
	out, err := controller_start(&h.ctl, .Word, p)
	testing.expect_value(t, err, Error.Geometry)
	testing.expect(t, !out.handled)
	testing.expect_value(t, controller_phase(&h.ctl), Phase.Idle)
	// invalid configuration leaves the controller zero
	var_c: Controller
	testing.expect_value(t, controller_init(&var_c, &h.eng, &h.view, "aa"), Error.Bad_Config)
	testing.expect(t, !var_c.ready)
	testing.expect_value(t, controller_init(&var_c, nil, &h.view), Error.Bad_Input)
	testing.expect_value(t, controller_init(nil, &h.eng, &h.view), Error.Bad_Input)
	// a second controller on the same engine and view is independent
	other: Controller
	testing.expect_value(t, controller_init(&other, &h.eng, &h.view, "xyz"), Error.None)
	controller_destroy(&other)
	controller_destroy(&other) // destroying twice frees nothing twice
	testing.expect_value(t, controller_phase(&other), Phase.Idle)
}

// An allocation failure while building label sprites fails the overlay only: the frame
// is reported failed, the view requests a redraw, nothing leaks, and a later frame works.
@(test)
test_overlay_allocation_failure_discards_the_frame_and_recovers :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	f := Failing {
		inner     = mem.tracking_allocator(&track),
		countdown = -1,
	}
	h: Harness
	if !harness_init(t, &h, "a b c d e f g h", "abc", failing_allocator(&f)) {return}
	p := params_for(200, 60, 1)
	if !testing.expect_value(t, mv.prepare(&h.view, p), mv.Error.None) {
		harness_destroy(&h)
		return
	}
	_, err := controller_start(&h.ctl, .Word, p)
	testing.expect_value(t, err, Error.None)
	f.countdown = 0
	rerr := try_render(&h, p)
	testing.expect_value(t, rerr, Error.Allocation)
	testing.expect_value(t, mv.pending_frames(&h.view), 0)
	testing.expect(t, mv.needs_redraw(&h.view, p), "a failed overlay requests a redraw")
	f.countdown = -1
	rerr = try_render(&h, p)
	testing.expect_value(t, rerr, Error.None)
	harness_destroy(&h)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
