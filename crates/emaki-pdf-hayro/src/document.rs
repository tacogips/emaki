use std::sync::{Arc, Mutex};

use emaki_page_core::{
    CancelToken, ImageRegion, PageMeta, PageSource, PageSourceKind, RenderError, RgbaBitmap,
    TextLayer,
};
use hayro::hayro_syntax::Pdf;

type ExtractedPage = (Option<Arc<TextLayer>>, Arc<[ImageRegion]>);

#[derive(Debug)]
pub struct PdfError(pub String);

pub struct HayroPdfSource {
    pub(crate) pdf: Pdf,
    id: u64,
    sizes: Vec<(f32, f32)>,
    extracted: Mutex<Vec<Option<ExtractedPage>>>,
}

impl HayroPdfSource {
    pub fn open(bytes: Arc<[u8]>) -> Result<Self, PdfError> {
        let id = bytes.iter().fold(0xcbf29ce484222325u64, |hash, byte| {
            (hash ^ u64::from(*byte)).wrapping_mul(0x100000001b3)
        });
        let pdf = Pdf::new(bytes.to_vec()).map_err(|e| PdfError(format!("{e:?}")))?;
        let sizes: Vec<_> = pdf
            .pages()
            .iter()
            .map(|page| page.render_dimensions())
            .collect();
        let extracted = Mutex::new(vec![None; sizes.len()]);
        Ok(Self {
            pdf,
            id,
            sizes,
            extracted,
        })
    }

    fn extracted(&self, page: u32) -> Option<ExtractedPage> {
        let mut cache = self.extracted.lock().ok()?;
        let entry = cache.get_mut(page as usize)?;
        Some(
            entry
                .get_or_insert_with(|| crate::extract::extract_page(&self.pdf, page as usize))
                .clone(),
        )
    }
}

impl PageSource for HayroPdfSource {
    fn source_id(&self) -> u64 {
        self.id
    }
    fn page_count(&self) -> u32 {
        self.sizes.len() as u32
    }
    fn page_meta(&self, page: u32) -> Option<PageMeta> {
        self.sizes
            .get(page as usize)
            .map(|&(width, height)| PageMeta {
                width,
                height,
                kind: PageSourceKind::Pdf,
            })
    }
    fn text_layer(&self, page: u32) -> Option<Arc<TextLayer>> {
        self.extracted(page).and_then(|(text, _)| text)
    }
    fn image_regions(&self, page: u32) -> Arc<[ImageRegion]> {
        self.extracted(page)
            .map_or_else(|| Arc::from([]), |(_, regions)| regions)
    }
    fn render(
        &self,
        page: u32,
        width_px: u32,
        height_px: u32,
        cancel: &CancelToken,
    ) -> Result<RgbaBitmap, RenderError> {
        crate::raster::render_page(&self.pdf, page, width_px, height_px, cancel)
    }
}
