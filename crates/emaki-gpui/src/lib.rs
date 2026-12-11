//! Native composable editor, document and terminal views.
pub mod color;
pub mod fonts;
pub mod kit;
pub mod term_view;

pub use fonts::{FontCatalog, to_gpui_font, to_gpui_font_weight};
pub use kit::*;
pub use term_view::TerminalView;
