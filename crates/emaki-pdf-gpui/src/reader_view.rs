//! Continuous and single-page reader.
use crate::{
    cache::{CacheKey, CacheLookup, ConsumerId, Lod, PageBitmapCache},
    overlay,
};
use emaki_core::heightmap::Heightmap;
use emaki_page_core::{
    NormPt, PageHighlight, PageSource, SelectionCtx, SelectionExtracted, select_lasso,
};
use gpui::{
    App, Bounds, Context, Entity, EventEmitter, FocusHandle, Focusable, KeyDownEvent, MouseButton,
    MouseDownEvent, MouseMoveEvent, MouseUpEvent, Pixels, Point, Render, ScrollEvent, Subscription,
    TextAlign, TextRun, Window, canvas, div, fill, hsla, point, prelude::*, px, rgba, size,
};
use std::{ops::Range, sync::Arc};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReaderLayout {
    Continuous,
    Single,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReaderTool {
    Browse,
    TextDrag,
    Lasso,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ScrollDir {
    Up,
    Down,
}
#[derive(Clone, Debug)]
pub enum PageReaderEvent {
    SelectionExtracted(SelectionExtracted),
    PageChanged(u32),
}

pub fn visible_pages(map: &Heightmap, scroll_y: f32, viewport_h: f32) -> Range<u32> {
    if map.line_count() == 0 || viewport_h <= 0.0 {
        return 0..0;
    }
    let start = map.line_at_height(scroll_y.max(0.0)).0;
    let end_y = (scroll_y.max(0.0) + viewport_h).min(map.total_height());
    let end = if end_y >= map.total_height() {
        map.line_count()
    } else {
        let line = map.line_at_height(end_y).0;
        if map.line_start(line) >= end_y {
            line
        } else {
            line + 1
        }
    };
    start as u32..end.max(start).min(map.line_count()) as u32
}
pub fn page_lod_width(display_w: f32, scale: f32) -> u32 {
    (display_w * scale).ceil().clamp(1.0, 4096.0) as u32
}
pub fn drag_rect_polygon(a: NormPt, b: NormPt) -> [NormPt; 4] {
    let (x0, x1) = (a.x.min(b.x), a.x.max(b.x));
    let (y0, y1) = (a.y.min(b.y), a.y.max(b.y));
    [
        NormPt { x: x0, y: y0 },
        NormPt { x: x1, y: y0 },
        NormPt { x: x1, y: y1 },
        NormPt { x: x0, y: y1 },
    ]
}
fn clamp_zoom(pct: u32) -> u32 {
    pct.clamp(25, 400)
}
struct Drag {
    page: u32,
    points: Vec<NormPt>,
}
pub struct PageReaderView {
    source: Arc<dyn PageSource>,
    cache: Entity<PageBitmapCache>,
    consumer: ConsumerId,
    layout: ReaderLayout,
    tool: ReaderTool,
    zoom: u32,
    range: Range<u32>,
    page: u32,
    map: Heightmap,
    scroll_y: f32,
    bounds: Option<Bounds<Pixels>>,
    visible: bool,
    highlights: Vec<PageHighlight>,
    drag: Option<Drag>,
    focus: FocusHandle,
    _subscription: Subscription,
}
impl EventEmitter<PageReaderEvent> for PageReaderView {}
impl Focusable for PageReaderView {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}
impl PageReaderView {
    pub fn new(
        source: Arc<dyn PageSource>,
        cache: Entity<PageBitmapCache>,
        _window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let consumer = cache.update(cx, |cache, _| cache.register_consumer(source.clone()));
        let subscription = cx.observe(&cache, |_, _, cx| cx.notify());
        cx.on_release(|this: &mut Self, cx| {
            this.cache
                .update(cx, |cache, cx| cache.release_consumer(this.consumer, cx))
        })
        .detach();
        let count = source.page_count();
        let mut this = Self {
            source,
            cache,
            consumer,
            layout: ReaderLayout::Continuous,
            tool: ReaderTool::Browse,
            zoom: 100,
            range: 0..count,
            page: 0,
            map: Heightmap::new(1.0),
            scroll_y: 0.0,
            bounds: None,
            visible: true,
            highlights: Vec::new(),
            drag: None,
            focus: cx.focus_handle(),
            _subscription: subscription,
        };
        this.rebuild();
        this
    }
    fn rebuild(&mut self) {
        let mut map = Heightmap::new(1.0);
        map.set_line_count(self.source.page_count() as usize);
        let heights: Vec<_> = (0..self.source.page_count())
            .map(|page| {
                let h = self.source.page_meta(page).map_or(800.0, |m| {
                    if m.width > 0.0 {
                        600.0 * m.height / m.width
                    } else {
                        800.0
                    }
                });
                (
                    page as usize,
                    (h * self.zoom as f32 / 100.0 + 16.0).max(1.0),
                )
            })
            .collect();
        map.set_text_heights(&heights);
        self.map = map;
    }
    pub fn set_layout(&mut self, layout: ReaderLayout) {
        self.layout = layout;
    }
    pub fn set_zoom(&mut self, pct: u32) {
        let page = self.map.line_at_height(self.scroll_y).0;
        let offset = self.scroll_y - self.map.line_start(page);
        let old = self.zoom;
        self.zoom = clamp_zoom(pct);
        self.rebuild();
        self.scroll_y = self.map.line_start(page) + offset * self.zoom as f32 / old as f32;
    }
    pub fn go_to_page(&mut self, page: u32) {
        if self.range.contains(&page) {
            self.page = page;
            self.scroll_y = self.map.line_start(page as usize);
        }
    }
    pub fn set_tool(&mut self, tool: ReaderTool) {
        self.tool = tool;
        self.drag = None;
    }
    pub fn set_highlights(&mut self, highlights: Vec<PageHighlight>) {
        self.highlights = highlights;
    }
    pub fn set_range(&mut self, range: Range<u32>) {
        let end = range.end.min(self.source.page_count());
        self.range = range.start.min(end)..end;
        if !self.range.contains(&self.page) {
            self.page = self.range.start;
            self.scroll_y = self.map.line_start(self.page as usize);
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
    pub fn can_scroll(&self, dir: ScrollDir) -> bool {
        match self.layout {
            ReaderLayout::Single => {
                let h = self.bounds.map_or(0.0, |b| f32::from(b.size.height));
                let start = self.map.line_start(self.page as usize);
                match dir {
                    ScrollDir::Up => self.scroll_y > start,
                    ScrollDir::Down => {
                        self.scroll_y + h < self.map.line_start(self.page as usize + 1)
                    }
                }
            }
            ReaderLayout::Continuous => {
                let h = self.bounds.map_or(0.0, |b| f32::from(b.size.height));
                match dir {
                    ScrollDir::Up => self.scroll_y > self.map.line_start(self.range.start as usize),
                    ScrollDir::Down => {
                        self.scroll_y + h < self.map.line_start(self.range.end as usize)
                    }
                }
            }
        }
    }
    fn page_bounds(&self, page: u32, bounds: Bounds<Pixels>) -> Bounds<Pixels> {
        let width = 600.0 * self.zoom as f32 / 100.0;
        let height = (self.map.text_height(page as usize) - 16.0).max(1.0);
        let top = self.map.line_start(page as usize) - self.scroll_y;
        Bounds::new(
            point(
                bounds.left() + (bounds.size.width - px(width)) / 2.0,
                bounds.top() + px(top),
            ),
            size(px(width), px(height)),
        )
    }
    fn point_on_page(&self, page: u32, position: Point<Pixels>) -> Option<NormPt> {
        let b = self.page_bounds(page, self.bounds?);
        Some(NormPt::from_local(
            f32::from(position.x - b.left()),
            f32::from(position.y - b.top()),
            f32::from(b.size.width),
            f32::from(b.size.height),
        ))
    }
    fn polygon(&self, drag: &Drag) -> Vec<NormPt> {
        if self.tool == ReaderTool::TextDrag && drag.points.len() >= 2 {
            drag_rect_polygon(
                drag.points[0],
                *drag.points.last().unwrap_or(&drag.points[0]),
            )
            .to_vec()
        } else {
            drag.points.clone()
        }
    }
    fn selection(&self, drag: &Drag) -> Option<SelectionExtracted> {
        let layer = self.source.text_layer(drag.page);
        let regions = self.source.image_regions(drag.page);
        select_lasso(
            layer.as_deref(),
            &regions,
            &self.polygon(drag),
            SelectionCtx {
                source_rev: self.source.source_id(),
                abs_page: drag.page,
                embed_id: None,
            },
        )
    }
    fn down(&mut self, e: &MouseDownEvent, window: &mut Window, cx: &mut Context<Self>) {
        window.focus(&self.focus, cx);
        if self.tool == ReaderTool::Browse {
            return;
        }
        if let Some(bounds) = self.bounds {
            let pages = if self.layout == ReaderLayout::Single {
                self.page..self.page.saturating_add(1)
            } else {
                visible_pages(&self.map, self.scroll_y, f32::from(bounds.size.height))
            };
            for page in pages.filter(|p| self.range.contains(p)) {
                if self.page_bounds(page, bounds).contains(&e.position) {
                    if let Some(p) = self.point_on_page(page, e.position) {
                        self.drag = Some(Drag {
                            page,
                            points: vec![p, p],
                        });
                        cx.stop_propagation();
                        cx.notify();
                    }
                    break;
                }
            }
        }
    }
    fn moved(&mut self, e: &MouseMoveEvent, _: &mut Window, cx: &mut Context<Self>) {
        if let Some(page) = self.drag.as_ref().map(|d| d.page)
            && let Some(p) = self.point_on_page(page, e.position)
        {
            if let Some(drag) = &mut self.drag {
                if self.tool == ReaderTool::TextDrag {
                    drag.points.truncate(1);
                }
                drag.points.push(p);
            }
            cx.stop_propagation();
            cx.notify();
        }
    }
    fn up(&mut self, _: &MouseUpEvent, _: &mut Window, cx: &mut Context<Self>) {
        if let Some(drag) = self.drag.take() {
            if let Some(selection) = self.selection(&drag) {
                cx.emit(PageReaderEvent::SelectionExtracted(selection));
            }
            cx.stop_propagation();
            cx.notify();
        }
    }
    fn scroll(&mut self, e: &ScrollEvent, _: &mut Window, cx: &mut Context<Self>) {
        let delta = f32::from(e.delta.pixel_delta(px(40.0)).y);
        let dir = if delta > 0.0 {
            ScrollDir::Up
        } else {
            ScrollDir::Down
        };
        if self.can_scroll(dir) {
            let h = self.bounds.map_or(0.0, |b| f32::from(b.size.height));
            let (start, end) = if self.layout == ReaderLayout::Single {
                (self.page, self.page.saturating_add(1).min(self.range.end))
            } else {
                (self.range.start, self.range.end)
            };
            let low = self.map.line_start(start as usize);
            let high = (self.map.line_start(end as usize) - h).max(low);
            self.scroll_y = (self.scroll_y - delta).clamp(low, high);
            let page = self.map.line_at_height(self.scroll_y).0 as u32;
            if page != self.page {
                self.page = page;
                cx.emit(PageReaderEvent::PageChanged(page));
            }
            cx.stop_propagation();
            cx.notify();
        }
    }
    fn key(&mut self, e: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        if self.layout == ReaderLayout::Single {
            let next = match e.keystroke.key.as_str() {
                "pageup" if self.page > self.range.start => Some(self.page - 1),
                "pagedown" if self.page.saturating_add(1) < self.range.end => Some(self.page + 1),
                _ => None,
            };
            if let Some(page) = next {
                self.go_to_page(page);
                cx.emit(PageReaderEvent::PageChanged(page));
                cx.notify();
            }
        }
    }
}
impl Render for PageReaderView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let entity = cx.entity();
        let bounds_entity = entity.clone();
        let scale = window.scale_factor();
        div()
            .size_full()
            .overflow_hidden()
            .track_focus(&self.focus)
            .on_mouse_down(MouseButton::Left, cx.listener(Self::down))
            .on_mouse_move(cx.listener(Self::moved))
            .on_mouse_up(MouseButton::Left, cx.listener(Self::up))
            .on_mouse_up_out(MouseButton::Left, cx.listener(Self::up))
            .on_scroll(cx.listener(Self::scroll))
            .on_key_down(cx.listener(Self::key))
            .child(
                canvas(
                    move |bounds, _, cx| {
                        bounds_entity.update(cx, |this, _| this.bounds = Some(bounds));
                    },
                    move |bounds, (), window, cx| {
                        entity.update(cx, |this, cx| {
                            let pages = if !this.visible {
                                0..0
                            } else if this.layout == ReaderLayout::Single {
                                this.page..this.page.saturating_add(1)
                            } else {
                                visible_pages(
                                    &this.map,
                                    this.scroll_y,
                                    f32::from(bounds.size.height),
                                )
                            };
                            let pages: Vec<_> = pages.filter(|p| this.range.contains(p)).collect();
                            let mut keys = Vec::new();
                            for &page in &pages {
                                let b = this.page_bounds(page, bounds);
                                let width = f32::from(b.size.width);
                                let height = f32::from(b.size.height);
                                let cap = if height > width {
                                    4096.0 * width / height
                                } else {
                                    4096.0
                                };
                                let w = page_lod_width(width, scale).min(cap.max(1.0) as u32);
                                for (lod, w) in [(Lod::Thumbnail, 120), (Lod::Page, w)] {
                                    keys.push(CacheKey {
                                        source_id: this.source.source_id(),
                                        page,
                                        lod,
                                        width_px: w,
                                    });
                                }
                            }
                            this.cache
                                .update(cx, |cache, cx| cache.request(this.consumer, &keys, cx));
                            for (i, &page) in pages.iter().enumerate() {
                                let b = this.page_bounds(page, bounds);
                                window.paint_quad(fill(b, hsla(0.0, 0.0, 0.9, 1.0)));
                                let thumb = keys[i * 2];
                                let full = keys[i * 2 + 1];
                                let painted = this.cache.update(cx, |cache, _| {
                                    let found = match cache.get(full) {
                                        CacheLookup::Ready(img) => Some((full, img)),
                                        _ => match cache.get(thumb) {
                                            CacheLookup::Ready(img) => Some((thumb, img)),
                                            _ => None,
                                        },
                                    };
                                    if let Some((key, img)) = found {
                                        let _ = window.paint_image(
                                            b,
                                            b,
                                            Default::default(),
                                            img,
                                            0,
                                            false,
                                        );
                                        cache.mark_painted(key);
                                        true
                                    } else {
                                        false
                                    }
                                });
                                if !painted {
                                    let label = format!("{}", page + 1);
                                    let run = TextRun {
                                        len: label.len(),
                                        font: window.text_style().font(),
                                        color: hsla(0.0, 0.0, 0.3, 1.0),
                                        background_color: None,
                                        underline: None,
                                        strikethrough: None,
                                    };
                                    let line = window.text_system().shape_line(
                                        label.into(),
                                        px(16.0),
                                        &[run],
                                        None,
                                    );
                                    let _ = line.paint(
                                        point(b.left() + px(8.0), b.top() + px(8.0)),
                                        px(20.0),
                                        TextAlign::Left,
                                        None,
                                        window,
                                        cx,
                                    );
                                }
                                let sz = (
                                    f32::from(b.size.width).max(1.0) as u32,
                                    f32::from(b.size.height).max(1.0) as u32,
                                );
                                for h in this.highlights.iter().filter(|h| h.page == page) {
                                    let c = h.color;
                                    overlay::paint_highlights(
                                        window,
                                        b.origin,
                                        sz,
                                        &h.rects,
                                        rgba(
                                            ((c.r * 255.0) as u32) << 24
                                                | ((c.g * 255.0) as u32) << 16
                                                | ((c.b * 255.0) as u32) << 8
                                                | (c.a * 255.0) as u32,
                                        )
                                        .into(),
                                    );
                                }
                                if let Some(drag) = this.drag.as_ref().filter(|d| d.page == page) {
                                    if let Some(selection) = this.selection(drag) {
                                        overlay::paint_highlights(
                                            window,
                                            b.origin,
                                            sz,
                                            &selection.sentence_rects,
                                            hsla(0.58, 0.8, 0.5, 0.3),
                                        );
                                    }
                                    let points: Vec<_> = this
                                        .polygon(drag)
                                        .iter()
                                        .map(|p| {
                                            point(
                                                b.left()
                                                    + b.size.width * (f32::from(p.x) / 10000.0),
                                                b.top()
                                                    + b.size.height * (f32::from(p.y) / 10000.0),
                                            )
                                        })
                                        .collect();
                                    overlay::paint_lasso(
                                        window,
                                        &points,
                                        hsla(0.58, 0.8, 0.5, 0.9),
                                    );
                                }
                            }
                            this.cache.update(cx, |cache, _| cache.flush(window));
                        });
                    },
                )
                .size_full(),
            )
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn reader_visible_ranges_and_zoom() {
        let mut h = Heightmap::new(100.0);
        h.set_line_count(4);
        assert_eq!(visible_pages(&h, 0.0, 100.0), 0..1);
        assert_eq!(visible_pages(&h, 150.0, 100.0), 1..3);
        assert_eq!(visible_pages(&h, 350.0, 100.0), 3..4);
        h.set_line_height(200.0);
        assert_eq!(visible_pages(&h, 200.0, 100.0), 1..2);
    }
    #[test]
    fn reader_lod_and_quad() {
        assert_eq!(clamp_zoom(10), 25);
        assert_eq!(page_lod_width(3000.0, 2.0), 4096);
        assert_eq!(
            drag_rect_polygon(NormPt { x: 8, y: 9 }, NormPt { x: 2, y: 3 }),
            [
                NormPt { x: 2, y: 3 },
                NormPt { x: 8, y: 3 },
                NormPt { x: 8, y: 9 },
                NormPt { x: 2, y: 9 }
            ]
        );
    }
}
