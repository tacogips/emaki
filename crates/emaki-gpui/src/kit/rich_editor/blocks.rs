//! Embedded block presentation for the rich editor.
use std::{cell::Cell, collections::BTreeMap, path::PathBuf, rc::Rc, sync::Arc};

use emaki_core::{
    canvas::CanvasDoc,
    rich::{MediaKind, RichStore},
};
use gpui::{
    Bounds, Context, Entity, MouseButton, Pixels, StyledImage, Subscription, Window, canvas, div,
    img, prelude::*, px,
};

use super::RichEditorPart;
use crate::kit::{
    custom_element::{CustomElementCtx, CustomElementRegistry},
    draw_canvas::{DrawCanvasEvent, DrawCanvasPart},
    media::{VideoBlockView, VideoFrameSource},
};

#[derive(Default)]
pub(super) struct Blocks {
    videos: BTreeMap<u64, (String, Option<String>, Entity<VideoBlockView>)>,
    canvases: BTreeMap<u64, (Entity<DrawCanvasPart>, Subscription)>,
}

impl Blocks {
    pub(super) fn render(
        &mut self,
        store: &RichStore,
        source: &Arc<dyn VideoFrameSource>,
        customs: &CustomElementRegistry,
        (canvases, document_rev): (&[CanvasDoc], u64),
        window: &mut Window,
        cx: &mut Context<RichEditorPart>,
    ) -> Vec<(u64, gpui::AnyElement)> {
        self.videos.retain(|id, _| {
            store.elements().iter().any(|element| {
                element.id == *id && matches!(&element.media, MediaKind::Video { .. })
            })
        });
        let mut result = Vec::new();
        for element in store.elements() {
            match &element.media {
                MediaKind::Image { src, alt } => {
                    let label = alt.clone();
                    result.push((
                        element.id,
                        img(PathBuf::from(src))
                            .with_fallback(move || {
                                div()
                                    .child(format!("Image unavailable: {label}"))
                                    .into_any_element()
                            })
                            .into_any_element(),
                    ));
                }
                MediaKind::Video { src, poster, .. } => {
                    let changed =
                        self.videos
                            .get(&element.id)
                            .is_none_or(|(old_src, old_poster, _)| {
                                old_src != src || old_poster != poster
                            });
                    if changed {
                        let id = element.id;
                        let path = src.clone();
                        let image = poster.clone();
                        let provider = source.clone();
                        let view = cx.new(|cx| VideoBlockView::new(id, path, image, provider, cx));
                        self.videos.insert(id, (src.clone(), poster.clone(), view));
                    }
                    if let Some((_, _, view)) = self.videos.get(&element.id) {
                        let video = view.clone();
                        let bounds = Rc::new(Cell::new(None::<Bounds<Pixels>>));
                        let capture = bounds.clone();
                        let seek_view = video.clone();
                        let duration = video.read(cx).playback().duration_ms;
                        let bar = div()
                            .id(("rich-video-scrubber", element.id))
                            .relative()
                            .w_full()
                            .h(px(18.0))
                            .bg(gpui::rgb(0x777777))
                            .on_mouse_down(MouseButton::Left, move |event, _, cx| {
                                if let Some(rect) = bounds.get() {
                                    let width = f32::from(rect.size.width);
                                    if width > 0.0 {
                                        let fraction = (f32::from(event.position.x - rect.left())
                                            / width)
                                            .clamp(0.0, 1.0);
                                        seek_view.update(cx, |view, cx| {
                                            view.seek(
                                                (duration as f64 * f64::from(fraction)) as u64,
                                                cx,
                                            )
                                        });
                                    }
                                }
                            })
                            .child(
                                canvas(move |rect, _, _| capture.set(Some(rect)), |_, (), _, _| {})
                                    .absolute()
                                    .size_full(),
                            );
                        result.push((element.id, div().child(video).child(bar).into_any_element()));
                    }
                }
                MediaKind::Canvas { canvas_id, title } => {
                    let view = self.canvases.entry(*canvas_id).or_insert_with(|| {
                        let doc = canvases
                            .iter()
                            .find(|doc| doc.id == *canvas_id)
                            .cloned()
                            .unwrap_or_else(|| CanvasDoc::new(*canvas_id, title));
                        let view = cx.new(|cx| DrawCanvasPart::new(doc, true, cx));
                        let subscription =
                            cx.subscribe(&view, |this, view, _: &DrawCanvasEvent, cx| {
                                let doc = view.read(cx).doc().clone();
                                this.canvas_changed(doc, cx);
                            });
                        (view, subscription)
                    });
                    result.push((
                        element.id,
                        div()
                            .h(px(element.metrics.height))
                            .child(view.0.clone())
                            .into_any_element(),
                    ));
                }
                MediaKind::Custom { kind, payload } => result.push((
                    element.id,
                    customs.render_element_or_placeholder(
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
                )),
            }
        }
        result
    }
}
