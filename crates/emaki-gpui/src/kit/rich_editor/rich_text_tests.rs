use super::*;
use emaki_core::palette::Palette;

fn span(from: usize, to: usize) -> RichSpan {
    RichSpan {
        from,
        to,
        inclusive: false,
        bold: Some(true),
        italic: None,
        underline: Some(true),
        strike: None,
        font_size: None,
        color: None,
        highlight: None,
    }
}
#[test]
fn spans_style_utf8_and_tab_boundaries_and_override() {
    let text = ExpandedTabs::new("猫\tX");
    let mut off = span(3, 4);
    off.bold = Some(false);
    off.underline = Some(false);
    let spans = [span(0, 4), off];
    let runs = colored_runs(
        &text,
        &[],
        &Palette::fallback(),
        &gpui::TextStyle::default(),
        0,
        None,
        (&[], &spans),
    );
    assert_eq!(
        runs.iter().map(|run| run.len).collect::<Vec<_>>(),
        vec![3, 3, 1]
    );
    assert_eq!(runs[0].font.weight, gpui::FontWeight::BOLD);
    assert!(runs[0].underline.is_some());
    assert_eq!(runs[1].font.weight, gpui::FontWeight::NORMAL);
    assert!(runs[1].underline.is_none());
}
#[test]
fn alignment_and_media_clipping() {
    assert_eq!(alignment_offset(BlockAlign::Center, 100.0, 40.0), 30.0);
    assert_eq!(alignment_offset(BlockAlign::Right, 100.0, 40.0), 60.0);
    assert_eq!(alignment_offset(BlockAlign::Right, 10.0, 40.0), 0.0);
    let viewport = IRect {
        x: 0,
        y: 0,
        w: 100,
        h: 50,
    };
    assert_eq!(
        clipped_media(
            IRect {
                x: 10,
                y: 40,
                w: 30,
                h: 20
            },
            viewport
        ),
        Some(IRect {
            x: 10,
            y: 40,
            w: 30,
            h: 10
        })
    );
    assert_eq!(
        clipped_media(
            IRect {
                x: 10,
                y: 50,
                w: 30,
                h: 20
            },
            viewport
        ),
        None
    );
}
