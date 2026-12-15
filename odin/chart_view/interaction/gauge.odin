package chart_interaction

import "core:math"
import charts "../../charts"

// Interpretation of a percentage: Remaining (higher is healthier) or Used (lower is
// healthier). Only the threshold classification inverts.
Quota_Mode :: enum u8 {
	Remaining,
	Used,
}

Line_Cap :: enum u8 {
	Butt,
	Square,
	Round,
}

// An optional borrowed string. The text is only read while a frame is prepared; the
// caller keeps it alive until then. The painter copies what it keeps.
Opt_String :: struct {
	text:    string,
	present: bool,
}

opt_string :: proc(text: string) -> Opt_String {
	return Opt_String{text = text, present = true}
}

DONUT_DEFAULT_SIZE :: f32(88)
DONUT_DEFAULT_STROKE :: f32(8)
QUOTA_DEFAULT_HEIGHT :: f32(8)
QUOTA_MIN_HEIGHT :: f32(2)

// Stateless circular gauge description. Plain value: copy freely.
Donut :: struct {
	fraction:         f32,
	size:             f32,
	stroke_width:     f32,
	line_cap:         Line_Cap, // partial arcs only; full circles use butt caps
	track_color:      Hsla,
	has_fill:         bool,
	fill_color:       Hsla, // explicit fill wins over thresholds and theme
	default_arc:      Hsla,
	use_thresholds:   bool,
	thresholds:       charts.ThresholdStops,
	palette:          Threshold_Palette,
	mode:             Quota_Mode,
	value_text:       Opt_String,
	label:            Opt_String,
	value_color:      Hsla,
	label_color:      Hsla,
}

donut_make :: proc(fraction: f32, theme: Chart_Theme) -> Donut {
	return Donut {
		fraction = charts.sanitize_fraction(fraction),
		size = DONUT_DEFAULT_SIZE,
		stroke_width = DONUT_DEFAULT_STROKE,
		line_cap = .Round,
		track_color = theme.track_bg,
		default_arc = theme.accent,
		thresholds = charts.default_threshold_stops(),
		palette = theme.thresholds,
		value_color = theme.value_text,
		label_color = theme.label_text,
	}
}

donut_from_percent :: proc(percent: f32, theme: Chart_Theme) -> Donut {
	return donut_make(charts.sanitize_percent(percent) / 100.0, theme)
}

// Diameter in points: at least 1, nonfinite restores the default.
donut_set_size :: proc(d: ^Donut, size: f32) {
	if size - size == 0 {
		d.size = max(size, 1.0)
	} else {
		d.size = DONUT_DEFAULT_SIZE
	}
}

donut_set_stroke :: proc(d: ^Donut, stroke: f32) {
	if stroke - stroke == 0 {
		d.stroke_width = max(stroke, 1.0)
	} else {
		d.stroke_width = DONUT_DEFAULT_STROKE
	}
}

donut_apply_theme :: proc(d: ^Donut, theme: Chart_Theme) {
	d.track_color = theme.track_bg
	d.value_color = theme.value_text
	d.label_color = theme.label_text
	d.palette = theme.thresholds
	d.default_arc = theme.accent
}

// donut_arc_color: explicit fill, then thresholds (when opted in), then the default arc.
donut_arc_color :: proc(d: Donut) -> Hsla {
	if d.has_fill {
		return d.fill_color
	}
	if d.use_thresholds {
		health := charts.effective_health_percent(d.fraction * 100.0, d.mode == .Used)
		return threshold_color(d.palette, charts.classify_threshold(health, d.thresholds))
	}
	return d.default_arc
}

// round_half_even rounds a nonnegative finite value to the nearest integer, ties to even
// (the archived `{:.0}` formatting of an exactly representable tie).
@(private)
round_half_even :: proc(v: f32) -> int {
	f := f64(v)
	// Non-finite, negative or absurdly large input never reaches the integer conversion.
	if !(f >= 0) || f - f != 0 {
		return 0
	}
	if f > 1.0e9 {
		return 1_000_000_000
	}
	fl := math.floor(f)
	n := int(fl)
	d := f - fl
	if d > 0.5 || (d == 0.5 && n % 2 == 1) {
		n += 1
	}
	return n
}

@(private)
write_percent :: proc(v: f32, dst: []u8) -> string {
	n := round_half_even(v)
	if n < 0 {
		n = 0
	}
	digits: [20]u8
	k := 0
	if n == 0 {
		digits[0] = '0'
		k = 1
	}
	for n > 0 && k < len(digits) {
		digits[k] = '0' + u8(n % 10)
		n /= 10
		k += 1
	}
	if k + 1 > len(dst) {
		return ""
	}
	for i in 0 ..< k {
		dst[i] = digits[k - 1 - i]
	}
	dst[k] = '%'
	return string(dst[:k + 1])
}

// donut_text returns the custom value text or the nearest-integer percent. dst needs 24
// bytes for the default text.
donut_text :: proc(d: Donut, dst: []u8) -> string {
	if d.value_text.present {
		return d.value_text.text
	}
	return write_percent(charts.sanitize_fraction(d.fraction) * 100.0, dst)
}

// Horizontal pill gauge description. Plain value.
Quota :: struct {
	percent:        f32,
	mode:           Quota_Mode,
	thresholds:     charts.ThresholdStops,
	palette:        Threshold_Palette,
	has_fill:       bool,
	fill_color:     Hsla,
	bar_height:     f32,
	track_color:    Hsla,
	text_color:     Hsla,
	muted_color:    Hsla,
	label:          Opt_String,
	percent_label:  Opt_String,
	reset_subtitle: Opt_String,
}

quota_make :: proc(percent: f32, theme: Chart_Theme) -> Quota {
	return Quota {
		percent = charts.sanitize_percent(percent),
		thresholds = charts.default_threshold_stops(),
		palette = theme.thresholds,
		bar_height = QUOTA_DEFAULT_HEIGHT,
		track_color = theme.track_bg,
		text_color = theme.value_text,
		muted_color = theme.axis_text,
	}
}

quota_set_height :: proc(q: ^Quota, h: f32) {
	if h - h == 0 {
		q.bar_height = max(h, QUOTA_MIN_HEIGHT)
	} else {
		q.bar_height = QUOTA_DEFAULT_HEIGHT
	}
}

quota_apply_theme :: proc(q: ^Quota, theme: Chart_Theme) {
	q.palette = theme.thresholds
	q.track_color = theme.track_bg
	q.text_color = theme.value_text
	q.muted_color = theme.axis_text
}

// quota_fill_color: explicit fill wins, otherwise the threshold level of the health.
quota_fill_color :: proc(q: Quota) -> Hsla {
	if q.has_fill {
		return q.fill_color
	}
	health := charts.effective_health_percent(q.percent, q.mode == .Used)
	return threshold_color(q.palette, charts.classify_threshold(health, q.thresholds))
}

quota_fill_fraction :: proc(q: Quota) -> f32 {
	return charts.sanitize_fraction(q.percent / 100.0)
}

quota_text :: proc(q: Quota, dst: []u8) -> string {
	if q.percent_label.present {
		return q.percent_label.text
	}
	return write_percent(charts.sanitize_percent(q.percent), dst)
}
