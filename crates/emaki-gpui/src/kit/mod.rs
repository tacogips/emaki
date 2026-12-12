//! Composable GPUI kit modules; see design-gpui-port.md §3.7.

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
