use super::{CenterMode, Column, WidthSpec};
pub fn resolve_width(spec: WidthSpec, viewport_w: u64, min_w: u64) -> u64 {
    min_w.max(match spec {
        WidthSpec::Fixed(px) => px,
        WidthSpec::Proportion { num, den } => {
            if den == 0 {
                viewport_w
            } else {
                viewport_w * u64::from(num) / u64::from(den)
            }
        }
    })
}
pub fn col_width(c: &Column, viewport_w: u64, min_w: u64) -> u64 {
    if c.maximized {
        min_w.max(viewport_w)
    } else {
        resolve_width(c.width, viewport_w, min_w)
    }
}
pub fn col_left(cols: &[Column], viewport_w: u64, min_w: u64, gap: u64, idx: usize) -> u64 {
    cols.iter()
        .take(idx)
        .map(|c| col_width(c, viewport_w, min_w) + gap)
        .sum()
}
pub fn col_right(cols: &[Column], viewport_w: u64, min_w: u64, gap: u64, idx: usize) -> u64 {
    col_left(cols, viewport_w, min_w, gap, idx)
        + cols.get(idx).map_or(0, |c| col_width(c, viewport_w, min_w))
}
pub fn strip_width(cols: &[Column], viewport_w: u64, min_w: u64, gap: u64) -> u64 {
    col_left(cols, viewport_w, min_w, gap, cols.len())
}
pub fn target_camera_x(
    mode: CenterMode,
    left: u64,
    right: u64,
    viewport_w: u64,
    camera_x: u64,
) -> u64 {
    let w = right.saturating_sub(left);
    if w >= viewport_w {
        return left;
    }
    match mode {
        CenterMode::Never => {
            if left < camera_x {
                left
            } else if right > camera_x + viewport_w {
                right.saturating_sub(viewport_w)
            } else {
                camera_x
            }
        }
        CenterMode::Always => left.saturating_sub((viewport_w - w) / 2),
        CenterMode::OnOverflow => {
            if left < camera_x || right > camera_x + viewport_w {
                left.saturating_sub((viewport_w - w) / 2)
            } else {
                camera_x
            }
        }
    }
}
pub fn visible_columns(
    cols: &[Column],
    viewport_w: u64,
    min_w: u64,
    gap: u64,
    cam_start: u64,
    cam_end: u64,
) -> Vec<usize> {
    (0..cols.len())
        .filter(|&i| {
            col_left(cols, viewport_w, min_w, gap, i) < cam_end
                && cam_start < col_right(cols, viewport_w, min_w, gap, i)
        })
        .collect()
}
