# Public kit and crate root

Design approved. Both inventory rows stay open. The consumer tests below await
the coordinator gate and have not been compiled or run by their author.

- [Manifest check](consumer/exports_test.odin) compares this file with a
  transcription of the pinned declarations and joins each row to a witness.
- [Witnesses](consumer/export_witness_test.odin) prove compile access only,
  apart from the recorded gap.
- [Behavior tests](consumer/export_behaviour_test.odin) assert selected results
  for header actions, icon primitives, grid and threshold boundaries, list and
  strip keys, media source validity, terminal scroll limits, the status line,
  color and weight, document selection, registry misses, markdown, canvas
  cancellation, Code undo, composer submission and Rich selection. A mapped
  name outside that list has no observed result here.

At `6937479572a8e8fa83aecd514469fa73a44d409d`, under
`crates/emaki-gpui/src/`, neither file defines runtime logic.
`kit/mod.rs` declares 24 modules and lifts 90 leaves. In `lib.rs`,
`pub use kit::*` exposes those same 114 bindings at root alongside
four direct modules and four direct leaves. Preserve both access paths.
Only the last segment of a lifted name becomes its binding. For example,
`kit::DiagramTool` and `DiagramTool` both originate in
`kit::diagram_canvas::input`. The glob does not flatten module contents.
`color::to_hsla` stays qualified.

## Proposed manifest

Each line pairs a source path with a production candidate under `odin/`.
A module names one entry point. A leaf names a declaration or member to
exercise, without asserting signature or behavior equivalence. The kit
module itself uses the union below. No forwarding package.

### Root modules

~~~text
color font_catalog.to_hsla
fonts font_catalog.Catalog
kit @kit
term_view terminal/view.View
~~~

### Root uses

~~~text
fonts::FontCatalog font_catalog.Catalog
fonts::to_gpui_font font_catalog.resolve_style
fonts::to_gpui_font_weight font_catalog.clamp_weight
term_view::TerminalView terminal/view.View
kit::* @kit
~~~

### Kit modules

~~~text
bento bento_view/interaction.Bento_Theme
bento_grid bento_grid.Grid
bento_icons bento_view/interaction.Icon.Close_X
carousel_strip strip_controller.Controller
charts chart_view/interaction.Bucket_In
code_editor editor.Config
custom_element element_host.Context
diagram_canvas diagram_input.Event
document_view document_view.Source
draw_canvas drawing_input.Event
icon_button bento_view/interaction.Icon
input workspace_host.Pane_Spec.vim
lasso_overlay lasso.Event
lasso_surface lasso.Frame
layout rich_layout.clip_rows
list_nav list_nav.Key
media media_playback.Source
pdf_embed element_host.markdown_init
rich_editor rich_editor.Event
stream_composer composer.Mode
text_cache text_cache.Cache
text_element rich_layout.build_row_geometry
vim_status vim_status.Line
widgets widgets.button
~~~

### Kit uses

~~~text
bento::BentoTheme bento_view/interaction.Bento_Theme
bento::bento_card bento_view/interaction.Panel
bento::bento_disabled_header_icon_btn bento_view/interaction.Item.disabled
bento::bento_drag_grip bento_view/interaction.grip_dot
bento::bento_header_icon_btn bento_view/interaction.Item_Kind.Header_Button
bento::bento_icon_theme bento_view/interaction.icon_theme_from_bento
bento::bento_loading_spinner bento_view/interaction.spinner_prims
bento::bento_pill_button bento_view/interaction.Item_Kind.Pill
bento::bento_section_header bento_view/interaction.Slot_Kind.Header
bento::bento_sidebar_toggle_button bento_view/interaction.Item_Kind.Sidebar_Toggle
bento::bento_stat_tile bento_view/interaction.Item_Kind.Stat_Tile
bento::bento_toggle_switch bento_view/interaction.Item_Kind.Toggle
bento::opaque_hsla bento_view/interaction.opaque_hsla
bento_grid::BentoDragChip bento_view/interaction.Snapshot.ghost
bento_grid::BentoDragPreview bento_grid.grid_preview_rows
bento_grid::BentoDraggedItem bento_grid.Item
bento_grid::BentoDropPlacement bento_grid.Placement
bento_grid::BentoGridLayout bento_grid.Grid
bento_grid::bento_ghost_placeholder bento_view/interaction.Panel_Layout.placeholder
bento_grid::classify_bento_row_drop bento_grid.classify_drop
bento_icons::render_close_x_icon bento_view/interaction.Icon.Close_X
bento_icons::render_refresh_icon bento_view/interaction.Icon.Refresh
bento_icons::render_settings_gear_icon bento_view/interaction.Icon.Settings_Gear
bento_icons::render_sliders_icon bento_view/interaction.Icon.Sliders
bento_icons::render_warning_triangle_icon bento_view/interaction.Icon.Warning_Triangle
carousel_strip::tiers::VisibilityTier strip_layout.Tier
carousel_strip::CarouselStripEvent strip_controller.result_events
carousel_strip::CarouselStripView strip_controller.Controller
carousel_strip::PaneKind strip_controller.Pane_Kind
carousel_strip::SnapMode strip_controller.Wheel_Snap
carousel_strip::StripConfig strip_controller.Config
carousel_strip::StripPaneEntry strip_controller.Entry_Info
carousel_strip::bind_default_keys strip_controller.chord_action
charts::ChartBucket chart_view/interaction.Bucket_In
charts::ChartSeries chart_view/interaction.Series_In
charts::ChartTheme chart_view/interaction.Chart_Theme
charts::DonutGauge chart_view/interaction.Donut
charts::QuotaBar chart_view/interaction.Quota
charts::QuotaBarMode chart_view/interaction.Quota_Mode
charts::StackedBarChart chart_view/interaction.Chart
charts::StackedBarConfig chart_view/interaction.Config
charts::StackedBarEvent chart_view/interaction.Effect
charts::StackedBarState chart_view/interaction.Chart
charts::ThresholdLevel charts.ThresholdLevel
charts::ThresholdPalette chart_view/interaction.Threshold_Palette
charts::ThresholdStops charts.ThresholdStops
code_editor::CodeEditorConfig editor.Config
code_editor::CodeEditorEvent editor.Transition
code_editor::CodeEditorPart editor.Engine
custom_element::CustomElementCtx element_host.Context
custom_element::HostDocument element_host.Host
custom_element::CustomElementRegistry element_host.Registry
custom_element::CustomElementRenderer element_host.Renderer
diagram_canvas::DiagramCanvasEvent diagram_input.Event
diagram_canvas::DiagramCanvasPart diagram_view.Scene
diagram_canvas::input::DiagramTool diagram_input.Tool_Kind
document_view::DocumentSource document_view.Source
document_view::DocumentViewEvent document_view.selection
document_view::DocumentViewPart document_view.View
draw_canvas::DrawCanvasEvent drawing_input.Event
draw_canvas::DrawCanvasPart drawing_input.Controller
icon_button::IconKind bento_view/interaction.Icon
icon_button::IconTheme bento_view/interaction.Icon_Theme
icon_button::icon_button bento_view/interaction.Item_Kind.Icon_Button
icon_button::icon_label_button bento_view/interaction.Item_Kind.Icon_Label_Button
icon_button::render_icon bento_view/interaction.icon_prims
icon_button::tooltip_view bento_view/interaction.Tooltip
input::KeymapProfile workspace_host.Pane_Spec.vim
lasso_overlay::LassoEvent lasso.Event
lasso_overlay::LassoOverlay lasso.Controller
lasso_surface::LassoFrame lasso.Frame
lasso_surface::LassoSurface lasso.Surface
list_nav::ListKey list_nav.Key
list_nav::activation_target list_nav.activation_target
list_nav::input_list_key list_nav.list_key
list_nav::list_key list_nav.list_key
list_nav::step_index list_nav.step_index
media::FfmpegFrameSource ffmpeg_source.source
media::VideoFrameSource media_playback.Source
pdf_embed::markdown::markdown_document element_host.markdown_init
pdf_embed::renderer::PdfEmbedRenderer element_host.Pdf_Renderer
rich_editor::RichEditorEvent rich_editor.Event
rich_editor::RichEditorPart rich_editor.State
stream_composer::ComposerKind composer.Mode
stream_composer::StreamComposer composer.Controller
stream_composer::StreamComposerEvent composer.Submit_Result
vim_status::VimStatusLine vim_status.Line
vim_status::VimStatusTheme vim_status.Theme
vim_status::vim_status_bar vim_status.prepare_bar
vim_status::vim_status_line vim_status.line
~~~

## Acceptance after approval

- [ ] Add only Darwin `#+test` files in [consumer](consumer/), package
  `main`. Load this manifest relative to the test with `#load`. Independently
  transcribe the pinned declarations and grouped uses into a test fixture.
  Recursively expand groups with their parent prefixes, then resolve the
  root glob once. Compare exact sets of scope, kind, origin and binding.
  Reject malformed input, unknown sections or targets, collisions, missing
  and extra rows. Negative fixtures must catch a dropped module, a duplicate,
  a swapped PDF prefix with unchanged counts and a root missing a kit leaf.
- [ ] Join each source key and exact target to a named test case with a
  typed reference through a real package import. Require every case to be
  reached and reject unused evidence. Share witnesses across the glob.
  Separate compile access, observed results and explicit gaps. Reject a
  renamed target, an unregistered gap or a missing witness. A gap explains
  coverage and blocks closure. Removing or privatizing a referenced
  declaration must break consumer compilation.
- [ ] Assert independent outcomes. Contrast enabled and disabled header
  actions, inspect icon primitives, cross a grid drop boundary and a chart
  threshold, suppress list navigation during composition and check a strip
  chord. Compare an incomplete media source with inert probe and open
  callbacks via `source_valid`. Check terminal scroll bounds, document
  selection after source replacement, red HSLA with fractional alpha and
  weight clamps at 99 and 901. Exercise registry misses and in-memory
  markdown, canvas cancellation, Code undo, Rich selection and composer
  submission. Release owned values with the originating allocator before
  fixture teardown. No windows, clipboard, devices, external files or network.
- [ ] Reuse [pane construction](consumer/inputs.odin) and cite
  [all_panes](consumer/offscreen_test.odin) only for offscreen composition.
  Preserve the [host review](design-review.md) and owner proofs and replay.
  No transition or algorithm changes. Any such change needs separate
  review and corresponding Lean or Quint evidence.
- [ ] Coordinator runs the supplied inventory and reference check, temporary
  index diff and parity checker, then `mise run --jobs 1 test:workspace-host`.
  Require complete logs, paths, exit statuses and named consumer cases in
  both modes. Update only the two [inventory](../../ODIN-PARITY.md) rows
  after approval. Each needs direct production, executable evidence and
  reviewed contract links before checking it.

## Open behavior

`FfmpegFrameSource` maps to the opt-in [ffmpeg_source](../ffmpeg_source/README.md),
which reads local Matroska files only. The default source keeps its
[local H.264 coverage](../media_playback/formats.md). Verify PDF render and
release with a controlled provider separately from markdown parsing.

Check drag preview and placeholder painting separately from snapshot
fields. Trace keymap choice and IME routing, Code hop labels, document
notifications, canvas output events and Rich submission through the host
observer. Prove wrapped composer hit testing and editable layout frame
invalidation with independent fixtures. Compare GPUI color conversion,
native font selection and painted weights separately. Until demonstrated,
keep these differences visible on the affected rows. Import success alone
establishes none of them.
