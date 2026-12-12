//! GPUI chart styling, shared formatters, and stateless gauge components.

use std::sync::Arc;

use gpui::{Hsla, SharedString, hsla};

use crate::kit::bento::BentoTheme;

pub mod donut_gauge;
pub mod math;
pub mod palette;
pub mod quota_bar;
pub mod stacked_bar;
mod stacked_bar_pan;
mod stacked_bar_tooltip;

pub use donut_gauge::DonutGauge;
pub use math::{ThresholdLevel, ThresholdStops};
pub use palette::{
    deterministic_family_color, deterministic_key_color, deterministic_vendor_model_color,
    hex_to_hsla, infer_vendor_family, splitmix_hash64, vendor_family_base_hue,
};
pub use quota_bar::{QuotaBar, QuotaBarMode};
pub use stacked_bar::{
    ChartBucket, ChartSeries, StackedBarChart, StackedBarConfig, StackedBarEvent, StackedBarState,
};

/// Semantic color palette mapped from [`ThresholdLevel`].
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ThresholdPalette {
    pub critical: Hsla,
    pub warning: Hsla,
    pub caution: Hsla,
    pub healthy: Hsla,
}

impl Default for ThresholdPalette {
    fn default() -> Self {
        Self {
            critical: hsla(0.99, 0.78, 0.58, 1.0),
            warning: hsla(0.11, 0.88, 0.56, 1.0),
            caution: hsla(0.24, 0.72, 0.50, 1.0),
            healthy: hsla(0.39, 0.66, 0.50, 1.0),
        }
    }
}

impl ThresholdPalette {
    /// Returns the palette color corresponding to `level`.
    #[must_use]
    pub fn color_for(&self, level: ThresholdLevel) -> Hsla {
        match level {
            ThresholdLevel::Critical => self.critical,
            ThresholdLevel::Warning => self.warning,
            ThresholdLevel::Caution => self.caution,
            ThresholdLevel::Healthy => self.healthy,
        }
    }
}

/// Shared visual theme tokens for charts, tooltips, legends, and gauges.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ChartTheme {
    pub gridline: Hsla,
    pub axis_text: Hsla,
    pub tooltip_bg: Hsla,
    pub tooltip_border: Hsla,
    pub tooltip_text: Hsla,
    pub tooltip_muted_text: Hsla,
    pub hover_column_bg: Hsla,
    pub legend_text: Hsla,
    pub legend_muted_text: Hsla,
    pub track_bg: Hsla,
    pub value_text: Hsla,
    pub label_text: Hsla,
    pub thresholds: ThresholdPalette,
}

impl Default for ChartTheme {
    fn default() -> Self {
        Self::dark()
    }
}

impl ChartTheme {
    /// Dark chart theme aligned with dark desktop surfaces.
    #[must_use]
    pub fn dark() -> Self {
        Self {
            gridline: hsla(0.0, 0.0, 1.0, 0.08),
            axis_text: hsla(0.62, 0.06, 0.58, 1.0),
            tooltip_bg: hsla(0.62, 0.12, 0.19, 0.92),
            tooltip_border: hsla(0.0, 0.0, 1.0, 0.14),
            tooltip_text: hsla(0.0, 0.0, 0.96, 1.0),
            tooltip_muted_text: hsla(0.62, 0.06, 0.58, 1.0),
            hover_column_bg: hsla(0.58, 0.60, 0.52, 0.20),
            legend_text: hsla(0.62, 0.08, 0.76, 1.0),
            legend_muted_text: hsla(0.62, 0.06, 0.58, 1.0),
            track_bg: hsla(0.0, 0.0, 1.0, 0.14),
            value_text: hsla(0.0, 0.0, 0.96, 1.0),
            label_text: hsla(0.62, 0.08, 0.76, 1.0),
            thresholds: ThresholdPalette::default(),
        }
    }

    /// Light chart theme aligned with light desktop surfaces.
    #[must_use]
    pub fn light() -> Self {
        Self {
            gridline: hsla(0.62, 0.15, 0.12, 0.08),
            axis_text: hsla(0.62, 0.08, 0.48, 1.0),
            tooltip_bg: hsla(0.0, 0.0, 1.0, 0.94),
            tooltip_border: hsla(0.62, 0.15, 0.12, 0.14),
            tooltip_text: hsla(0.62, 0.14, 0.12, 1.0),
            tooltip_muted_text: hsla(0.62, 0.08, 0.48, 1.0),
            hover_column_bg: hsla(0.58, 0.65, 0.48, 0.16),
            legend_text: hsla(0.62, 0.10, 0.32, 1.0),
            legend_muted_text: hsla(0.62, 0.08, 0.48, 1.0),
            track_bg: hsla(0.62, 0.15, 0.12, 0.14),
            value_text: hsla(0.62, 0.14, 0.12, 1.0),
            label_text: hsla(0.62, 0.10, 0.32, 1.0),
            thresholds: ThresholdPalette {
                critical: hsla(0.99, 0.76, 0.48, 1.0),
                warning: hsla(0.10, 0.88, 0.46, 1.0),
                caution: hsla(0.24, 0.70, 0.42, 1.0),
                healthy: hsla(0.39, 0.66, 0.38, 1.0),
            },
        }
    }

    /// Derives a [`ChartTheme`] directly from a [`BentoTheme`].
    #[must_use]
    pub fn from_bento(theme: &BentoTheme) -> Self {
        let caution_l = (theme.warning.l + theme.positive.l) * 0.5;
        Self {
            gridline: theme.border_subtle,
            axis_text: theme.text_muted,
            tooltip_bg: theme.surface_elevated,
            tooltip_border: theme.border,
            tooltip_text: theme.text_primary,
            tooltip_muted_text: theme.text_muted,
            hover_column_bg: theme.accent_muted,
            legend_text: theme.text_secondary,
            legend_muted_text: theme.text_muted,
            track_bg: theme.border,
            value_text: theme.text_primary,
            label_text: theme.text_secondary,
            thresholds: ThresholdPalette {
                critical: theme.critical,
                warning: theme.warning,
                caution: hsla(0.24, 0.72, caution_l, 1.0),
                healthy: theme.positive,
            },
        }
    }
}

/// Shared formatter callback for numeric axis ticks and tooltip values.
pub type ValueFormatter = Arc<dyn Fn(f64) -> SharedString + Send + Sync>;

/// Returns the default compact numeric formatter backed by [`math::format_compact_value`].
#[must_use]
pub fn default_value_formatter() -> ValueFormatter {
    Arc::new(|value| SharedString::from(math::format_compact_value(value)))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn charts_threshold_palette_returns_distinct_colors() {
        let palette = ThresholdPalette::default();
        let colors = [
            palette.color_for(ThresholdLevel::Critical),
            palette.color_for(ThresholdLevel::Warning),
            palette.color_for(ThresholdLevel::Caution),
            palette.color_for(ThresholdLevel::Healthy),
        ];
        for i in 0..colors.len() {
            for j in (i + 1)..colors.len() {
                assert_ne!(colors[i], colors[j], "levels {i} and {j} must be distinct");
            }
        }
    }

    #[test]
    fn charts_theme_dark_light_and_from_bento_inherit_tokens() {
        assert_eq!(ChartTheme::default(), ChartTheme::dark());
        assert_ne!(ChartTheme::dark(), ChartTheme::light());

        for bento in [BentoTheme::dark(), BentoTheme::light()] {
            let chart = ChartTheme::from_bento(&bento);
            assert_eq!(chart.gridline, bento.border_subtle);
            assert_eq!(chart.axis_text, bento.text_muted);
            assert_eq!(chart.tooltip_bg, bento.surface_elevated);
            assert_eq!(chart.tooltip_border, bento.border);
            assert_eq!(chart.tooltip_text, bento.text_primary);
            assert_eq!(chart.tooltip_muted_text, bento.text_muted);
            assert_eq!(chart.hover_column_bg, bento.accent_muted);
            assert_eq!(chart.legend_text, bento.text_secondary);
            assert_eq!(chart.legend_muted_text, bento.text_muted);
            assert_eq!(chart.track_bg, bento.border);
            assert_eq!(chart.value_text, bento.text_primary);
            assert_eq!(chart.label_text, bento.text_secondary);
            assert_eq!(chart.thresholds.critical, bento.critical);
            assert_eq!(chart.thresholds.warning, bento.warning);
            assert_eq!(chart.thresholds.healthy, bento.positive);
        }
    }

    #[test]
    fn charts_default_value_formatter_formats_compact_values() {
        let fmt = default_value_formatter();
        assert_eq!(fmt(0.0).as_ref(), "0");
        assert_eq!(fmt(1_500.0).as_ref(), "1.5K");
    }
}
