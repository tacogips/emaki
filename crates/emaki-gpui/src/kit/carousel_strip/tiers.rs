//! Visibility and input helpers.
use emaki_core::strip::{PaneId, StripState, col_left, col_width, visible_columns};
use std::collections::HashMap;
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum VisibilityTier {
    Active,
    Overscan,
    Offscreen,
}
pub fn column_tiers(
    state: &StripState,
    vw: u64,
    cam: u64,
    overscan_cols: usize,
) -> Vec<VisibilityTier> {
    let active = visible_columns(
        &state.columns,
        vw,
        state.min_col_w,
        state.gap,
        cam,
        cam.saturating_add(vw),
    );
    let mut tiers = vec![VisibilityTier::Offscreen; state.columns.len()];
    for &i in &active {
        let start = i.saturating_sub(overscan_cols);
        let end = i
            .saturating_add(overscan_cols)
            .saturating_add(1)
            .min(tiers.len());
        for tier in &mut tiers[start..end] {
            if *tier == VisibilityTier::Offscreen {
                *tier = VisibilityTier::Overscan;
            }
        }
    }
    for i in active {
        tiers[i] = VisibilityTier::Active;
    }
    tiers
}
pub fn tier_changes(
    prev: &HashMap<PaneId, VisibilityTier>,
    next: &HashMap<PaneId, VisibilityTier>,
) -> Vec<(PaneId, VisibilityTier)> {
    let mut changes: Vec<_> = next
        .iter()
        .filter(|(id, tier)| prev.get(id) != Some(*tier))
        .map(|(&id, &tier)| (id, tier))
        .collect();
    changes.sort_by_key(|x| x.0);
    changes
}
pub fn snap_target(state: &StripState, vw: u64, visual_cam: f32) -> usize {
    let center = visual_cam + vw as f32 / 2.0;
    state
        .columns
        .iter()
        .enumerate()
        .min_by(|(i, a), (j, b)| {
            let ca = col_left(&state.columns, vw, state.min_col_w, state.gap, *i) as f32
                + col_width(a, vw, state.min_col_w) as f32 / 2.0;
            let cb = col_left(&state.columns, vw, state.min_col_w, state.gap, *j) as f32
                + col_width(b, vw, state.min_col_w) as f32 / 2.0;
            (ca - center).abs().total_cmp(&(cb - center).abs())
        })
        .map_or(0, |(i, _)| i)
}
pub fn wheel_axis(dx: f32, dy: f32, shift: bool, line_delta: bool) -> Option<f32> {
    let delta = if dx.abs() > dy.abs() {
        dx
    } else if shift {
        dy
    } else {
        return None;
    };
    Some(delta * if line_delta { 40.0 } else { 1.0 })
}
#[cfg(test)]
mod tests {
    use super::*;
    use emaki_core::strip::{CenterMode, Column, StripMode, WidthSpec};
    #[test]
    fn tiers_snap_and_wheel() {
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
        assert_eq!(
            column_tiers(&state, 600, 0, 1),
            vec![
                VisibilityTier::Active,
                VisibilityTier::Overscan,
                VisibilityTier::Offscreen
            ]
        );
        assert_eq!(
            tier_changes(
                &HashMap::from([(1, VisibilityTier::Active)]),
                &HashMap::from([(1, VisibilityTier::Offscreen)])
            )
            .len(),
            1
        );
        assert_eq!(snap_target(&state, 600, 650.0), 1);
        assert_eq!(wheel_axis(0.0, 1.0, false, false), None);
        assert_eq!(wheel_axis(0.0, 1.0, true, true), Some(40.0));
    }
}
