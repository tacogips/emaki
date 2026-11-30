use super::*;
use crate::lasso::{HitBox, TargetKind};
fn variants() -> Vec<FrontendCommand> {
    use FrontendCommand as C;
    vec![
        C::InsertText(" \\s\n😀\u{fffc}".into()),
        C::DeleteBackward,
        C::DeleteForward,
        C::SetSelection { anchor: 2, head: 3 },
        C::Undo,
        C::Redo,
        C::ScrollTo(-4),
        C::InsertElement {
            anchor: 0,
            media: MediaKindWire::Image {
                src: "".into(),
                alt: "a".into(),
            },
        },
        C::InsertElement {
            anchor: 0,
            media: MediaKindWire::Video {
                src: "s".into(),
                poster: Some("".into()),
                duration_ms: 42,
                playing: true,
                position_ms: 2,
            },
        },
        C::InsertElement {
            anchor: 1,
            media: MediaKindWire::Custom {
                kind: "x".into(),
                payload: "y".into(),
            },
        },
        C::SeekVideo { id: 0, t_ms: 12 },
        C::CanvasAddRect {
            x0: 1,
            y0: 2,
            x1: 3,
            y1: 4,
        },
        C::CanvasDelete(0),
        C::CanvasUndo,
        C::CanvasRedo,
        C::ComposerInsert("".into()),
        C::Submit,
        C::StartStream,
        C::AppendStream {
            id: 0,
            chunk: "hi".into(),
        },
        C::FinishStream(0),
        C::NavigateHistory(2),
        C::LassoSelect {
            poly: vec![
                SurfacePt { x: 0, y: 0 },
                SurfacePt { x: 10, y: 0 },
                SurfacePt { x: 10, y: 10 },
            ],
            targets: vec![
                LassoTarget {
                    hit_box: HitBox {
                        x0: 1,
                        y0: 1,
                        x1: 2,
                        y1: 2,
                    },
                    kind: TargetKind::TextSpan {
                        block_id: 0,
                        from: 0,
                        to: 1,
                    },
                },
                LassoTarget {
                    hit_box: HitBox {
                        x0: 1,
                        y0: 1,
                        x1: 2,
                        y1: 2,
                    },
                    kind: TargetKind::MediaElement { id: 1 },
                },
            ],
        },
    ]
}
#[test]
fn every_variant_roundtrips() {
    for c in variants() {
        assert_eq!(decode(&encode(&c)), Some(c));
    }
}
#[test]
fn fixed_seed_roundtrips_and_execution() {
    let choices = variants();
    let mut seed = 0x1234_5678_u64;
    let mut cmds = Vec::new();
    for _ in 0..500 {
        seed ^= seed << 13;
        seed ^= seed >> 7;
        seed ^= seed << 17;
        let mut c = choices[(seed as usize) % choices.len()].clone();
        if let FrontendCommand::InsertText(ref mut s) = c {
            *s = ["", " ", "\n", "\\", "😀", "\u{fffc}"][(seed as usize >> 8) % 6]
                .repeat((seed as usize >> 16) % 4);
        }
        assert_eq!(decode(&encode(&c)), Some(c.clone()));
        cmds.push(c);
    }
    let mut a = BackendEngine::new("hello");
    let mut b = BackendEngine::new("hello");
    assert_eq!(Some(run_direct(&mut a, &cmds)), run_via_wire(&mut b, &cmds));
    assert_eq!(a.snapshot(), b.snapshot());
}
#[test]
fn malformed_rejected() {
    for s in [
        "Bogus 1",
        "InsertText",
        "SetSelection a b",
        "InsertText \\q",
        "InsertText a b",
        "LassoSelect 18446744073709551615",
        "InsertText a\nb",
    ] {
        assert_eq!(decode(s), None);
    }
}
#[test]
fn stream_scenario() {
    let mut e = BackendEngine::new("");
    run_direct(
        &mut e,
        &[
            FrontendCommand::StartStream,
            FrontendCommand::AppendStream {
                id: 0,
                chunk: "hi".into(),
            },
            FrontendCommand::Submit,
        ],
    );
    assert_eq!(e.snapshot().stream_entries, vec![(0, "hi".into(), true)]);
}

#[test]
fn unicode_whitespace_and_rich_undo() {
    let cmd = FrontendCommand::InsertText("\u{a0}\u{2003}".into());
    assert_eq!(decode(&encode(&cmd)), Some(cmd));
    let mut engine = BackendEngine::new("");
    engine.dispatch(FrontendCommand::InsertElement {
        anchor: 0,
        media: MediaKindWire::Video {
            src: "x".into(),
            poster: None,
            duration_ms: 100,
            playing: false,
            position_ms: 0,
        },
    });
    engine.dispatch(FrontendCommand::Undo);
    assert_eq!(
        engine.dispatch(FrontendCommand::SeekVideo { id: 1, t_ms: 5 }),
        StatePatch::None
    );
    engine.dispatch(FrontendCommand::Redo);
    assert_ne!(
        engine.dispatch(FrontendCommand::SeekVideo { id: 1, t_ms: 5 }),
        StatePatch::None
    );
    engine.dispatch(FrontendCommand::DeleteBackward);
    assert_eq!(
        engine.dispatch(FrontendCommand::SeekVideo { id: 1, t_ms: 5 }),
        StatePatch::None
    );
}

#[test]
fn identical_replacement_then_undo_keeps_element() {
    use FrontendCommand as C;
    let commands = vec![
        C::InsertElement {
            anchor: 0,
            media: MediaKindWire::Video {
                src: "x".into(),
                poster: None,
                duration_ms: 100,
                playing: false,
                position_ms: 0,
            },
        },
        C::SetSelection { anchor: 3, head: 4 },
        C::InsertText("h".into()),
        C::Undo,
    ];
    let mut direct = BackendEngine::new("hello");
    let mut wire = BackendEngine::new("hello");
    assert_eq!(
        Some(run_direct(&mut direct, &commands)),
        run_via_wire(&mut wire, &commands)
    );
    assert!(direct.snapshot().text.starts_with('\u{fffc}'));
    assert_eq!(direct.rich.elements().len(), 1);
    assert_eq!(direct.rich.elements()[0].pos, 0);
    let seek = C::SeekVideo { id: 1, t_ms: 5 };
    assert_ne!(direct.dispatch(seek.clone()), StatePatch::None);
    assert_ne!(
        wire.dispatch(decode(&encode(&seek)).expect("seek round trip")),
        StatePatch::None
    );
    assert_eq!(
        Some(run_direct(&mut direct, &[C::Undo])),
        run_via_wire(&mut wire, &[C::Undo])
    );
    assert_eq!(direct.snapshot().text, "hello");
    assert!(direct.rich.elements().is_empty());
    assert_eq!(direct.snapshot(), wire.snapshot());
}
