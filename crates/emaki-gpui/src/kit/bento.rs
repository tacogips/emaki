//! Translucent glass Bento design-system primitives for macOS vibrancy windows.

use std::f32::consts::TAU;

use gpui::prelude::*;
use gpui::{
    AnyElement, Div, ElementId, FontWeight, Hsla, PathBuilder, SharedString, Stateful,
    WindowAppearance, canvas, div, hsla, point, px,
};

use crate::kit::icon_button::IconTheme;

/// Theme palette and geometry tokens for translucent Bento cards and tiles.
///
/// Surface and border colors use translucent alpha values (`0.0 < a < 1.0`) so
/// macOS vibrancy windows (`WindowBackgroundAppearance::Blurred`) show through
/// cleanly in both dark and light appearances.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BentoTheme {
    pub window_tint: Hsla,
    pub surface: Hsla,
    pub surface_elevated: Hsla,
    pub surface_subtle: Hsla,
    pub border: Hsla,
    pub border_subtle: Hsla,
    pub text_primary: Hsla,
    pub text_secondary: Hsla,
    pub text_muted: Hsla,
    pub accent: Hsla,
    pub accent_muted: Hsla,
    pub positive: Hsla,
    pub warning: Hsla,
    pub critical: Hsla,
    pub card_radius: f32,
    pub tile_radius: f32,
    pub card_padding: f32,
}

impl Default for BentoTheme {
    fn default() -> Self {
        Self::dark()
    }
}

impl BentoTheme {
    /// Dark translucent glass palette tuned for dark vibrancy backdrops.
    #[must_use]
    pub fn dark() -> Self {
        Self {
            window_tint: hsla(0.62, 0.14, 0.08, 0.42),
            surface: hsla(0.62, 0.12, 0.14, 0.56),
            surface_elevated: hsla(0.62, 0.12, 0.19, 0.72),
            surface_subtle: hsla(0.62, 0.10, 0.11, 0.38),
            border: hsla(0.0, 0.0, 1.0, 0.14),
            border_subtle: hsla(0.0, 0.0, 1.0, 0.08),
            text_primary: hsla(0.0, 0.0, 0.96, 1.0),
            text_secondary: hsla(0.62, 0.08, 0.76, 1.0),
            text_muted: hsla(0.62, 0.06, 0.58, 1.0),
            accent: hsla(0.58, 0.78, 0.60, 1.0),
            accent_muted: hsla(0.58, 0.60, 0.52, 0.28),
            positive: hsla(0.39, 0.66, 0.52, 1.0),
            warning: hsla(0.11, 0.88, 0.58, 1.0),
            critical: hsla(0.99, 0.78, 0.60, 1.0),
            card_radius: 12.0,
            tile_radius: 8.0,
            card_padding: 14.0,
        }
    }

    /// Light translucent glass palette tuned for light vibrancy backdrops.
    #[must_use]
    pub fn light() -> Self {
        Self {
            window_tint: hsla(0.60, 0.18, 0.95, 0.45),
            surface: hsla(0.0, 0.0, 0.98, 0.62),
            surface_elevated: hsla(0.0, 0.0, 1.0, 0.78),
            surface_subtle: hsla(0.60, 0.12, 0.93, 0.48),
            border: hsla(0.62, 0.15, 0.12, 0.14),
            border_subtle: hsla(0.62, 0.15, 0.12, 0.08),
            text_primary: hsla(0.62, 0.14, 0.12, 1.0),
            text_secondary: hsla(0.62, 0.10, 0.32, 1.0),
            text_muted: hsla(0.62, 0.08, 0.48, 1.0),
            accent: hsla(0.58, 0.78, 0.46, 1.0),
            accent_muted: hsla(0.58, 0.65, 0.48, 0.20),
            positive: hsla(0.39, 0.66, 0.38, 1.0),
            warning: hsla(0.10, 0.88, 0.46, 1.0),
            critical: hsla(0.99, 0.76, 0.48, 1.0),
            card_radius: 12.0,
            tile_radius: 8.0,
            card_padding: 14.0,
        }
    }

    /// Selects the dark or light Bento palette matching a GPUI window appearance.
    #[must_use]
    pub fn from_window_appearance(appearance: WindowAppearance) -> Self {
        match appearance {
            WindowAppearance::Dark | WindowAppearance::VibrantDark => Self::dark(),
            WindowAppearance::Light | WindowAppearance::VibrantLight => Self::light(),
        }
    }
}

/// Builds a translucent glass Bento card container.
#[must_use]
pub fn bento_card(theme: &BentoTheme) -> Div {
    div()
        .flex()
        .flex_col()
        .gap(px(10.0))
        .p(px(theme.card_padding))
        .rounded(px(theme.card_radius))
        .bg(theme.surface)
        .border_1()
        .border_color(theme.border)
}

/// Builds a horizontal Bento section header with a semibold title and optional muted subtitle.
#[must_use]
pub fn bento_section_header(
    title: impl Into<SharedString>,
    subtitle: Option<SharedString>,
    theme: &BentoTheme,
) -> Div {
    let mut row = div()
        .flex()
        .flex_row()
        .items_center()
        .justify_between()
        .gap(px(8.0))
        .w_full()
        .min_w_0()
        .overflow_hidden()
        .child(
            div()
                .min_w_0()
                .text_xs()
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(theme.text_secondary)
                .truncate()
                .child(title.into()),
        );
    if let Some(subtitle) = subtitle {
        row = row.child(
            div()
                .flex_1()
                .min_w_0()
                .text_right()
                .text_xs()
                .text_color(theme.text_muted)
                .truncate()
                .child(subtitle),
        );
    }
    row
}

/// Builds an inset translucent KPI stat tile with a label, prominent value, and optional detail.
#[must_use]
pub fn bento_stat_tile(
    label: impl Into<SharedString>,
    value: impl Into<SharedString>,
    detail: Option<SharedString>,
    theme: &BentoTheme,
) -> Div {
    let mut tile = div()
        .flex()
        .flex_col()
        .min_w_0()
        .overflow_hidden()
        .gap(px(2.0))
        .px(px(12.0))
        .py(px(10.0))
        .rounded(px(theme.tile_radius))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .child(
            div()
                .text_xs()
                .text_color(theme.text_muted)
                .truncate()
                .child(label.into()),
        )
        .child(
            div()
                .text_lg()
                .font_weight(FontWeight::SEMIBOLD)
                .text_color(theme.text_primary)
                .truncate()
                .child(value.into()),
        );
    if let Some(detail) = detail {
        tile = tile.child(
            div()
                .text_xs()
                .text_color(theme.text_secondary)
                .truncate()
                .child(detail),
        );
    }
    tile
}

/// Returns an opaque (`a = 1.0`) copy of `color` for modal dialogs, dropdowns,
/// and tooltips rendered over translucent vibrancy surfaces.
#[must_use]
pub fn opaque_hsla(color: Hsla) -> Hsla {
    hsla(color.h, color.s, color.l, 1.0)
}

/// Derives an [`IconTheme`] from a [`BentoTheme`] with an opaque tooltip surface.
#[must_use]
pub fn bento_icon_theme(theme: &BentoTheme) -> IconTheme {
    IconTheme {
        surface_bg: theme.surface_subtle,
        text: theme.text_secondary,
        border: theme.border_subtle,
        hover_bg: theme.surface_elevated,
        active_bg: theme.accent_muted,
        active_fg: theme.text_primary,
        active_border: theme.accent,
        tooltip_bg: opaque_hsla(theme.surface_elevated),
        tooltip_border: theme.border,
        tooltip_text: theme.text_primary,
    }
}

/// Builds an iOS-style pill toggle switch (`40x22` standard, or `30x17` when `compact` is `true`).
#[must_use]
pub fn bento_toggle_switch(
    id: impl Into<ElementId>,
    checked: bool,
    compact: bool,
    theme: &BentoTheme,
) -> Stateful<Div> {
    let track_bg = if checked {
        theme.positive
    } else {
        theme.border
    };
    let (track_w, track_h, knob_d) = if compact {
        (30.0, 17.0, 13.0)
    } else {
        (40.0, 22.0, 18.0)
    };
    let knob = div()
        .size(px(knob_d))
        .rounded_full()
        .bg(hsla(0.0, 0.0, 1.0, 0.96))
        .border_1()
        .border_color(hsla(0.0, 0.0, 0.0, 0.12));

    let mut track = div()
        .id(id)
        .flex()
        .flex_row()
        .items_center()
        .flex_none()
        .w(px(track_w))
        .h(px(track_h))
        .px(px(2.0))
        .rounded_full()
        .bg(track_bg)
        .cursor_pointer();
    track = if checked {
        track.justify_end()
    } else {
        track.justify_start()
    };
    track.child(knob)
}

/// Builds a compact selectable Bento filter pill button.
#[must_use]
pub fn bento_pill_button(
    id: impl Into<ElementId>,
    label: impl Into<SharedString>,
    active: bool,
    theme: &BentoTheme,
) -> Stateful<Div> {
    div()
        .id(id)
        .px(px(9.0))
        .py(px(4.0))
        .rounded(px(6.0))
        .bg(if active {
            theme.accent_muted
        } else {
            theme.surface_subtle
        })
        .border_1()
        .border_color(if active {
            theme.accent
        } else {
            theme.border_subtle
        })
        .text_xs()
        .font_weight(if active {
            FontWeight::SEMIBOLD
        } else {
            FontWeight::NORMAL
        })
        .text_color(if active {
            theme.text_primary
        } else {
            theme.text_secondary
        })
        .cursor_pointer()
        .child(label.into())
}

/// Builds a 2x3 6-dot drag grip handle for rearrangeable Bento panel headers.
#[must_use]
pub fn bento_drag_grip(color: Hsla) -> Div {
    let dot = || div().size(px(2.5)).rounded_full().bg(color.opacity(0.65));
    let row = || {
        div()
            .flex()
            .flex_row()
            .gap(px(2.5))
            .child(dot())
            .child(dot())
    };
    div()
        .flex()
        .flex_col()
        .gap(px(2.5))
        .pr(px(2.0))
        .child(row())
        .child(row())
        .child(row())
}

/// Renders an animated `22x22` rotating accent arc spinner and subtle label inside a panel body.
#[must_use]
pub fn bento_loading_spinner(
    angle: f32,
    label: impl Into<SharedString>,
    min_height: f32,
    theme: &BentoTheme,
) -> AnyElement {
    let track_color: Hsla = theme.border_subtle;
    let arc_color: Hsla = theme.accent;

    let spinner = canvas(
        |bounds, _, _| bounds,
        move |bounds, _, window, _| {
            let cx_pt = f32::from(bounds.origin.x) + f32::from(bounds.size.width) * 0.5;
            let cy_pt = f32::from(bounds.origin.y) + f32::from(bounds.size.height) * 0.5;
            let r = (f32::from(bounds.size.width).min(f32::from(bounds.size.height)) * 0.5 - 2.0)
                .max(4.0);

            let mut ring = PathBuilder::stroke(px(2.2));
            let steps = 28_usize;
            for i in 0..=steps {
                let a = (i as f32 / steps as f32) * TAU;
                let p = point(px(cx_pt + r * a.cos()), px(cy_pt + r * a.sin()));
                if i == 0 {
                    ring.move_to(p);
                } else {
                    ring.line_to(p);
                }
            }
            if let Ok(path) = ring.build() {
                window.paint_path(path, track_color);
            }

            let mut arc = PathBuilder::stroke(px(2.4));
            let sweep = TAU * 0.66;
            let arc_steps = 20_usize;
            for i in 0..=arc_steps {
                let a = angle + (i as f32 / arc_steps as f32) * sweep;
                let p = point(px(cx_pt + r * a.cos()), px(cy_pt + r * a.sin()));
                if i == 0 {
                    arc.move_to(p);
                } else {
                    arc.line_to(p);
                }
            }
            if let Ok(path) = arc.build() {
                window.paint_path(path, arc_color);
            }
        },
    )
    .size(px(22.0));

    div()
        .w_full()
        .min_h(px(min_height))
        .flex()
        .flex_row()
        .items_center()
        .justify_center()
        .gap(px(10.0))
        .child(spinner)
        .child(
            div()
                .text_xs()
                .text_color(theme.text_muted)
                .child(label.into()),
        )
        .into_any_element()
}

/// Builds a uniform `26x26` `rounded(6px)` Bento header text/glyph icon button.
#[must_use]
pub fn bento_header_icon_btn(
    id: impl Into<ElementId>,
    label: impl Into<SharedString>,
    theme: &BentoTheme,
) -> Stateful<Div> {
    div()
        .id(id)
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
        .flex()
        .items_center()
        .justify_center()
        .text_xs()
        .text_color(theme.text_secondary)
        .cursor_pointer()
        .child(label.into())
}

/// Builds a disabled `26x26` `rounded(6px)` Bento header button so layout width stays rock-solid.
#[must_use]
pub fn bento_disabled_header_icon_btn(label: impl Into<SharedString>, theme: &BentoTheme) -> Div {
    div()
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .flex()
        .items_center()
        .justify_center()
        .text_xs()
        .text_color(theme.text_muted)
        .opacity(0.42)
        .child(label.into())
}

/// Builds a `26x26` Bento sidebar fold/expand toggle button with a `16x12` split-pane glyph.
#[must_use]
pub fn bento_sidebar_toggle_button(
    id: impl Into<ElementId>,
    collapsed: bool,
    theme: &BentoTheme,
) -> Stateful<Div> {
    let mut left_pane = div()
        .w(px(5.0))
        .h_full()
        .border_r_1()
        .border_color(theme.text_secondary);
    if !collapsed {
        left_pane = left_pane.bg(theme.text_secondary.opacity(0.45));
    }

    let icon = div()
        .w(px(16.0))
        .h(px(12.0))
        .rounded(px(2.5))
        .border_1()
        .border_color(theme.text_secondary)
        .flex()
        .flex_row()
        .overflow_hidden()
        .child(left_pane);

    div()
        .id(id)
        .size(px(26.0))
        .rounded(px(6.0))
        .bg(theme.surface_subtle)
        .border_1()
        .border_color(theme.border_subtle)
        .hover(|s| s.bg(theme.surface_elevated).border_color(theme.border))
        .flex()
        .items_center()
        .justify_center()
        .cursor_pointer()
        .child(icon)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn bento_theme_default_is_dark_and_differs_from_light() {
        let dark = BentoTheme::dark();
        let light = BentoTheme::light();
        assert_eq!(BentoTheme::default(), dark);
        assert_ne!(dark, light);
    }

    #[test]
    fn bento_theme_from_window_appearance_maps_all_variants() {
        assert_eq!(
            BentoTheme::from_window_appearance(WindowAppearance::Dark),
            BentoTheme::dark()
        );
        assert_eq!(
            BentoTheme::from_window_appearance(WindowAppearance::VibrantDark),
            BentoTheme::dark()
        );
        assert_eq!(
            BentoTheme::from_window_appearance(WindowAppearance::Light),
            BentoTheme::light()
        );
        assert_eq!(
            BentoTheme::from_window_appearance(WindowAppearance::VibrantLight),
            BentoTheme::light()
        );
    }

    #[test]
    fn bento_theme_surfaces_and_borders_are_translucent() {
        for theme in [BentoTheme::dark(), BentoTheme::light()] {
            for color in [
                theme.window_tint,
                theme.surface,
                theme.surface_elevated,
                theme.surface_subtle,
                theme.border,
                theme.border_subtle,
            ] {
                assert!(
                    0.0 < color.a && color.a < 1.0,
                    "expected translucent alpha in (0.0, 1.0), got {}",
                    color.a
                );
            }
            assert!(
                theme.surface_elevated.a >= theme.surface.a,
                "expected elevated surface alpha ({}) >= base surface alpha ({})",
                theme.surface_elevated.a,
                theme.surface.a
            );
        }
    }

    #[test]
    fn bento_theme_contrast_polarity() {
        let dark = BentoTheme::dark();
        assert!(dark.text_primary.l > 0.7);
        assert!(dark.surface.l < 0.35);

        let light = BentoTheme::light();
        assert!(light.text_primary.l < 0.3);
        assert!(light.surface.l > 0.75);
    }

    #[test]
    fn bento_theme_geometry_defaults_are_positive_and_finite() {
        for theme in [BentoTheme::dark(), BentoTheme::light()] {
            assert!(theme.card_radius.is_finite() && theme.card_radius > 0.0);
            assert!(theme.tile_radius.is_finite() && theme.tile_radius > 0.0);
            assert!(theme.card_padding.is_finite() && theme.card_padding > 0.0);
            assert_eq!(theme.card_radius, 12.0);
            assert_eq!(theme.tile_radius, 8.0);
            assert_eq!(theme.card_padding, 14.0);
        }
    }

    #[test]
    fn bento_primitives_smoke_construct_headless() {
        for theme in [BentoTheme::dark(), BentoTheme::light()] {
            let _card: Div = bento_card(&theme);
            let _header_with_sub: Div =
                bento_section_header("Usage", Some("Last 7d".into()), &theme);
            let _header_no_sub: Div = bento_section_header("Usage", None, &theme);
            let _tile_with_detail: Div =
                bento_stat_tile("Tokens", "1.2M", Some("+12%".into()), &theme);
            let _tile_no_detail: Div = bento_stat_tile("Cost", "$4.20", None, &theme);

            let opaque = opaque_hsla(theme.surface_elevated);
            assert_eq!(opaque.a, 1.0);
            assert_eq!(opaque.h, theme.surface_elevated.h);
            let icon_theme = bento_icon_theme(&theme);
            assert_eq!(icon_theme.tooltip_bg.a, 1.0);

            let _toggle_on = bento_toggle_switch(("sw", 0_usize), true, false, &theme);
            let _toggle_compact = bento_toggle_switch(("sw", 1_usize), false, true, &theme);
            let _pill_active = bento_pill_button(("pill", 0_usize), "7d", true, &theme);
            let _pill_idle = bento_pill_button(("pill", 1_usize), "30d", false, &theme);
            let _grip = bento_drag_grip(theme.text_muted);
            let _spinner = bento_loading_spinner(0.5, "Loading...", 80.0, &theme);
            let _hdr_btn = bento_header_icon_btn(("hdr", 0_usize), "<", &theme);
            let _hdr_disabled = bento_disabled_header_icon_btn(">", &theme);
            let _sb_open = bento_sidebar_toggle_button(("sb", 0_usize), false, &theme);
            let _sb_folded = bento_sidebar_toggle_button(("sb", 1_usize), true, &theme);
        }
    }
}
