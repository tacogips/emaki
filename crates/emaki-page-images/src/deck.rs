use crate::OcrPageLayer;
use emaki_page_core::{
    CancelToken, ImageRegion, PageMeta, PageSource, PageSourceKind, RenderError, RgbaBitmap,
    TextLayer,
};
use std::{path::PathBuf, sync::Arc};
#[derive(Debug)]
pub struct DeckError(pub String);
impl std::fmt::Display for DeckError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}
impl std::error::Error for DeckError {}
pub struct ImagePageSource {
    paths: Vec<PathBuf>,
    dimensions: Vec<(u32, u32)>,
    layers: Vec<Option<Arc<TextLayer>>>,
    id: u64,
}
impl ImagePageSource {
    pub fn from_paths(paths: Vec<PathBuf>) -> Result<Self, DeckError> {
        let dimensions = paths
            .iter()
            .map(|p| image::image_dimensions(p).map_err(|e| DeckError(e.to_string())))
            .collect::<Result<Vec<_>, _>>()?;
        let mut id = 0xcbf29ce484222325u64;
        for path in &paths {
            for byte in path
                .as_os_str()
                .as_encoded_bytes()
                .iter()
                .copied()
                .chain(std::iter::once(0))
            {
                id = (id ^ u64::from(byte)).wrapping_mul(0x100000001b3);
            }
        }
        let layers = vec![None; paths.len()];
        Ok(Self {
            paths,
            dimensions,
            layers,
            id,
        })
    }
    pub fn attach_ocr(&mut self, page: u32, layer: OcrPageLayer) -> Result<(), DeckError> {
        let slot = self
            .layers
            .get_mut(page as usize)
            .ok_or_else(|| DeckError("page out of range".into()))?;
        *slot = Some(Arc::new(layer.to_text_layer()));
        Ok(())
    }
}
impl PageSource for ImagePageSource {
    fn source_id(&self) -> u64 {
        self.id
    }
    fn page_count(&self) -> u32 {
        self.paths.len() as u32
    }
    fn page_meta(&self, page: u32) -> Option<PageMeta> {
        let &(w, h) = self.dimensions.get(page as usize)?;
        Some(PageMeta {
            width: w as f32,
            height: h as f32,
            kind: PageSourceKind::ScannedImage {
                has_ocr: self.layers[page as usize].is_some(),
            },
        })
    }
    fn text_layer(&self, page: u32) -> Option<Arc<TextLayer>> {
        self.layers.get(page as usize)?.clone()
    }
    fn image_regions(&self, _: u32) -> Arc<[ImageRegion]> {
        Arc::from([])
    }
    fn render(
        &self,
        page: u32,
        width_px: u32,
        height_px: u32,
        cancel: &CancelToken,
    ) -> Result<RgbaBitmap, RenderError> {
        if cancel.is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let path = self
            .paths
            .get(page as usize)
            .ok_or(RenderError::PageOutOfRange)?;
        let image = image::open(path)
            .map_err(|e| RenderError::Backend(e.to_string()))?
            .to_rgba8();
        if cancel.is_cancelled() {
            return Err(RenderError::Cancelled);
        }
        let pixels = image::imageops::resize(
            &image,
            width_px,
            height_px,
            image::imageops::FilterType::Triangle,
        )
        .into_raw();
        Ok(RgbaBitmap {
            width: width_px,
            height: height_px,
            pixels,
        })
    }
}
