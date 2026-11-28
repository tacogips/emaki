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
