//! Virtualized page catalog.
use crate::{
    cache::{CacheKey, CacheLookup, ConsumerId, Lod, PageBitmapCache},
    catalog_grid::{self, CatalogMode, GestureMachine, GestureOutcome, GridMetrics},
    overlay,
    reader_view::ScrollDir,
};
use emaki_page_core::{PageHighlight, PageSource, SelectionCtx, SelectionExtracted, select_lasso};
use gpui::{
    App, Bounds, Context, DispatchPhase, Entity, EventEmitter, FocusHandle, Focusable,
    HitboxBehavior, KeyDownEvent, MouseButton, MouseDownEvent, MouseMoveEvent, MouseUpEvent,
    Pixels, Render, ScrollEvent, ScrollStrategy, Subscription, TextAlign, TextRun,
    UniformListScrollHandle, Window, canvas, div, fill, hsla, point, prelude::*, px, rgba, size,
    uniform_list,
};
use std::{cell::Cell, ops::Range, rc::Rc, sync::Arc};

fn wheel_consumes(offset_y: f32, max_offset_y: f32, delta_y: f32) -> bool {
    max_offset_y > 0.0
        && ((delta_y > 0.0 && offset_y < 0.0) || (delta_y < 0.0 && -offset_y < max_offset_y))
}

#[derive(Clone, Debug)]
pub enum PageCatalogEvent {
    PageActivated(u32),
    SelectionExtracted(SelectionExtracted),
}

pub struct PageCatalogView {
    source: Arc<dyn PageSource>,
    cache: Entity<PageBitmapCache>,
    consumer: ConsumerId,
    card: f32,
    width: f32,
    range: Range<u32>,
    highlights: Vec<PageHighlight>,
    visible: bool,
    focus: FocusHandle,
    focused_page: u32,
    scroll: UniformListScrollHandle,
    gesture: GestureMachine,
    capture_origin: Option<(f32, f32, u32)>,
    lasso: Vec<(f32, f32)>,
    _subscription: Subscription,
}
impl EventEmitter<PageCatalogEvent> for PageCatalogView {}
impl Focusable for PageCatalogView {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}
impl PageCatalogView {
    pub fn new(
        source: Arc<dyn PageSource>,
        cache: Entity<PageBitmapCache>,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let consumer = cache.update(cx, |c, _| c.register_consumer(source.clone()));
        let subscription = cx.observe(&cache, |_, _, cx| cx.notify());
        cx.on_release(|this: &mut Self, cx| {
            this.cache
                .update(cx, |c, cx| c.release_consumer(this.consumer, cx));
        })
        .detach();
        let count = source.page_count();
        Self {
            source,
            cache,
            consumer,
            card: 160.0,
            width: 160.0,
            range: 0..count,
            highlights: Vec::new(),
            visible: true,
            focus: cx.focus_handle(),
            focused_page: 0,
            scroll: UniformListScrollHandle::new(),
            gesture: GestureMachine::default(),
            capture_origin: None,
            lasso: Vec::new(),
            _subscription: subscription,
        }
    }
    pub fn can_scroll(&self, dir: ScrollDir) -> bool {
        let state = self.scroll.0.borrow();
        let handle = &state.base_handle;
        wheel_consumes(
            handle.offset().y.into(),
            handle.max_offset().y.into(),
            match dir {
                ScrollDir::Up => 1.0,
                ScrollDir::Down => -1.0,
            },
        )
    }
    pub fn set_card_size(&mut self, px: f32) {
        self.card = px.clamp(120.0, 360.0);
    }
    pub fn set_highlights(&mut self, highlights: Vec<PageHighlight>) {
        self.highlights = highlights;
    }
    pub fn set_range(&mut self, range: Range<u32>) {
        let end = range.end.min(self.source.page_count());
        self.range = range.start.min(end)..end;
        self.focused_page = self.focused_page.clamp(
            self.range.start,
            end.saturating_sub(1).max(self.range.start),
        );
    }
    pub fn set_mode(&mut self, mode: CatalogMode) {
        self.gesture.on_escape();
        self.gesture.mode = mode;
        self.capture_origin = None;
        self.lasso.clear();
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
    fn metrics(&self) -> GridMetrics {
        catalog_grid::grid_metrics(self.width, self.card, 8.0)
    }
    fn aspect(&self, page: u32) -> f32 {
        self.source.page_meta(page).map_or(0.75, |m| {
            if m.width.is_finite() && m.height.is_finite() && m.width > 0.0 && m.height > 0.0 {
                m.width / m.height
            } else {
                0.75
            }
        })
    }
    fn key(&mut self, event: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        let cols = self.metrics().cols as u32;
        let page = match event.keystroke.key.as_str() {
            "escape" => {
                self.gesture.on_escape();
                self.capture_origin = None;
                self.lasso.clear();
                cx.notify();
                return;
            }
            "enter" => {
                if let GestureOutcome::Activate(page) = self.gesture.on_key_enter(self.focused_page)
                    && self.range.contains(&page)
                {
                    cx.emit(PageCatalogEvent::PageActivated(page));
                }
                return;
            }
            "left" => self.focused_page.saturating_sub(1),
            "right" => self.focused_page.saturating_add(1),
            "up" => self.focused_page.saturating_sub(cols),
            "down" => self.focused_page.saturating_add(cols),
            _ => return,
        };
        if !self.range.is_empty() {
            self.focused_page = page.clamp(self.range.start, self.range.end - 1);
            self.scroll.scroll_to_item(
                (self.focused_page - self.range.start) as usize / cols as usize,
                ScrollStrategy::Nearest,
            );
            cx.notify();
        }
    }
    fn move_pointer(&mut self, e: &MouseMoveEvent, _: &mut Window, cx: &mut Context<Self>) {
        if let Some((x, y, _)) = self.capture_origin {
            let p = (f32::from(e.position.x) - x, f32::from(e.position.y) - y);
            self.gesture.on_move(p);
            self.lasso.push(p);
            cx.notify();
        }
    }
    fn up(&mut self, e: &MouseUpEvent, _: &mut Window, cx: &mut Context<Self>) {
        if let Some((x, y, row_start)) = self.capture_origin.take() {
            let p = (f32::from(e.position.x) - x, f32::from(e.position.y) - y);
            match self.gesture.on_up(p) {
                GestureOutcome::Activate(p) => {
                    cx.emit(PageCatalogEvent::PageActivated(row_start + p))
                }
                GestureOutcome::LassoDone { page, points } => {
                    let page = row_start + page;
                    let points: Vec<_> = points.into_iter().map(catalog_grid::to_norm).collect();
                    let layer = self.source.text_layer(page);
                    if let Some(selection) = select_lasso(
                        layer.as_deref(),
                        &self.source.image_regions(page),
                        &points,
                        SelectionCtx {
                            source_rev: self.source.source_id(),
                            abs_page: page,
                            embed_id: None,
                        },
                    ) {
                        cx.emit(PageCatalogEvent::SelectionExtracted(selection));
                    }
                }
                _ => {}
            }
            self.lasso.clear();
            cx.notify();
        }
    }
    fn down_row(
        &mut self,
        event: &MouseDownEvent,
        row: usize,
        bounds: Bounds<Pixels>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) {
        window.focus(&self.focus, cx);
        let m = self.metrics();
        let start = self.range.start + (row * m.cols) as u32;
        let end = (start + m.cols as u32).min(self.range.end);
        let aspects: Vec<_> = (start..end).map(|p| self.aspect(p)).collect();
        let origin = (f32::from(bounds.left()), f32::from(bounds.top()));
        let p = (
            f32::from(event.position.x) - origin.0,
            f32::from(event.position.y) - origin.1,
        );
        if let Some((page, _)) = catalog_grid::catalog_hit(p, 0.0, &m, &aspects) {
            self.focused_page = start + page;
            self.gesture.on_down(p, 0.0, &m, &aspects);
            self.capture_origin = Some((origin.0, origin.1, start));
            self.lasso = vec![p];
            cx.notify();
        }
    }
}
impl Render for PageCatalogView {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let m = self.metrics();
        let count = (self.range.end - self.range.start) as usize;
        let rows = count.div_ceil(m.cols);
        let scale = window.scale_factor();
        let width_entity = cx.entity();
        let scroll = self.scroll.clone();
        let capture_scroll = scroll.clone();
        let consumes = Rc::new(Cell::new(false));
        let capture_consumes = consumes.clone();
        div().size_full().relative().track_focus(&self.focus)
            .on_scroll(move |_, _, cx| { if consumes.get() { cx.stop_propagation(); } })
            .on_key_down(cx.listener(Self::key))
            .on_mouse_move(cx.listener(Self::move_pointer))
            .on_mouse_up(MouseButton::Left, cx.listener(Self::up))
            .on_mouse_up_out(MouseButton::Left, cx.listener(Self::up))
            .child(canvas(move |bounds, _, cx| {
                width_entity.update(cx, |this, cx| {
                    let width = f32::from(bounds.size.width);
                    if width > 0.0 && (width - this.width).abs() > 0.5 { this.width = width; cx.notify(); }
                });
            }, |_, (), _, _| {}).absolute().size_full())
            .child(canvas(
                |bounds, window, _| window.insert_hitbox(bounds, HitboxBehavior::Normal),
                move |_, hitbox, window, _| {
                    let scroll = capture_scroll.clone();
                    let consumes = capture_consumes.clone();
                    window.on_mouse_event(move |event: &ScrollEvent, phase, window, _| {
                        if phase == DispatchPhase::Capture {
                            let state = scroll.0.borrow();
                            let handle = &state.base_handle;
                            consumes.set(hitbox.is_hovered(window) && wheel_consumes(
                                handle.offset().y.into(), handle.max_offset().y.into(),
                                event.delta.pixel_delta(px(40.0)).y.into(),
                            ));
                        }
                    });
                },
            ).absolute().size_full())
            .child(uniform_list("catalog-rows", rows, cx.processor(move |this, range: Range<usize>, window, cx| {
                let m = this.metrics();
                let demand_start = range.start.saturating_sub(1);
                let demand_end = range.end.saturating_add(1).min(rows);
                let mut keys = Vec::new();
                if this.visible {
                    for index in demand_start * m.cols..(demand_end * m.cols).min(count) {
                        let page = this.range.start + index as u32;
                        let (_, _, w, h) = catalog_grid::fit_page(m.card, m.cell_h, this.aspect(page));
                        if w > 0.0 && h > 0.0 {
                            let width = (w * scale).ceil().min(720.0 * w / h.max(w)).max(1.0) as u32;
                            keys.push(CacheKey { source_id: this.source.source_id(), page, lod: Lod::Thumbnail, width_px: width });
                        }
                    }
                }
                this.cache.update(cx, |cache, cx| cache.request(this.consumer, &keys, cx));
                this.cache.update(cx, |cache, _| cache.flush(window));
                range.map(|row| {
                    let entity = cx.entity();
                    let draw_entity = entity.clone();
                    let row_keys = keys.clone();
                    let row_bounds = Rc::new(Cell::new(None));
                    let paint_bounds = row_bounds.clone();
                    div().id(row).w_full().h(px(m.cell_h + m.gap))
                    .on_mouse_down(MouseButton::Left, move |event, window, cx| {
                        if let Some(bounds) = row_bounds.get() { entity.update(cx, |this, cx| this.down_row(event, row, bounds, window, cx)); }
                    }).child(
                        canvas(move |bounds, _, _| { paint_bounds.set(Some(bounds)); }, move |bounds, (), window, cx| {
                            draw_entity.update(cx, |this, cx| {
                                let start = this.range.start + (row * m.cols) as u32;
                                let end = (start + m.cols as u32).min(this.range.end);
                                for page in start..end {
                                    let col = (page - start) as f32;
                                    let (x, y, w, h) = catalog_grid::fit_page(m.card, m.cell_h, this.aspect(page));
                                    let b = Bounds::new(point(bounds.left() + px(col * (m.card + m.gap) + x), bounds.top() + px(y)), size(px(w), px(h)));
                                    window.paint_quad(fill(b, hsla(0.0, 0.0, 0.9, 1.0)));
                                    let key = row_keys.iter().find(|k| k.page == page).copied();
                                    let painted = key.is_some_and(|key| this.cache.update(cx, |cache, _| {
                                        if let CacheLookup::Ready(img) = cache.get(key) {
                                            let _ = window.paint_image(b, b, Default::default(), img, 0, false);
                                            cache.mark_painted(key); true
                                        } else { false }
                                    }));
                                    if !painted {
                                        let label = format!("{}", page + 1);
                                        let run = TextRun { len: label.len(), font: window.text_style().font(), color: hsla(0.0, 0.0, 0.3, 1.0), background_color: None, underline: None, strikethrough: None };
                                        let line = window.text_system().shape_line(label.into(), px(16.0), &[run], None);
                                        let _ = line.paint(point(b.left() + px(8.0), b.top() + px(8.0)), px(20.0), TextAlign::Left, None, window, cx);
                                    }
                                    for highlight in this.highlights.iter().filter(|h| h.page == page) {
                                        let c = highlight.color;
                                        let color = rgba(((c.r * 255.0) as u32) << 24 | ((c.g * 255.0) as u32) << 16 | ((c.b * 255.0) as u32) << 8 | (c.a * 255.0) as u32);
                                        overlay::paint_highlights(window, b.origin, (w.max(1.0) as u32, h.max(1.0) as u32), &highlight.rects, color.into());
                                    }
                                }
                                if this.gesture.mode == CatalogMode::Select && this.capture_origin.is_some_and(|(_, _, s)| s == start) {
                                    let pts: Vec<_> = this.lasso.iter().map(|&(x, y)| point(bounds.left() + px(x), bounds.top() + px(y))).collect();
                                    overlay::paint_lasso(window, &pts, hsla(0.58, 0.8, 0.5, 0.9));
                                }
                                this.cache.update(cx, |cache, _| cache.flush(window));
                            });
                        }).size_full()
                    )
                }).collect::<Vec<_>>()
            })).track_scroll(&scroll).size_full())
    }
}

#[cfg(test)]
mod catalog_scroll_tests {
    use super::wheel_consumes;

    #[test]
    fn top_up_bubbles() {
        assert!(!wheel_consumes(0.0, 500.0, 40.0));
    }
    #[test]
    fn top_down_consumes() {
        assert!(wheel_consumes(0.0, 500.0, -40.0));
    }
    #[test]
    fn bottom_down_bubbles() {
        assert!(!wheel_consumes(-500.0, 500.0, -40.0));
    }
    #[test]
    fn middle_up_consumes() {
        assert!(wheel_consumes(-200.0, 500.0, 40.0));
    }
    #[test]
    fn no_range_bubbles() {
        assert!(!wheel_consumes(-100.0, 0.0, -40.0));
    }
    #[test]
    fn zero_delta_bubbles() {
        assert!(!wheel_consumes(-200.0, 500.0, 0.0));
    }
}
