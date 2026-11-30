//! Rich inline styles mapped to the shared text element's decorations.
use emaki_core::{
    decor::{FontStyle, FontWeight, Mark, MarkStyle, UnderlineStyle},
    palette::Rgba,
    rich::RichStore,
};

pub(super) fn rich_marks(store: &RichStore, foreground: Rgba) -> Vec<Mark> {
    store
        .spans()
        .iter()
        .map(|span| {
            let color = span.color.unwrap_or(foreground);
            Mark::new(
                span.from,
                span.to,
                MarkStyle {
                    color: span.color,
                    background: span.highlight,
                    font_weight: span.bold.map(|bold| {
                        if bold {
                            FontWeight::Bold
                        } else {
                            FontWeight::Normal
                        }
                    }),
                    font_style: span.italic.map(|italic| {
                        if italic {
                            FontStyle::Italic
                        } else {
                            FontStyle::Normal
                        }
                    }),
                    underline: span
                        .underline
                        .filter(|enabled| *enabled)
                        .map(|_| UnderlineStyle {
                            color,
                            thickness: 1,
                        }),
                    strike: span.strike.filter(|enabled| *enabled).map(|_| color),
                    ..Default::default()
                },
            )
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;
    use emaki_core::rich::RichSpan;

    #[test]
    fn rich_spans_map_styles_and_utf8_offsets() {
        let color = Rgba::from_u8(120, 30, 40, 255);
        let highlight = Rgba::from_u8(20, 30, 40, 120);
        let mut store = RichStore::new();
        store.add_span(
            RichSpan {
                from: 3,
                to: 7,
                inclusive: false,
                bold: Some(true),
                italic: Some(true),
                underline: Some(true),
                strike: Some(true),
                font_size: None,
                color: Some(color),
                highlight: Some(highlight),
            },
            7,
        );
        let marks = rich_marks(&store, Rgba::from_u8(1, 2, 3, 255));
        assert_eq!(marks.len(), 1);
        assert_eq!((marks[0].from, marks[0].to), (3, 7));
        assert_eq!(marks[0].style.color, Some(color));
        assert_eq!(marks[0].style.background, Some(highlight));
        assert_eq!(marks[0].style.font_weight, Some(FontWeight::Bold));
        assert_eq!(marks[0].style.font_style, Some(FontStyle::Italic));
        assert_eq!(marks[0].style.underline.map(|u| u.color), Some(color));
        assert_eq!(marks[0].style.strike, Some(color));
    }

    #[test]
    fn false_font_styles_and_default_underline_color() {
        let default = Rgba::from_u8(1, 2, 3, 255);
        let mut store = RichStore::new();
        store.add_span(
            RichSpan {
                from: 0,
                to: 1,
                inclusive: false,
                bold: Some(false),
                italic: Some(false),
                underline: Some(true),
                strike: Some(false),
                font_size: None,
                color: None,
                highlight: None,
            },
            1,
        );
        let marks = rich_marks(&store, default);
        assert_eq!(marks[0].style.font_weight, Some(FontWeight::Normal));
        assert_eq!(marks[0].style.font_style, Some(FontStyle::Normal));
        assert_eq!(marks[0].style.underline.map(|u| u.color), Some(default));
        assert_eq!(marks[0].style.strike, None);
    }
}
