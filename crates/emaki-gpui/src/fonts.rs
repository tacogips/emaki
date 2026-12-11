//! Font family discovery, case-insensitive alias lookup, and CSS fallback-list
//! resolution for GPUI.
//!
//! Informed by Anomaly's `rune-text/src/fonts/{aliases,families}.rs`.

use std::collections::HashMap;
use std::sync::OnceLock;

use emaki_core::typography::{FontSlot, TextStyleSpec, parse_font_family_list};
use gpui::{Font, FontStyle, FontWeight, SharedString, Window};

static SYSTEM_CATALOG: OnceLock<FontCatalog> = OnceLock::new();

/// Case-insensitive index of installed font families for fast fallback resolution.
#[derive(Debug, Clone, Default)]
pub struct FontCatalog {
    by_lower: HashMap<String, SharedString>,
}

impl FontCatalog {
    /// Builds a catalog from an iterator of installed family names.
    #[must_use]
    pub fn from_names<I, S>(names: I) -> Self
    where
        I: IntoIterator<Item = S>,
        S: Into<String>,
    {
        let mut by_lower = HashMap::new();
        for name in names {
            let owned: String = name.into();
            let trimmed = owned.trim();
            if trimmed.is_empty() {
                continue;
            }
            let key = to_lowercase_fast(trimmed);
            by_lower
                .entry(key)
                .or_insert_with(|| SharedString::from(trimmed.to_owned()));
        }
        Self { by_lower }
    }

    /// Returns the process-wide catalog populated once from GPUI's platform text system.
    #[must_use]
    pub fn system(window: &Window) -> &'static Self {
        SYSTEM_CATALOG.get_or_init(|| Self::from_names(window.text_system().all_font_names()))
    }

    /// Looks up an exact installed family name case-insensitively.
    #[must_use]
    pub fn lookup(&self, name: &str) -> Option<SharedString> {
        let trimmed = name.trim();
        if trimmed.is_empty() {
            return None;
        }
        let key = to_lowercase_fast(trimmed);
        self.by_lower.get(&key).cloned()
    }

    /// Resolves a CSS comma-separated font-family list (e.g.
    /// `"Iosevka", "JetBrains Mono", Menlo, monospace`) to the first installed
    /// canonical family name, or `None` when the platform system font should be used.
    #[must_use]
    pub fn resolve_list(&self, css_list: &str) -> Option<SharedString> {
        for candidate in parse_font_family_list(css_list) {
            if let Some(resolved) = self.resolve_single(&candidate) {
                return resolved;
            }
        }
        None
    }

    /// Resolves a single family token.
    /// Returns `Some(None)` when the token explicitly selects the platform system font,
    /// `Some(Some(name))` when it matched an installed family, and `None` to keep searching.
    fn resolve_single(&self, candidate: &str) -> Option<Option<SharedString>> {
        let lower = to_lowercase_fast(candidate);
        match lower.as_str() {
            "system-ui" | "-apple-system" | "blinkmacsystemfont" | ".applesystemuifont" => {
                return Some(None);
            }
            "sans-serif" | "ui-sans-serif" => {
                return self
                    .first_installed(&["Helvetica Neue", "Inter", "Arial", "Segoe UI"])
                    .map(Some);
            }
            "serif" | "ui-serif" => {
                return self
                    .first_installed(&["Georgia", "New York", "Times New Roman", "Palatino"])
                    .map(Some);
            }
            "monospace" | "ui-monospace" | "sf mono" => {
                return self
                    .first_installed(&[
                        "SF Mono",
                        "Menlo",
                        "JetBrains Mono",
                        "Monaco",
                        "Cascadia Mono",
                        "Consolas",
                        "Courier New",
                    ])
                    .map(Some);
            }
            _ => {}
        }
        if let Some(found) = self.by_lower.get(&lower) {
            return Some(Some(found.clone()));
        }
        // Common macOS SF Pro aliases map to the platform system UI font when not installed as a separate face.
        if matches!(
            lower.as_str(),
            "sf pro" | "sf pro text" | "sf pro display" | "san francisco"
        ) {
            return Some(None);
        }
        None
    }

    fn first_installed(&self, candidates: &[&str]) -> Option<SharedString> {
        candidates.iter().find_map(|name| self.lookup(name))
    }
}

fn to_lowercase_fast(s: &str) -> String {
    if s.is_ascii() {
        s.to_ascii_lowercase()
    } else {
        s.to_lowercase()
    }
}

/// Maps a numeric CSS/OpenType weight (`100.0..=900.0`) to [`gpui::FontWeight`].
#[must_use]
pub fn to_gpui_font_weight(weight: f32) -> FontWeight {
    FontWeight(weight.clamp(100.0, 900.0))
}

/// Converts a pure [`TextStyleSpec`] into a GPUI [`Font`] using optional
/// `catalog` and slot family defaults (`sans_fallback`, `serif_fallback`, `mono_fallback`).
#[must_use]
pub fn to_gpui_font(
    spec: TextStyleSpec,
    catalog: Option<&FontCatalog>,
    sans_fallback: Option<&str>,
    serif_fallback: Option<&str>,
    mono_fallback: Option<&str>,
) -> Font {
    let family_name: Option<SharedString> = match spec.family {
        FontSlot::System => None,
        FontSlot::Sans => resolve_slot(catalog, sans_fallback.unwrap_or("sans-serif")),
        FontSlot::Serif => resolve_slot(catalog, serif_fallback.unwrap_or("serif")),
        FontSlot::Mono => resolve_slot(catalog, mono_fallback.unwrap_or("monospace")),
        FontSlot::Named(list) => resolve_slot(catalog, list),
    };
    let mut font = Font {
        weight: to_gpui_font_weight(spec.weight),
        style: if spec.italic {
            FontStyle::Italic
        } else {
            FontStyle::Normal
        },
        ..Font::default()
    };
    if let Some(name) = family_name {
        font.family = name;
    }
    font
}

fn resolve_slot(catalog: Option<&FontCatalog>, list: &str) -> Option<SharedString> {
    if let Some(catalog) = catalog {
        catalog.resolve_list(list)
    } else {
        parse_font_family_list(list)
            .into_iter()
            .next()
            .map(SharedString::from)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn resolves_fallback_list_case_insensitively() {
        let catalog = FontCatalog::from_names(["Helvetica Neue", "Menlo", "Hiragino Sans"]);
        assert_eq!(
            catalog.resolve_list("\"Missing Font\", 'hiragino sans', Menlo"),
            Some(SharedString::from("Hiragino Sans"))
        );
        assert_eq!(
            catalog.resolve_list("monospace"),
            Some(SharedString::from("Menlo"))
        );
        assert_eq!(catalog.resolve_list("system-ui, Menlo"), None);
        assert_eq!(catalog.resolve_list("NonExistentOnly"), None);
    }

    #[test]
    fn bridges_text_style_spec_to_gpui_font() {
        let catalog = FontCatalog::from_names(["Menlo", "Georgia"]);
        let spec = TextStyleSpec::new(13.0, 600.0).mono().italic();
        let font = to_gpui_font(spec, Some(&catalog), None, None, None);
        assert_eq!(font.family, SharedString::from("Menlo"));
        assert_eq!(font.weight, FontWeight(600.0));
        assert_eq!(font.style, FontStyle::Italic);
    }
}
