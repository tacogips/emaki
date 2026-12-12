//! emaki-pdf-gpui workspace scaffold.

pub mod cache;
pub mod catalog_grid;
pub mod catalog_view;
pub mod embed;
pub mod overlay;
pub mod reader_view;
pub mod viewport;
pub use cache::{AtlasEvictor, CacheConfig, EvictReason, PageBitmapCache};
pub use catalog_view::{PageCatalogEvent, PageCatalogView};
pub use embed::{PdfBookEmbed, PdfPageEmbed, PdfSourceResolver};
pub use reader_view::{PageReaderEvent, PageReaderView};
pub use viewport::{
    BASE_PDF_DPI, FIT_WIDTH_HORIZONTAL_PADDING, MAX_RASTER_EDGE_PX, MAX_SCALE_FACTOR, MAX_ZOOM,
    MIN_SCALE_FACTOR, MIN_ZOOM, PAGE_BASE_WIDTH, PAGE_GAP, ScrollbarGeometry, ZOOM_STEP,
    clamp_scroll_x, clamp_zoom, effective_render_dpi, fit_width_zoom, keep_window, key_page,
    key_scroll_delta, last_rendered_retain_window, retina_page_width_px, scroll_limits,
    scrollbar_geometry, scrolled,
};
