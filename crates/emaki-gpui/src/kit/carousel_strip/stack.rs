//! Pure pane stack and transition geometry.
use emaki_core::strip::PaneId;
use std::collections::HashMap;
pub const MIN_PANE_H: f32 = 80.0;
pub const DIVIDER: f32 = 4.0;
pub const TRANSITION_MS: u64 = 180;
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct RectF {
    pub x: f32,
    pub y: f32,
    pub w: f32,
    pub h: f32,
}
pub fn stack_heights(weights: &[f32], h: f32) -> Vec<f32> {
    if weights.is_empty() {
        return vec![];
    }
    let available = (h - DIVIDER * weights.len().saturating_sub(1) as f32).max(0.0);
    let n = weights.len() as f32;
    if available < MIN_PANE_H * n {
        return vec![available / n; weights.len()];
    }
    let mut heights = vec![0.0; weights.len()];
    let mut remaining = available;
    let mut free: Vec<usize> = (0..weights.len()).collect();
    while !free.is_empty() {
        let sum: f32 = free.iter().map(|&i| weights[i].max(0.0)).sum();
        let low: Vec<usize> = free
            .iter()
            .copied()
            .filter(|&i| {
                if sum > 0.0 {
                    remaining * weights[i].max(0.0) / sum < MIN_PANE_H
                } else {
                    remaining / (free.len() as f32) < MIN_PANE_H
                }
            })
            .collect();
        if low.is_empty() {
            for &i in &free {
                heights[i] = if sum > 0.0 {
                    remaining * weights[i].max(0.0) / sum
                } else {
                    remaining / free.len() as f32
                };
            }
            break;
        }
        for i in low {
            heights[i] = MIN_PANE_H;
            remaining -= MIN_PANE_H;
            free.retain(|&j| j != i);
        }
    }
    heights
}
pub fn drag_divider(weights: &[f32], k: usize, dy: f32, h: f32) -> Vec<f32> {
    let mut result = weights.to_vec();
    if k + 1 >= weights.len() {
        return result;
    }
    let heights = stack_heights(weights, h);
    let total = heights[k] + heights[k + 1];
    if total < 2.0 * MIN_PANE_H {
        return result;
    }
    let first = (heights[k] + dy).clamp(MIN_PANE_H, total - MIN_PANE_H);
    let pair = weights[k] + weights[k + 1];
    result[k] = pair * first / total;
    result[k + 1] = pair - result[k];
    result
}
pub fn join_weight(weights: &[f32]) -> f32 {
    if weights.is_empty() {
        1.0
    } else {
        weights.iter().sum::<f32>() / weights.len() as f32
    }
}
pub fn interpolate_rect(from: RectF, to: RectF, t: f32) -> RectF {
    let t = 1.0 - (1.0 - t.clamp(0.0, 1.0)).powi(3);
    let lerp = |a, b| a + (b - a) * t;
    RectF {
        x: lerp(from.x, to.x),
        y: lerp(from.y, to.y),
        w: lerp(from.w, to.w),
        h: lerp(from.h, to.h),
    }
}
pub fn transition_set(
    prev: &HashMap<PaneId, RectF>,
    next: &HashMap<PaneId, RectF>,
) -> Vec<(PaneId, RectF, RectF)> {
    let mut result: Vec<_> = next
        .iter()
        .filter_map(|(&id, &to)| {
            prev.get(&id)
                .filter(|&&from| from != to)
                .map(|&from| (id, from, to))
        })
        .collect();
    result.sort_by_key(|x| x.0);
    result
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn splitter_and_transitions() {
        let h = stack_heights(&[1.0, 1.0], 500.0);
        assert_eq!(h[0], h[1]);
        let w = drag_divider(&[1.0, 1.0], 0, 100.0, 500.0);
        assert!((w[0] + w[1] - 2.0).abs() < 0.01);
        let three = drag_divider(&[1.0, 1.0, 1.0], 0, 50.0, 600.0);
        assert!((three[0] + three[1] - 2.0).abs() < 0.01);
        assert_eq!(three[2], 1.0);
        let d = stack_heights(&w, 500.0);
        assert!((d[0] - d[1] - 200.0).abs() < 0.01);
        assert!((d[0] + d[1] - h[0] - h[1]).abs() < 0.01);
        let d = stack_heights(&drag_divider(&[1.0, 1.0], 0, 1000.0, 500.0), 500.0);
        assert!((d[1] - 80.0).abs() < 0.01);
        assert_eq!(join_weight(&[1.0, 3.0]), 2.0);
        let a = RectF {
            x: 0.0,
            y: 0.0,
            w: 100.0,
            h: 100.0,
        };
        let b = RectF {
            x: 0.0,
            y: 0.0,
            w: 100.0,
            h: 48.0,
        };
        assert_eq!(interpolate_rect(a, b, 0.0), a);
        assert_eq!(interpolate_rect(a, b, 1.0), b);
        let mut previous = a.h;
        for step in 1..=10 {
            let height = interpolate_rect(a, b, step as f32 / 10.0).h;
            assert!(height <= previous && height >= b.h);
            previous = height;
        }
        // A consume changes pane bounds even when the strip camera stays fixed.
        assert_eq!(
            transition_set(&HashMap::from([(1, a)]), &HashMap::from([(1, b), (2, b)])),
            vec![(1, a, b)]
        );
    }
}
