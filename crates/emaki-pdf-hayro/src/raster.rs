use emaki_page_core::{CancelToken, RenderError, RgbaBitmap};
use hayro::hayro_syntax::Pdf;

pub fn render_page(
    pdf: &Pdf,
    page: u32,
    width: u32,
    height: u32,
    cancel: &CancelToken,
) -> Result<RgbaBitmap, RenderError> {
    if cancel.is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let page = pdf
        .pages()
        .get(page as usize)
        .ok_or(RenderError::PageOutOfRange)?;
    let (page_width, page_height) = page.render_dimensions();
    if width == 0 || height == 0 || page_width <= 0.0 || page_height <= 0.0 {
        return Err(RenderError::Backend("invalid raster dimensions".into()));
    }
    let scale = (width.min(8192) as f32 / page_width).min(height.min(8192) as f32 / page_height);
    if cancel.is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let pixmap = hayro::render(
        page,
        &hayro::RenderCache::new(),
        &hayro_interpret::InterpreterSettings::default(),
        &hayro::RenderSettings::default(),
        &hayro::PixmapSettings {
            x_scale: scale,
            y_scale: scale,
            bg_color: hayro::vello_cpu::color::palette::css::WHITE,
        },
    );
    if cancel.is_cancelled() {
        return Err(RenderError::Cancelled);
    }
    let pixels = pixmap
        .data()
        .iter()
        .flat_map(|p| [p.r, p.g, p.b, p.a])
        .collect();
    Ok(RgbaBitmap {
        width: u32::from(pixmap.width()),
        height: u32::from(pixmap.height()),
        pixels,
    })
}
