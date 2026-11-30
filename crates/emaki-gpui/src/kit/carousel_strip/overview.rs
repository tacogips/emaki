//! Overview presentation geometry; reducer geometry remains in normal viewport units.
use emaki_core::strip::{StripCommand, StripState, col_left, col_width, visible_columns};
#[derive(Clone, Debug, PartialEq)]
pub struct OverviewGeometry {
    pub extent: u64,
    pub columns: Vec<(f32, f32)>,
    pub visible: Vec<usize>,
}
pub fn overview_geometry(
    state: &StripState,
    vw: u64,
    zoom_pct: u32,
    overview_cam: u64,
) -> OverviewGeometry {
    let zoom = zoom_pct.max(1);
    let extent = vw.saturating_mul(100) / u64::from(zoom);
    let z = zoom as f32 / 100.0;
    let columns = state
        .columns
        .iter()
        .enumerate()
        .map(|(i, c)| {
            let left = col_left(&state.columns, vw, state.min_col_w, state.gap, i);
            (
                (left as f32 - overview_cam as f32) * z,
                col_width(c, vw, state.min_col_w) as f32 * z,
            )
        })
        .collect();
    let visible = visible_columns(
        &state.columns,
        vw,
        state.min_col_w,
        state.gap,
        overview_cam,
        overview_cam.saturating_add(extent),
    );
    OverviewGeometry {
        extent,
        columns,
        visible,
    }
}
pub fn clamp_overview_cam(cam: u64, extent: u64, strip_width: u64) -> u64 {
    cam.min(strip_width.saturating_sub(extent))
}
pub fn initial_overview_cam(camera_x: u64, vw: u64, extent: u64, strip_width: u64) -> u64 {
    clamp_overview_cam(
        camera_x.saturating_sub(extent.saturating_sub(vw) / 2),
        extent,
        strip_width,
    )
}
pub fn exit_spring_start(overview_cam: u64, vw: u64, extent: u64) -> f32 {
    overview_cam.saturating_add(extent.saturating_sub(vw) / 2) as f32
}
pub fn click_exit_commands(i: usize) -> [StripCommand; 2] {
    [
        StripCommand::ToggleOverview { zoom_pct: 45 },
        StripCommand::FocusColumn(i),
    ]
}
#[cfg(test)]
mod tests {
    use super::*;
    use emaki_core::strip::{CenterMode, Column, StripMode, WidthSpec};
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
    #[test]
    fn overview_width_uses_normal_viewport() {
        let s = state(WidthSpec::Proportion { num: 1, den: 1 }, 1);
        let g = overview_geometry(&s, 1200, 45, 0);
        assert_eq!(g.extent, 2666);
        assert!((g.columns[0].1 - 540.0).abs() < 0.5);
    }
    #[test]
    fn click_exit_recenters_in_normal_domain() {
        let mut s = state(WidthSpec::Fixed(600), 3);
        s.apply(StripCommand::ToggleOverview { zoom_pct: 45 }, 1200);
        for cmd in click_exit_commands(2) {
            s.apply(cmd, 1200);
        }
        assert_eq!(s.camera_x, 600);
        let left = col_left(&s.columns, 1200, s.min_col_w, s.gap, 2);
        let right = left + col_width(&s.columns[2], 1200, s.min_col_w);
        assert_eq!((left, right), (1200, 1800));
        assert!(left >= s.camera_x && right <= s.camera_x + 1200);
        assert!(
            overview_geometry(&s, 1200, 100, s.camera_x)
                .visible
                .contains(&2)
        );
    }
}
