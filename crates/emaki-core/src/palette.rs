//! Color palette and default token colors ported from `src/render/palette.ts` and `src/language/tags.ts`.

use std::collections::HashMap;

/// RGBA color in `[0.0, 1.0]` floating-point channels.
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct Rgba {
    pub r: f32,
    pub g: f32,
    pub b: f32,
    pub a: f32,
}

impl Rgba {
    pub const fn new(r: f32, g: f32, b: f32, a: f32) -> Self {
        Self { r, g, b, a }
    }

    pub fn from_u8(r: u8, g: u8, b: u8, a: u8) -> Self {
        Self {
            r: r as f32 / 255.0,
            g: g as f32 / 255.0,
            b: b as f32 / 255.0,
            a: a as f32 / 255.0,
        }
    }

    pub fn with_alpha(self, a: f32) -> Self {
        Self {
            a: a.clamp(0.0, 1.0),
            ..self
        }
    }

    pub fn mul_alpha(self, factor: f32) -> Self {
        Self {
            a: (self.a * factor).clamp(0.0, 1.0),
            ..self
        }
    }

    pub fn parse_hex(input: &str) -> Option<Self> {
        let hex = input.trim().strip_prefix('#')?;
        match hex.len() {
            3 => {
                let b = hex.as_bytes();
                let parse_nib = |c: u8| -> Option<u8> {
                    let v = (c as char).to_digit(16)? as u8;
                    Some(v * 17)
                };
                Some(Self::from_u8(
                    parse_nib(b[0])?,
                    parse_nib(b[1])?,
                    parse_nib(b[2])?,
                    255,
                ))
            }
            6 => {
                let r = u8::from_str_radix(&hex[0..2], 16).ok()?;
                let g = u8::from_str_radix(&hex[2..4], 16).ok()?;
                let b = u8::from_str_radix(&hex[4..6], 16).ok()?;
                Some(Self::from_u8(r, g, b, 255))
            }
            8 => {
                let r = u8::from_str_radix(&hex[0..2], 16).ok()?;
                let g = u8::from_str_radix(&hex[2..4], 16).ok()?;
                let b = u8::from_str_radix(&hex[4..6], 16).ok()?;
                let a = u8::from_str_radix(&hex[6..8], 16).ok()?;
                Some(Self::from_u8(r, g, b, a))
            }
            _ => None,
        }
    }

    /// IEC 61966-2-1 sRGB transfer decode (gamma-encoded `[0, 1]` -> linear light).
    #[must_use]
    pub fn srgb_decode(c: f32) -> f32 {
        let c = c.clamp(0.0, 1.0);
        if c <= 0.04045 {
            c / 12.92
        } else {
            ((c + 0.055) / 1.055).powf(2.4)
        }
    }

    /// IEC 61966-2-1 sRGB transfer encode (linear light `[0, 1]` -> gamma-encoded).
    #[must_use]
    pub fn srgb_encode(c: f32) -> f32 {
        let c = c.clamp(0.0, 1.0);
        if c <= 0.0031308 {
            c * 12.92
        } else {
            1.055 * c.powf(1.0 / 2.4) - 0.055
        }
    }

    /// WCAG 2.1 relative luminance in linear sRGB `[0.0, 1.0]`.
    #[must_use]
    pub fn relative_luminance(self) -> f32 {
        0.2126 * Self::srgb_decode(self.r)
            + 0.7152 * Self::srgb_decode(self.g)
            + 0.0722 * Self::srgb_decode(self.b)
    }

    /// WCAG 2.1 contrast ratio in `[1.0, 21.0]` between `self` and `other`.
    #[must_use]
    pub fn contrast_ratio(self, other: Self) -> f32 {
        let l1 = self.relative_luminance();
        let l2 = other.relative_luminance();
        let (hi, lo) = if l1 >= l2 { (l1, l2) } else { (l2, l1) };
        (hi + 0.05) / (lo + 0.05)
    }

    /// Picks whichever of `dark` or `light` has higher WCAG 2.1 contrast on `self`.
    #[must_use]
    pub fn contrasting_ink(self, dark: Self, light: Self) -> Self {
        if self.contrast_ratio(dark) >= self.contrast_ratio(light) {
            dark
        } else {
            light
        }
    }

    /// Converts sRGB `[0, 1]` to Björn Ottosson's perceptual Oklab `[L, a, b]`.
    #[must_use]
    pub fn to_oklab(self) -> [f32; 3] {
        let r = Self::srgb_decode(self.r);
        let g = Self::srgb_decode(self.g);
        let b = Self::srgb_decode(self.b);
        let l = (0.412_221_47 * r + 0.536_332_55 * g + 0.051_445_995 * b).cbrt();
        let m = (0.211_903_5 * r + 0.680_699_5 * g + 0.107_396_96 * b).cbrt();
        let s = (0.088_302_46 * r + 0.281_718_85 * g + 0.629_978_7 * b).cbrt();
        [
            0.210_454_26 * l + 0.793_617_8 * m - 0.004_072_047 * s,
            1.977_998_5 * l - 2.428_592_2 * m + 0.450_593_7 * s,
            0.025_904_037 * l + 0.782_771_77 * m - 0.808_675_77 * s,
        ]
    }

    /// Converts Oklab `[L, a, b]` with alpha to clamped sRGB [`Rgba`].
    #[must_use]
    pub fn from_oklab([l, a, b]: [f32; 3], alpha: f32) -> Self {
        let l_ = l + 0.396_337_78 * a + 0.215_803_76 * b;
        let m_ = l - 0.105_561_346 * a - 0.063_854_17 * b;
        let s_ = l - 0.089_484_18 * a - 1.291_485_5 * b;
        let l3 = l_ * l_ * l_;
        let m3 = m_ * m_ * m_;
        let s3 = s_ * s_ * s_;
        let r = 4.076_741_7 * l3 - 3.307_711_6 * m3 + 0.230_969_94 * s3;
        let g = -1.268_438 * l3 + 2.609_757_4 * m3 - 0.341_319_38 * s3;
        let b_ = -0.004_196_086_3 * l3 - 0.703_418_6 * m3 + 1.707_614_7 * s3;
        Self {
            r: Self::srgb_encode(r),
            g: Self::srgb_encode(g),
            b: Self::srgb_encode(b_),
            a: alpha.clamp(0.0, 1.0),
        }
    }

    /// Perceptually blends `self` toward `other` by `t` in `[0.0, 1.0]` in Oklab space.
    #[must_use]
    pub fn mix_oklab(self, other: Self, t: f32) -> Self {
        let t = t.clamp(0.0, 1.0);
        let inv = 1.0 - t;
        let a = self.to_oklab();
        let b = other.to_oklab();
        Self::from_oklab(
            [
                a[0] * inv + b[0] * t,
                a[1] * inv + b[1] * t,
                a[2] * inv + b[2] * t,
            ],
            self.a * inv + other.a * t,
        )
    }
}

/// Editor color palette (`src/render/palette.ts`).
#[derive(Debug, Clone)]
pub struct Palette {
    pub tokens: HashMap<String, Rgba>,
    pub text: Rgba,
    pub gutter: Rgba,
    pub gutter_bg: Rgba,
    pub cursor: Rgba,
    pub composition: Rgba,
    pub label_fill: Rgba,
    pub label_text: Rgba,
    pub handle: Rgba,
    pub selection: Rgba,
    pub background: Rgba,
    pub active_line: Rgba,
    pub status_bg: Rgba,
    pub status_text: Rgba,
}

impl Default for Palette {
    fn default() -> Self {
        Self::fallback()
    }
}

impl Palette {
    pub fn fallback() -> Self {
        Self {
            tokens: default_token_colors(),
            text: Rgba::from_u8(216, 222, 233, 255),
            gutter: Rgba::from_u8(122, 127, 135, 255),
            gutter_bg: Rgba::new(0.039, 0.049, 0.068, 1.0),
            cursor: Rgba::new(0.9, 0.92, 0.94, 1.0),
            composition: Rgba::new(0.53, 0.75, 0.82, 1.0),
            label_fill: Rgba::new(0.15, 0.19, 0.25, 0.95),
            label_text: Rgba::from_u8(235, 203, 139, 255),
            handle: Rgba::new(0.53, 0.75, 0.82, 1.0),
            selection: Rgba::new(0.218, 0.4, 0.582, 0.55),
            background: Rgba::new(0.047, 0.059, 0.082, 1.0),
            active_line: Rgba::new(0.10, 0.125, 0.17, 0.65),
            status_bg: Rgba::new(0.075, 0.095, 0.135, 1.0),
            status_text: Rgba::from_u8(216, 222, 233, 255),
        }
    }

    pub fn token_color(&self, tag: &str) -> Option<Rgba> {
        self.tokens.get(tag).copied()
    }
}

/// Default colors for the 23 standard tags and `json-*` tags.
pub fn default_token_colors() -> HashMap<String, Rgba> {
    let entries: &[(&str, (u8, u8, u8))] = &[
        ("keyword", (129, 161, 193)),
        ("string", (163, 190, 140)),
        ("number", (180, 142, 173)),
        ("comment", (97, 110, 136)),
        ("operator", (129, 161, 193)),
        ("punctuation", (136, 192, 208)),
        ("type", (143, 188, 187)),
        ("function", (136, 192, 208)),
        ("variable", (216, 222, 233)),
        ("property", (143, 188, 187)),
        ("constant", (208, 135, 112)),
        ("tag", (129, 161, 193)),
        ("attribute", (143, 188, 187)),
        ("heading", (136, 192, 208)),
        ("emphasis", (235, 203, 139)),
        ("strong", (208, 135, 112)),
        ("link", (136, 192, 208)),
        ("regexp", (235, 203, 139)),
        ("escape", (235, 203, 139)),
        ("meta", (208, 135, 112)),
        ("inserted", (163, 190, 140)),
        ("deleted", (191, 97, 106)),
        ("invalid", (191, 97, 106)),
        // JSON-specific tags
        ("json-key", (143, 188, 187)),
        ("json-string", (163, 190, 140)),
        ("json-number", (180, 142, 173)),
        ("json-bool", (129, 161, 193)),
        ("json-null", (208, 135, 112)),
        ("json-punct", (136, 192, 208)),
        ("json-invalid", (191, 97, 106)),
    ];
    entries
        .iter()
        .map(|&(k, (r, g, b))| (k.to_string(), Rgba::from_u8(r, g, b, 255)))
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wcag_luminance_and_contrast_match_extremes() {
        let black = Rgba::new(0.0, 0.0, 0.0, 1.0);
        let white = Rgba::new(1.0, 1.0, 1.0, 1.0);
        assert!((black.relative_luminance() - 0.0).abs() < 1e-6);
        assert!((white.relative_luminance() - 1.0).abs() < 1e-6);
        assert!((black.contrast_ratio(white) - 21.0).abs() < 1e-3);
        // Yellow (#FDE047) has high linear luminance and must pick dark ink.
        let yellow = Rgba::parse_hex("#FDE047").unwrap();
        assert_eq!(yellow.contrasting_ink(black, white), black);
        // Deep indigo (#1E1B4B) must pick light ink.
        let indigo = Rgba::parse_hex("#1E1B4B").unwrap();
        assert_eq!(indigo.contrasting_ink(black, white), white);
    }

    #[test]
    fn oklab_round_trip_and_mix_preserve_endpoints() {
        let accent = Rgba::parse_hex("#2B8AEF").unwrap();
        let round = Rgba::from_oklab(accent.to_oklab(), accent.a);
        assert!((round.r - accent.r).abs() < 1e-3);
        assert!((round.g - accent.g).abs() < 1e-3);
        assert!((round.b - accent.b).abs() < 1e-3);

        let bg = Rgba::parse_hex("#FFFFFF").unwrap();
        let at_zero = bg.mix_oklab(accent, 0.0);
        let at_one = bg.mix_oklab(accent, 1.0);
        assert!((at_zero.r - bg.r).abs() < 1e-3);
        assert!((at_one.b - accent.b).abs() < 1e-3);
    }
}
