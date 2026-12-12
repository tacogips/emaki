//! Deterministic hash-based and vendor-family-grouped HSLA chart series palettes.

use gpui::{Hsla, hsla};

/// Parses a 6-digit `#RRGGBB` or `RRGGBB` hex string into an opaque [`Hsla`] color.
#[must_use]
pub fn hex_to_hsla(hex: &str) -> Option<Hsla> {
    let clean = hex.trim().trim_start_matches('#');
    if clean.len() != 6 || !clean.is_ascii() {
        return None;
    }
    let r = f32::from(u8::from_str_radix(&clean[0..2], 16).ok()?) / 255.0;
    let g = f32::from(u8::from_str_radix(&clean[2..4], 16).ok()?) / 255.0;
    let b = f32::from(u8::from_str_radix(&clean[4..6], 16).ok()?) / 255.0;
    let (max, min) = (r.max(g).max(b), r.min(g).min(b));
    let delta = max - min;
    let l = (max + min) * 0.5;
    let s = if delta == 0.0 {
        0.0
    } else {
        delta / (1.0 - (2.0 * l - 1.0).abs())
    };
    let mut h = if delta == 0.0 {
        0.0
    } else if (max - r).abs() < f32::EPSILON {
        (((g - b) / delta) % 6.0) / 6.0
    } else if (max - g).abs() < f32::EPSILON {
        (((b - r) / delta) + 2.0) / 6.0
    } else {
        (((r - g) / delta) + 4.0) / 6.0
    };
    if h < 0.0 {
        h += 1.0;
    }
    Some(hsla(h, s, l, 1.0))
}

/// Deterministic 64-bit FNV-1a + SplitMix64 avalanche hash for stable series color assignment.
#[must_use]
pub fn splitmix_hash64(input: &str) -> u64 {
    let mut h = input.bytes().fold(0xcbf2_9ce4_8422_2325_u64, |acc, b| {
        (acc ^ u64::from(b)).wrapping_mul(0x0100_0000_01b3)
    });
    h = (h ^ (h >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
    h = (h ^ (h >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
    h ^ (h >> 31)
}

/// Infers a normalized vendor or prefix family from a model/provider identifier
/// (e.g. `"claude-sonnet-4-6"` -> `"anthropic"`, `"gemini-2.5-pro"` -> `"google"`,
/// `"acme/model-alpha"` -> `"acme"`).
#[must_use]
pub fn infer_vendor_family(model: &str) -> String {
    let lower = model.trim().to_ascii_lowercase();
    if let Some((prefix, _)) = lower.split_once('/') {
        let p = prefix.trim();
        if !p.is_empty() {
            return p.to_owned();
        }
    }
    if lower.starts_with("claude") || lower.contains("anthropic") {
        return "anthropic".to_owned();
    }
    if lower.starts_with("gpt")
        || lower.starts_with("codex")
        || lower.starts_with("o1")
        || lower.starts_with("o3")
        || lower.starts_with("o4")
        || lower.contains("openai")
    {
        return "openai".to_owned();
    }
    if lower.starts_with("gemini") || lower.starts_with("gemma") || lower.contains("google") {
        return "google".to_owned();
    }
    if lower.starts_with("muse") || lower.starts_with("llama") || lower.contains("meta") {
        return "meta".to_owned();
    }
    if lower.starts_with("kiro")
        || lower.starts_with("nova")
        || lower.starts_with("titan")
        || lower.contains("amazon")
    {
        return "amazon".to_owned();
    }
    if lower.starts_with("deepseek") {
        return "deepseek".to_owned();
    }
    if lower.starts_with("qwen") {
        return "alibaba".to_owned();
    }
    if lower.starts_with("mistral") || lower.starts_with("codestral") {
        return "mistral".to_owned();
    }
    if lower.starts_with("grok") {
        return "xai".to_owned();
    }
    lower
        .split(['-', '_', ':'])
        .next()
        .filter(|s| !s.is_empty())
        .unwrap_or("other")
        .to_owned()
}

/// Returns a well-separated base hue in `[0.0, 1.0)` for known vendor families, falling back
/// to a deterministic hash hue for custom vendors.
#[must_use]
pub fn vendor_family_base_hue(vendor: &str) -> f32 {
    match vendor {
        "anthropic" => 0.055, // coral / terracotta orange
        "amazon" => 0.135,    // golden amber
        "openai" => 0.430,    // emerald / teal green
        "deepseek" => 0.515,  // cyan
        "google" => 0.595,    // azure / cobalt blue
        "xai" => 0.675,       // indigo
        "meta" => 0.765,      // violet / purple
        "alibaba" => 0.895,   // magenta / rose
        "mistral" => 0.975,   // crimson
        other => ((splitmix_hash64(other) & 0xffff) as f32) / 65536.0,
    }
}

/// Computes a deterministic color anchored around `base_hue` (`±0.038` = `±13.7°` spread)
/// with per-key saturation and lightness variation plus an optional `lightness_shift`.
#[must_use]
pub fn deterministic_family_color(
    key: &str,
    base_hue: f32,
    lightness_shift: f32,
    is_dark: bool,
) -> Hsla {
    let key_hash = splitmix_hash64(key);
    let hue_delta = (((key_hash & 0xffff) as f32) / 65535.0 - 0.5) * 0.076;
    let h = (base_hue + hue_delta).rem_euclid(1.0);
    let s = 0.58 + (((key_hash >> 16) & 0xff) as f32 / 255.0) * 0.26;
    let base_l = if is_dark { 0.50 } else { 0.34 };
    let l = (base_l + (((key_hash >> 24) & 0xff) as f32 / 255.0) * 0.18 + lightness_shift)
        .clamp(0.28, 0.74);
    hsla(h, s, l, 1.0)
}

/// Computes a deterministic vendor-grouped series color for a model identifier.
#[must_use]
pub fn deterministic_vendor_model_color(
    model_key: &str,
    lightness_shift: f32,
    is_dark: bool,
) -> Hsla {
    let vendor = infer_vendor_family(model_key);
    let base_hue = vendor_family_base_hue(&vendor);
    deterministic_family_color(model_key, base_hue, lightness_shift, is_dark)
}

/// Computes a uniform full-spectrum deterministic series color for an arbitrary key
/// (such as a machine name, directory path, or tag).
#[must_use]
pub fn deterministic_key_color(key: &str, is_dark: bool) -> Hsla {
    let h64 = splitmix_hash64(key);
    let h = ((h64 & 0xffff) as f32) / 65536.0;
    let s = 0.60 + (((h64 >> 16) & 0xff) as f32 / 255.0) * 0.22;
    let base_l = if is_dark { 0.54 } else { 0.38 };
    let l = (base_l + (((h64 >> 24) & 0xff) as f32 / 255.0) * 0.12).clamp(0.30, 0.74);
    hsla(h, s, l, 1.0)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn circular_hue_dist(a: f32, b: f32) -> f32 {
        let d = (a - b).abs();
        d.min(1.0 - d)
    }

    #[test]
    fn hex_to_hsla_parses_rgb_and_rejects_invalid() {
        let red = hex_to_hsla("#ff0000").expect("red");
        assert!((red.h - 0.0).abs() < 1e-4 || (red.h - 1.0).abs() < 1e-4);
        assert!((red.s - 1.0).abs() < 1e-4);
        assert!((red.l - 0.5).abs() < 1e-4);

        let gray = hex_to_hsla("808080").expect("gray");
        assert_eq!(gray.s, 0.0);

        assert!(hex_to_hsla("#12345").is_none());
        assert!(hex_to_hsla("#zzzzzz").is_none());
    }

    #[test]
    fn same_vendor_models_share_color_family_with_distinct_shades() {
        let g_pro = deterministic_vendor_model_color("gemini-2.5-pro", 0.0, true);
        let g_flash = deterministic_vendor_model_color("gemini-2.5-flash", 0.0, true);
        assert_ne!(g_pro, g_flash);
        assert!(
            circular_hue_dist(g_pro.h, g_flash.h) <= 0.08,
            "expected same-vendor Gemini hues to stay close: {} vs {}",
            g_pro.h,
            g_flash.h
        );

        let c_opus = deterministic_vendor_model_color("claude-opus-4-6", 0.0, true);
        let c_sonnet = deterministic_vendor_model_color("claude-sonnet-4-6", 0.0, true);
        assert_ne!(c_opus, c_sonnet);
        assert!(circular_hue_dist(c_opus.h, c_sonnet.h) <= 0.08);
        assert!(
            circular_hue_dist(c_opus.h, g_pro.h) >= 0.25,
            "Claude and Gemini must be in distinct color families: {} vs {}",
            c_opus.h,
            g_pro.h
        );

        let custom_a = deterministic_vendor_model_color("acme/model-alpha", 0.0, true);
        let custom_b = deterministic_vendor_model_color("acme/model-beta", 0.0, true);
        assert_ne!(custom_a, custom_b);
        assert!(circular_hue_dist(custom_a.h, custom_b.h) <= 0.08);
    }

    #[test]
    fn deterministic_key_color_is_stable_and_polarity_aware() {
        let dark = deterministic_key_color("macbook-pro", true);
        let light = deterministic_key_color("macbook-pro", false);
        assert_eq!(dark, deterministic_key_color("macbook-pro", true));
        assert_eq!(dark.h, light.h);
        assert!(dark.l > light.l);
    }
}
