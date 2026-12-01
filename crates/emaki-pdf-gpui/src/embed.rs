//! PDF embed resolution and views.
use crate::{
    cache::{CacheKey, CacheLookup, ConsumerId, Lod, PageBitmapCache},
    catalog_view::PageCatalogView,
    overlay,
    reader_view::{PageReaderView, ReaderTool, ScrollDir, drag_rect_polygon},
};
use emaki_page_core::{
    EmbedView, NormPt, NormRect, PageHighlight, PageSource, PdfEmbedSpec, SelectionCtx,
    SelectionExtracted, select_lasso,
};
use gpui::{
    App, Bounds, ContentMask, Context, Entity, EventEmitter, MouseButton, MouseDownEvent,
    MouseMoveEvent, MouseUpEvent, Pixels, Point, Render, SharedString, Subscription, Window,
    canvas, div, fill, hsla, point, prelude::*, px, rgba, size,
};
use std::{ops::Range, sync::Arc};

pub trait PdfSourceResolver {
    fn resolve(&self, src: &str) -> Option<Arc<dyn PageSource>>;
}
pub enum EmbedOutcome {
    Page {
        source: Arc<dyn PageSource>,
        page: u32,
        crop: Option<NormRect>,
    },
    Book {
        source: Arc<dyn PageSource>,
        range: Range<u32>,
        view: EmbedView,
    },
    Fallback(String),
}
pub fn resolve_embed(kind: &str, payload: &str, resolver: &dyn PdfSourceResolver) -> EmbedOutcome {
    let spec = match PdfEmbedSpec::parse(kind, payload) {
        Ok(spec) => spec,
        Err(reason) => return EmbedOutcome::Fallback(format!("Invalid PDF embed: {reason:?}")),
    };
    let src = match &spec {
        PdfEmbedSpec::Page { src, .. } | PdfEmbedSpec::Book { src, .. } => src,
    };
    let Some(source) = resolver.resolve(src) else {
        return EmbedOutcome::Fallback(format!("PDF not found: {src}"));
    };
    let Ok(range) = spec.resolve(source.page_count()) else {
        return EmbedOutcome::Fallback("Invalid PDF embed: page out of range".into());
    };
    match spec {
        PdfEmbedSpec::Page { crop, .. } => EmbedOutcome::Page {
            source,
            page: range.start,
            crop,
        },
        PdfEmbedSpec::Book { view, .. } => EmbedOutcome::Book {
            source,
            range,
            view,
        },
    }
}

pub struct PdfPageEmbed {
    source: Arc<dyn PageSource>,
    page: u32,
    crop: NormRect,
    cache: Entity<PageBitmapCache>,
    consumer: ConsumerId,
    embed_id: u64,
    visible: bool,
    highlights: Vec<PageHighlight>,
    tool: ReaderTool,
    bounds: Option<Bounds<Pixels>>,
    drag: Vec<NormPt>,
    _subscription: Subscription,
}
impl EventEmitter<SelectionExtracted> for PdfPageEmbed {}
impl PdfPageEmbed {
    pub fn new(
        source: Arc<dyn PageSource>,
        page: u32,
        crop: Option<NormRect>,
        cache: Entity<PageBitmapCache>,
        embed_id: u64,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let consumer = cache.update(cx, |cache, _| cache.register_consumer(source.clone()));
        let subscription = cx.observe(&cache, |_, _, cx| cx.notify());
        cx.on_release(|this: &mut Self, cx| {
            this.cache
                .update(cx, |cache, cx| cache.release_consumer(this.consumer, cx))
        })
        .detach();
        Self {
            source,
            page,
            crop: crop.unwrap_or(NormRect {
                x0: 0,
                y0: 0,
                x1: 10000,
                y1: 10000,
            }),
            cache,
            consumer,
            embed_id,
            visible: true,
            highlights: Vec::new(),
            tool: ReaderTool::Browse,
            bounds: None,
            drag: Vec::new(),
            _subscription: subscription,
        }
    }
    pub fn set_visible(&mut self, visible: bool, cx: &mut Context<Self>) {
        self.visible = visible;
        self.cache.update(cx, |cache, cx| {
            cache.set_visible(self.consumer, visible);
            if !visible {
                cache.request(self.consumer, &[], cx);
            }
        });
        cx.notify();
    }
    pub fn set_highlights(&mut self, highlights: Vec<PageHighlight>) {
        self.highlights = highlights;
    }
    pub fn set_tool(&mut self, tool: ReaderTool) {
        self.tool = tool;
        self.drag.clear();
    }
    fn local(&self, p: Point<Pixels>) -> Option<NormPt> {
        let b = self.bounds?;
        let x = (f32::from(p.x - b.left()) / f32::from(b.size.width)).clamp(0.0, 1.0);
        let y = (f32::from(p.y - b.top()) / f32::from(b.size.height)).clamp(0.0, 1.0);
        Some(NormPt {
            x: (f32::from(self.crop.x0) + x * f32::from(self.crop.x1 - self.crop.x0)) as u16,
            y: (f32::from(self.crop.y0) + y * f32::from(self.crop.y1 - self.crop.y0)) as u16,
        })
    }
    fn down(&mut self, e: &MouseDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        if self.tool != ReaderTool::Browse
            && let Some(p) = self.local(e.position)
        {
            self.drag = vec![p, p];
            cx.stop_propagation();
            cx.notify();
        }
    }
    fn moved(&mut self, e: &MouseMoveEvent, _: &mut Window, cx: &mut Context<Self>) {
        if !self.drag.is_empty()
            && let Some(p) = self.local(e.position)
        {
            if self.tool == ReaderTool::TextDrag {
                self.drag.truncate(1);
            }
            self.drag.push(p);
            cx.stop_propagation();
            cx.notify();
        }
    }
    fn up(&mut self, _: &MouseUpEvent, _: &mut Window, cx: &mut Context<Self>) {
        if !self.drag.is_empty() {
            let poly = if self.tool == ReaderTool::TextDrag {
                drag_rect_polygon(self.drag[0], *self.drag.last().unwrap_or(&self.drag[0])).to_vec()
            } else {
                self.drag.clone()
            };
            let layer = self.source.text_layer(self.page);
            let regions = self.source.image_regions(self.page);
            if let Some(selection) = select_lasso(
                layer.as_deref(),
                &regions,
                &poly,
                SelectionCtx {
                    source_rev: self.source.source_id(),
                    abs_page: self.page,
                    embed_id: Some(self.embed_id),
                },
            ) {
                cx.emit(selection);
            }
            self.drag.clear();
            cx.stop_propagation();
            cx.notify();
        }
    }
}
impl Render for PdfPageEmbed {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let entity = cx.entity();
        let bounds_entity = entity.clone();
        let scale = window.scale_factor();
        div()
            .size_full()
            .overflow_hidden()
            .on_mouse_down(MouseButton::Left, cx.listener(Self::down))
            .on_mouse_move(cx.listener(Self::moved))
            .on_mouse_up(MouseButton::Left, cx.listener(Self::up))
            .on_mouse_up_out(MouseButton::Left, cx.listener(Self::up))
            .child(
                canvas(
                    move |b, _, cx| {
                        bounds_entity.update(cx, |this, _| this.bounds = Some(b));
                    },
                    move |bounds, (), window, cx| {
                        entity.update(cx, |this, cx| {
                            let cw = f32::from(this.crop.x1 - this.crop.x0) / 10000.0;
                            let ch = f32::from(this.crop.y1 - this.crop.y0) / 10000.0;
                            let w = f32::from(bounds.size.width) / cw;
                            let h = f32::from(bounds.size.height) / ch;
                            let full = Bounds::new(
                                point(
                                    bounds.left() - px(w * f32::from(this.crop.x0) / 10000.0),
                                    bounds.top() - px(h * f32::from(this.crop.y0) / 10000.0),
                                ),
                                size(px(w), px(h)),
                            );
                            let cap = 4096.0_f32.min(4096.0 * w / h.max(1.0)).max(1.0);
                            let width = (w * scale).ceil().clamp(1.0, cap) as u32;
                            let key = CacheKey {
                                source_id: this.source.source_id(),
                                page: this.page,
                                lod: Lod::Page,
                                width_px: width,
                            };
                            this.cache.update(cx, |cache, cx| {
                                cache.request(
                                    this.consumer,
                                    if this.visible && w > 0.0 && h > 0.0 {
                                        std::slice::from_ref(&key)
                                    } else {
                                        &[]
                                    },
                                    cx,
                                )
                            });
                            window.with_content_mask(Some(ContentMask { bounds }), |window| {
                                window.paint_quad(fill(bounds, hsla(0.0, 0.0, 0.9, 1.0)));
                                this.cache.update(cx, |cache, _| {
                                    if let CacheLookup::Ready(img) = cache.get(key) {
                                        let _ = window.paint_image(
                                            full,
                                            full,
                                            Default::default(),
                                            img,
                                            0,
                                            false,
                                        );
                                        cache.mark_painted(key);
                                    }
                                });
                                for highlight in
                                    this.highlights.iter().filter(|h| h.page == this.page)
                                {
                                    let c = highlight.color;
                                    overlay::paint_highlights(
                                        window,
                                        full.origin,
                                        (w.max(1.0) as u32, h.max(1.0) as u32),
                                        &highlight.rects,
                                        rgba(
                                            ((c.r * 255.0) as u32) << 24
                                                | ((c.g * 255.0) as u32) << 16
                                                | ((c.b * 255.0) as u32) << 8
                                                | (c.a * 255.0) as u32,
                                        )
                                        .into(),
                                    );
                                }
                            });
                            this.cache.update(cx, |cache, _| cache.flush(window));
                        });
                    },
                )
                .size_full(),
            )
    }
}

enum BookView {
    Reader(Entity<PageReaderView>),
    Catalog(Entity<PageCatalogView>),
}
pub struct PdfBookEmbed {
    view: BookView,
}
impl PdfBookEmbed {
    pub fn new(
        source: Arc<dyn PageSource>,
        range: Range<u32>,
        view: EmbedView,
        cache: Entity<PageBitmapCache>,
        _: u64,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let view = match view {
            EmbedView::Reader => BookView::Reader(cx.new(|cx| {
                let mut v = PageReaderView::new(source, cache, window, cx);
                v.set_range(range);
                v
            })),
            EmbedView::Catalog => BookView::Catalog(cx.new(|cx| {
                let mut v = PageCatalogView::new(source, cache, window, cx);
                v.set_range(range);
                v
            })),
        };
        Self { view }
    }
    pub fn can_scroll(&self, dir: ScrollDir, cx: &App) -> bool {
        match &self.view {
            BookView::Reader(v) => v.read(cx).can_scroll(dir),
            BookView::Catalog(v) => v.read(cx).can_scroll(dir),
        }
    }
    pub fn set_visible(&mut self, visible: bool, cx: &mut Context<Self>) {
        match &self.view {
            BookView::Reader(v) => v.update(cx, |v, cx| v.set_visible(visible, cx)),
            BookView::Catalog(v) => v.update(cx, |v, cx| v.set_visible(visible, cx)),
        }
    }
    pub fn set_highlights(&mut self, highlights: Vec<PageHighlight>, cx: &mut Context<Self>) {
        match &self.view {
            BookView::Reader(v) => v.update(cx, |v, _| v.set_highlights(highlights)),
            BookView::Catalog(v) => v.update(cx, |v, _| v.set_highlights(highlights)),
        }
    }
}
impl Render for PdfBookEmbed {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        let child = match &self.view {
            BookView::Reader(v) => v.clone().into_any_element(),
            BookView::Catalog(v) => v.clone().into_any_element(),
        };
        div().size_full().overflow_hidden().child(child)
    }
}
pub struct FallbackCard(pub SharedString);
impl Render for FallbackCard {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        div().size_full().child(self.0.clone())
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use emaki_page_core::{CancelToken, ImageRegion, PageMeta, RenderError, RgbaBitmap, TextLayer};
    struct Source;
    impl PageSource for Source {
        fn source_id(&self) -> u64 {
            1
        }
        fn page_count(&self) -> u32 {
            4
        }
        fn page_meta(&self, _: u32) -> Option<PageMeta> {
            None
        }
        fn text_layer(&self, _: u32) -> Option<Arc<TextLayer>> {
            None
        }
        fn image_regions(&self, _: u32) -> Arc<[ImageRegion]> {
            Arc::from([])
        }
        fn render(
            &self,
            _: u32,
            _: u32,
            _: u32,
            _: &CancelToken,
        ) -> Result<RgbaBitmap, RenderError> {
            Err(RenderError::Cancelled)
        }
    }
    struct Resolver;
    impl PdfSourceResolver for Resolver {
        fn resolve(&self, src: &str) -> Option<Arc<dyn PageSource>> {
            (src == "x.pdf").then(|| Arc::new(Source) as Arc<dyn PageSource>)
        }
    }
    #[test]
    fn embed_resolves_and_rejects_invalid_specs() {
        assert!(matches!(
            resolve_embed("pdf-page", "x.pdf#page=2", &Resolver),
            EmbedOutcome::Page { page: 1, .. }
        ));
        assert!(
            matches!(resolve_embed("pdf-book", "x.pdf", &Resolver), EmbedOutcome::Book { range, view: EmbedView::Reader, .. } if range == (0..4))
        );
        assert!(
            matches!(resolve_embed("pdf-page", "x.pdf#page=99", &Resolver), EmbedOutcome::Fallback(s) if s == "Invalid PDF embed: page out of range")
        );
        for (kind, payload) in [
            ("pdf-page", "x.pdf#page=1&crop=-0.2,0.1,0.5,0.8"),
            ("pdf-book", "x.pdf#pages="),
        ] {
            assert!(
                matches!(resolve_embed(kind, payload, &Resolver), EmbedOutcome::Fallback(s) if s.starts_with("Invalid PDF embed:"))
            );
        }
        assert!(
            matches!(resolve_embed("pdf-book", "missing.pdf", &Resolver), EmbedOutcome::Fallback(s) if s == "PDF not found: missing.pdf")
        );
    }
}
