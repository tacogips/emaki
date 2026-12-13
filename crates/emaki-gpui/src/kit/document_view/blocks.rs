//! Embedded document media. Presentation follows the existing rich-view layout.
use std::{collections::BTreeMap, path::PathBuf, sync::Arc};

use emaki_core::{
    canvas::CanvasDoc,
    rich::{MediaKind, RichStore},
};
use gpui::{Context, Entity, StyledImage, Window, div, img, prelude::*, px};

use super::DocumentViewPart;
use crate::kit::{
    custom_element::{CustomElementCtx, CustomElementRegistry},
    draw_canvas::DrawCanvasPart,
    layout::IRect,
    media::{VideoBlockView, VideoFrameSource},
};

struct CanvasInput {
    doc: CanvasDoc,
    editable: bool,
}

fn canvas_input(canvases: &[CanvasDoc], id: u64, title: &str) -> CanvasInput {
    CanvasInput {
        doc: canvases
            .iter()
            .find(|doc| doc.id == id)
            .cloned()
            .unwrap_or_else(|| CanvasDoc::new(id, title)),
        editable: false,
    }
}

pub(super) struct MediaLayout<'a> {
    pub(super) canvases: &'a [CanvasDoc],
    pub(super) document_rev: u64,
    pub(super) fit_media: bool,
    pub(super) rects: &'a [(u64, IRect)],
}

/// Owned by exactly one immutable rich document. DocumentViewPart::set_source
/// drops the entire cache, so repeated paints never need to prune video IDs.
#[derive(Default)]
pub(super) struct Blocks {
    videos: BTreeMap<u64, (String, Option<String>, Entity<VideoBlockView>)>,
    canvases: BTreeMap<u64, Entity<DrawCanvasPart>>,
}

impl Blocks {
    pub(super) fn render(
        &mut self,
        store: &RichStore,
        source: &Arc<dyn VideoFrameSource>,
        customs: &CustomElementRegistry,
        layout: MediaLayout<'_>,
        window: &mut Window,
        cx: &mut Context<DocumentViewPart>,
    ) -> Vec<gpui::AnyElement> {
        let MediaLayout {
            canvases,
            document_rev,
            fit_media,
            rects,
        } = layout;
        debug_assert_eq!(store.elements().len(), rects.len());
        let mut result = Vec::with_capacity(rects.len());
        for (element, (id, rect)) in store.elements().iter().zip(rects) {
            debug_assert_eq!(element.id, *id);
            let child = match &element.media {
                MediaKind::Image { src, alt } => {
                    let label = alt.clone();
                    img(PathBuf::from(src))
                        .when(fit_media, |image| image.size_full())
                        .with_fallback(move || {
                            div()
                                .child(format!("Image unavailable: {label}"))
                                .into_any_element()
                        })
                        .into_any_element()
                }
                MediaKind::Video { src, poster, .. } => {
                    let changed = self
                        .videos
                        .get(&element.id)
                        .is_none_or(|(path, image, _)| path != src || image != poster);
                    if changed {
                        let id = element.id;
                        let path = src.clone();
                        let image = poster.clone();
                        let provider = source.clone();
                        let view = cx.new(|cx| VideoBlockView::new(id, path, image, provider, cx));
                        self.videos.insert(id, (src.clone(), poster.clone(), view));
                    }
                    let Some((_, _, view)) = self.videos.get(&element.id) else {
                        continue;
                    };
                    div().child(view.clone()).into_any_element()
                }
                MediaKind::Canvas { canvas_id, title } => {
                    let view = self.canvases.entry(*canvas_id).or_insert_with(|| {
                        let input = canvas_input(canvases, *canvas_id, title);
                        cx.new(|cx| DrawCanvasPart::new(input.doc, input.editable, cx))
                    });
                    div()
                        .h(px(element.metrics.height))
                        .child(view.clone())
                        .into_any_element()
                }
                MediaKind::Custom { kind, payload } => customs.render_element_or_placeholder(
                    CustomElementCtx {
                        host: cx.entity_id(),
                        document_rev,
                        element_id: element.id,
                    },
                    kind,
                    payload,
                    window,
                    cx,
                ),
            };
            result.push(
                div()
                    .absolute()
                    .left(px(rect.x as f32))
                    .top(px(rect.y as f32))
                    .w(px(rect.w as f32))
                    .h(px(rect.h as f32))
                    .child(child)
                    .into_any_element(),
            );
        }
        result
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn canvas_resolution_preserves_document_and_is_read_only() {
        let mut doc = CanvasDoc::new(7, "stored");
        doc.camera.pan_x = 42.0;
        let input = canvas_input(&[doc], 7, "element title");
        assert_eq!(input.doc.id, 7);
        assert_eq!(input.doc.title, "stored");
        assert_eq!(input.doc.camera.pan_x, 42.0);
        assert!(!input.editable);
    }

    #[test]
    fn missing_canvas_has_empty_fallback_and_is_read_only() {
        let input = canvas_input(&[CanvasDoc::new(7, "other")], 9, "missing");
        assert_eq!(input.doc.id, 9);
        assert_eq!(input.doc.title, "missing");
        assert!(input.doc.shapes().is_empty());
        assert!(!input.editable);
    }
}
