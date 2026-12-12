//! Crisp 16x16 monochrome vector icons, themed tooltips, and icon buttons.

use std::f32::consts::TAU;

use gpui::prelude::*;
use gpui::{
    AnyElement, AnyView, App, Bounds, Context, Div, ElementId, Hsla, PathBuilder, Pixels,
    SharedString, Stateful, Window, canvas, div, hsla, point, px,
};

/// Monochrome geometric icon identifiers for toolbars and panes.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum IconKind {
    OpenPdf,
    OpenImages,
    Back,
    Forward,
    PdfView,
    CanvasView,
    RunOcr,
    Menu,
    Settings,
    Toc,
    Search,
    Chat,
    History,
    Pin,
    Close,
    Library,
}

/// Color palette for monochrome icon buttons and their hover tooltips.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct IconTheme {
    pub surface_bg: Hsla,
    pub text: Hsla,
    pub border: Hsla,
    pub hover_bg: Hsla,
    pub active_bg: Hsla,
    pub active_fg: Hsla,
    pub active_border: Hsla,
    pub tooltip_bg: Hsla,
    pub tooltip_border: Hsla,
    pub tooltip_text: Hsla,
}

impl Default for IconTheme {
    fn default() -> Self {
        Self {
            surface_bg: hsla(0.0, 0.0, 0.12, 1.0),
            text: hsla(0.0, 0.0, 0.90, 1.0),
            border: hsla(0.0, 0.0, 0.28, 1.0),
            hover_bg: hsla(0.0, 0.0, 0.24, 1.0),
            active_bg: hsla(0.58, 0.72, 0.56, 1.0),
            active_fg: hsla(0.0, 0.0, 0.10, 1.0),
            active_border: hsla(0.58, 0.72, 0.56, 1.0),
            tooltip_bg: hsla(0.0, 0.0, 0.16, 1.0),
            tooltip_border: hsla(0.0, 0.0, 0.28, 1.0),
            tooltip_text: hsla(0.0, 0.0, 0.90, 1.0),
        }
    }
}

impl IconTheme {
    /// Returns `(background, foreground, border)` colors for a button state.
    #[must_use]
    pub fn button_colors(&self, active: bool) -> (Hsla, Hsla, Hsla) {
        if active {
            (self.active_bg, self.active_fg, self.active_border)
        } else {
            (self.surface_bg, self.text, self.border)
        }
    }
}

struct TextTooltip {
    text: SharedString,
    theme: IconTheme,
}

impl Render for TextTooltip {
    fn render(&mut self, _window: &mut Window, _cx: &mut Context<Self>) -> impl IntoElement {
        div()
            .px(px(8.0))
            .py(px(4.0))
            .rounded(px(5.0))
            .bg(self.theme.tooltip_bg)
            .border_1()
            .border_color(self.theme.tooltip_border)
            .text_color(self.theme.tooltip_text)
            .text_xs()
            .child(self.text.clone())
    }
}

/// Builds a bordered tooltip view for hover descriptions.
#[must_use]
pub fn tooltip_view(text: impl Into<SharedString>, theme: IconTheme, cx: &mut App) -> AnyView {
    let text = text.into();
    cx.new(move |_| TextTooltip { text, theme }).into()
}

/// Renders a crisp monochrome geometric vector icon at `size_px` using GPUI `canvas`.
#[must_use]
pub fn render_icon(kind: IconKind, size_px: f32, color: Hsla) -> AnyElement {
    canvas(
        |_bounds, _window, _cx| {},
        move |bounds, (), window, _cx| paint_icon(kind, bounds, color, window),
    )
    .w(px(size_px))
    .h(px(size_px))
    .flex_none()
    .into_any_element()
}

fn button_shell(
    id: impl Into<ElementId>,
    active: bool,
    description: SharedString,
    theme: IconTheme,
) -> (Stateful<Div>, Hsla) {
    let (bg, fg, border) = theme.button_colors(active);
    let hover_bg = theme.hover_bg;
    let base = div()
        .id(id)
        .flex_none()
        .flex()
        .items_center()
        .justify_center()
        .cursor_pointer()
        .bg(bg)
        .border_1()
        .border_color(border)
        .tooltip(move |_window, cx| tooltip_view(description.clone(), theme, cx));
    let el = if active {
        base
    } else {
        base.hover(move |s| s.bg(hover_bg))
    };
    (el, fg)
}

/// Renders a 28x28 rounded icon button with hover highlight, active accent, and tooltip.
#[must_use]
pub fn icon_button(
    id: impl Into<ElementId>,
    kind: IconKind,
    active: bool,
    description: impl Into<SharedString>,
    theme: IconTheme,
) -> Stateful<Div> {
    let (el, fg) = button_shell(id, active, description.into(), theme);
    el.w(px(28.0))
        .h(px(28.0))
        .rounded(px(6.0))
        .child(render_icon(kind, 15.0, fg))
}

/// Renders a compact icon + short label button with hover highlight, active accent, and tooltip.
#[must_use]
pub fn icon_label_button(
    id: impl Into<ElementId>,
    kind: IconKind,
    label: impl Into<SharedString>,
    active: bool,
    description: impl Into<SharedString>,
    theme: IconTheme,
) -> Stateful<Div> {
    let (el, fg) = button_shell(id, active, description.into(), theme);
    el.h(px(26.0))
        .px(px(8.0))
        .flex_row()
        .gap(px(5.0))
        .rounded(px(5.0))
        .whitespace_nowrap()
        .text_color(fg)
        .child(render_icon(kind, 14.0, fg))
        .child(label.into())
}

struct CanvasPen<'a> {
    ox: f32,
    oy: f32,
    scale: f32,
    color: Hsla,
    window: &'a mut Window,
}

impl CanvasPen<'_> {
    fn pt(&self, x: f32, y: f32) -> gpui::Point<Pixels> {
        point(px(self.ox + x * self.scale), px(self.oy + y * self.scale))
    }

    fn poly(&mut self, xy: &[f32], width: f32, closed: bool) {
        let mut pts = xy.as_chunks::<2>().0.iter();
        let Some(&[x0, y0]) = pts.next() else { return };
        let mut b = PathBuilder::stroke(px((width * self.scale).max(1.0)));
        b.move_to(self.pt(x0, y0));
        for &[x, y] in pts {
            b.line_to(self.pt(x, y));
        }
        if closed {
            b.line_to(self.pt(x0, y0));
        }
        if let Ok(path) = b.build() {
            self.window.paint_path(path, self.color);
        }
    }

    fn line(&mut self, x1: f32, y1: f32, x2: f32, y2: f32, width: f32) {
        self.poly(&[x1, y1, x2, y2], width, false);
    }

    fn rect(&mut self, x: f32, y: f32, w: f32, h: f32, width: f32) {
        self.poly(&[x, y, x + w, y, x + w, y + h, x, y + h], width, true);
    }

    fn circle(&mut self, cx: f32, cy: f32, r: f32, width: f32, filled: bool) {
        const SEGS: usize = 18;
        let mut xy = Vec::with_capacity(SEGS * 2);
        for i in 0..SEGS {
            let a = (i as f32 / SEGS as f32) * TAU;
            xy.push(cx + r * a.cos());
            xy.push(cy + r * a.sin());
        }
        if filled {
            let mut b = PathBuilder::fill();
            b.move_to(self.pt(xy[0], xy[1]));
            for &[x, y] in xy[2..].as_chunks::<2>().0 {
                b.line_to(self.pt(x, y));
            }
            b.close();
            if let Ok(path) = b.build() {
                self.window.paint_path(path, self.color);
            }
        } else {
            self.poly(&xy, width, true);
        }
    }
}

fn paint_icon(kind: IconKind, bounds: Bounds<Pixels>, color: Hsla, window: &mut Window) {
    let (w, h) = (f32::from(bounds.size.width), f32::from(bounds.size.height));
    let side = w.min(h);
    if side <= 0.0 {
        return;
    }
    let mut pen = CanvasPen {
        ox: f32::from(bounds.origin.x) + (w - side) * 0.5,
        oy: f32::from(bounds.origin.y) + (h - side) * 0.5,
        scale: side / 16.0,
        color,
        window,
    };
    let s = 1.45;
    match kind {
        IconKind::OpenPdf => {
            pen.poly(
                &[3.0, 2.0, 10.0, 2.0, 13.0, 5.0, 13.0, 14.0, 3.0, 14.0],
                s,
                true,
            );
            pen.poly(&[10.0, 2.0, 10.0, 5.0, 13.0, 5.0], 1.2, false);
            pen.line(5.5, 8.5, 10.5, 8.5, 1.2);
            pen.line(5.5, 11.0, 9.0, 11.0, 1.2);
        }
        IconKind::OpenImages => {
            pen.rect(2.0, 3.0, 12.0, 10.0, s);
            pen.circle(5.5, 6.2, 1.1, 1.0, true);
            pen.poly(
                &[2.5, 11.8, 6.0, 8.4, 8.8, 10.6, 11.0, 8.6, 13.5, 11.8],
                1.25,
                false,
            );
        }
        IconKind::Back => pen.poly(&[10.5, 3.5, 5.5, 8.0, 10.5, 12.5], 1.7, false),
        IconKind::Forward => pen.poly(&[5.5, 3.5, 10.5, 8.0, 5.5, 12.5], 1.7, false),
        IconKind::PdfView => {
            pen.rect(3.0, 2.2, 10.0, 11.6, s);
            pen.line(5.5, 5.5, 10.5, 5.5, 1.2);
            pen.line(5.5, 8.0, 10.5, 8.0, 1.2);
            pen.line(5.5, 10.5, 8.5, 10.5, 1.2);
        }
        IconKind::CanvasView => {
            for (cx, cy) in [(3.8, 4.2), (12.2, 4.2), (8.0, 12.2)] {
                pen.circle(cx, cy, 1.6, 1.3, false);
            }
            pen.line(5.5, 4.2, 10.5, 4.2, 1.25);
            pen.line(4.7, 5.6, 7.1, 10.7, 1.25);
            pen.line(11.3, 5.6, 8.9, 10.7, 1.25);
        }
        IconKind::RunOcr => {
            pen.poly(&[2.5, 5.5, 2.5, 2.5, 5.5, 2.5], s, false);
            pen.poly(&[10.5, 2.5, 13.5, 2.5, 13.5, 5.5], s, false);
            pen.poly(&[2.5, 10.5, 2.5, 13.5, 5.5, 13.5], s, false);
            pen.poly(&[10.5, 13.5, 13.5, 13.5, 13.5, 10.5], s, false);
            pen.line(4.2, 8.0, 11.8, 8.0, 1.35);
        }
        IconKind::Menu => {
            pen.line(2.5, 4.0, 13.5, 4.0, 1.6);
            pen.line(2.5, 8.0, 13.5, 8.0, 1.6);
            pen.line(2.5, 12.0, 13.5, 12.0, 1.6);
        }
        IconKind::Settings => {
            pen.circle(8.0, 8.0, 2.1, 1.3, false);
            pen.circle(8.0, 8.0, 4.5, 1.4, false);
            for i in 0..8 {
                let a = (i as f32 / 8.0) * TAU;
                let (c, sn) = (a.cos(), a.sin());
                pen.line(
                    8.0 + 4.4 * c,
                    8.0 + 4.4 * sn,
                    8.0 + 6.5 * c,
                    8.0 + 6.5 * sn,
                    1.5,
                );
            }
        }
        IconKind::Toc => {
            for y in [4.0, 8.0, 12.0] {
                pen.circle(3.2, y, 0.95, 1.0, true);
            }
            pen.line(6.0, 4.0, 13.5, 4.0, 1.4);
            pen.line(6.0, 8.0, 13.5, 8.0, 1.4);
            pen.line(6.0, 12.0, 11.5, 12.0, 1.4);
        }
        IconKind::Search => {
            pen.circle(6.8, 6.8, 3.9, s, false);
            pen.line(9.8, 9.8, 13.5, 13.5, 1.7);
        }
        IconKind::Chat => {
            let b = [
                2.5, 3.0, 13.5, 3.0, 13.5, 10.4, 7.6, 10.4, 4.4, 13.2, 4.8, 10.4, 2.5, 10.4,
            ];
            pen.poly(&b, s, true);
            pen.line(5.0, 5.8, 11.0, 5.8, 1.15);
            pen.line(5.0, 8.0, 9.2, 8.0, 1.15);
        }
        IconKind::History => {
            pen.circle(8.0, 8.0, 5.4, s, false);
            pen.poly(&[8.0, 4.8, 8.0, 8.0, 10.8, 9.6], 1.45, false);
        }
        IconKind::Pin => {
            let h = [5.5, 2.5, 10.5, 2.5, 9.8, 7.2, 11.8, 9.2, 4.2, 9.2, 6.2, 7.2];
            pen.poly(&h, 1.35, true);
            pen.line(8.0, 9.2, 8.0, 14.0, 1.5);
        }
        IconKind::Close => {
            pen.line(4.0, 4.0, 12.0, 12.0, 1.65);
            pen.line(12.0, 4.0, 4.0, 12.0, 1.65);
        }
        IconKind::Library => {
            pen.rect(2.5, 3.0, 3.0, 10.0, 1.25);
            pen.rect(6.5, 3.0, 3.0, 10.0, 1.25);
            pen.rect(10.5, 4.5, 3.0, 8.5, 1.25);
        }
    }
}

#[cfg(test)]
mod tests {
    use super::IconKind::*;
    use super::*;

    #[test]
    fn active_and_inactive_button_colors_differ() {
        let theme = IconTheme::default();
        assert_ne!(theme.button_colors(true), theme.button_colors(false));
    }

    #[test]
    fn icon_kinds_are_distinct() {
        let all = [
            OpenPdf, OpenImages, Back, Forward, PdfView, CanvasView, RunOcr, Menu, Settings, Toc,
            Search, Chat, History, Pin, Close, Library,
        ];
        for (i, a) in all.iter().enumerate() {
            for (j, b) in all.iter().enumerate() {
                assert_eq!(a == b, i == j);
            }
        }
    }
}
