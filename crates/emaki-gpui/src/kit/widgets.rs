//! Small GPUI controls; styling approach references gpui-component/src/button.

use emaki_core::palette::Palette;
use gpui::{Div, ElementId, SharedString, Stateful, div, prelude::*, px};

use crate::color::to_hsla;

/// Creates a clickable button; callers attach their own click handler.
pub fn button(id: impl Into<ElementId>, label: impl Into<SharedString>) -> Stateful<Div> {
    toggle_button(id, label, false)
}

/// Creates a button with an active state.
pub fn toggle_button(
    id: impl Into<ElementId>,
    label: impl Into<SharedString>,
    active: bool,
) -> Stateful<Div> {
    let palette = Palette::fallback();
    let background = if active {
        palette.selection
    } else {
        palette.status_bg
    };
    let hover = to_hsla(palette.active_line);
    div()
        .id(id)
        .px(px(8.0))
        .py(px(4.0))
        .rounded(px(4.0))
        .bg(to_hsla(background))
        .text_color(to_hsla(palette.text))
        .cursor_pointer()
        .hover(move |style| style.bg(hover))
        .child(label.into())
}

/// Creates a horizontal toolbar row.
pub fn toolbar() -> Div {
    div().flex().flex_row().gap(px(4.0))
}

/// Applies disabled styling without attaching an event handler.
pub fn disabled(el: Stateful<Div>) -> Stateful<Div> {
    el.opacity(0.5)
}
