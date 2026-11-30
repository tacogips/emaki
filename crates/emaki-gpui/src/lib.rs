//! GPUI Kit native editor, rich media/canvas, and terminal frontend for emaki.

pub mod app;
pub mod color;
pub mod draw_canvas;
pub mod kit;
pub mod rich_view;
pub mod term_view;

pub use app::{EmakiWorkspace, WorkspaceMode, language_for_path};
pub use draw_canvas::DrawCanvasView;
pub use rich_view::RichMediaView;
pub use term_view::TerminalView;
