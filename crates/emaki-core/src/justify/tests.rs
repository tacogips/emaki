use super::*;

fn mono_measure(text: &str) -> f64 {
    text.chars().count() as f64 * 10.0
}

#[test]
fn empty_paragraph_solves_to_empty_layout() {
    let p = Paragraph::new(10.0);
    let layout = solve(&p, &[200.0], &Options::default()).expect("valid empty");
    assert!(layout.lines.is_empty());
}

#[test]
fn rejects_invalid_inputs() {
    let p = Paragraph::from_text("hello world", mono_measure);
    assert_eq!(solve(&p, &[], &Options::default()), Err(Invalid::Measure));
    assert_eq!(
        solve(&p, &[0.0], &Options::default()),
        Err(Invalid::Measure)
    );
    assert_eq!(
        solve(&p, &[f64::NAN], &Options::default()),
        Err(Invalid::Measure)
    );
    let bad_lines = Options {
        lines: Some(LineCount::Exactly(0)),
        ..Options::default()
    };
    assert_eq!(solve(&p, &[100.0], &bad_lines), Err(Invalid::LineCount));
    let bad_policy = Options {
        shrink: 1.5,
        ..Options::default()
    };
    assert_eq!(solve(&p, &[100.0], &bad_policy), Err(Invalid::Policy));
    let bad_space = Paragraph::from_text("hello", |_| 0.0);
    assert_eq!(
        solve(&bad_space, &[100.0], &Options::default()),
        Err(Invalid::Space)
    );
}

#[test]
fn balances_paragraph_without_rivers_and_keeps_last_line_natural() {
    let text = "In olden times when wishing still helped one there lived a king whose daughters were all beautiful but the youngest was so beautiful that the sun itself was astonished.";
    let p = Paragraph::from_text(text, mono_measure);
    let opts = Options::word_spacing_only();
    let layout = solve(&p, &[320.0], &opts).expect("solved");
    assert!(layout.lines.len() >= 4);
    assert_eq!(layout.lines.first().unwrap().start, 0);
    assert_eq!(layout.lines.last().unwrap().end, p.len());
    for pair in layout.lines.windows(2) {
        assert_eq!(pair[0].end, pair[1].start);
    }
    let last = layout.lines.last().unwrap();
    assert!(last.last);
    assert_eq!(last.word_spacing, 0.0);
    for line in &layout.lines[..layout.lines.len() - 1] {
        assert!(!line.last);
        assert!(line.word_spacing >= -p.space() * opts.shrink - 1e-6);
    }
}

#[test]
fn hanging_punctuation_extends_effective_measure() {
    let p = Paragraph::from_text("alpha beta. gamma delta", mono_measure);
    assert!(p.end_hangs[1] > 0.0);
    let with_hang = solve(&p, &[105.0], &Options::word_spacing_only()).expect("with hang");
    let no_hang = solve(
        &p,
        &[105.0],
        &Options {
            hanging: 0.0,
            ..Options::word_spacing_only()
        },
    )
    .expect("no hang");
    // "alpha beta." is 110px natural, hanging '.' (10px * 0.5 = 5px) allows it to fit 105px.
    assert!(with_hang.lines[0].hanging > 0.0);
    assert_eq!(no_hang.lines[0].hanging, 0.0);
}

#[test]
fn pretty_breaks_avoids_lonely_short_orphan_without_changing_line_count() {
    // Words: 60 + 10 + 60 + 10 + 60 + 10 + 20 = 230px total.
    // At width 210px: greedy puts first 3 words (200px) on line 1, and "go" (20px) alone on line 2.
    let text = "aaaaaa bbbbbb cccccc go";
    let p = Paragraph::from_text(text, mono_measure);
    let breaks = pretty_breaks(&p, 210.0, &PrettyOptions::default());
    assert_eq!(breaks.len(), 2, "must preserve greedy line count");
    let last = breaks.last().unwrap();
    assert!(last.1 - last.0 >= 2, "orphan word must not sit alone");
    assert_eq!(breaks, vec![(0, 1), (1, 4)]);
}

#[test]
fn pretty_breaks_leaves_balanced_paragraph_untouched() {
    let text = "hello world today";
    let p = Paragraph::from_text(text, mono_measure);
    let breaks = pretty_breaks(&p, 120.0, &PrettyOptions::default());
    assert_eq!(breaks, vec![(0, 2), (2, 3)]);
}
