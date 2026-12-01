//! Pure placement and click replay geometry for strip gestures.
use super::super::stack::RectF;
use emaki_core::strip::PaneId;

pub type Pos = (f32, f32);

pub fn normal_display_x(basis_x: f32, camera_pos: f32) -> f32 {
    basis_x - camera_pos
}

pub fn overview_basis_x(geom_x: f32, overview_cam: u64, zoom_pct: u32) -> f32 {
    geom_x + overview_cam as f32 * (zoom_pct as f32 / 100.0)
}

pub fn overview_display_x(basis_x: f32, overview_pos: f32, zoom_pct: u32) -> f32 {
    basis_x - overview_pos * (zoom_pct as f32 / 100.0)
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BasisMode {
    Normal,
    Overview { zoom_pct: u32 },
}

pub fn convert_basis(rect: RectF, from: BasisMode, to: BasisMode) -> RectF {
    if from == to {
        return rect;
    }
    let scale = |mode| match mode {
        BasisMode::Normal => 1.0,
        BasisMode::Overview { zoom_pct } => zoom_pct as f32 / 100.0,
    };
    let factor = scale(to) / scale(from);
    RectF {
        x: rect.x * factor,
        w: rect.w * factor,
        ..rect
    }
}

fn contains(pos: Pos, rect: RectF) -> bool {
    pos.0 >= rect.x && pos.0 < rect.x + rect.w && pos.1 >= rect.y && pos.1 < rect.y + rect.h
}

pub fn pane_at(pos: Pos, rects: &[(PaneId, RectF)]) -> Option<PaneId> {
    rects
        .iter()
        .find(|(_, rect)| contains(pos, *rect))
        .map(|(id, _)| *id)
}

pub fn hits_chrome(pos: Pos, rects: &[RectF]) -> bool {
    rects.iter().any(|rect| contains(pos, *rect))
}

#[derive(Clone, Debug, PartialEq)]
pub struct PlacementSnapshot {
    pub mode: BasisMode,
    pub camera: f32,
    pub viewport: (f32, f32),
    pub origin: Pos,
    pub layout_epoch: u64,
    pub target: Option<PaneId>,
    pub animating: bool,
}

pub fn click_still_valid(
    press: &PlacementSnapshot,
    release: &PlacementSnapshot,
    placement_moved: bool,
    press_pos: Pos,
    release_pos: Pos,
    rects_at_release: &[(PaneId, RectF)],
) -> bool {
    press.mode == release.mode
        && press.viewport == release.viewport
        && press.origin == release.origin
        && press.layout_epoch == release.layout_epoch
        && !press.animating
        && !placement_moved
        && press.camera == release.camera
        && press.target.is_some()
        && pane_at(press_pos, rects_at_release) == press.target
        && pane_at(release_pos, rects_at_release) == press.target
}

pub fn placement_moved_step(
    prev: bool,
    snapshot: &PlacementSnapshot,
    now: &PlacementSnapshot,
    transition_active: bool,
    spring_unsettled: bool,
    gliding: bool,
) -> bool {
    prev || transition_active
        || spring_unsettled
        || gliding
        || now.layout_epoch != snapshot.layout_epoch
        || now.origin != snapshot.origin
}

#[cfg(test)]
mod tests;
