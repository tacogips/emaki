#+build darwin
#+test
package pdf_source

// Text initialization allocation sweeps. Every ordinal runs on a fresh source, so the lazy
// PDFKit creation happens inside the swept call. A refusal is Out_Of_Memory with nothing
// published; PDFKit unavailability is the designed fallback (absence, no error). The two are
// never confused, and a refusal never poisons the source for later calls.

import "core:testing"
import page "../page"
import fx "fixture"

SWEEP_LIMIT :: 400

@(test)
text_layer_sweep_every_ordinal_on_a_fresh_source :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	finished := false
	last := 0
	for fail_at in 1 ..= SWEEP_LIMIT {
		s := open_ok(t, data)
		view := page_source(s)
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		layer, present, res := page.page_source_text_layer(view, 0, allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res == .None {
			testing.expect(t, present && len(layer.layer.blocks) > 0)
			page.text_layer_lease_release(&layer)
			finished = true
		} else {
			testing.expect(t, !present && layer.owner == nil && layer.release == nil && len(layer.layer.blocks) == 0)
			// The refusal is not cached as PDFKit unavailability: the source still serves text.
			again, has, ares := page.page_source_text_layer(view, 0)
			testing.expect(t, has && ares == .None)
			page.text_layer_lease_release(&again)
		}
		testing.expect_value(t, counting.live, 0)
		last = fail_at
		close(&s)
		if finished {
			break
		}
	}
	testing.expect(t, finished)
	// Past the early metadata allocations: block metadata, owner, backing, blocks and words.
	testing.expect(t, last > 8, "the sweep reached the owner allocations")
}

@(test)
page_and_match_text_sweeps_every_ordinal_on_a_fresh_source :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	finished := false
	for fail_at in 1 ..= SWEEP_LIMIT {
		s := open_ok(t, data)
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		text, present, res := extract_page_text(s, 0, allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res == .None {
			testing.expect(t, present && len(text) > 0)
			delete(text, allocator)
			finished = true
		} else {
			testing.expect(t, !present && len(text) == 0)
		}
		testing.expect_value(t, counting.live, 0)
		close(&s)
		if finished {
			break
		}
	}
	testing.expect(t, finished)

	finished = false
	for fail_at in 1 ..= SWEEP_LIMIT {
		s := open_ok(t, data)
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		rects, res := locate_text(s, 0, "lean", allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res == .None {
			testing.expect(t, len(rects) > 0)
			delete(rects, allocator)
			finished = true
		} else {
			testing.expect(t, len(rects) == 0)
		}
		testing.expect_value(t, counting.live, 0)
		close(&s)
		if finished {
			break
		}
	}
	testing.expect(t, finished)

	finished = false
	for fail_at in 1 ..= SWEEP_LIMIT {
		s := open_ok(t, data)
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		text, present, res := extract_region_text(s, 0, NORM_FULL, allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res == .None {
			testing.expect(t, present && len(text) > 0)
			delete(text, allocator)
			finished = true
		} else {
			testing.expect(t, !present && len(text) == 0)
		}
		testing.expect_value(t, counting.live, 0)
		close(&s)
		if finished {
			break
		}
	}
	testing.expect(t, finished)
}

@(test)
pdfkit_unavailability_is_a_fallback_not_a_failure_at_every_ordinal :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	defer hooks = {}
	for fail_at in 0 ..= 12 {
		hooks = {}
		s := open_ok(t, data)
		hooks.fail_kit_create = true
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		view := page_source(s)
		layer, present, res := page.page_source_text_layer(view, 0, allocator)
		// Unavailable PDFKit is absence with no error, whatever the allocator would do.
		testing.expect(t, !present && res == .None && layer.owner == nil)
		text, tpresent, tres := extract_page_text(s, 0, allocator)
		testing.expect(t, !tpresent && tres == .None && len(text) == 0)
		rects, lres := locate_text(s, 0, "lean", allocator)
		testing.expect(t, len(rects) == 0 && lres == .None)
		testing.expect_value(t, counting.count, 0)
		testing.expect_value(t, counting.live, 0)
		hooks = {}
		close(&s)
	}
}
