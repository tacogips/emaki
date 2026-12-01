use super::*;
use crate::kit::carousel_strip::{overview::overview_geometry, stack::interpolate_rect};
use emaki_core::strip::{CenterMode, Column, StripMode, StripState, WidthSpec};

fn rect(x: f32, w: f32) -> RectF {
    RectF {
        x,
        y: 10.0,
        w,
        h: 100.0,
    }
}
fn state(width: WidthSpec, n: usize) -> StripState {
    StripState {
        columns: (0..n)
            .map(|i| Column {
                panes: vec![i as u64],
                active_pane: 0,
                width,
                maximized: false,
            })
            .collect(),
        focused_col: 0,
        camera_x: 0,
        gap: 0,
        min_col_w: 1,
        center_mode: CenterMode::Never,
        mode: StripMode::Normal,
    }
}
fn close(a: f32, b: f32) {
    assert!((a - b).abs() < 1e-4, "{a} != {b}");
}
fn snapshot() -> PlacementSnapshot {
    PlacementSnapshot {
        mode: BasisMode::Normal,
        camera: 104.0,
        viewport: (1200.0, 800.0),
        origin: (0.0, 0.0),
        layout_epoch: 1,
        target: Some(1),
        animating: false,
    }
}

#[test]
fn normal_fractional_moves() {
    let mut last = normal_display_x(600.0, 104.0);
    for i in 1..=4 {
        let next = normal_display_x(600.0, 104.0 + i as f32 * 0.25);
        assert_eq!(last - next, 0.25);
        last = next;
    }
}
#[test]
fn overview_static_fractional_moves() {
    let s = state(WidthSpec::Fixed(600), 3);
    for i in 0..3 {
        let display = |pos: f32| {
            let cam = pos.floor() as u64;
            let g = overview_geometry(&s, 1200, 45, cam);
            overview_display_x(overview_basis_x(g.columns[i].0, cam, 45), pos, 45)
        };
        let mut last = display(104.0);
        for step in 1..=4 {
            let next = display(104.0 + step as f32 * 0.25 / 0.45);
            close(last - next, 0.25);
            last = next;
        }
    }
}
#[test]
fn overview_interpolated_fractional_moves() {
    let cam = 104;
    let a = rect(overview_basis_x(400.0, cam, 45), 270.0);
    let b = rect(overview_basis_x(500.0, cam, 45), 180.0);
    let basis = interpolate_rect(a, b, 0.5).x;
    close(
        overview_display_x(basis, 104.0, 45) - overview_display_x(basis, 105.0, 45),
        0.45,
    );
    let mut last = overview_display_x(basis, 104.0, 45);
    for step in 1..=4 {
        let next = overview_display_x(basis, 104.0 + step as f32 * 0.25 / 0.45, 45);
        close(last - next, 0.25);
        last = next;
    }
}
#[test]
fn basis_conversions() {
    let normal = rect(1100.0, 600.0);
    let overview = BasisMode::Overview { zoom_pct: 45 };
    let scaled = convert_basis(normal, BasisMode::Normal, overview);
    close(scaled.x, 495.0);
    close(overview_display_x(scaled.x, 267.0, 45), 374.85);
    assert_eq!((scaled.y, scaled.h), (normal.y, normal.h));
    let back = convert_basis(scaled, overview, BasisMode::Normal);
    close(back.x, 1100.0);
    close(normal_display_x(back.x, 1000.0), 100.0);
    assert_eq!(
        convert_basis(normal, BasisMode::Normal, BasisMode::Normal),
        normal
    );
    let other = convert_basis(scaled, overview, BasisMode::Overview { zoom_pct: 50 });
    close(other.x, 550.0);
}
#[test]
fn hit_tests_are_half_open_and_first_match() {
    let r = rect(0.0, 100.0);
    let panes = [(1, r), (2, r)];
    assert_eq!(pane_at((0.0, 10.0), &panes), Some(1));
    assert!(hits_chrome((99.0, 109.0), &[r]));
    for p in [(100.0, 10.0), (0.0, 110.0), (-1.0, 10.0)] {
        assert_eq!(pane_at(p, &panes), None);
        assert!(!hits_chrome(p, &[r]));
    }
    assert_eq!(pane_at((0.0, 10.0), &[]), None);
    assert!(!hits_chrome((0.0, 10.0), &[]));
}
#[test]
fn replay_validity() {
    let press = snapshot();
    let panes = [(1, rect(0.0, 600.0)), (2, rect(600.0, 600.0))];
    let valid = |p: &PlacementSnapshot, r: &PlacementSnapshot, moved, a, b, rs: &[(u64, RectF)]| {
        click_still_valid(p, r, moved, a, b, rs)
    };
    let point = (500.0, 50.0);
    assert!(valid(&press, &press, false, point, point, &panes));
    let mut release = press.clone();
    release.mode = BasisMode::Overview { zoom_pct: 45 };
    assert!(!valid(&press, &release, false, point, point, &panes));
    release = press.clone();
    release.layout_epoch += 1;
    assert!(!valid(&press, &release, false, point, point, &panes));
    release = press.clone();
    release.camera += 0.25;
    assert!(!valid(&press, &release, false, point, point, &panes));
    release = press.clone();
    release.viewport.0 += 1.0;
    assert!(!valid(&press, &release, false, point, point, &panes));
    release = press.clone();
    release.origin.0 += 20.0;
    assert!(!valid(&press, &release, false, point, point, &panes));
    let mut animated = press.clone();
    animated.animating = true;
    assert!(!valid(&animated, &press, false, point, point, &panes));
    assert!(!valid(&press, &press, true, point, point, &panes));
    assert!(!valid(&press, &press, false, (700.0, 50.0), point, &panes));
    assert!(!valid(&press, &press, false, point, (700.0, 50.0), &panes));
    let transition = [(1, rect(0.0, 412.8)), (2, rect(412.8, 787.2))];
    assert!(!valid(&press, &press, false, point, point, &transition));
    let mut no_target = press.clone();
    no_target.target = None;
    assert!(!valid(&no_target, &no_target, false, point, point, &[]));
}
#[test]
fn movement_is_sticky() {
    let press = snapshot();
    assert!(!placement_moved_step(
        false, &press, &press, false, false, false
    ));
    let mut moved = press.clone();
    moved.origin.0 += 20.0;
    let flag = placement_moved_step(false, &press, &moved, false, false, false);
    assert!(flag && placement_moved_step(flag, &press, &press, false, false, false));
    for flags in [
        (true, false, false),
        (false, true, false),
        (false, false, true),
    ] {
        assert!(placement_moved_step(
            false, &press, &press, flags.0, flags.1, flags.2
        ));
    }
    moved = press.clone();
    moved.layout_epoch += 1;
    assert!(placement_moved_step(
        false, &press, &moved, false, false, false
    ));
}
#[test]
fn overview_full_width_regression() {
    let s = state(WidthSpec::Proportion { num: 1, den: 1 }, 1);
    close(overview_geometry(&s, 1200, 45, 0).columns[0].1, 540.0);
}
