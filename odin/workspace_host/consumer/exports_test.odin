#+test
#+build darwin
package main

// Compares the manifest in ../exports.md with an independent transcription of the pinned
// Rust declarations, then joins every manifest row to a typed import witness.

import "core:slice"
import "core:strings"
import "core:testing"

@(private = "file")
MANIFEST :: #load("../exports.md", string)

// crates/emaki-gpui/src/kit/mod.rs at 6937479572a8e8fa83aecd514469fa73a44d409d.
@(private = "file")
PINNED_KIT :: `
pub mod bento;
pub mod bento_grid;
pub mod bento_icons;
pub mod carousel_strip;
pub mod charts;
pub mod code_editor;
pub mod custom_element;
pub mod diagram_canvas;
pub mod document_view;
pub mod draw_canvas;
pub mod icon_button;
pub mod input;
pub mod lasso_overlay;
pub mod lasso_surface;
pub mod layout;
pub mod list_nav;
pub mod media;
pub mod pdf_embed;
pub mod rich_editor;
pub mod stream_composer;
pub mod text_cache;
pub mod text_element;
pub mod vim_status;
pub mod widgets;

pub use bento::{
    BentoTheme, bento_card, bento_disabled_header_icon_btn, bento_drag_grip, bento_header_icon_btn,
    bento_icon_theme, bento_loading_spinner, bento_pill_button, bento_section_header,
    bento_sidebar_toggle_button, bento_stat_tile, bento_toggle_switch, opaque_hsla,
};
pub use bento_grid::{
    BentoDragChip, BentoDragPreview, BentoDraggedItem, BentoDropPlacement, BentoGridLayout,
    bento_ghost_placeholder, classify_bento_row_drop,
};
pub use bento_icons::{
    render_close_x_icon, render_refresh_icon, render_settings_gear_icon, render_sliders_icon,
    render_warning_triangle_icon,
};
pub use carousel_strip::tiers::VisibilityTier;
pub use carousel_strip::{
    CarouselStripEvent, CarouselStripView, PaneKind, SnapMode, StripConfig, StripPaneEntry,
    bind_default_keys,
};
pub use charts::{
    ChartBucket, ChartSeries, ChartTheme, DonutGauge, QuotaBar, QuotaBarMode, StackedBarChart,
    StackedBarConfig, StackedBarEvent, StackedBarState, ThresholdLevel, ThresholdPalette,
    ThresholdStops,
};
pub use code_editor::{CodeEditorConfig, CodeEditorEvent, CodeEditorPart};
pub use custom_element::{CustomElementCtx, HostDocument};
pub use custom_element::{CustomElementRegistry, CustomElementRenderer};
pub use diagram_canvas::{DiagramCanvasEvent, DiagramCanvasPart, input::DiagramTool};
pub use document_view::{DocumentSource, DocumentViewEvent, DocumentViewPart};
pub use draw_canvas::{DrawCanvasEvent, DrawCanvasPart};
pub use icon_button::{
    IconKind, IconTheme, icon_button, icon_label_button, render_icon, tooltip_view,
};
pub use input::KeymapProfile;
pub use lasso_overlay::{LassoEvent, LassoOverlay};
pub use lasso_surface::{LassoFrame, LassoSurface};
pub use list_nav::{ListKey, activation_target, input_list_key, list_key, step_index};
pub use media::{FfmpegFrameSource, VideoFrameSource};
pub use pdf_embed::{markdown::markdown_document, renderer::PdfEmbedRenderer};
pub use rich_editor::{RichEditorEvent, RichEditorPart};
pub use stream_composer::{ComposerKind, StreamComposer, StreamComposerEvent};
pub use vim_status::{VimStatusLine, VimStatusTheme, vim_status_bar, vim_status_line};
`

// crates/emaki-gpui/src/lib.rs at the same commit.
@(private = "file")
PINNED_ROOT :: `
pub mod color;
pub mod fonts;
pub mod kit;
pub mod term_view;

pub use fonts::{FontCatalog, to_gpui_font, to_gpui_font_weight};
pub use kit::*;
pub use term_view::TerminalView;
`

@(private = "file")
Export_Scope :: enum {
	Root,
	Kit,
}

@(private = "file")
Export_Kind :: enum {
	Module,
	Use,
}

@(private = "file")
Binding :: struct {
	scope:  Export_Scope,
	kind:   Export_Kind,
	origin: string,
	name:   string,
}

@(private = "file")
Export_Row :: struct {
	scope:          Export_Scope,
	kind:           Export_Kind,
	source, target: string,
}

@(private = "file")
Export_Error :: enum {
	None,
	Malformed,
	Unknown_Section,
	Duplicate,
	Collision,
	Missing,
	Extra,
	Unknown_Target,
	Unregistered_Gap,
	Missing_Witness,
	Unused_Witness,
}

@(private = "file")
Export_Gap :: struct {
	source, target: string,
}

// Gaps explain coverage and block closure of the inventory rows.
@(private = "file")
EXPORT_GAPS := [?]Export_Gap{{"media::FfmpegFrameSource", "!formats"}}

@(private = "file")
last_segment :: proc(path: string) -> string {
	i := strings.last_index(path, "::")
	return path if i < 0 else path[i + 2:]
}

// expand_use flattens a grouped use tree, carrying each parent prefix.
@(private = "file")
expand_use :: proc(prefix, tree: string, out: ^[dynamic]string) -> bool {
	depth, start := 0, 0
	for i in 0 ..= len(tree) {
		c := tree[i] if i < len(tree) else u8(',')
		if c == '{' {depth += 1}
		if c == '}' {depth -= 1}
		if c != ',' || depth != 0 {continue}
		item := strings.trim_space(tree[start:i])
		start = i + 1
		if item == "" {continue}
		open := strings.index_byte(item, '{')
		if open < 0 {
			if strings.index_any(item, " \t\n}") >= 0 {return false}
			append(out, strings.concatenate({prefix, item}))
			continue
		}
		head := item[:open]
		if !strings.has_suffix(head, "::") || !strings.has_suffix(item, "}") {return false}
		if !expand_use(strings.concatenate({prefix, head}), item[open + 1:len(item) - 1], out) {return false}
	}
	return depth == 0
}

@(private = "file")
pinned_scope :: proc(scope: Export_Scope, source: string, out: ^[dynamic]Binding) -> bool {
	rest := source
	for statement in strings.split_iterator(&rest, ";") {
		s := strings.trim_space(statement)
		switch {
		case s == "":
		case strings.has_prefix(s, "pub mod "):
			name := s[len("pub mod "):]
			append(out, Binding{scope, .Module, name, name})
		case strings.has_prefix(s, "pub use "):
			leaves: [dynamic]string
			if !expand_use("", s[len("pub use "):], &leaves) {return false}
			for leaf in leaves {
				append(out, Binding{scope, .Use, leaf, last_segment(leaf)})
			}
		case:
			return false
		}
	}
	return true
}

// resolve_glob replaces the root `kit::*` use with every kit binding, once.
@(private = "file")
resolve_glob :: proc(bindings: []Binding) -> (out: [dynamic]Binding, globs: int) {
	for b in bindings {
		if b.scope != .Root || b.origin != "kit::*" {
			append(&out, b)
			continue
		}
		globs += 1
		for k in bindings {
			if k.scope == .Kit {
				append(&out, Binding{.Root, k.kind, strings.concatenate({"kit::", k.origin}), k.name})
			}
		}
	}
	return
}

@(private = "file")
pinned_bindings :: proc() -> (out: [dynamic]Binding, ok: bool) {
	raw: [dynamic]Binding
	if !pinned_scope(.Root, PINNED_ROOT, &raw) || !pinned_scope(.Kit, PINNED_KIT, &raw) {return}
	resolved, globs := resolve_glob(raw[:])
	return resolved, globs == 1
}

@(private = "file")
parse_manifest :: proc(text: string) -> (rows: [dynamic]Export_Row, err: Export_Error) {
	Section :: struct {
		title: string,
		scope: Export_Scope,
		kind:  Export_Kind,
	}
	sections := [4]Section {
		{"### Root modules", .Root, .Module},
		{"### Root uses", .Root, .Use},
		{"### Kit modules", .Kit, .Module},
		{"### Kit uses", .Kit, .Use},
	}
	seen: [4]bool
	inside, fenced := false, false
	current := -1
	rest := text
	for line in strings.split_lines_iterator(&rest) {
		if !fenced && strings.has_prefix(line, "## ") {
			inside = line == "## Proposed manifest"
			current = -1
			continue
		}
		if !inside {continue}
		if !fenced && strings.has_prefix(line, "###") {
			current = -1
			for s, i in sections {
				if line == s.title {current = i}
			}
			if current < 0 {return rows, .Unknown_Section}
			if seen[current] {return rows, .Duplicate}
			seen[current] = true
			continue
		}
		if line == "~~~text" {
			if fenced || current < 0 {return rows, .Malformed}
			fenced = true
			continue
		}
		if line == "~~~" {
			if !fenced {return rows, .Malformed}
			fenced, current = false, -1
			continue
		}
		if !fenced {continue}
		fields := strings.split(line, " ")
		if len(fields) != 2 || fields[0] == "" || fields[1] == "" {return rows, .Malformed}
		s := sections[current]
		for row in rows {
			if row.scope == s.scope && row.source == fields[0] {
				return rows, .Duplicate
			}
		}
		append(&rows, Export_Row{s.scope, s.kind, fields[0], fields[1]})
	}
	if fenced {return rows, .Malformed}
	for present in seen {
		if !present {return rows, .Missing}
	}
	return rows, .None
}

@(private = "file")
manifest_bindings :: proc(rows: []Export_Row) -> (out: [dynamic]Binding, globs: int) {
	raw: [dynamic]Binding
	for r in rows {
		append(&raw, Binding{r.scope, r.kind, r.source, last_segment(r.source)})
	}
	return resolve_glob(raw[:])
}

@(private = "file")
binding_less :: proc(a, b: Binding) -> bool {
	if a.scope != b.scope {return a.scope < b.scope}
	if a.kind != b.kind {return a.kind < b.kind}
	if a.origin != b.origin {return a.origin < b.origin}
	return a.name < b.name
}

// compare_bindings requires equal sets and unique binding names inside each scope and kind.
// A module and a leaf may share a name, as `icon_button` does.
@(private = "file")
compare_bindings :: proc(want, got: []Binding) -> Export_Error {
	for a, i in got {
		for b in got[i + 1:] {
			if a == b {return .Duplicate}
			if a.scope == b.scope && a.kind == b.kind && a.name == b.name {return .Collision}
		}
	}
	for w in want {
		if !slice.contains(got, w) {return .Missing}
	}
	for g in got {
		if !slice.contains(want, g) {return .Extra}
	}
	return .None
}

// check_witnesses joins each manifest row to exactly one witness with the same source key
// and exact target. The kit module and the root glob share the kit rows' witnesses.
@(private = "file")
check_witnesses :: proc(rows: []Export_Row, witnesses: []Export_Witness) -> Export_Error {
	used := make([]bool, len(witnesses))
	for row in rows {
		if row.target == "@kit" {
			if row.source != "kit" && row.source != "kit::*" {return .Unknown_Target}
			continue
		}
		if strings.has_prefix(row.target, "!") {
			registered := false
			for gap in EXPORT_GAPS {
				registered ||= gap.source == row.source && gap.target == row.target
			}
			if !registered {return .Unregistered_Gap}
			continue
		}
		matches, sources := 0, 0
		for w, i in witnesses {
			if w.source != row.source {continue}
			sources += 1
			if w.target == row.target {
				matches += 1
				used[i] = true
			}
		}
		if sources == 0 {return .Missing_Witness}
		if matches == 0 {return .Unknown_Target}
		if sources > 1 {return .Duplicate}
	}
	for u in used {
		if !u {return .Unused_Witness}
	}
	for gap in EXPORT_GAPS {
		found := false
		for row in rows {
			found ||= row.source == gap.source && row.target == gap.target
		}
		if !found {return .Unused_Witness}
	}
	return .None
}

@(private = "file")
check_manifest :: proc(text: string, witnesses: []Export_Witness) -> Export_Error {
	rows, err := parse_manifest(text)
	if err != .None {return err}
	want, ok := pinned_bindings()
	if !ok {return .Malformed}
	got, globs := manifest_bindings(rows[:])
	if globs != 1 {return .Missing}
	if e := compare_bindings(want[:], got[:]); e != .None {return e}
	return check_witnesses(rows[:], witnesses)
}

@(test)
exports_pinned_declarations_expand_to_the_recorded_shape :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	bindings, ok := pinned_bindings()
	if !testing.expect(t, ok) {return}
	count: [Export_Scope][Export_Kind]int
	for b in bindings {
		count[b.scope][b.kind] += 1
	}
	testing.expect_value(t, count[.Kit][.Module], 24)
	testing.expect_value(t, count[.Kit][.Use], 90)
	testing.expect_value(t, count[.Root][.Module], 4 + 24)
	testing.expect_value(t, count[.Root][.Use], 4 + 90)
	testing.expect(t, slice.contains(bindings[:], Binding{.Kit, .Use, "diagram_canvas::input::DiagramTool", "DiagramTool"}))
	testing.expect(t, slice.contains(bindings[:], Binding{.Root, .Use, "kit::pdf_embed::renderer::PdfEmbedRenderer", "PdfEmbedRenderer"}))
}

@(test)
exports_manifest_matches_pinned_sources_and_witnesses :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	witnesses, cases_reached := export_witnesses()
	testing.expect(t, cases_reached, "a witness case recorded nothing")
	testing.expect_value(t, check_manifest(MANIFEST, witnesses), Export_Error.None)
}

@(test)
exports_negative_fixtures_fail_for_their_own_reason :: proc(t: ^testing.T) {
	context.allocator = context.temp_allocator
	witnesses, _ := export_witnesses()
	Edit :: struct {
		old, new: string,
	}
	Fixture :: struct {
		name:  string,
		edits: []Edit,
		want:  Export_Error,
	}
	fixtures := []Fixture {
		{"dropped module", {{"\nlasso_surface lasso.Frame\n", "\n"}}, .Missing},
		{"dropped root glob", {{"\nkit::* @kit\n", "\n"}}, .Missing},
		{"duplicate", {{"\nlasso_surface lasso.Frame\n", "\nlasso_surface lasso.Frame\nlasso_surface lasso.Frame\n"}}, .Duplicate},
		{
			"swapped PDF prefix",
			{
				{"pdf_embed::markdown::markdown_document", "pdf_embed::renderer::markdown_document"},
				{"pdf_embed::renderer::PdfEmbedRenderer", "pdf_embed::markdown::PdfEmbedRenderer"},
			},
			.Missing,
		},
		{"extra row", {{"\nlasso_surface lasso.Frame\n", "\nlasso_surface lasso.Frame\nextra lasso.Frame\n"}}, .Extra},
		{"colliding binding", {{"\nlasso_surface lasso.Frame\n", "\nlasso_surface lasso.Frame\nother::layout lasso.Frame\n"}}, .Collision},
		{"malformed row", {{"\nlasso_surface lasso.Frame\n", "\nlasso_surface\n"}}, .Malformed},
		{"unknown section", {{"### Kit uses", "### Kit extras"}}, .Unknown_Section},
		{"renamed target", {{"list_nav::step_index list_nav.step_index", "list_nav::step_index list_nav.step_row"}}, .Unknown_Target},
		{"forwarding kit target", {{"\nwidgets widgets.button\n", "\nwidgets @kit\n"}}, .Unknown_Target},
		{"unregistered gap", {{"media::VideoFrameSource media_playback.Source", "media::VideoFrameSource !video"}}, .Unregistered_Gap},
	}
	for f in fixtures {
		text := MANIFEST
		for edit in f.edits {
			testing.expectf(t, strings.count(text, edit.old) == 1, "%s: edit does not apply once", f.name)
			text, _ = strings.replace(text, edit.old, edit.new, 1)
		}
		got := check_manifest(text, witnesses)
		testing.expectf(t, got == f.want, "%s: got %v, want %v", f.name, got, f.want)
	}

	// A missing and an unused witness.
	for w, i in witnesses {
		if w.source != "bento::bento_card" {continue}
		fewer := slice.clone_to_dynamic(witnesses)
		ordered_remove(&fewer, i)
		testing.expect_value(t, check_manifest(MANIFEST, fewer[:]), Export_Error.Missing_Witness)
	}
	more := slice.clone_to_dynamic(witnesses)
	append(&more, Export_Witness{"bento::unused", "bento_view/interaction.Panel", "probe"})
	testing.expect_value(t, check_manifest(MANIFEST, more[:]), Export_Error.Unused_Witness)

	// A root that loses one kit leaf no longer equals the pinned root.
	want, _ := pinned_bindings()
	short := slice.clone_to_dynamic(want[:])
	removed := false
	for b, i in short {
		if b.scope == .Root && b.origin == "kit::list_nav::step_index" {
			ordered_remove(&short, i)
			removed = true
			break
		}
	}
	testing.expect(t, removed)
	testing.expect_value(t, compare_bindings(want[:], short[:]), Export_Error.Missing)
}
