//! Translucent glass Bento design-system primitives for macOS vibrancy windows.

use gpui::prelude::*;
use gpui::{Div, FontWeight, Hsla, SharedString, WindowAppearance, div, hsla, px};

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
        }
    }
}
