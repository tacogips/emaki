#+test
#+build darwin
package main

// Compile access only. Every line names a production declaration through a real package
// import, so removing or privatizing it breaks this package. The recorded target is the
// source text of that reference, so it cannot drift from what the compiler checked.
// Nothing here claims signature or behavior equivalence.

import "core:strings"
import bv "emaki:bento_view/interaction"
import bg "emaki:bento_grid"
import cv "emaki:chart_view/interaction"
import ch "emaki:charts"
import comp "emaki:composer"
import di "emaki:diagram_input"
import dview "emaki:diagram_view"
import docv "emaki:document_view"
import drin "emaki:drawing_input"
import ed "emaki:editor"
import eh "emaki:element_host"
import fc "emaki:font_catalog"
import las "emaki:lasso"
import ln "emaki:list_nav"
import ff "emaki:ffmpeg_source"
import mp "emaki:media_playback"
import re "emaki:rich_editor"
import rl "emaki:rich_layout"
import sc "emaki:strip_controller"
import sl "emaki:strip_layout"
import tv "emaki:terminal/view"
import tc "emaki:text_cache"
import vs "emaki:vim_status"
import wg "emaki:widgets"
import host "emaki:workspace_host"

Export_Witness :: struct {
	source, target, test_case: string,
}

@(private = "file")
Ledger :: struct {
	witnesses: [dynamic]Export_Witness,
	test_case: string,
}

@(private = "file")
ALIASES := [?][2]string {
	{"bv", "bento_view/interaction"},
	{"bg", "bento_grid"},
	{"cv", "chart_view/interaction"},
	{"ch", "charts"},
	{"comp", "composer"},
	{"di", "diagram_input"},
	{"dview", "diagram_view"},
	{"docv", "document_view"},
	{"drin", "drawing_input"},
	{"ed", "editor"},
	{"eh", "element_host"},
	{"fc", "font_catalog"},
	{"las", "lasso"},
	{"ln", "list_nav"},
	{"ff", "ffmpeg_source"},
	{"mp", "media_playback"},
	{"re", "rich_editor"},
	{"rl", "rich_layout"},
	{"sc", "strip_controller"},
	{"sl", "strip_layout"},
	{"tv", "terminal/view"},
	{"tc", "text_cache"},
	{"vs", "vim_status"},
	{"wg", "widgets"},
	{"host", "workspace_host"},
}

@(private = "file")
record :: proc(l: ^Ledger, source, alias, declaration: string) {
	for a in ALIASES {
		if a[0] == alias {
			append(&l.witnesses, Export_Witness{source, strings.concatenate({a[1], ".", declaration}), l.test_case})
			return
		}
	}
	// An unmapped alias records nothing and surfaces as a missing witness.
}

// value witnesses a procedure or an enum member.
@(private = "file")
value :: proc(l: ^Ledger, source: string, v: $T, expr := #caller_expression(v)) {
	dot := strings.index_byte(expr, '.')
	record(l, source, expr[:dot], expr[dot + 1:])
}

// named witnesses a type written as typeid_of(alias.Name), with or without parameters.
@(private = "file")
named :: proc(l: ^Ledger, source: string, id: typeid, expr := #caller_expression(id)) {
	inner := strings.trim_suffix(strings.trim_prefix(expr, "typeid_of("), ")")
	if open := strings.index_byte(inner, '('); open >= 0 {
		inner = inner[:open]
	}
	dot := strings.index_byte(inner, '.')
	record(l, source, inner[:dot], inner[dot + 1:])
}

// field witnesses a struct field named as offset_of(alias.Type, field).
@(private = "file")
field :: proc(l: ^Ledger, source: string, offset: uintptr, expr := #caller_expression(offset)) {
	inner := strings.trim_suffix(strings.trim_prefix(expr, "offset_of("), ")")
	dot := strings.index_byte(inner, '.')
	comma := strings.index_byte(inner, ',')
	decl := strings.concatenate({inner[dot + 1:comma], ".", strings.trim_space(inner[comma + 1:])})
	record(l, source, inner[:dot], decl)
}

@(private = "file")
root_access :: proc(l: ^Ledger) {
	value(l, "color", fc.to_hsla)
	named(l, "fonts", typeid_of(fc.Catalog))
	named(l, "term_view", typeid_of(tv.View))
	named(l, "fonts::FontCatalog", typeid_of(fc.Catalog))
	value(l, "fonts::to_gpui_font", fc.resolve_style)
	value(l, "fonts::to_gpui_font_weight", fc.clamp_weight)
	named(l, "term_view::TerminalView", typeid_of(tv.View))
}

@(private = "file")
module_access :: proc(l: ^Ledger) {
	named(l, "bento", typeid_of(bv.Bento_Theme))
	named(l, "bento_grid", typeid_of(bg.Grid))
	value(l, "bento_icons", bv.Icon.Close_X)
	named(l, "carousel_strip", typeid_of(sc.Controller))
	named(l, "charts", typeid_of(cv.Bucket_In))
	named(l, "code_editor", typeid_of(ed.Config))
	named(l, "custom_element", typeid_of(eh.Context))
	named(l, "diagram_canvas", typeid_of(di.Event))
	named(l, "document_view", typeid_of(docv.Source))
	named(l, "draw_canvas", typeid_of(drin.Event))
	named(l, "icon_button", typeid_of(bv.Icon))
	field(l, "input", offset_of(host.Pane_Spec, vim))
	named(l, "lasso_overlay", typeid_of(las.Event))
	named(l, "lasso_surface", typeid_of(las.Frame))
	value(l, "layout", rl.clip_rows)
	named(l, "list_nav", typeid_of(ln.Key))
	named(l, "media", typeid_of(mp.Source))
	value(l, "pdf_embed", eh.markdown_init)
	named(l, "rich_editor", typeid_of(re.Event))
	named(l, "stream_composer", typeid_of(comp.Mode))
	named(l, "text_cache", typeid_of(tc.Cache(int, int)))
	value(l, "text_element", rl.build_row_geometry)
	named(l, "vim_status", typeid_of(vs.Line))
	value(l, "widgets", wg.button)
}

@(private = "file")
bento_access :: proc(l: ^Ledger) {
	named(l, "bento::BentoTheme", typeid_of(bv.Bento_Theme))
	named(l, "bento::bento_card", typeid_of(bv.Panel))
	field(l, "bento::bento_disabled_header_icon_btn", offset_of(bv.Item, disabled))
	value(l, "bento::bento_drag_grip", bv.grip_dot)
	value(l, "bento::bento_header_icon_btn", bv.Item_Kind.Header_Button)
	value(l, "bento::bento_icon_theme", bv.icon_theme_from_bento)
	value(l, "bento::bento_loading_spinner", bv.spinner_prims)
	value(l, "bento::bento_pill_button", bv.Item_Kind.Pill)
	value(l, "bento::bento_section_header", bv.Slot_Kind.Header)
	value(l, "bento::bento_sidebar_toggle_button", bv.Item_Kind.Sidebar_Toggle)
	value(l, "bento::bento_stat_tile", bv.Item_Kind.Stat_Tile)
	value(l, "bento::bento_toggle_switch", bv.Item_Kind.Toggle)
	value(l, "bento::opaque_hsla", bv.opaque_hsla)
	field(l, "bento_grid::BentoDragChip", offset_of(bv.Snapshot, ghost))
	value(l, "bento_grid::BentoDragPreview", bg.grid_preview_rows)
	named(l, "bento_grid::BentoDraggedItem", typeid_of(bg.Item))
	named(l, "bento_grid::BentoDropPlacement", typeid_of(bg.Placement))
	named(l, "bento_grid::BentoGridLayout", typeid_of(bg.Grid))
	field(l, "bento_grid::bento_ghost_placeholder", offset_of(bv.Panel_Layout, placeholder))
	value(l, "bento_grid::classify_bento_row_drop", bg.classify_drop)
	value(l, "bento_icons::render_close_x_icon", bv.Icon.Close_X)
	value(l, "bento_icons::render_refresh_icon", bv.Icon.Refresh)
	value(l, "bento_icons::render_settings_gear_icon", bv.Icon.Settings_Gear)
	value(l, "bento_icons::render_sliders_icon", bv.Icon.Sliders)
	value(l, "bento_icons::render_warning_triangle_icon", bv.Icon.Warning_Triangle)
	named(l, "icon_button::IconKind", typeid_of(bv.Icon))
	named(l, "icon_button::IconTheme", typeid_of(bv.Icon_Theme))
	value(l, "icon_button::icon_button", bv.Item_Kind.Icon_Button)
	value(l, "icon_button::icon_label_button", bv.Item_Kind.Icon_Label_Button)
	value(l, "icon_button::render_icon", bv.icon_prims)
	named(l, "icon_button::tooltip_view", typeid_of(bv.Tooltip))
}

@(private = "file")
strip_and_chart_access :: proc(l: ^Ledger) {
	named(l, "carousel_strip::tiers::VisibilityTier", typeid_of(sl.Tier))
	value(l, "carousel_strip::CarouselStripEvent", sc.result_events)
	named(l, "carousel_strip::CarouselStripView", typeid_of(sc.Controller))
	named(l, "carousel_strip::PaneKind", typeid_of(sc.Pane_Kind))
	named(l, "carousel_strip::SnapMode", typeid_of(sc.Wheel_Snap))
	named(l, "carousel_strip::StripConfig", typeid_of(sc.Config))
	named(l, "carousel_strip::StripPaneEntry", typeid_of(sc.Entry_Info))
	value(l, "carousel_strip::bind_default_keys", sc.chord_action)
	named(l, "charts::ChartBucket", typeid_of(cv.Bucket_In))
	named(l, "charts::ChartSeries", typeid_of(cv.Series_In))
	named(l, "charts::ChartTheme", typeid_of(cv.Chart_Theme))
	named(l, "charts::DonutGauge", typeid_of(cv.Donut))
	named(l, "charts::QuotaBar", typeid_of(cv.Quota))
	named(l, "charts::QuotaBarMode", typeid_of(cv.Quota_Mode))
	named(l, "charts::StackedBarChart", typeid_of(cv.Chart))
	named(l, "charts::StackedBarConfig", typeid_of(cv.Config))
	named(l, "charts::StackedBarEvent", typeid_of(cv.Effect))
	named(l, "charts::StackedBarState", typeid_of(cv.Chart))
	named(l, "charts::ThresholdLevel", typeid_of(ch.ThresholdLevel))
	named(l, "charts::ThresholdPalette", typeid_of(cv.Threshold_Palette))
	named(l, "charts::ThresholdStops", typeid_of(ch.ThresholdStops))
}

@(private = "file")
document_and_canvas_access :: proc(l: ^Ledger) {
	named(l, "code_editor::CodeEditorConfig", typeid_of(ed.Config))
	named(l, "code_editor::CodeEditorEvent", typeid_of(ed.Transition))
	named(l, "code_editor::CodeEditorPart", typeid_of(ed.Engine))
	named(l, "custom_element::CustomElementCtx", typeid_of(eh.Context))
	named(l, "custom_element::HostDocument", typeid_of(eh.Host))
	named(l, "custom_element::CustomElementRegistry", typeid_of(eh.Registry))
	named(l, "custom_element::CustomElementRenderer", typeid_of(eh.Renderer))
	named(l, "diagram_canvas::DiagramCanvasEvent", typeid_of(di.Event))
	named(l, "diagram_canvas::DiagramCanvasPart", typeid_of(dview.Scene))
	named(l, "diagram_canvas::input::DiagramTool", typeid_of(di.Tool_Kind))
	named(l, "document_view::DocumentSource", typeid_of(docv.Source))
	value(l, "document_view::DocumentViewEvent", docv.selection)
	named(l, "document_view::DocumentViewPart", typeid_of(docv.View))
	named(l, "draw_canvas::DrawCanvasEvent", typeid_of(drin.Event))
	named(l, "draw_canvas::DrawCanvasPart", typeid_of(drin.Controller))
	field(l, "input::KeymapProfile", offset_of(host.Pane_Spec, vim))
	named(l, "lasso_overlay::LassoEvent", typeid_of(las.Event))
	named(l, "lasso_overlay::LassoOverlay", typeid_of(las.Controller))
	named(l, "lasso_surface::LassoFrame", typeid_of(las.Frame))
	named(l, "lasso_surface::LassoSurface", typeid_of(las.Surface))
}

@(private = "file")
input_and_media_access :: proc(l: ^Ledger) {
	named(l, "list_nav::ListKey", typeid_of(ln.Key))
	value(l, "list_nav::activation_target", ln.activation_target)
	value(l, "list_nav::input_list_key", ln.list_key)
	value(l, "list_nav::list_key", ln.list_key)
	value(l, "list_nav::step_index", ln.step_index)
	value(l, "media::FfmpegFrameSource", ff.source)
	named(l, "media::VideoFrameSource", typeid_of(mp.Source))
	value(l, "pdf_embed::markdown::markdown_document", eh.markdown_init)
	named(l, "pdf_embed::renderer::PdfEmbedRenderer", typeid_of(eh.Pdf_Renderer))
	named(l, "rich_editor::RichEditorEvent", typeid_of(re.Event))
	named(l, "rich_editor::RichEditorPart", typeid_of(re.State))
	named(l, "stream_composer::ComposerKind", typeid_of(comp.Mode))
	named(l, "stream_composer::StreamComposer", typeid_of(comp.Controller))
	named(l, "stream_composer::StreamComposerEvent", typeid_of(comp.Submit_Result))
	named(l, "vim_status::VimStatusLine", typeid_of(vs.Line))
	named(l, "vim_status::VimStatusTheme", typeid_of(vs.Theme))
	value(l, "vim_status::vim_status_bar", vs.prepare_bar)
	value(l, "vim_status::vim_status_line", vs.line)
}

// export_witnesses runs every named case. Strings are owned by context.allocator.
export_witnesses :: proc() -> (witnesses: []Export_Witness, cases_reached: bool) {
	Case :: struct {
		name: string,
		run:  proc(l: ^Ledger),
	}
	cases := [?]Case {
		{"root_access", root_access},
		{"module_access", module_access},
		{"bento_access", bento_access},
		{"strip_and_chart_access", strip_and_chart_access},
		{"document_and_canvas_access", document_and_canvas_access},
		{"input_and_media_access", input_and_media_access},
	}
	l: Ledger
	cases_reached = true
	for c in cases {
		l.test_case = c.name
		before := len(l.witnesses)
		c.run(&l)
		cases_reached &&= len(l.witnesses) > before
	}
	return l.witnesses[:], cases_reached
}
