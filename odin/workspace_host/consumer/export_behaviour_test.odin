#+test
#+build darwin
package main

// Observed results of production operations reached through the exported names. All inputs
// are in memory. No windows, clipboard, devices, files or network.

import "core:testing"
import gpu "../../../vendor/gekko/gpu"
import window "../../../vendor/gekko/window"
import bg "emaki:bento_grid"
import bv "emaki:bento_view/interaction"
import ch "emaki:charts"
import comp "emaki:composer"
import doc "emaki:document"
import docv "emaki:document_view"
import drw "emaki:drawing"
import drin "emaki:drawing_input"
import ed "emaki:editor"
import eh "emaki:element_host"
import fc "emaki:font_catalog"
import ln "emaki:list_nav"
import mp "emaki:media_playback"
import rc "emaki:rich_commands"
import re "emaki:rich_editor"
import sc "emaki:strip_controller"
import tv "emaki:terminal/view"
import typography "emaki:typography"
import vim "emaki:vim"
import vs "emaki:vim_status"

@(test)
exports_bento_disabled_header_action_does_not_fire :: proc(t: ^testing.T) {
	v: bv.View
	defer bv.view_destroy(&v)
	if !testing.expect_value(t, bv.view_init(&v, {max_panels = 2}, context.allocator), bv.Status.Ok) {return}
	items := [2]bv.Item {
		{kind = .Header_Button, id = 1, label = "go"},
		{kind = .Header_Button, id = 2, label = "no", disabled = true},
	}
	panels := [1]bv.Panel{{id = 1, height = 200, title = "p", items = items[:]}}
	testing.expect_value(t, bv.view_load(&v, {panels = panels[:]}).status, bv.Status.Ok)
	metrics := bv.View_Metrics{width = 400, height = 600, scale = 1, margin = 16, min_column_width = 100, column_gap = 8, row_gap = 8}
	testing.expect_value(t, bv.view_resize(&v, metrics).status, bv.Status.Ok)
	for local in u64(1) ..= 2 {
		rect, found := bv.view_slot_rect(&v, {scope = .Panel, has_panel = true, panel = 1, role = .Header_Button, local = local})
		if !testing.expect(t, found) {return}
		x, y := f64(rect.x + rect.w / 2), f64(rect.y + rect.h / 2)
		activated := 0
		for kind in ([3]bv.Pointer_Kind{.Move, .Down, .Up}) {
			for effect in bv.view_route(&v, bv.Pointer_Event{kind, x, y}).effects {
				if effect.kind == .Activated {activated += 1}
			}
		}
		testing.expect_value(t, activated, 1 if local == 1 else 0)
	}
}

@(test)
exports_icon_grid_and_threshold_boundaries :: proc(t: ^testing.T) {
	prims: [bv.MAX_ICON_PRIMS]bv.Prim
	sink := bv.Prim_Sink{out = prims[:]}
	testing.expect(t, bv.icon_prims(.Close_X, {0, 0, 15, 15}, &sink))
	testing.expect_value(t, sink.n, 2)
	testing.expect_value(t, prims[0].p0, [2]f32{3.5, 3.5})
	testing.expect_value(t, prims[0].p1, [2]f32{11.5, 11.5})
	testing.expect(t, !bv.icon_prims(.None, {0, 0, 15, 15}, &sink))

	ids := []u64{7}
	above, ok_above := bg.classify_drop(0.25, 0.219, ids)
	below, ok_below := bg.classify_drop(0.25, 0.22, ids)
	testing.expect(t, ok_above && ok_below)
	testing.expect_value(t, above.kind, bg.Placement_Kind.Before_Row_Of)
	testing.expect_value(t, below.kind, bg.Placement_Kind.Left_Of)

	stops := ch.ThresholdStops{15, 35, 65}
	testing.expect_value(t, ch.classify_threshold(15, stops), ch.ThresholdLevel.Critical)
	testing.expect_value(t, ch.classify_threshold(15.01, stops), ch.ThresholdLevel.Warning)
}

@(test)
exports_navigation_media_and_scroll :: proc(t: ^testing.T) {
	testing.expect_value(t, ln.list_key(.Down, false, false), ln.Command.Down)
	testing.expect_value(t, ln.list_key(.Down, false, true), ln.Command.Pass)

	action, bound := sc.chord_action({key = .H, mods = {platform = true}})
	testing.expect(t, bound && action == .Focus_Left)
	_, plain := sc.chord_action({key = .H})
	testing.expect(t, !plain)

	probe :: proc(_: rawptr, _: string, _: mp.Output, _: ^mp.Cancel) -> (mp.Info, mp.Error) {
		return {}, .Metadata
	}
	open :: proc(_: rawptr, _: string, _: mp.Info, _: u64, _: ^mp.Cancel) -> (mp.Stream, mp.Error) {
		return {}, .Metadata
	}
	testing.expect(t, !mp.source_valid({probe = probe}))
	testing.expect(t, !mp.source_valid({open = open}))
	testing.expect(t, mp.source_valid({probe = probe, open = open}))

	// Ten rows of 20 in a 50 high view scroll at most 150.
	testing.expect_value(t, tv.clamp_scroll_y(1000, 10, 20, 50), 150)
	testing.expect_value(t, tv.clamp_scroll_y(-5, 10, 20, 50), 0)

	line := vs.line(vim.Snapshot{has_prompt = true, prompt_kind = .Ex})
	testing.expect(t, line.prompt && line.left[0] == ":")
}

@(test)
exports_color_and_font_weight :: proc(t: ^testing.T) {
	hsla, status := fc.to_hsla({1, 0, 0, 0.25})
	testing.expect_value(t, status, fc.Status.Ok)
	testing.expect_value(t, hsla, fc.Hsla{0, 1, 0.5, 0.25})
	testing.expect_value(t, fc.clamp_weight(99), 100)
	testing.expect_value(t, fc.clamp_weight(901), 900)
	testing.expect_value(t, fc.clamp_weight(450), 450)
}

@(test)
exports_document_selection_resets_on_replacement :: proc(t: ^testing.T) {
	v: docv.View
	if !testing.expect_value(t, docv.init(&v), docv.Error.None) {return}
	defer docv.destroy(&v)
	_, err := docv.set_source(&v, docv.Text_Source{text = "hello"})
	testing.expect_value(t, err, docv.Error.None)
	testing.expect_value(t, docv.set_selection(&v, {0, 5}), docv.Error.None)
	text, ok := docv.selected_text(&v)
	testing.expect(t, ok && text == "hello")
	_, err = docv.set_source(&v, docv.Text_Source{text = "other words"})
	testing.expect_value(t, err, docv.Error.None)
	sel, bound := docv.selection(&v)
	testing.expect(t, bound)
	testing.expect_value(t, sel, doc.Selection{0, 0})
}

@(test)
exports_registry_miss_and_markdown :: proc(t: ^testing.T) {
	r: eh.Registry
	if !testing.expect_value(t, eh.init(&r, context.allocator), eh.Error.None) {return}
	defer testing.expect_value(t, eh.destroy(&r), eh.Error.None)
	result, err := eh.render(&r, "nope", "", {})
	testing.expect_value(t, err, eh.Error.Missing)
	testing.expect_value(t, result.reason, eh.Placeholder_Reason.Missing)

	md: eh.Markdown
	if !testing.expect_value(t, eh.markdown_init(&md, "a\n![[a.pdf#page=1]]", context.allocator), eh.Error.None) {return}
	defer eh.markdown_destroy(&md)
	testing.expect_value(t, len(eh.markdown_elements(&md)), 1)
}

@(test)
exports_canvas_cancel_discards_the_stroke :: proc(t: ^testing.T) {
	canvas: drw.Canvas_Doc
	if !testing.expect_value(t, drw.canvas_init(&canvas, 1, "t"), drw.Error.None) {return}
	defer drw.canvas_destroy(&canvas)
	c: drin.Controller
	if !testing.expect_value(t, drin.init(&c, &canvas, true), drw.Error.None) {return}
	defer drin.destroy(&c)
	drin.dispatch(&c, drin.Set_Bounds{{true, drin.Bounds{{0, 0}, {100, 100}}}})
	drin.dispatch(&c, drin.Set_Tool{.Rect})
	drin.dispatch(&c, drin.Down{.Left, {10, 10}})
	token := drin.state(&c).left
	if !testing.expect(t, token != 0) {return}
	drin.dispatch(&c, drin.Cancel{})
	testing.expect_value(t, drin.state(&c).left, u64(0))
	drin.dispatch(&c, drin.Up{.Left, token, {50, 50}})
	testing.expect_value(t, len(drw.shapes(&canvas)), 0)
}

@(test)
exports_code_undo_restores_text :: proc(t: ^testing.T) {
	e: ed.Engine
	if !testing.expect_value(t, ed.engine_init(&e, "ab", ed.config_default()), ed.Error.None) {return}
	defer ed.engine_destroy(&e)
	applied, err := ed.engine_insert_text(&e, "x")
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, ed.engine_text(&e), "xab")
	applied, err = ed.engine_undo(&e)
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, ed.engine_text(&e), "ab")
}

@(test)
exports_composer_submits_only_a_focused_draft :: proc(t: ^testing.T) {
	c: comp.Controller
	if !testing.expect_value(t, comp.controller_init(&c, comp.config_default()), ed.Error.None) {return}
	defer comp.controller_destroy(&c)
	status, _, _ := comp.controller_submit(&c)
	testing.expect_value(t, status, comp.Submit_Result.Deferred)
	comp.controller_set_focus(&c, true)
	status, _, _ = comp.controller_submit(&c)
	testing.expect_value(t, status, comp.Submit_Result.Empty)
	applied, _ := comp.controller_insert(&c, "send")
	testing.expect(t, applied)
	submitted: comp.Submitted
	status, submitted, _ = comp.controller_submit(&c)
	testing.expect_value(t, status, comp.Submit_Result.Submitted)
	testing.expect_value(t, submitted.text, "send")
	testing.expect_value(t, comp.controller_draft(&c), "")
}

@(test)
exports_rich_selection_is_reported :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(t, status, typography.Status.Ok) {return}
	style := re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	p: re.Panel
	if !testing.expect_value(t, re.init(&p, "hello", nil, style), re.Error.None) {return}
	defer re.destroy(&p)
	box := gpu.Rect{0, 0, 300, 100}
	metrics := window.Metrics{width = 400, height = 300, scale = 1, pixel_w = 400, pixel_h = 300, revision = 1}
	testing.expect_value(t, re.configure(&p, {bounds = box, clip = box, metrics = metrics, focused = true}, style).err, re.Error.None)
	testing.expect_value(t, re.layout(&p), re.Error.None)
	r := re.dispatch(&p, {kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{1, 4}}})
	testing.expect_value(t, r.err, re.Error.None)
	testing.expect(t, r.selection_changed)
	testing.expect_value(t, re.selected_range(&p), rc.UTF16_Range{1, 4})
}
