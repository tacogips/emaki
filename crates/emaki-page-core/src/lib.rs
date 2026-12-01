//! Shared page geometry, content and selection model.
pub mod coords;
pub mod embed_spec;
pub mod model;
pub mod search;
pub mod selection;
pub use coords::{CoordError, NORM_SCALE, NormPt, NormRect, PxRect};
pub use embed_spec::{EmbedView, PageSel, PdfEmbedSpec, SpecError};
pub use model::*;
pub use search::{TextMatch, find_text, find_text_in_layer};
pub use selection::{SelectionCtx, SelectionExtracted, select_lasso};
