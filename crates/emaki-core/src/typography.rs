//! Reusable typography primitives, CSS font-family list parsing, zero-allocation
//! single-line whitespace normalization, and UAX #9 first-strong text direction.
//!
//! Informed by Anomaly's `rune-core::tok` and `rune-text` (`whitespace`,
//! `direction`, `families`), kept zero-dependency in `emaki-core`.

use std::borrow::Cow;

/// Semantic font family slot.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum FontSlot {
    /// Platform default UI font.
    #[default]
    System,
    /// Proportional sans-serif family.
    Sans,
    /// Proportional serif family.
    Serif,
    /// Monospace family.
    Mono,
    /// Explicit family name or comma-separated CSS family list.
    Named(&'static str),
}

/// Pure-data typographic style specification reusable across editors and viewers.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TextStyleSpec {
    /// Font size in logical points/pixels.
    pub size: f32,
    /// CSS/OpenType numeric weight (`400.0` normal, `500.0` medium, `600.0` semibold, `700.0` bold).
    pub weight: f32,
    /// Semantic font family slot.
    pub family: FontSlot,
    /// Explicit line height in points; `0.0` resolves to `size * default_line_ratio`.
    pub line_height: f32,
    /// Additional letter spacing in points (`0.0` for natural tracking).
    pub tracking: f32,
    /// Whether italic styling is requested.
    pub italic: bool,
}

impl TextStyleSpec {
    /// Creates a regular sans/system text style at `size` and `weight`.
    #[must_use]
    pub const fn new(size: f32, weight: f32) -> Self {
        Self {
            size,
            weight,
            family: FontSlot::System,
            line_height: 0.0,
            tracking: 0.0,
            italic: false,
        }
    }

    #[must_use]
    pub const fn family(self, family: FontSlot) -> Self {
        Self { family, ..self }
    }

    #[must_use]
    pub const fn mono(self) -> Self {
        Self {
            family: FontSlot::Mono,
            ..self
        }
    }

    #[must_use]
    pub const fn serif(self) -> Self {
        Self {
            family: FontSlot::Serif,
            ..self
        }
    }

    #[must_use]
    pub const fn italic(self) -> Self {
        Self {
            italic: true,
            ..self
        }
    }

    #[must_use]
    pub const fn line_height(self, line_height: f32) -> Self {
        Self {
            line_height,
            ..self
        }
    }

    #[must_use]
    pub const fn tracking(self, tracking: f32) -> Self {
        Self { tracking, ..self }
    }

    /// Resolved line height in points (defaults to `1.35 * size` when unset).
    #[must_use]
    pub fn resolved_line_height(self) -> f32 {
        if self.line_height > 0.0 {
            self.line_height
        } else {
            self.size * 1.35
        }
    }

    /// Returns a copy scaled proportionally by `factor` (clamped to `[0.5, 4.0]`).
    #[must_use]
    pub fn scaled(self, factor: f32) -> Self {
        let factor = if factor.is_finite() {
            factor.clamp(0.5, 4.0)
        } else {
            1.0
        };
        Self {
            size: self.size * factor,
            line_height: if self.line_height > 0.0 {
                self.line_height * factor
            } else {
                0.0
            },
            tracking: self.tracking * factor,
            ..self
        }
    }
}

/// Cohesive semantic typography scale for UI chrome, document prose, and code.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct TypographyScale {
    pub caption: TextStyleSpec,
    pub xs: TextStyleSpec,
    pub sm: TextStyleSpec,
    pub body: TextStyleSpec,
    pub label: TextStyleSpec,
    pub section: TextStyleSpec,
    pub title: TextStyleSpec,
    pub heading_1: TextStyleSpec,
    pub heading_2: TextStyleSpec,
    pub heading_3: TextStyleSpec,
    pub mono_body: TextStyleSpec,
    pub mono_caption: TextStyleSpec,
}

impl Default for TypographyScale {
    fn default() -> Self {
        Self::DEFAULT
    }
}

impl TypographyScale {
    /// Default 1.0x typography scale tuned for desktop reading and editing.
    pub const DEFAULT: Self = Self {
        caption: TextStyleSpec::new(11.0, 400.0).line_height(15.0),
        xs: TextStyleSpec::new(11.5, 400.0).line_height(16.0),
        sm: TextStyleSpec::new(12.0, 400.0).line_height(17.0),
        body: TextStyleSpec::new(12.5, 400.0).line_height(18.5),
        label: TextStyleSpec::new(12.0, 500.0).line_height(16.0),
        section: TextStyleSpec::new(11.5, 600.0).line_height(16.0),
        title: TextStyleSpec::new(14.0, 600.0).line_height(20.0),
        heading_1: TextStyleSpec::new(22.0, 700.0).line_height(28.0),
        heading_2: TextStyleSpec::new(18.0, 600.0).line_height(24.0),
        heading_3: TextStyleSpec::new(15.0, 600.0).line_height(21.0),
        mono_body: TextStyleSpec::new(12.5, 400.0).mono().line_height(18.5),
        mono_caption: TextStyleSpec::new(11.5, 500.0).mono().line_height(16.0),
    };

    /// Returns the entire scale multiplied by `factor`.
    #[must_use]
    pub fn scaled(self, factor: f32) -> Self {
        Self {
            caption: self.caption.scaled(factor),
            xs: self.xs.scaled(factor),
            sm: self.sm.scaled(factor),
            body: self.body.scaled(factor),
            label: self.label.scaled(factor),
            section: self.section.scaled(factor),
            title: self.title.scaled(factor),
            heading_1: self.heading_1.scaled(factor),
            heading_2: self.heading_2.scaled(factor),
            heading_3: self.heading_3.scaled(factor),
            mono_body: self.mono_body.scaled(factor),
            mono_caption: self.mono_caption.scaled(factor),
        }
    }
}

/// Parses a CSS-style comma-separated font-family list such as
/// `"SF Pro Text", "Hiragino Sans", sans-serif` into ordered, trimmed,
/// unquoted, case-insensitively deduplicated family names.
///
/// Empty segments and control-only segments are dropped.
#[must_use]
pub fn parse_font_family_list(raw: &str) -> Vec<String> {
    let mut out = Vec::new();
    let mut seen_lower = Vec::new();
    let mut cur = String::new();
    let mut quote: Option<char> = None;

    let mut flush = |buf: &mut String| {
        let trimmed = buf.trim().trim_matches(|c| c == '"' || c == '\'').trim();
        if !trimmed.is_empty() && !trimmed.chars().all(char::is_control) {
            let lower = if trimmed.is_ascii() {
                trimmed.to_ascii_lowercase()
            } else {
                trimmed.to_lowercase()
            };
            if !seen_lower.iter().any(|existing| existing == &lower) {
                seen_lower.push(lower);
                out.push(trimmed.to_owned());
            }
        }
        buf.clear();
    };

    for ch in raw.chars() {
        match quote {
            Some(q) if ch == q => quote = None,
            Some(_) => cur.push(ch),
            None if ch == '"' || ch == '\'' => quote = Some(ch),
            None if ch == ',' => flush(&mut cur),
            None => cur.push(ch),
        }
    }
    flush(&mut cur);
    out
}

/// Text reading direction (HTML `dir` / UAX #9).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum TextDirection {
    #[default]
    Ltr,
    Rtl,
    Auto,
}

impl TextDirection {
    /// Resolves `text`'s direction from its first strong character outside bidi
    /// isolates (UAX #9 P2/P3), or `None` if `text` has no strong characters.
    #[must_use]
    pub fn of(text: &str) -> Option<Self> {
        first_strong_direction(text)
    }

    #[must_use]
    pub const fn is_rtl(self) -> bool {
        matches!(self, Self::Rtl)
    }
}

/// Detects the first strong LTR or RTL character outside UAX #9 isolate spans
/// (`LRI`/`RLI`/`FSI`..`PDI`) in the first paragraph of `text`.
#[must_use]
pub fn first_strong_direction(text: &str) -> Option<TextDirection> {
    let mut isolates = 0u32;
    for c in text.chars() {
        match c {
            // LRI, RLI, FSI
            '\u{2066}' | '\u{2067}' | '\u{2068}' => isolates += 1,
            // PDI
            '\u{2069}' => isolates = isolates.saturating_sub(1),
            // Paragraph separators
            '\n' | '\r' | '\u{0085}' | '\u{2029}' if isolates == 0 => return None,
            _ if isolates > 0 => {}
            _ if is_strong_rtl(c) => return Some(TextDirection::Rtl),
            _ if is_strong_ltr(c) => return Some(TextDirection::Ltr),
            _ => {}
        }
    }
    None
}

fn is_strong_rtl(c: char) -> bool {
    matches!(
        c,
        '\u{0590}'..='\u{08FF}'
            | '\u{FB1D}'..='\u{FDFF}'
            | '\u{FE70}'..='\u{FEFF}'
            | '\u{10800}'..='\u{10FFF}'
            | '\u{1E800}'..='\u{1EFFF}'
    )
}

fn is_strong_ltr(c: char) -> bool {
    c.is_ascii_alphabetic() || (c.is_alphabetic() && !is_strong_rtl(c))
}

#[inline]
const fn is_ascii_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t'..=b'\r')
}

/// Collapsible Unicode whitespace, excluding NBSP (`U+00A0`), figure space
/// (`U+2007`), and narrow NBSP (`U+202F`).
#[inline]
fn is_collapsible_ws(c: char) -> bool {
    c.is_whitespace() && !matches!(c, '\u{00A0}' | '\u{2007}' | '\u{202F}')
}

/// Returns `true` when `c` can act as a grapheme base for a combining mark.
#[inline]
fn is_space_base(c: char) -> bool {
    !c.is_control() && !matches!(c, '\u{2028}' | '\u{2029}')
}

/// Common Unicode combining mark blocks (`Mn`/`Mc`/`Me`) without ICU tables.
#[inline]
fn is_combining_mark(c: char) -> bool {
    matches!(
        c,
        '\u{0300}'..='\u{036F}'
            | '\u{1AB0}'..='\u{1AFF}'
            | '\u{1DC0}'..='\u{1DFF}'
            | '\u{20D0}'..='\u{20FF}'
            | '\u{FE20}'..='\u{FE2F}'
    )
}

/// Returns `true` when `s` is already in canonical single-line form as produced
/// by [`collapse_whitespace`], allowing callers to borrow without allocating.
#[must_use]
pub fn is_whitespace_collapsed(s: &str) -> bool {
    if s.is_empty() {
        return true;
    }
    if s.is_ascii() {
        let bytes = s.as_bytes();
        if is_ascii_ws(bytes[0]) || is_ascii_ws(bytes[bytes.len() - 1]) {
            return false;
        }
        let mut prev_space = false;
        for &b in bytes {
            if b == b' ' {
                if prev_space {
                    return false;
                }
                prev_space = true;
            } else if is_ascii_ws(b) {
                return false;
            } else {
                prev_space = false;
            }
        }
        return true;
    }

    let mut chars = s.chars();
    let Some(first) = chars.next() else {
        return true;
    };
    let mut prev_space = false;
    if is_collapsible_ws(first) {
        if first != ' ' {
            return false;
        }
        match chars.next() {
            Some(second) if !is_collapsible_ws(second) && is_combining_mark(second) => {}
            _ => return false,
        }
    }
    for c in chars {
        if is_collapsible_ws(c) {
            if c != ' ' || prev_space {
                return false;
            }
            prev_space = true;
        } else {
            prev_space = false;
        }
    }
    !prev_space
}

fn collapse_alloc(s: &str) -> String {
    let mut out = String::with_capacity(s.len());
    let mut pending_ws: Option<bool> = None;
    let mut chunk_start: Option<usize> = None;

    for (idx, c) in s.char_indices() {
        if is_collapsible_ws(c) {
            if let Some(start) = chunk_start.take() {
                out.push_str(&s[start..idx]);
            }
            pending_ws = Some(is_space_base(c));
        } else {
            if let Some(last_is_base) = pending_ws.take()
                && (!out.is_empty() || (last_is_base && is_combining_mark(c)))
            {
                out.push(' ');
            }
            if chunk_start.is_none() {
                chunk_start = Some(idx);
            }
        }
    }
    if let Some(start) = chunk_start {
        out.push_str(&s[start..]);
    }
    out
}

/// Collapses runs of collapsible Unicode whitespace to single ASCII spaces and
/// trims leading/trailing runs, returning [`Cow::Borrowed`] with zero allocation
/// when `s` is already normalized.
///
/// Preserves non-breaking spaces (`U+00A0`, `U+2007`, `U+202F`), zero-width
/// joiners, and a leading space base before a combining mark.
#[must_use]
pub fn collapse_whitespace(s: &str) -> Cow<'_, str> {
    if is_whitespace_collapsed(s) {
        Cow::Borrowed(s)
    } else {
        Cow::Owned(collapse_alloc(s))
    }
}

/// Owned counterpart to [`collapse_whitespace`], moving `s` without allocating
/// when it is already normalized.
#[must_use]
pub fn collapse_whitespace_owned(s: String) -> String {
    if is_whitespace_collapsed(&s) {
        s
    } else {
        collapse_alloc(&s)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_css_font_family_lists_with_quotes_and_dedup() {
        assert_eq!(
            parse_font_family_list(r#" "SF Pro Text", 'Hiragino Sans', sf pro text, Menlo "#),
            vec!["SF Pro Text", "Hiragino Sans", "Menlo"]
        );
        assert!(parse_font_family_list(" , \t , \"\" ").is_empty());
        assert_eq!(
            parse_font_family_list("Inter, \"Noto Sans JP\", sans-serif"),
            vec!["Inter", "Noto Sans JP", "sans-serif"]
        );
    }

    #[test]
    fn typography_scale_scales_cleanly_and_resolves_line_heights() {
        let base = TypographyScale::DEFAULT;
        assert_eq!(base.body.resolved_line_height(), 18.5);
        assert_eq!(TextStyleSpec::new(10.0, 400.0).resolved_line_height(), 13.5);
        let large = base.scaled(1.12);
        assert!((large.body.size - 14.0).abs() < 1e-4);
        assert!((large.body.resolved_line_height() - 18.5 * 1.12).abs() < 1e-4);
    }

    #[test]
    fn whitespace_collapsing_borrows_when_canonical_and_preserves_nbsp() {
        let already = collapse_whitespace("Hello world");
        assert!(matches!(already, Cow::Borrowed("Hello world")));

        let normalized = collapse_whitespace("  Hello\t\n\u{3000}world  ");
        assert_eq!(normalized.as_ref(), "Hello world");

        let nbsp = collapse_whitespace("100\u{00A0}km\nper\thour");
        assert_eq!(nbsp.as_ref(), "100\u{00A0}km per hour");

        let combining = collapse_whitespace(" \u{0301}a");
        assert_eq!(combining.as_ref(), " \u{0301}a");
        assert!(is_whitespace_collapsed(" \u{0301}a"));
    }

    #[test]
    fn first_strong_direction_handles_ltr_rtl_cjk_and_isolates() {
        assert_eq!(TextDirection::of("Hello"), Some(TextDirection::Ltr));
        assert_eq!(TextDirection::of("日本語"), Some(TextDirection::Ltr));
        assert_eq!(TextDirection::of("مرحبا"), Some(TextDirection::Rtl));
        assert_eq!(TextDirection::of("שלום"), Some(TextDirection::Rtl));
        assert_eq!(TextDirection::of("12345"), None);
        // Isolate containing LTR text is skipped before an RTL strong char.
        assert_eq!(
            TextDirection::of("\u{2066}abc\u{2069} مرحبا"),
            Some(TextDirection::Rtl)
        );
    }
}
