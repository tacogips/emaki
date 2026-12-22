#+build darwin
package rich_layout_integration

import "core:testing"
import NS "core:sys/darwin/Foundation"
import r "../../odin/rich"
import l "../../odin/rich_layout"

// Rust rich_text_tests alignment_and_media_clipping, driven through the real
// layout build. One text row of height 40 places the first block at y=40 inside a
// viewport of height 50 at x=10, so the layout, not a test formula, decides the
// raw box and the published clip.

@(private = "file")
build_media_view :: proc(test: ^testing.T, w: ^l.Workspace, p: ^l.Plan, elements: []r.Rich_Element, viewport: l.IRect, text := "A￼") -> bool {
	options := options_for(100)
	options.inputs.viewport = viewport
	options.inputs.wrap = false
	options.font.line_height = 40
	return testing.expect_value(test, l.build(p, w, {text = text, elements = elements}, options), l.Error.None)
}

@(test)
media_block_clips_at_viewport_bottom :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)

	// The block box spans the viewport width like the Rust push_block call, so the
	// 20 tall block at y=40 clips to height 10. The element width of 30 is unused.
	one := []r.Rich_Element{{id = 7, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}}}
	if !build_media_view(test, &w, &p, one, {10, 0, 100, 50}) {return}
	view := l.view(&p)
	if testing.expect_value(test, len(view.raw_media), 1) {
		testing.expect_value(test, view.raw_media[0].rect, l.IRect{10, 40, 100, 20})
	}
	if testing.expect_value(test, len(view.media), 1) {
		testing.expect_value(test, view.media[0].id, u64(7))
		testing.expect_value(test, view.media[0].rect, l.IRect{10, 40, 100, 10})
	}
	// Hit coordinates at a nonzero origin: inside the clip hits the block, the
	// clipped-away lower half lies outside the viewport and misses.
	hit, ok := l.hit_test(&p, view.inputs, {11, 45})
	testing.expect(test, ok && hit.media.present && hit.media.value == 7)
	_, outside := l.hit_test(&p, view.inputs, {11, 55})
	testing.expect(test, !outside)
	_, left := l.hit_test(&p, view.inputs, {9, 45})
	testing.expect(test, !left)

	// A block that begins at y=50 is fully clipped. The preceding 30 by 10 block
	// ends exactly at 50 and stays whole.
	two := []r.Rich_Element{
		{id = 5, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 10}},
		{id = 6, pos = 4, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}},
	}
	if !build_media_view(test, &w, &p, two, {10, 0, 100, 50}, "A￼￼") {return}
	view = l.view(&p)
	if testing.expect_value(test, len(view.raw_media), 1) {
		testing.expect_value(test, view.raw_media[0].id, u64(5))
		testing.expect_value(test, view.raw_media[0].rect, l.IRect{10, 40, 100, 10})
	}
	if testing.expect_value(test, len(view.media), 1) {
		testing.expect_value(test, view.media[0].id, u64(5))
		testing.expect_value(test, view.media[0].rect, l.IRect{10, 40, 100, 10})
	}

	// Primitive cases of the same rule, including the original 30 by 20 block at
	// y=40 and y=50 from the Rust test, an empty rectangle and a negative origin.
	viewport := l.IRect{0, 0, 100, 50}
	partial, partial_shown := l.clipped_media({10, 40, 30, 20}, viewport)
	testing.expect(test, partial_shown)
	testing.expect_value(test, partial, l.IRect{10, 40, 30, 10})
	_, shown := l.clipped_media({10, 50, 30, 20}, viewport)
	testing.expect(test, !shown)
	_, empty := l.clipped_media({10, 10, 0, 20}, viewport)
	testing.expect(test, !empty)
	negative, negative_shown := l.clipped_media({-10, -5, 30, 20}, viewport)
	testing.expect(test, negative_shown)
	testing.expect_value(test, negative, l.IRect{0, 0, 20, 15})
}

// Negative edge and empty rectangle through the real build. A scroll of 45 moves
// the 40 tall text row to y=-45 and the block from y=40 to y=-5, so the raw box
// starts above the viewport and the published clip starts at the viewport top.
@(test)
media_block_clips_at_negative_edge_and_empty_viewport :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	one := []r.Rich_Element{{id = 7, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}}}

	options := options_for(100)
	options.inputs.viewport = {10, 0, 100, 50}
	options.inputs.scroll_y = 45
	options.inputs.wrap = false
	options.font.line_height = 40
	if !testing.expect_value(test, l.build(&p, &w, {text = "A￼", elements = one}, options), l.Error.None) {return}
	view := l.view(&p)
	if testing.expect_value(test, len(view.raw_media), 1) {
		testing.expect_value(test, view.raw_media[0].rect, l.IRect{10, -5, 100, 20})
	}
	if testing.expect_value(test, len(view.media), 1) {
		testing.expect_value(test, view.media[0].rect, l.IRect{10, 0, 100, 15})
	}

	// A zero width viewport leaves nothing visible, so neither list keeps the block.
	options.inputs.scroll_y = 0
	options.inputs.viewport = {10, 0, 0, 50}
	options.inputs.content_key += 1
	if !testing.expect_value(test, l.build(&p, &w, {text = "A￼", elements = one}, options), l.Error.None) {return}
	view = l.view(&p)
	testing.expect_value(test, len(view.raw_media), 0)
	testing.expect_value(test, len(view.media), 0)
}

// Hit coordinates and text offsets at a nonzero viewport and window origin.
@(test)
text_hits_at_nonzero_origin_report_offsets :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None) {return}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	one := []r.Rich_Element{{id = 7, pos = 1, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 30, height = 20}}}
	options := options_for(100)
	options.inputs.viewport = {10, 20, 100, 50}
	options.inputs.wrap = false
	options.font.line_height = 40
	if !testing.expect_value(test, l.build(&p, &w, {text = "A￼", elements = one}, options), l.Error.None) {return}
	view := l.view(&p)

	// The text row occupies y 20 to 60 and the block starts at y=60.
	start, start_ok := l.hit_test(&p, view.inputs, {11, 25})
	if testing.expect(test, start_ok) {
		testing.expect_value(test, start.position.offset, uint(0))
		testing.expect(test, !start.media.present)
	}
	end, end_ok := l.hit_test(&p, view.inputs, {108, 25})
	if testing.expect(test, end_ok) {
		testing.expect_value(test, end.position.offset, uint(1))
	}
	block, block_ok := l.hit_test(&p, view.inputs, {20, 65})
	testing.expect(test, block_ok && block.media.present && block.media.value == 7)
	// Above the viewport, below the clip and left of the origin all miss.
	_, above := l.hit_test(&p, view.inputs, {20, 10})
	testing.expect(test, !above)
	_, below := l.hit_test(&p, view.inputs, {20, 75})
	testing.expect(test, !below)
	_, left := l.hit_test(&p, view.inputs, {5, 25})
	testing.expect(test, !left)

	// Window queries subtract the window origin before the same lookup.
	units, units_ok := l.character_index_window(&p, view.inputs, {16, 32}, {5, 7})
	if testing.expect(test, units_ok) {
		testing.expect_value(test, units, uint(0))
	}
	units, units_ok = l.character_index_window(&p, view.inputs, {113, 32}, {5, 7})
	if testing.expect(test, units_ok) {
		testing.expect_value(test, units, uint(1))
	}
}
