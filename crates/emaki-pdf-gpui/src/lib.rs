//! emaki-pdf-gpui workspace scaffold.

pub mod cache;
pub mod catalog_grid;
pub mod catalog_view;
pub mod embed;
pub mod overlay;
pub mod reader_view;
pub use cache::{AtlasEvictor, CacheConfig, EvictReason, PageBitmapCache};
pub use catalog_view::{PageCatalogEvent, PageCatalogView};
pub use embed::{PdfBookEmbed, PdfPageEmbed, PdfSourceResolver};
pub use reader_view::{PageReaderEvent, PageReaderView};
