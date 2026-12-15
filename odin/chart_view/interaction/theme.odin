package chart_interaction

import charts "../../charts"

// Semantic colors indexed by charts.ThresholdLevel.
Threshold_Palette :: struct {
	critical, warning, caution, healthy: Hsla,
}

// Shared visual tokens for charts, tooltips, legends and gauges. `accent` is the donut
// arc color when thresholds are off (the archived default, or the host theme accent).
Chart_Theme :: struct {
	gridline:           Hsla,
	axis_text:          Hsla,
	tooltip_bg:         Hsla,
	tooltip_border:     Hsla,
	tooltip_text:       Hsla,
	tooltip_muted_text: Hsla,
	hover_column_bg:    Hsla,
	legend_text:        Hsla,
	legend_muted_text:  Hsla,
	track_bg:           Hsla,
	value_text:         Hsla,
	label_text:         Hsla,
	accent:             Hsla,
	thresholds:         Threshold_Palette,
}

// Plain application theme inputs (the Bento-style token set), mapped by theme_from_plain.
Plain_Theme :: struct {
	border_subtle:    Hsla,
	border:           Hsla,
	text_primary:     Hsla,
	text_secondary:   Hsla,
	text_muted:       Hsla,
	surface_elevated: Hsla,
	accent:           Hsla,
	accent_muted:     Hsla,
	critical:         Hsla,
	warning:          Hsla,
	positive:         Hsla,
}

default_threshold_palette :: proc() -> Threshold_Palette {
	return Threshold_Palette {
		critical = Hsla{0.99, 0.78, 0.58, 1.0},
		warning = Hsla{0.11, 0.88, 0.56, 1.0},
		caution = Hsla{0.24, 0.72, 0.50, 1.0},
		healthy = Hsla{0.39, 0.66, 0.50, 1.0},
	}
}

threshold_color :: proc(p: Threshold_Palette, level: charts.ThresholdLevel) -> Hsla {
	switch level {
	case .Critical:
		return p.critical
	case .Warning:
		return p.warning
	case .Caution:
		return p.caution
	case .Healthy:
		return p.healthy
	}
	return p.healthy
}

theme_dark :: proc() -> Chart_Theme {
	return Chart_Theme {
		gridline = Hsla{0.0, 0.0, 1.0, 0.08},
		axis_text = Hsla{0.62, 0.06, 0.58, 1.0},
		tooltip_bg = Hsla{0.62, 0.12, 0.19, 0.92},
		tooltip_border = Hsla{0.0, 0.0, 1.0, 0.14},
		tooltip_text = Hsla{0.0, 0.0, 0.96, 1.0},
		tooltip_muted_text = Hsla{0.62, 0.06, 0.58, 1.0},
		hover_column_bg = Hsla{0.58, 0.60, 0.52, 0.20},
		legend_text = Hsla{0.62, 0.08, 0.76, 1.0},
		legend_muted_text = Hsla{0.62, 0.06, 0.58, 1.0},
		track_bg = Hsla{0.0, 0.0, 1.0, 0.14},
		value_text = Hsla{0.0, 0.0, 0.96, 1.0},
		label_text = Hsla{0.62, 0.08, 0.76, 1.0},
		accent = Hsla{0.58, 0.78, 0.60, 1.0},
		thresholds = default_threshold_palette(),
	}
}

theme_light :: proc() -> Chart_Theme {
	return Chart_Theme {
		gridline = Hsla{0.62, 0.15, 0.12, 0.08},
		axis_text = Hsla{0.62, 0.08, 0.48, 1.0},
		tooltip_bg = Hsla{0.0, 0.0, 1.0, 0.94},
		tooltip_border = Hsla{0.62, 0.15, 0.12, 0.14},
		tooltip_text = Hsla{0.62, 0.14, 0.12, 1.0},
		tooltip_muted_text = Hsla{0.62, 0.08, 0.48, 1.0},
		hover_column_bg = Hsla{0.58, 0.65, 0.48, 0.16},
		legend_text = Hsla{0.62, 0.10, 0.32, 1.0},
		legend_muted_text = Hsla{0.62, 0.08, 0.48, 1.0},
		track_bg = Hsla{0.62, 0.15, 0.12, 0.14},
		value_text = Hsla{0.62, 0.14, 0.12, 1.0},
		label_text = Hsla{0.62, 0.10, 0.32, 1.0},
		accent = Hsla{0.58, 0.78, 0.60, 1.0},
		thresholds = Threshold_Palette {
			critical = Hsla{0.99, 0.76, 0.48, 1.0},
			warning = Hsla{0.10, 0.88, 0.46, 1.0},
			caution = Hsla{0.24, 0.70, 0.42, 1.0},
			healthy = Hsla{0.39, 0.66, 0.38, 1.0},
		},
	}
}

// theme_from_plain maps application tokens: subtle border to grid, muted text to axes
// and muted tooltip, elevated surface to panel, border to panel outline and track,
// primary text to tooltip and value, secondary to legend and label, muted to hidden
// legend, muted accent to hover and accent to the donut. Caution lightness is the mean
// of warning and positive lightness.
theme_from_plain :: proc(t: Plain_Theme) -> Chart_Theme {
	caution_l := (t.warning.l + t.positive.l) * 0.5
	return Chart_Theme {
		gridline = t.border_subtle,
		axis_text = t.text_muted,
		tooltip_bg = t.surface_elevated,
		tooltip_border = t.border,
		tooltip_text = t.text_primary,
		tooltip_muted_text = t.text_muted,
		hover_column_bg = t.accent_muted,
		legend_text = t.text_secondary,
		legend_muted_text = t.text_muted,
		track_bg = t.border,
		value_text = t.text_primary,
		label_text = t.text_secondary,
		accent = t.accent,
		thresholds = Threshold_Palette {
			critical = t.critical,
			warning = t.warning,
			caution = Hsla{0.24, 0.72, caution_l, 1.0},
			healthy = t.positive,
		},
	}
}
