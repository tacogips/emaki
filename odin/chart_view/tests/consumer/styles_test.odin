package chart_view_consumer_test

// Styles: theme tokens, threshold palette, donut and quota models and the deterministic
// palette. The assertions port the archived tests of mod.rs, palette.rs, donut_gauge.rs and
// quota_bar.rs (6937479) and pin fixed reference vectors produced by the original Rust
// functions (hash, family and f32 HSLA bit patterns). Token values are copied from the
// archived source, never read back from the package under test.

import "core:testing"
import charts "../../../charts"
import ci "../../interaction"

hsla :: proc(h, s, l, a: f32) -> ci.Hsla {
	return ci.Hsla{h, s, l, a}
}

Frac_Text :: struct {
	value: f32,
	text:  string,
}

Pct_Color :: struct {
	value: f32,
	want:  ci.Hsla,
}

circular_hue_dist :: proc(a, b: f32) -> f32 {
	d := abs(a - b)
	return min(d, 1.0 - d)
}

bits :: proc(c: ci.Hsla) -> [4]u32 {
	return {transmute(u32)c.h, transmute(u32)c.s, transmute(u32)c.l, transmute(u32)c.a}
}

expect_bits :: proc(t: ^testing.T, got: ci.Hsla, h, s, l: u32, label: string, loc := #caller_location) {
	testing.expect_value(t, bits(got), [4]u32{h, s, l, 0x3f800000}, loc = loc)
	_ = label
}

// ---------------------------------------------------------------------------
// Theme

@(test)
test_threshold_palette_levels_are_distinct_and_mapped :: proc(t: ^testing.T) {
	p := ci.default_threshold_palette()
	testing.expect_value(t, p.critical, hsla(0.99, 0.78, 0.58, 1))
	testing.expect_value(t, p.warning, hsla(0.11, 0.88, 0.56, 1))
	testing.expect_value(t, p.caution, hsla(0.24, 0.72, 0.50, 1))
	testing.expect_value(t, p.healthy, hsla(0.39, 0.66, 0.50, 1))
	levels := [?]charts.ThresholdLevel{.Critical, .Warning, .Caution, .Healthy}
	for i in 0 ..< len(levels) {
		for j in i + 1 ..< len(levels) {
			testing.expectf(t, ci.threshold_color(p, levels[i]) != ci.threshold_color(p, levels[j]), "levels %d and %d must be distinct", i, j)
		}
	}
	testing.expect_value(t, ci.threshold_color(p, .Critical), p.critical)
	testing.expect_value(t, ci.threshold_color(p, .Warning), p.warning)
	testing.expect_value(t, ci.threshold_color(p, .Caution), p.caution)
	testing.expect_value(t, ci.threshold_color(p, .Healthy), p.healthy)
}

@(test)
test_dark_theme_tokens :: proc(t: ^testing.T) {
	d := ci.theme_dark()
	testing.expect_value(t, d.gridline, hsla(0.0, 0.0, 1.0, 0.08))
	testing.expect_value(t, d.axis_text, hsla(0.62, 0.06, 0.58, 1.0))
	testing.expect_value(t, d.tooltip_bg, hsla(0.62, 0.12, 0.19, 0.92))
	testing.expect_value(t, d.tooltip_border, hsla(0.0, 0.0, 1.0, 0.14))
	testing.expect_value(t, d.tooltip_text, hsla(0.0, 0.0, 0.96, 1.0))
	testing.expect_value(t, d.tooltip_muted_text, hsla(0.62, 0.06, 0.58, 1.0))
	testing.expect_value(t, d.hover_column_bg, hsla(0.58, 0.60, 0.52, 0.20))
	testing.expect_value(t, d.legend_text, hsla(0.62, 0.08, 0.76, 1.0))
	testing.expect_value(t, d.legend_muted_text, hsla(0.62, 0.06, 0.58, 1.0))
	testing.expect_value(t, d.track_bg, hsla(0.0, 0.0, 1.0, 0.14))
	testing.expect_value(t, d.value_text, hsla(0.0, 0.0, 0.96, 1.0))
	testing.expect_value(t, d.label_text, hsla(0.62, 0.08, 0.76, 1.0))
	testing.expect_value(t, d.accent, hsla(0.58, 0.78, 0.60, 1.0))
	testing.expect_value(t, d.thresholds, ci.default_threshold_palette())
}

@(test)
test_light_theme_tokens_and_difference :: proc(t: ^testing.T) {
	l := ci.theme_light()
	testing.expect_value(t, l.gridline, hsla(0.62, 0.15, 0.12, 0.08))
	testing.expect_value(t, l.axis_text, hsla(0.62, 0.08, 0.48, 1.0))
	testing.expect_value(t, l.tooltip_bg, hsla(0.0, 0.0, 1.0, 0.94))
	testing.expect_value(t, l.tooltip_border, hsla(0.62, 0.15, 0.12, 0.14))
	testing.expect_value(t, l.tooltip_text, hsla(0.62, 0.14, 0.12, 1.0))
	testing.expect_value(t, l.tooltip_muted_text, hsla(0.62, 0.08, 0.48, 1.0))
	testing.expect_value(t, l.hover_column_bg, hsla(0.58, 0.65, 0.48, 0.16))
	testing.expect_value(t, l.legend_text, hsla(0.62, 0.10, 0.32, 1.0))
	testing.expect_value(t, l.legend_muted_text, hsla(0.62, 0.08, 0.48, 1.0))
	testing.expect_value(t, l.track_bg, hsla(0.62, 0.15, 0.12, 0.14))
	testing.expect_value(t, l.value_text, hsla(0.62, 0.14, 0.12, 1.0))
	testing.expect_value(t, l.label_text, hsla(0.62, 0.10, 0.32, 1.0))
	testing.expect_value(t, l.accent, hsla(0.58, 0.78, 0.60, 1.0))
	testing.expect_value(t, l.thresholds.critical, hsla(0.99, 0.76, 0.48, 1.0))
	testing.expect_value(t, l.thresholds.warning, hsla(0.10, 0.88, 0.46, 1.0))
	testing.expect_value(t, l.thresholds.caution, hsla(0.24, 0.70, 0.42, 1.0))
	testing.expect_value(t, l.thresholds.healthy, hsla(0.39, 0.66, 0.38, 1.0))
	testing.expect(t, l != ci.theme_dark())
}

@(test)
test_theme_from_plain_maps_every_token :: proc(t: ^testing.T) {
	// Distinct values everywhere so a swapped mapping cannot pass. Lightness 0.25 and 0.75
	// have an exact mean.
	p := ci.Plain_Theme {
		border_subtle    = hsla(0.01, 0.11, 0.21, 0.31),
		border           = hsla(0.02, 0.12, 0.22, 0.32),
		text_primary     = hsla(0.03, 0.13, 0.23, 0.33),
		text_secondary   = hsla(0.04, 0.14, 0.24, 0.34),
		text_muted       = hsla(0.05, 0.15, 0.26, 0.35),
		surface_elevated = hsla(0.06, 0.16, 0.27, 0.36),
		accent           = hsla(0.07, 0.17, 0.28, 0.37),
		accent_muted     = hsla(0.08, 0.18, 0.29, 0.38),
		critical         = hsla(0.09, 0.19, 0.30, 0.39),
		warning          = hsla(0.10, 0.20, 0.25, 0.40),
		positive         = hsla(0.12, 0.22, 0.75, 0.42),
	}
	c := ci.theme_from_plain(p)
	testing.expect_value(t, c.gridline, p.border_subtle)
	testing.expect_value(t, c.axis_text, p.text_muted)
	testing.expect_value(t, c.tooltip_bg, p.surface_elevated)
	testing.expect_value(t, c.tooltip_border, p.border)
	testing.expect_value(t, c.tooltip_text, p.text_primary)
	testing.expect_value(t, c.tooltip_muted_text, p.text_muted)
	testing.expect_value(t, c.hover_column_bg, p.accent_muted)
	testing.expect_value(t, c.legend_text, p.text_secondary)
	testing.expect_value(t, c.legend_muted_text, p.text_muted)
	testing.expect_value(t, c.track_bg, p.border)
	testing.expect_value(t, c.value_text, p.text_primary)
	testing.expect_value(t, c.label_text, p.text_secondary)
	testing.expect_value(t, c.accent, p.accent)
	testing.expect_value(t, c.thresholds.critical, p.critical)
	testing.expect_value(t, c.thresholds.warning, p.warning)
	testing.expect_value(t, c.thresholds.healthy, p.positive)
	// Caution: hue and saturation fixed, lightness the mean of warning and positive, opaque.
	testing.expect_value(t, c.thresholds.caution, hsla(0.24, 0.72, 0.5, 1.0))
}

// ---------------------------------------------------------------------------
// Value formatting default

@(test)
test_default_formatter_is_compact :: proc(t: ^testing.T) {
	f := ci.default_formatter()
	buf: [ci.FORMAT_STACK]u8
	n := f.format(nil, 0, buf[:])
	testing.expect_value(t, string(buf[:n]), "0")
	n = f.format(nil, 1500, buf[:])
	testing.expect_value(t, string(buf[:n]), "1.5K")
}

// ---------------------------------------------------------------------------
// Hex parsing

@(test)
test_hex_to_hsla_values_and_rejections :: proc(t: ^testing.T) {
	red, ok := ci.hex_to_hsla("#ff0000")
	testing.expect(t, ok)
	testing.expect(t, abs(red.h) < 1e-4 || abs(red.h - 1) < 1e-4)
	testing.expect(t, abs(red.s - 1) < 1e-4)
	testing.expect(t, abs(red.l - 0.5) < 1e-4)
	testing.expect_value(t, red.a, f32(1))

	green, gok := ci.hex_to_hsla("00ff00")
	testing.expect(t, gok)
	testing.expect(t, abs(green.h - 1.0 / 3.0) < 1e-5)
	blue, bok := ci.hex_to_hsla("#0000FF")
	testing.expect(t, bok)
	testing.expect(t, abs(blue.h - 2.0 / 3.0) < 1e-5)
	// Magenta: the red-dominant branch gives a negative hue that wraps to 5/6.
	magenta, mok := ci.hex_to_hsla("#ff00ff")
	testing.expect(t, mok)
	testing.expect(t, abs(magenta.h - 5.0 / 6.0) < 1e-5)

	gray, rok := ci.hex_to_hsla("808080")
	testing.expect(t, rok)
	testing.expect_value(t, gray.s, f32(0))
	testing.expect_value(t, gray.h, f32(0))
	white, wok := ci.hex_to_hsla("ffffff")
	testing.expect(t, wok)
	testing.expect_value(t, white.l, f32(1))
	black, kok := ci.hex_to_hsla("#000000")
	testing.expect(t, kok)
	testing.expect_value(t, black.l, f32(0))

	// Surrounding whitespace (including U+3000) and repeated hashes are trimmed.
	_, ok1 := ci.hex_to_hsla("##112233")
	_, ok2 := ci.hex_to_hsla(" FF0088 ")
	_, ok3 := ci.hex_to_hsla("　ff0088　")
	testing.expect(t, ok1 && ok2 && ok3)

	for bad in ([]string{"", "#", "#12345", "#1234567", "#zzzzzz", "12345g", "ff00 ff", "#ff00f\xff"}) {
		_, bok2 := ci.hex_to_hsla(bad)
		testing.expectf(t, !bok2, "%q must be rejected", bad)
	}
}

// ---------------------------------------------------------------------------
// Deterministic palette: fixed reference vectors from the original Rust functions

Palette_Vector :: struct {
	key:         string,
	hash:        u64,
	family:      string,
	key_dark:    [3]u32, // deterministic_key_color(key, true) h, s, l
	key_light_l: u32, // lightness of deterministic_key_color(key, false); h and s are shared
	model_dark:  [3]u32, // deterministic_vendor_model_color(key, 0.0, true)
	model_light_l: u32, // lightness of the same with is_dark false
}

palette_vectors :: proc() -> [5]Palette_Vector {
	return {
		{"", 0xf52a15e9a9b5e89b, "other", {0x3f689b00, 0x3f419380, 0x3f1e997b}, 0x3eeb4770, {0x3f362446, 0x3f43b97c, 0x3f1e8a0f}, 0x3eeb289a},
		{"日本語/モデル", 0x8625907628491323, "日本語", {0x3d991800, 0x3f29b916, 0x3f0f0f0f}, 0x3ecc3299, {0x3e9d7fec, 0x3f2788d0, 0x3f073a6e}, 0x3ebc8956},
		{"claude-sonnet-4-6", 0xe32e193c1b3bf0c0, "anthropic", {0x3f70c000, 0x3f26a183, 0x3f0d7e22}, 0x3ec910bf, {0x3db531ba, 0x3f23e152, 0x3f04e10a}, 0x3eb7d68f},
		{"gemini-2.5-pro", 0x488f7f083c1107d0, "google", {0x3cfa0000, 0x3f1d5acc, 0x3f1177df}, 0x3ed10437, {0x3f0f2f8e, 0x3f18ead6, 0x3f0ad7a4}, 0x3ec3c3c4},
		{"macbook-pro", 0xbdae8c1d402900a2, "macbook", {0x3b220000, 0x3f22a7c7, 0x3f11f33b}, 0x3ed1faf1, {0x3f719ff2, 0x3f1f2e8a, 0x3f0b90b0}, 0x3ec535da},
	}
}

@(test)
test_palette_fixed_reference_vectors :: proc(t: ^testing.T) {
	vectors := palette_vectors()
	for v in vectors {
		testing.expectf(t, ci.splitmix_hash64(v.key) == v.hash, "%q: hash %x", v.key, ci.splitmix_hash64(v.key))
		buf: [64]u8
		family, fok := ci.infer_vendor_family(v.key, buf[:])
		testing.expect(t, fok)
		testing.expectf(t, family == v.family, "%q: family %q", v.key, family)

		expect_bits(t, ci.deterministic_key_color(v.key, true), v.key_dark[0], v.key_dark[1], v.key_dark[2], v.key)
		expect_bits(t, ci.deterministic_key_color(v.key, false), v.key_dark[0], v.key_dark[1], v.key_light_l, v.key)
		expect_bits(t, ci.deterministic_vendor_model_color(v.key, 0, true), v.model_dark[0], v.model_dark[1], v.model_dark[2], v.key)
		expect_bits(t, ci.deterministic_vendor_model_color(v.key, 0, false), v.model_dark[0], v.model_dark[1], v.model_light_l, v.key)

		// Extreme lightness shifts clamp to [0.28, 0.74] in both polarities.
		expect_bits(t, ci.deterministic_vendor_model_color(v.key, -0.5, true), v.model_dark[0], v.model_dark[1], 0x3e8f5c29, v.key)
		expect_bits(t, ci.deterministic_vendor_model_color(v.key, -0.5, false), v.model_dark[0], v.model_dark[1], 0x3e8f5c29, v.key)
		expect_bits(t, ci.deterministic_vendor_model_color(v.key, 0.5, true), v.model_dark[0], v.model_dark[1], 0x3f3d70a4, v.key)
		expect_bits(t, ci.deterministic_vendor_model_color(v.key, 0.5, false), v.model_dark[0], v.model_dark[1], 0x3f3d70a4, v.key)
	}
}

@(test)
test_vendor_family_inference_table :: proc(t: ^testing.T) {
	Case :: struct {
		model, family: string,
	}
	cases := [?]Case {
		{"", "other"},
		{" ", "other"},
		{"　", "other"},
		{"-leading-dash", "other"},
		{"claude-sonnet-4-6", "anthropic"},
		{"CLAUDE-OPUS", "anthropic"},
		{"my-anthropic-proxy", "anthropic"},
		{"gpt-5", "openai"},
		{"codex-mini", "openai"},
		{"o1-preview", "openai"},
		{"o3-mini", "openai"},
		{"o4-mini", "openai"},
		{"custom-openai", "openai"},
		{"gemini-2.5-pro", "google"},
		{"gemma-3", "google"},
		{"google-vertex", "google"},
		{"muse-1", "meta"},
		{"llama-4", "meta"},
		{"meta-ai", "meta"},
		{"kiro-1", "amazon"},
		{"nova-pro", "amazon"},
		{"titan-lite", "amazon"},
		{"amazon-bedrock", "amazon"},
		{"deepseek-r1", "deepseek"},
		{"qwen-2.5", "alibaba"},
		{"mistral-large", "mistral"},
		{"codestral-latest", "mistral"},
		{"grok-3", "xai"},
		{"acme/model-alpha", "acme"},
		{"  ACME / model-beta ", "acme"},
		{"/claude-sonnet", "/claude"},
		{"foo_bar", "foo"},
		{"baz:qux", "baz"},
		{"macbook-pro", "macbook"},
		{"日本語-モデル", "日本語"},
		{"日本語/モデル", "日本語"},
	}
	for c in cases {
		buf: [64]u8
		family, ok := ci.infer_vendor_family(c.model, buf[:])
		testing.expectf(t, ok && family == c.family, "%q: family %q, want %q", c.model, family, c.family)
	}
	// A destination that is too short is reported, not truncated.
	tiny: [2]u8
	_, ok := ci.infer_vendor_family("acme/model", tiny[:])
	testing.expect(t, !ok)
}

@(test)
test_vendor_base_hues_are_fixed_and_unknown_vendors_hash :: proc(t: ^testing.T) {
	testing.expect_value(t, ci.vendor_family_base_hue("anthropic"), f32(0.055))
	testing.expect_value(t, ci.vendor_family_base_hue("amazon"), f32(0.135))
	testing.expect_value(t, ci.vendor_family_base_hue("openai"), f32(0.430))
	testing.expect_value(t, ci.vendor_family_base_hue("deepseek"), f32(0.515))
	testing.expect_value(t, ci.vendor_family_base_hue("google"), f32(0.595))
	testing.expect_value(t, ci.vendor_family_base_hue("xai"), f32(0.675))
	testing.expect_value(t, ci.vendor_family_base_hue("meta"), f32(0.765))
	testing.expect_value(t, ci.vendor_family_base_hue("alibaba"), f32(0.895))
	testing.expect_value(t, ci.vendor_family_base_hue("mistral"), f32(0.975))
	// Unknown vendors (case sensitive, as the archived match arms) use the hash hue.
	for name in ([]string{"acme", "Anthropic", "日本語", ""}) {
		h := ci.vendor_family_base_hue(name)
		testing.expectf(t, h >= 0 && h < 1, "%q: hue %v", name, h)
		testing.expect_value(t, h, f32(ci.splitmix_hash64(name) & 0xffff) / 65536.0)
	}
}

@(test)
test_same_vendor_models_share_a_hue_family_with_distinct_shades :: proc(t: ^testing.T) {
	g_pro := ci.deterministic_vendor_model_color("gemini-2.5-pro", 0, true)
	g_flash := ci.deterministic_vendor_model_color("gemini-2.5-flash", 0, true)
	testing.expect(t, g_pro != g_flash)
	testing.expect(t, circular_hue_dist(g_pro.h, g_flash.h) <= 0.08)

	c_opus := ci.deterministic_vendor_model_color("claude-opus-4-6", 0, true)
	c_sonnet := ci.deterministic_vendor_model_color("claude-sonnet-4-6", 0, true)
	testing.expect(t, c_opus != c_sonnet)
	testing.expect(t, circular_hue_dist(c_opus.h, c_sonnet.h) <= 0.08)
	testing.expect(t, circular_hue_dist(c_opus.h, g_pro.h) >= 0.25, "Claude and Gemini must be in distinct families")

	custom_a := ci.deterministic_vendor_model_color("acme/model-alpha", 0, true)
	custom_b := ci.deterministic_vendor_model_color("acme/model-beta", 0, true)
	testing.expect(t, custom_a != custom_b)
	testing.expect(t, circular_hue_dist(custom_a.h, custom_b.h) <= 0.08)
}

@(test)
test_key_color_is_stable_polarity_aware_and_wraps_hue :: proc(t: ^testing.T) {
	dark := ci.deterministic_key_color("macbook-pro", true)
	light := ci.deterministic_key_color("macbook-pro", false)
	testing.expect_value(t, dark, ci.deterministic_key_color("macbook-pro", true))
	testing.expect_value(t, dark.h, light.h)
	testing.expect(t, dark.l > light.l)
	// Japanese and empty keys are valid inputs with every component in range.
	for key in ([]string{"", "日本語", "モデル/ａｂｃ", "🐈"}) {
		for polarity in ([]bool{true, false}) {
			c := ci.deterministic_key_color(key, polarity)
			testing.expect(t, c.h >= 0 && c.h < 1 && c.s >= 0.6 && c.s <= 0.82 + 1e-6 && c.l >= 0.30 && c.l <= 0.74)
			m := ci.deterministic_vendor_model_color(key, 0, polarity)
			testing.expect(t, m.h >= 0 && m.h < 1 && m.l >= 0.28 && m.l <= 0.74)
		}
	}
	// A base hue near the end of the wheel wraps instead of leaving [0, 1).
	for key in ([]string{"a", "b", "c", "d", "e", "f", "g", "h"}) {
		c := ci.deterministic_family_color(key, 0.999, 0, true)
		testing.expectf(t, c.h >= 0 && c.h < 1, "%q: hue %v", key, c.h)
		c = ci.deterministic_family_color(key, 0.001, 0, false)
		testing.expectf(t, c.h >= 0 && c.h < 1, "%q: hue %v", key, c.h)
	}
}

// ---------------------------------------------------------------------------
// Donut

@(test)
test_donut_arc_color_precedence_and_thresholds :: proc(t: ^testing.T) {
	th := ci.theme_dark()
	p := th.thresholds
	custom := hsla(0.82, 0.70, 0.55, 1.0)

	d := ci.donut_make(0.1, th)
	d.use_thresholds = true
	d.has_fill = true
	d.fill_color = custom
	testing.expect_value(t, ci.donut_arc_color(d), custom)

	cases := [?]Pct_Color{{0.1, p.critical}, {0.3, p.warning}, {0.5, p.caution}, {0.8, p.healthy}}
	for c in cases {
		gauge := ci.donut_make(c.value, th)
		gauge.use_thresholds = true
		testing.expect_value(t, ci.donut_arc_color(gauge), c.want)
	}
	// Used mode inverts the health.
	g := ci.donut_make(0.9, th)
	g.use_thresholds = true
	g.mode = .Used
	testing.expect_value(t, ci.donut_arc_color(g), p.critical)
	g = ci.donut_make(0.1, th)
	g.use_thresholds = true
	g.mode = .Used
	testing.expect_value(t, ci.donut_arc_color(g), p.healthy)
	// Without thresholds and without a fill the theme accent is used.
	g = ci.donut_make(0.1, th)
	testing.expect_value(t, ci.donut_arc_color(g), th.accent)
	// The default gauge (archived defaults).
	testing.expect_value(t, g.size, f32(88))
	testing.expect_value(t, g.stroke_width, f32(8))
	testing.expect_value(t, g.line_cap, ci.Line_Cap.Round)
}

@(test)
test_donut_constructors_clamp_and_setters_sanitize :: proc(t: ^testing.T) {
	zero: f32
	nan := zero / zero
	th := ci.theme_dark()
	testing.expect_value(t, ci.donut_from_percent(120, th).fraction, f32(1))
	testing.expect_value(t, ci.donut_from_percent(-25, th).fraction, f32(0))
	testing.expect_value(t, ci.donut_from_percent(nan, th).fraction, f32(0))
	testing.expect_value(t, ci.donut_from_percent(50, th).fraction, f32(0.5))
	testing.expect_value(t, ci.donut_make(nan, th).fraction, f32(0))
	testing.expect_value(t, ci.donut_make(1.5, th).fraction, f32(1))
	testing.expect_value(t, ci.donut_make(-0.5, th).fraction, f32(0))

	d := ci.donut_make(0.5, th)
	ci.donut_set_size(&d, 0.2)
	testing.expect_value(t, d.size, f32(1))
	ci.donut_set_size(&d, 120)
	testing.expect_value(t, d.size, f32(120))
	ci.donut_set_size(&d, nan)
	testing.expect_value(t, d.size, f32(88))
	ci.donut_set_stroke(&d, -3)
	testing.expect_value(t, d.stroke_width, f32(1))
	ci.donut_set_stroke(&d, 12)
	testing.expect_value(t, d.stroke_width, f32(12))
	ci.donut_set_stroke(&d, nan)
	testing.expect_value(t, d.stroke_width, f32(8))

	light := ci.theme_light()
	ci.donut_apply_theme(&d, light)
	testing.expect_value(t, d.track_color, light.track_bg)
	testing.expect_value(t, d.value_color, light.value_text)
	testing.expect_value(t, d.label_color, light.label_text)
	testing.expect_value(t, d.palette, light.thresholds)
	testing.expect_value(t, d.default_arc, light.accent)
}

@(test)
test_donut_percent_text_rounds_ties_to_even :: proc(t: ^testing.T) {
	th := ci.theme_dark()
	buf: [24]u8
	// Exactly representable ties: 0.125 and 0.375 give 12.5 and 37.5 percent.
	ties := [?]Frac_Text{{0, "0%"}, {0.5, "50%"}, {1, "100%"}, {0.125, "12%"}, {0.375, "38%"}, {0.25, "25%"}}
	for c in ties {
		gauge := ci.donut_make(c.value, th)
		testing.expect_value(t, ci.donut_text(gauge, buf[:]), c.text)
	}
	d := ci.donut_make(0.5, th)
	d.value_text = ci.opt_string("42 / 100")
	testing.expect_value(t, ci.donut_text(d, buf[:]), "42 / 100")
	d.value_text = ci.opt_string("残り")
	testing.expect_value(t, ci.donut_text(d, buf[:]), "残り")
	// A destination that is too short yields an empty text instead of overrunning.
	tiny: [2]u8
	d.value_text = {}
	testing.expect_value(t, ci.donut_text(d, tiny[:]), "")
}

// ---------------------------------------------------------------------------
// Quota

@(test)
test_quota_remaining_and_used_thresholds :: proc(t: ^testing.T) {
	th := ci.theme_dark()
	p := th.thresholds
	remaining := [?]Pct_Color {
		{10, p.critical},
		{15, p.critical},
		{15.5, p.warning},
		{25, p.warning},
		{35, p.warning},
		{35.5, p.caution},
		{50, p.caution},
		{65, p.caution},
		{65.5, p.healthy},
		{80, p.healthy},
		{100, p.healthy},
		{0, p.critical},
	}
	for c in remaining {
		q := ci.quota_make(c.value, th)
		testing.expectf(t, ci.quota_fill_color(q) == c.want, "remaining %v", c.value)
	}
	used := [?]Pct_Color {
		{90, p.critical},
		{85, p.critical},
		{84.5, p.warning},
		{70, p.warning},
		{65, p.warning},
		{64.5, p.caution},
		{45, p.caution},
		{35, p.caution},
		{34.5, p.healthy},
		{10, p.healthy},
	}
	for c in used {
		q := ci.quota_make(c.value, th)
		q.mode = .Used
		testing.expectf(t, ci.quota_fill_color(q) == c.want, "used %v", c.value)
	}
}

@(test)
test_quota_override_custom_stops_and_sanitization :: proc(t: ^testing.T) {
	zero: f32
	nan := zero / zero
	th := ci.theme_dark()
	custom := hsla(0.75, 0.80, 0.60, 1.0)
	q := ci.quota_make(5, th)
	q.has_fill = true
	q.fill_color = custom
	testing.expect_value(t, ci.quota_fill_color(q), custom)

	// Custom stops: 50 / 60 / 70.
	stops := charts.ThresholdStops{critical_max = 50, warning_max = 60, caution_max = 70}
	custom_cases := [?]Pct_Color{{50, th.thresholds.critical}, {55, th.thresholds.warning}, {65, th.thresholds.caution}, {75, th.thresholds.healthy}}
	for c in custom_cases {
		gauge := ci.quota_make(c.value, th)
		gauge.thresholds = stops
		testing.expectf(t, ci.quota_fill_color(gauge) == c.want, "custom stops at %v", c.value)
	}
	// Non-monotonic stops are raised to the running maximum; nonfinite stops fall back.
	g := ci.quota_make(30, th)
	g.thresholds = charts.ThresholdStops{critical_max = 40, warning_max = 20, caution_max = 65}
	testing.expect_value(t, ci.quota_fill_color(g), th.thresholds.critical)
	g = ci.quota_make(10, th)
	g.thresholds = charts.ThresholdStops{critical_max = nan, warning_max = nan, caution_max = nan}
	testing.expect_value(t, ci.quota_fill_color(g), th.thresholds.critical)

	buf: [24]u8
	testing.expect_value(t, ci.quota_text(ci.quota_make(-5, th), buf[:]), "0%")
	testing.expect_value(t, ci.quota_text(ci.quota_make(150, th), buf[:]), "100%")
	testing.expect_value(t, ci.quota_text(ci.quota_make(nan, th), buf[:]), "0%")
	// Ties to even on exactly representable values.
	quota_ties := [?]Frac_Text{{0.5, "0%"}, {1.5, "2%"}, {2.5, "2%"}, {99.5, "100%"}, {41.5, "42%"}, {42, "42%"}}
	for c in quota_ties {
		testing.expect_value(t, ci.quota_text(ci.quota_make(c.value, th), buf[:]), c.text)
	}
	label := ci.quota_make(42, th)
	label.percent_label = ci.opt_string("42 / 100")
	testing.expect_value(t, ci.quota_text(label, buf[:]), "42 / 100")

	testing.expect_value(t, ci.quota_fill_fraction(ci.quota_make(50, th)), f32(0.5))
	testing.expect_value(t, ci.quota_fill_fraction(ci.quota_make(0, th)), f32(0))
	testing.expect_value(t, ci.quota_fill_fraction(ci.quota_make(100, th)), f32(1))

	h := ci.quota_make(10, th)
	testing.expect_value(t, h.bar_height, f32(8))
	ci.quota_set_height(&h, 1)
	testing.expect_value(t, h.bar_height, f32(2))
	ci.quota_set_height(&h, 6)
	testing.expect_value(t, h.bar_height, f32(6))
	ci.quota_set_height(&h, nan)
	testing.expect_value(t, h.bar_height, f32(8))
	light := ci.theme_light()
	ci.quota_apply_theme(&h, light)
	testing.expect_value(t, h.palette, light.thresholds)
	testing.expect_value(t, h.track_color, light.track_bg)
	testing.expect_value(t, h.text_color, light.value_text)
	testing.expect_value(t, h.muted_color, light.axis_text)
}
