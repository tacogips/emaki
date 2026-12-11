//! Anti-aliased circular donut progress gauge painted with GPUI `canvas` and cubic Bezier arcs.

use std::f32::consts::TAU;

use gpui::prelude::*;
use gpui::{
    App, FontWeight, Hsla, LineCap, LineJoin, PathBuilder, PathStyle, SharedString, StrokeOptions,
    Window, canvas, div, hsla, point, px,
};

use crate::kit::bento::BentoTheme;
use crate::kit::charts::math::{self, CubicArcSegment, Rect2, ThresholdStops};
use crate::kit::charts::{ChartTheme, QuotaBarMode, ThresholdPalette};

/// Stateless circular ring progress gauge with centered value and optional label overlay.
#[derive(IntoElement)]
pub struct DonutGauge {
    fraction: f32,
    size: f32,
    stroke_width: f32,
    line_cap: LineCap,
    track_color: Hsla,
    fill_color: Option<Hsla>,
    default_arc_color: Hsla,
    use_threshold_colors: bool,
    thresholds: ThresholdStops,
    threshold_palette: ThresholdPalette,
    mode: QuotaBarMode,
    value_text: Option<SharedString>,
    label: Option<SharedString>,
    value_color: Hsla,
    label_color: Hsla,
}

impl DonutGauge {
    /// Creates a new [`DonutGauge`] from a normalized progress fraction in `[0.0, 1.0]`.
    #[must_use]
    pub fn new(fraction: f32) -> Self {
        let theme = ChartTheme::default();
        Self {
            fraction: math::sanitize_fraction(fraction),
            size: 88.0,
            stroke_width: 8.0,
            line_cap: LineCap::Round,
            track_color: theme.track_bg,
            fill_color: None,
            default_arc_color: hsla(0.58, 0.78, 0.60, 1.0),
            use_threshold_colors: false,
            thresholds: ThresholdStops::default(),
            threshold_palette: theme.thresholds,
            mode: QuotaBarMode::default(),
            value_text: None,
            label: None,
            value_color: theme.value_text,
            label_color: theme.label_text,
        }
    }

    /// Creates a new [`DonutGauge`] from a percentage in `[0.0, 100.0]`.
    #[must_use]
    pub fn from_percent(percent: f32) -> Self {
        Self::new(math::sanitize_percent(percent) / 100.0)
    }

    /// Sets the outer square diameter in pixels.
    #[must_use]
    pub fn size(mut self, size: f32) -> Self {
        self.size = if size.is_finite() {
            size.max(1.0)
        } else {
            88.0
        };
        self
    }

    /// Sets the ring stroke thickness in pixels.
    #[must_use]
    pub fn stroke_width(mut self, stroke_width: f32) -> Self {
        self.stroke_width = if stroke_width.is_finite() {
            stroke_width.max(1.0)
        } else {
            8.0
        };
        self
    }

    /// Sets the stroke cap style for partial progress arcs.
    #[must_use]
    pub fn line_cap(mut self, line_cap: LineCap) -> Self {
        self.line_cap = line_cap;
        self
    }

    /// Sets the background ring track color.
    #[must_use]
    pub fn track_color(mut self, color: Hsla) -> Self {
        self.track_color = color;
        self
    }

    /// Sets an explicit arc fill color, overriding threshold and theme colors.
    #[must_use]
    pub fn fill_color(mut self, color: Hsla) -> Self {
        self.fill_color = Some(color);
        self
    }

    /// Sets the threshold stops used when threshold coloring is enabled.
    #[must_use]
    pub fn thresholds(mut self, thresholds: ThresholdStops) -> Self {
        self.thresholds = thresholds;
        self
    }

    /// Sets the palette used when threshold coloring is enabled.
    #[must_use]
    pub fn threshold_palette(mut self, palette: ThresholdPalette) -> Self {
        self.threshold_palette = palette;
        self
    }

    /// Enables semantic threshold-based arc coloring.
    #[must_use]
    pub fn with_threshold_colors(mut self) -> Self {
        self.use_threshold_colors = true;
        self
    }

    /// Sets whether the fraction represents remaining or used quota for threshold coloring.
    #[must_use]
    pub fn mode(mut self, mode: QuotaBarMode) -> Self {
        self.mode = mode;
        self
    }

    /// Sets the centered primary value text.
    #[must_use]
    pub fn value_text(mut self, text: impl Into<SharedString>) -> Self {
        self.value_text = Some(text.into());
        self
    }

    /// Sets an optional secondary label beneath the centered value text.
    #[must_use]
    pub fn label(mut self, label: impl Into<SharedString>) -> Self {
        self.label = Some(label.into());
        self
    }

    /// Sets the centered value text color.
    #[must_use]
    pub fn value_color(mut self, color: Hsla) -> Self {
        self.value_color = color;
        self
    }

    /// Sets the optional secondary label color.
    #[must_use]
    pub fn label_color(mut self, color: Hsla) -> Self {
        self.label_color = color;
        self
    }

    /// Applies ring track, text, and threshold palette colors from a [`ChartTheme`].
    #[must_use]
    pub fn theme(mut self, theme: &ChartTheme) -> Self {
        self.track_color = theme.track_bg;
        self.value_color = theme.value_text;
        self.label_color = theme.label_text;
        self.threshold_palette = theme.thresholds;
        self
    }

    /// Applies ring track, accent, text, and threshold colors derived from a [`BentoTheme`].
    #[must_use]
    pub fn bento_theme(mut self, theme: &BentoTheme) -> Self {
        self.default_arc_color = theme.accent;
        self.theme(&ChartTheme::from_bento(theme))
    }

    /// Resolves the active progress arc color.
    #[must_use]
    pub fn resolved_arc_color(&self) -> Hsla {
        if let Some(color) = self.fill_color {
            return color;
        }
        if self.use_threshold_colors {
            let health = math::effective_health_percent(
                self.fraction * 100.0,
                self.mode == QuotaBarMode::Used,
            );
            let level = math::classify_threshold(health, self.thresholds);
            return self.threshold_palette.color_for(level);
        }
        self.default_arc_color
    }
}

fn paint_arc_cubics(
    window: &mut Window,
    segments: &[CubicArcSegment],
    stroke_width: f32,
    line_cap: LineCap,
    close_path: bool,
    color: Hsla,
) {
    let Some(first) = segments.first() else {
        return;
    };
    let mut builder =
        PathBuilder::stroke(px(stroke_width)).with_style(PathStyle::Stroke(StrokeOptions {
            line_width: stroke_width,
            line_cap,
            line_join: LineJoin::Round,
            miter_limit: 4.0,
        }));
    builder.move_to(point(px(first.p0.x), px(first.p0.y)));
    for seg in segments {
        builder.cubic_bezier_to(
            point(px(seg.p1.x), px(seg.p1.y)),
            point(px(seg.c1.x), px(seg.c1.y)),
            point(px(seg.c2.x), px(seg.c2.y)),
        );
    }
    if close_path {
        builder.close();
    }
    if let Ok(path) = builder.build() {
        window.paint_path(path, color);
    }
}

impl RenderOnce for DonutGauge {
    fn render(self, _window: &mut Window, _cx: &mut App) -> impl IntoElement {
        let fraction = self.fraction;
        let stroke_width = self.stroke_width;
        let line_cap = self.line_cap;
        let track_color = self.track_color;
        let arc_color = self.resolved_arc_color();
        let value_text: SharedString = self
            .value_text
            .unwrap_or_else(|| format!("{:.0}%", fraction * 100.0).into());

        let ring = canvas(
            |_bounds, _window, _cx| {},
            move |bounds, (), window, _cx| {
                let local_rect = Rect2 {
                    x: f32::from(bounds.origin.x),
                    y: f32::from(bounds.origin.y),
                    width: f32::from(bounds.size.width),
                    height: f32::from(bounds.size.height),
                };
                let Some(geom) = math::compute_donut_ring_geometry(local_rect, stroke_width) else {
                    return;
                };
                let track_segments = math::donut_arc_cubics(geom.center, geom.radius, 0.0, TAU);
                paint_arc_cubics(
                    window,
                    &track_segments,
                    geom.stroke_width,
                    LineCap::Butt,
                    true,
                    track_color,
                );
                let sweep = math::progress_to_sweep_rad(fraction);
                if sweep > 0.0 {
                    let arc_segments = math::donut_arc_cubics(geom.center, geom.radius, 0.0, sweep);
                    let full = math::is_full_circle(fraction);
                    paint_arc_cubics(
                        window,
                        &arc_segments,
                        geom.stroke_width,
                        if full { LineCap::Butt } else { line_cap },
                        full,
                        arc_color,
                    );
                }
            },
        )
        .absolute()
        .inset_0();

        let mut overlay = div()
            .flex()
            .flex_col()
            .items_center()
            .justify_center()
            .child(
                div()
                    .text_sm()
                    .font_weight(FontWeight::SEMIBOLD)
                    .text_color(self.value_color)
                    .child(value_text),
            );
        if let Some(label) = self.label {
            overlay = overlay.child(div().text_xs().text_color(self.label_color).child(label));
        }

        div()
            .relative()
            .w(px(self.size))
            .h(px(self.size))
            .flex()
            .items_center()
            .justify_center()
            .flex_none()
            .child(ring)
            .child(overlay)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn charts_donut_gauge_resolved_arc_color_precedence_and_thresholds() {
        let palette = ThresholdPalette::default();
        let custom = hsla(0.82, 0.70, 0.55, 1.0);

        assert_eq!(
            DonutGauge::new(0.1)
                .with_threshold_colors()
                .fill_color(custom)
                .resolved_arc_color(),
            custom
        );

        assert_eq!(
            DonutGauge::new(0.1)
                .with_threshold_colors()
                .resolved_arc_color(),
            palette.critical
        );
        assert_eq!(
            DonutGauge::new(0.3)
                .with_threshold_colors()
                .resolved_arc_color(),
            palette.warning
        );
        assert_eq!(
            DonutGauge::new(0.5)
                .with_threshold_colors()
                .resolved_arc_color(),
            palette.caution
        );
        assert_eq!(
            DonutGauge::new(0.8)
                .with_threshold_colors()
                .resolved_arc_color(),
            palette.healthy
        );

        assert_eq!(
            DonutGauge::new(0.9)
                .mode(QuotaBarMode::Used)
                .with_threshold_colors()
                .resolved_arc_color(),
            palette.critical
        );
        assert_eq!(
            DonutGauge::new(0.1)
                .mode(QuotaBarMode::Used)
                .with_threshold_colors()
                .resolved_arc_color(),
            palette.healthy
        );
    }

    #[test]
    fn charts_donut_gauge_clamps_from_percent_and_non_finite() {
        let over = DonutGauge::from_percent(120.0);
        assert_eq!(over.fraction, 1.0);

        let under = DonutGauge::from_percent(-25.0);
        assert_eq!(under.fraction, 0.0);

        let nan_gauge = DonutGauge::new(f32::NAN);
        assert_eq!(nan_gauge.fraction, 0.0);
    }
}
