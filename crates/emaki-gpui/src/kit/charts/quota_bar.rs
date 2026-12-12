//! Stateless horizontal pill quota bar with threshold-based semantic coloring.

use gpui::prelude::*;
use gpui::{App, FontWeight, Hsla, SharedString, Window, div, px, relative};

use crate::kit::bento::BentoTheme;
use crate::kit::charts::math::{self, ThresholdStops};
use crate::kit::charts::{ChartTheme, ThresholdPalette};

/// Interpretation of the percentage value passed to a quota gauge.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum QuotaBarMode {
    /// Percentage represents remaining capacity (higher is healthier).
    #[default]
    Remaining,
    /// Percentage represents used capacity (lower is healthier).
    Used,
}

/// Horizontal pill progress bar with optional label, percentage readout, and reset subtitle.
#[derive(IntoElement)]
pub struct QuotaBar {
    percent: f32,
    mode: QuotaBarMode,
    thresholds: ThresholdStops,
    palette: ThresholdPalette,
    fill_color: Option<Hsla>,
    bar_height: f32,
    track_color: Hsla,
    text_color: Hsla,
    muted_color: Hsla,
    label: Option<SharedString>,
    percent_label: Option<SharedString>,
    reset_subtitle: Option<SharedString>,
}

impl QuotaBar {
    /// Creates a new [`QuotaBar`] from a percentage in `[0.0, 100.0]` (sanitized).
    #[must_use]
    pub fn new(percent: f32) -> Self {
        let theme = ChartTheme::default();
        Self {
            percent: math::sanitize_percent(percent),
            mode: QuotaBarMode::default(),
            thresholds: ThresholdStops::default(),
            palette: theme.thresholds,
            fill_color: None,
            bar_height: 8.0,
            track_color: theme.track_bg,
            text_color: theme.value_text,
            muted_color: theme.axis_text,
            label: None,
            percent_label: None,
            reset_subtitle: None,
        }
    }

    /// Sets whether the percentage represents remaining or used quota.
    #[must_use]
    pub fn mode(mut self, mode: QuotaBarMode) -> Self {
        self.mode = mode;
        self
    }

    /// Overrides the threshold stops used for semantic fill coloring.
    #[must_use]
    pub fn thresholds(mut self, thresholds: ThresholdStops) -> Self {
        self.thresholds = thresholds;
        self
    }

    /// Overrides the semantic threshold color palette.
    #[must_use]
    pub fn palette(mut self, palette: ThresholdPalette) -> Self {
        self.palette = palette;
        self
    }

    /// Sets an explicit fill color, overriding threshold-based coloring.
    #[must_use]
    pub fn fill_color(mut self, color: Hsla) -> Self {
        self.fill_color = Some(color);
        self
    }

    /// Sets the pill bar height in pixels (clamped to `>= 2.0`).
    #[must_use]
    pub fn bar_height(mut self, height: f32) -> Self {
        self.bar_height = if height.is_finite() {
            height.max(2.0)
        } else {
            8.0
        };
        self
    }

    /// Sets the pill track background color.
    #[must_use]
    pub fn track_color(mut self, color: Hsla) -> Self {
        self.track_color = color;
        self
    }

    /// Sets the primary text color for the label and percentage readout.
    #[must_use]
    pub fn text_color(mut self, color: Hsla) -> Self {
        self.text_color = color;
        self
    }

    /// Sets the muted text color for the optional reset subtitle.
    #[must_use]
    pub fn muted_color(mut self, color: Hsla) -> Self {
        self.muted_color = color;
        self
    }

    /// Sets an optional top label above the bar row.
    #[must_use]
    pub fn label(mut self, label: impl Into<SharedString>) -> Self {
        self.label = Some(label.into());
        self
    }

    /// Overrides the right-aligned percentage label text.
    #[must_use]
    pub fn percent_label(mut self, label: impl Into<SharedString>) -> Self {
        self.percent_label = Some(label.into());
        self
    }

    /// Sets an optional muted subtitle below the bar row (e.g. reset countdown).
    #[must_use]
    pub fn reset_subtitle(mut self, subtitle: impl Into<SharedString>) -> Self {
        self.reset_subtitle = Some(subtitle.into());
        self
    }

    /// Applies colors and threshold palette from a [`ChartTheme`].
    #[must_use]
    pub fn theme(mut self, theme: &ChartTheme) -> Self {
        self.palette = theme.thresholds;
        self.track_color = theme.track_bg;
        self.text_color = theme.value_text;
        self.muted_color = theme.axis_text;
        self
    }

    /// Applies colors and threshold palette derived from a [`BentoTheme`].
    #[must_use]
    pub fn bento_theme(self, theme: &BentoTheme) -> Self {
        self.theme(&ChartTheme::from_bento(theme))
    }

    /// Resolves the active fill color, respecting explicit overrides and threshold mode.
    #[must_use]
    pub fn resolved_fill_color(&self) -> Hsla {
        if let Some(color) = self.fill_color {
            return color;
        }
        let health = math::effective_health_percent(self.percent, self.mode == QuotaBarMode::Used);
        let level = math::classify_threshold(health, self.thresholds);
        self.palette.color_for(level)
    }

    /// Resolves the formatted percentage label (explicit override or rounded integer percent).
    #[must_use]
    pub fn resolved_percent_label(&self) -> SharedString {
        self.percent_label
            .clone()
            .unwrap_or_else(|| format!("{:.0}%", self.percent).into())
    }
}

impl RenderOnce for QuotaBar {
    fn render(self, _window: &mut Window, _cx: &mut App) -> impl IntoElement {
        let fill_fraction = math::sanitize_fraction(self.percent / 100.0);
        let fill_color = self.resolved_fill_color();
        let percent_label = self.resolved_percent_label();
        let radius = px(self.bar_height * 0.5);

        let mut track = div()
            .flex_1()
            .min_w_0()
            .h(px(self.bar_height))
            .rounded(radius)
            .overflow_hidden()
            .bg(self.track_color);
        if fill_fraction > 0.0 {
            track = track.child(
                div()
                    .h_full()
                    .w(relative(fill_fraction))
                    .rounded(radius)
                    .bg(fill_color),
            );
        }

        let bar_row = div()
            .flex()
            .flex_row()
            .items_center()
            .gap(px(6.0))
            .w_full()
            .min_w_0()
            .overflow_hidden()
            .child(track)
            .child(
                div()
                    .flex_none()
                    .min_w(px(32.0))
                    .flex()
                    .justify_end()
                    .whitespace_nowrap()
                    .text_xs()
                    .font_weight(FontWeight::MEDIUM)
                    .text_color(self.text_color)
                    .child(percent_label),
            );

        let mut container = div()
            .flex()
            .flex_col()
            .gap(px(4.0))
            .w_full()
            .min_w_0()
            .overflow_hidden();
        if let Some(label) = self.label {
            container = container.child(
                div()
                    .w_full()
                    .min_w_0()
                    .truncate()
                    .text_xs()
                    .text_color(self.text_color)
                    .child(label),
            );
        }
        container = container.child(bar_row);
        if let Some(subtitle) = self.reset_subtitle {
            container = container.child(
                div()
                    .w_full()
                    .min_w_0()
                    .truncate()
                    .text_xs()
                    .text_color(self.muted_color)
                    .child(subtitle),
            );
        }
        container
    }
}

#[cfg(test)]
mod tests {
    use gpui::hsla;

    use super::*;

    #[test]
    fn charts_quota_bar_remaining_and_used_thresholds() {
        let palette = ThresholdPalette::default();

        assert_eq!(QuotaBar::new(10.0).resolved_fill_color(), palette.critical);
        assert_eq!(QuotaBar::new(15.0).resolved_fill_color(), palette.critical);
        assert_eq!(QuotaBar::new(25.0).resolved_fill_color(), palette.warning);
        assert_eq!(QuotaBar::new(50.0).resolved_fill_color(), palette.caution);
        assert_eq!(QuotaBar::new(80.0).resolved_fill_color(), palette.healthy);

        assert_eq!(
            QuotaBar::new(90.0)
                .mode(QuotaBarMode::Used)
                .resolved_fill_color(),
            palette.critical
        );
        assert_eq!(
            QuotaBar::new(70.0)
                .mode(QuotaBarMode::Used)
                .resolved_fill_color(),
            palette.warning
        );
        assert_eq!(
            QuotaBar::new(45.0)
                .mode(QuotaBarMode::Used)
                .resolved_fill_color(),
            palette.caution
        );
        assert_eq!(
            QuotaBar::new(10.0)
                .mode(QuotaBarMode::Used)
                .resolved_fill_color(),
            palette.healthy
        );
    }

    #[test]
    fn charts_quota_bar_override_and_sanitization() {
        let custom = hsla(0.75, 0.80, 0.60, 1.0);
        assert_eq!(
            QuotaBar::new(5.0).fill_color(custom).resolved_fill_color(),
            custom
        );

        assert_eq!(QuotaBar::new(-5.0).resolved_percent_label().as_ref(), "0%");
        assert_eq!(
            QuotaBar::new(150.0).resolved_percent_label().as_ref(),
            "100%"
        );
        assert_eq!(
            QuotaBar::new(f32::NAN).resolved_percent_label().as_ref(),
            "0%"
        );
        assert_eq!(
            QuotaBar::new(42.0)
                .percent_label("42 / 100")
                .resolved_percent_label()
                .as_ref(),
            "42 / 100"
        );
    }
}
