use super::*;
use crate::kit::carousel_strip::tiers::snap_target;
use emaki_core::strip::{CenterMode, Column, StripMode, StripState, WidthSpec};

fn trigger() -> PanTrigger {
    PanTrigger {
        button: PanButton::Right,
        modifiers: PanModifiers::default(),
    }
}
fn axis(cam_now: f32) -> PanAxis {
    PanAxis {
        cam_now,
        scale: 1.0,
        max: 1200.0,
    }
}
fn begin(p: &mut DragPan, pos: Pos) {
    assert_eq!(p.begin(trigger(), pos), PanOutcome::Claim);
}
fn release(
    p: &mut DragPan,
    pos: Pos,
    t: f32,
    a: PanAxis,
    mode: PanRelease,
    out: bool,
) -> PanOutcome {
    p.release(Some(PanButton::Right), pos, t, a, mode, out, true)
}
fn panning(cam: f32, x: f32) -> DragPan {
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        p.move_to((x, 0.0), 0.0, axis(cam)),
        PanOutcome::SetVisual(cam - x)
    );
    p
}

#[test]
fn natural_sign() {
    for (x, expected) in [(-100.0, 600.0), (100.0, 400.0)] {
        let mut p = DragPan::new(4.0);
        begin(&mut p, (0.0, 0.0));
        assert_eq!(
            p.move_to((x, 0.0), 0.0, axis(500.0)),
            PanOutcome::SetVisual(expected)
        );
    }
}

#[test]
fn threshold_and_release_only_displacement() {
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(p.move_to((3.9, 0.0), 0.0, axis(200.0)), PanOutcome::None);
    assert_eq!(
        release(
            &mut p,
            (3.9, 0.0),
            0.1,
            axis(200.0),
            PanRelease::Free,
            false
        ),
        PanOutcome::ReplayClick
    );
    assert_eq!(p.phase(), Phase::Idle);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        p.move_to((4.0, 0.0), 0.0, axis(200.0)),
        PanOutcome::SetVisual(196.0)
    );
    assert_eq!(p.phase(), Phase::Panning);
    for (x, expected) in [
        (3.9, PanOutcome::ReplayClick),
        (4.0, PanOutcome::Settle(196.0)),
        (6.0, PanOutcome::Settle(194.0)),
    ] {
        let mut p = DragPan::new(4.0);
        begin(&mut p, (0.0, 0.0));
        assert_eq!(
            release(&mut p, (x, 0.0), 0.0, axis(200.0), PanRelease::Free, false),
            expected
        );
    }
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        release(
            &mut p,
            (4.0, 0.0),
            0.0,
            axis(200.0),
            PanRelease::SnapToColumn,
            false
        ),
        PanOutcome::CommitSnap {
            projected_rest: 196.0
        }
    );
    begin(&mut p, (100.0, 100.0));
    assert_eq!(
        p.move_to((102.0, 100.0), 0.0, axis(200.0)),
        PanOutcome::None
    );
    assert_eq!(
        release(
            &mut p,
            (110.0, 100.0),
            0.1,
            axis(200.0),
            PanRelease::Free,
            false
        ),
        PanOutcome::Settle(190.0)
    );
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        release(
            &mut p,
            (100.0, 0.0),
            0.0,
            axis(200.0),
            PanRelease::Free,
            true
        ),
        PanOutcome::None
    );
    assert_eq!(p.phase(), Phase::Idle);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        p.release(
            Some(PanButton::Right),
            (0.0, 0.0),
            0.0,
            axis(0.0),
            PanRelease::Free,
            false,
            false
        ),
        PanOutcome::DropClick
    );
}

#[test]
fn trigger_matching() {
    let right = trigger();
    let alt_left = PanTrigger {
        button: PanButton::Left,
        modifiers: PanModifiers {
            alt: true,
            ..Default::default()
        },
    };
    let triggers = [right, alt_left];
    assert_eq!(
        match_trigger(&triggers, Some(PanButton::Right), PanModifiers::default()),
        Some(right)
    );
    assert_eq!(
        match_trigger(&triggers, Some(PanButton::Left), alt_left.modifiers),
        Some(alt_left)
    );
    assert_eq!(
        match_trigger(&triggers, Some(PanButton::Left), PanModifiers::default()),
        None
    );
    assert_eq!(
        match_trigger(
            &triggers,
            Some(PanButton::Right),
            PanModifiers {
                platform: true,
                ..Default::default()
            }
        ),
        None
    );
    assert_eq!(
        match_trigger(
            &triggers,
            Some(PanButton::Left),
            PanModifiers {
                alt: true,
                shift: true,
                ..Default::default()
            }
        ),
        None
    );
    assert_eq!(
        match_trigger(&[], Some(PanButton::Right), PanModifiers::default()),
        None
    );
    assert_eq!(
        match_trigger(&triggers, None, PanModifiers::default()),
        None
    );
    for button in [PanButton::Middle, PanButton::Left] {
        let configured = PanTrigger {
            button,
            modifiers: PanModifiers::default(),
        };
        assert_eq!(
            match_trigger(&[configured], Some(button), PanModifiers::default()),
            Some(configured)
        );
    }
}

#[test]
fn clamp_and_immediate_reverse() {
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        p.move_to((600.0, 0.0), 0.0, axis(500.0)),
        PanOutcome::SetVisual(0.0)
    );
    assert_eq!(
        p.move_to((601.0, 0.0), 0.01, axis(500.0)),
        PanOutcome::SetVisual(0.0)
    );
    assert_eq!(
        p.move_to((600.0, 0.0), 0.02, axis(500.0)),
        PanOutcome::SetVisual(1.0)
    );
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        p.move_to((-800.0, 0.0), 0.0, axis(500.0)),
        PanOutcome::SetVisual(1200.0)
    );
    assert_eq!(
        p.move_to((-799.0, 0.0), 0.01, axis(500.0)),
        PanOutcome::SetVisual(1199.0)
    );
}

#[test]
fn continuous_tracking() {
    let mut small = DragPan::new(4.0);
    let mut large = DragPan::new(4.0);
    begin(&mut small, (0.0, 0.0));
    begin(&mut large, (0.0, 0.0));
    let mut result = PanOutcome::None;
    for i in 1..=40 {
        result = small.move_to((-(i as f32) * 0.25, 0.0), i as f32 * 0.01, axis(123.0));
    }
    assert_eq!(result, large.move_to((-10.0, 0.0), 0.4, axis(123.0)));
    assert_eq!(result, PanOutcome::SetVisual(133.0));
}

#[test]
fn free_glide_settles_once_and_bounds() {
    let mut g = Glide {
        pos: 200.0,
        vel: 100.0,
        min: 0.0,
        max: 1200.0,
    };
    assert_eq!(g.projected_rest(), 225.0);
    let mut previous = g.pos;
    let mut settled = None;
    for _ in 0..1000 {
        if let Some(pos) = g.step(1.0 / 60.0) {
            assert!(settled.replace(pos).is_none());
        }
        assert!(g.pos >= previous);
        previous = g.pos;
    }
    assert!((settled.unwrap() - 225.0).abs() < 0.5);
    let mut g = Glide {
        pos: 1199.0,
        vel: 8000.0,
        min: 0.0,
        max: 1200.0,
    };
    assert_eq!(g.step(1.0 / 60.0), Some(1200.0));
    assert_eq!(g.step(1.0 / 60.0), None);
    let mut p = panning(200.0, -20.0);
    assert_eq!(
        release(
            &mut p,
            (-25.0, 0.0),
            1.0,
            axis(200.0),
            PanRelease::Free,
            false
        ),
        PanOutcome::Settle(225.0)
    );
}

#[test]
fn snap_uses_projected_rest() {
    let state = StripState {
        columns: (0..3)
            .map(|i| Column {
                panes: vec![i],
                active_pane: 0,
                width: WidthSpec::Fixed(600),
                maximized: false,
            })
            .collect(),
        focused_col: 0,
        camera_x: 0,
        gap: 0,
        min_col_w: 1,
        center_mode: CenterMode::Never,
        mode: StripMode::Normal,
    };
    let mut p = panning(0.0, -200.0);
    assert_eq!(
        p.move_to((-220.0, 0.0), 0.02, axis(0.0)),
        PanOutcome::SetVisual(220.0)
    );
    let outcome = release(
        &mut p,
        (-220.0, 0.0),
        0.025,
        axis(0.0),
        PanRelease::SnapToColumn,
        false,
    );
    let PanOutcome::CommitSnap { projected_rest } = outcome else {
        panic!("expected snap: {outcome:?}");
    };
    assert!((projected_rest - 470.0).abs() < 0.01);
    assert_ne!(
        snap_target(&state, 600, projected_rest),
        snap_target(&state, 600, 220.0)
    );
}

#[test]
fn overview_scale_and_glide() {
    let a = PanAxis {
        cam_now: 100.0,
        scale: 100.0 / 45.0,
        max: 500.0,
    };
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        p.move_to((-45.0, 0.0), 0.0, a),
        PanOutcome::SetVisual(200.0)
    );
    assert_eq!(
        p.move_to((-90.0, 0.0), 0.02, a),
        PanOutcome::SetVisual(300.0)
    );
    assert_eq!(
        release(&mut p, (-90.0, 0.0), 0.025, a, PanRelease::Free, false),
        PanOutcome::StartGlide
    );
    let mut result = PanOutcome::None;
    for _ in 0..1000 {
        result = p.step_glide(1.0 / 60.0);
        if matches!(result, PanOutcome::Settle(_)) {
            break;
        }
    }
    assert_eq!(result, PanOutcome::Settle(500.0));
}

#[test]
fn cancel_up_out_and_gliding() {
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(
        release(
            &mut p,
            (20.0, 0.0),
            0.0,
            axis(200.0),
            PanRelease::SnapToColumn,
            true
        ),
        PanOutcome::None
    );
    let mut p = panning(200.0, -50.0);
    assert_eq!(
        release(
            &mut p,
            (-60.0, 0.0),
            0.0,
            axis(200.0),
            PanRelease::SnapToColumn,
            true
        ),
        PanOutcome::Settle(250.0)
    );
    let mut p = panning(200.0, -10.0);
    p.move_to((-20.0, 0.0), 0.01, axis(200.0));
    assert_eq!(
        release(
            &mut p,
            (-20.0, 0.0),
            0.015,
            axis(200.0),
            PanRelease::Free,
            false
        ),
        PanOutcome::StartGlide
    );
    assert_eq!(p.cancel(), PanOutcome::Settle(220.0));
}

#[test]
fn velocity_pause_cap_and_release_position() {
    assert_eq!(estimate_velocity(&[(0.0, 200.0), (0.02, 220.0)], 0.08), 0.0);
    assert_eq!(
        estimate_velocity(&[(0.0, 0.0), (0.01, 1000.0)], 0.01),
        8000.0
    );
    assert_eq!(estimate_velocity(&[(0.0, 0.0), (1.0, 40.0)], 1.0), 0.0);
    let mut p = panning(190.0, -10.0);
    p.move_to((-30.0, 0.0), 0.02, axis(190.0));
    assert_eq!(
        release(
            &mut p,
            (-30.0, 0.0),
            0.08,
            axis(190.0),
            PanRelease::Free,
            false
        ),
        PanOutcome::Settle(220.0)
    );
    let mut p = panning(190.0, -10.0);
    p.move_to((-20.0, 0.0), 0.01, axis(190.0));
    p.move_to((-30.0, 0.0), 0.02, axis(190.0));
    assert_eq!(
        release(
            &mut p,
            (-35.0, 0.0),
            0.025,
            axis(190.0),
            PanRelease::Free,
            false
        ),
        PanOutcome::StartGlide
    );
    assert_eq!(p.abandon_glide_for_wheel(), Some(225.0));
    assert_eq!(p.phase(), Phase::Idle);
}

#[test]
fn concurrency_and_up_ownership() {
    assert!(press_eligible(false, false, false));
    assert!(!press_eligible(true, false, false));
    assert!(!press_eligible(false, true, false));
    assert!(!press_eligible(false, false, true));
    assert!(claim_gate(true, false, true, true));
    for args in [
        (false, false, true, true),
        (true, true, true, true),
        (true, false, false, true),
        (true, false, true, false),
    ] {
        assert!(!claim_gate(args.0, args.1, args.2, args.3));
    }
    for over in [true, false] {
        for trigger_first in [true, false] {
            let mut owned = UpOwnership::default();
            owned.on_down(Some(PanButton::Right));
            owned.claim(PanButton::Right);
            assert_eq!(owned.owned, Some(PanButton::Right));
            let mut p = panning(200.0, -50.0);
            assert_eq!(
                p.release(
                    Some(PanButton::Left),
                    (0.0, 0.0),
                    0.0,
                    axis(200.0),
                    PanRelease::Free,
                    false,
                    true
                ),
                PanOutcome::Pass
            );
            owned.on_down(Some(PanButton::Left));
            assert_eq!(
                p.observe_down(Some(PanButton::Left), over),
                PanOutcome::Settle(250.0)
            );
            assert_eq!(
                p.observe_down(Some(PanButton::Left), over),
                PanOutcome::Pass
            );
            let order = if trigger_first {
                [PanButton::Right, PanButton::Left]
            } else {
                [PanButton::Left, PanButton::Right]
            };
            for b in order {
                assert_eq!(owned.on_up(Some(b), false), b == PanButton::Right);
            }
            assert_eq!(owned.owned, None);
        }
    }
    let mut owned = UpOwnership::default();
    owned.claim(PanButton::Right);
    assert!(!owned.on_up(Some(PanButton::Right), true));
    owned.on_move(true);
    assert!(!owned.on_up(Some(PanButton::Right), false));
    owned.claim(PanButton::Right);
    owned.on_down(Some(PanButton::Right));
    assert!(!owned.on_up(Some(PanButton::Right), false));
}

#[test]
fn rebase_at_crossing() {
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    assert_eq!(p.move_to((-2.0, 0.0), 0.0, axis(0.0)), PanOutcome::None);
    assert_eq!(
        p.move_to((-10.0, 0.0), 0.01, axis(300.0)),
        PanOutcome::SetVisual(310.0)
    );
    let mut p = DragPan::new(4.0);
    begin(&mut p, (0.0, 0.0));
    let overview = PanAxis {
        cam_now: 400.0,
        scale: 100.0 / 45.0,
        max: 500.0,
    };
    assert_eq!(
        p.move_to((-90.0, 0.0), 0.0, overview),
        PanOutcome::SetVisual(500.0)
    );
}

#[test]
fn deactivation_and_fresh_press() {
    let mut p = DragPan::new(4.0);
    let mut owned = UpOwnership::default();
    begin(&mut p, (0.0, 0.0));
    owned.claim(PanButton::Right);
    assert_eq!(p.deactivate(), PanOutcome::None);
    assert_eq!(
        release(
            &mut p,
            (0.0, 0.0),
            0.0,
            axis(200.0),
            PanRelease::Free,
            false
        ),
        PanOutcome::None
    );
    assert!(owned.on_up(Some(PanButton::Right), false));
    begin(&mut p, (0.0, 0.0));
    p.move_to((-50.0, 0.0), 0.0, axis(200.0));
    assert_eq!(p.deactivate(), PanOutcome::Settle(250.0));
    assert_eq!(
        release(
            &mut p,
            (-50.0, 0.0),
            0.0,
            axis(200.0),
            PanRelease::SnapToColumn,
            false
        ),
        PanOutcome::None
    );
    begin(&mut p, (0.0, 0.0));
    p.move_to((-10.0, 0.0), 0.0, axis(200.0));
    p.move_to((-20.0, 0.0), 0.01, axis(200.0));
    assert_eq!(
        release(
            &mut p,
            (-20.0, 0.0),
            0.015,
            axis(200.0),
            PanRelease::Free,
            false
        ),
        PanOutcome::StartGlide
    );
    assert_eq!(p.deactivate(), PanOutcome::Settle(220.0));
    assert_eq!(p.deactivate(), PanOutcome::None);
    begin(&mut p, (0.0, 0.0));
}
