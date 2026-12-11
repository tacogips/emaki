//! Composable GPUI kit modules; see design-gpui-port.md §3.7.

pub mod carousel_strip;
pub mod code_editor;
pub mod custom_element;
pub mod diagram_canvas;
pub mod document_view;
pub mod draw_canvas;
pub mod input;
pub mod lasso_overlay;
pub mod lasso_surface;
pub mod layout;
pub mod media;
pub mod pdf_embed;
pub mod rich_editor;
pub mod stream_composer;
pub mod text_cache;
pub mod text_element;
pub mod widgets;

pub use carousel_strip::tiers::VisibilityTier;
pub use carousel_strip::{
    CarouselStripEvent, CarouselStripView, PaneKind, SnapMode, StripConfig, StripPaneEntry,
    bind_default_keys,
};
pub use code_editor::{CodeEditorConfig, CodeEditorEvent, CodeEditorPart};
pub use custom_element::{CustomElementCtx, HostDocument};
pub use custom_element::{CustomElementRegistry, CustomElementRenderer};
pub use diagram_canvas::{DiagramCanvasEvent, DiagramCanvasPart, input::DiagramTool};
pub use document_view::{DocumentSource, DocumentViewEvent, DocumentViewPart};
pub use draw_canvas::{DrawCanvasEvent, DrawCanvasPart};
pub use lasso_overlay::{LassoEvent, LassoOverlay};
pub use lasso_surface::{LassoFrame, LassoSurface};
pub use media::{FfmpegFrameSource, VideoFrameSource};
pub use pdf_embed::{markdown::markdown_document, renderer::PdfEmbedRenderer};
pub use rich_editor::{RichEditorEvent, RichEditorPart};
pub use stream_composer::{ComposerKind, StreamComposer, StreamComposerEvent};
