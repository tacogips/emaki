//! Effective font sizes used only while shaping rich spans.

pub(super) fn effective_font_size(span: Option<f32>, base: f32) -> f32 {
    span.map_or(base, |size| size.clamp(1.0, 400.0))
}

#[cfg(test)]
mod tests {
    use super::super::commands::RichCommands;
    use super::effective_font_size;
    use emaki_core::rich::{RichSpan, RichStore};

    #[test]
    fn effective_sizes_clamp_explicit_values_and_preserve_base() {
        assert_eq!(effective_font_size(Some(0.0), 16.0), 1.0);
        assert_eq!(effective_font_size(Some(800.0), 16.0), 400.0);
        assert_eq!(effective_font_size(Some(14.5), 16.0), 14.5);
        assert_eq!(effective_font_size(None, 16.0), 16.0);
    }

    #[test]
    fn persisted_sizes_are_resolved_without_rewriting_data() {
        let mut store = RichStore::new();
        store.add_span(
            RichSpan {
                from: 0,
                to: 1,
                inclusive: false,
                bold: None,
                italic: None,
                underline: None,
                strike: None,
                font_size: Some(24.0),
                color: None,
                highlight: None,
            },
            1,
        );
        let live = RichCommands::new("A", store);
        let saved = live.to_json();
        assert!(saved.contains("\"fontSize\":24"));
        let mut loaded = RichCommands::new("", RichStore::new());
        loaded.load_json(&saved).unwrap();
        assert_eq!(
            effective_font_size(live.store.spans()[0].font_size, 16.0),
            24.0
        );
        assert_eq!(
            effective_font_size(loaded.store.spans()[0].font_size, 16.0),
            24.0
        );

        for (raw, effective) in [(0, 1.0), (800, 400.0)] {
            let json = saved.replace("\"fontSize\":24", &format!("\"fontSize\":{raw}"));
            loaded.load_json(&json).unwrap();
            assert_eq!(
                effective_font_size(loaded.store.spans()[0].font_size, 16.0),
                effective
            );
            let round_trip = loaded.to_json();
            let parsed = emaki_core::rich::from_json(&round_trip).unwrap();
            assert_eq!(parsed.store.spans()[0].font_size, Some(raw as f32));
        }
    }
}
