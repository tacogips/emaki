//! Pure catalog layout and gesture routing.

/// Dimensions shared by catalog layout and hit testing.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct GridMetrics {
    pub card: f32,
    pub gap: f32,
    pub cols: usize,
    pub cell_h: f32,
}

/// Compute the grid for a viewport width, card width and gap.
pub fn grid_metrics(width: f32, card: f32, gap: f32) -> GridMetrics {
    let card = card.clamp(120.0, 360.0);
    let gap = gap.max(0.0);
    let cols = (((width + gap) / (card + gap)).floor() as usize).max(1);
    GridMetrics {
        card,
        gap,
        cols,
        cell_h: card * 4.0 / 3.0,
    }
}

/// Center an aspect-ratio (width / height) page in a cell.
pub fn fit_page(cell_w: f32, cell_h: f32, aspect: f32) -> (f32, f32, f32, f32) {
    if cell_w <= 0.0 || cell_h <= 0.0 || !aspect.is_finite() || aspect <= 0.0 {
        return (0.0, 0.0, 0.0, 0.0);
    }
    let w = cell_w.min(cell_h * aspect);
    let h = w / aspect;
    ((cell_w - w) / 2.0, (cell_h - h) / 2.0, w, h)
}

fn page_rect(page: usize, m: &GridMetrics, aspect: f32, scroll_y: f32) -> (f32, f32, f32, f32) {
    let (x, y, w, h) = fit_page(m.card, m.cell_h, aspect);
    (
        x + (page % m.cols) as f32 * (m.card + m.gap),
        y + (page / m.cols) as f32 * (m.cell_h + m.gap) - scroll_y,
        w,
        h,
    )
}

/// Return the zero-based page and page-local fractions for a point in the fitted page.
pub fn catalog_hit(
    point: (f32, f32),
    scroll_y: f32,
    m: &GridMetrics,
    aspects: &[f32],
) -> Option<(u32, (f32, f32))> {
    let (x, y) = (point.0, point.1 + scroll_y);
    if !x.is_finite() || !y.is_finite() || x < 0.0 || y < 0.0 || m.cols == 0 {
        return None;
    }
    let col = (x / (m.card + m.gap)).floor() as usize;
    let row = (y / (m.cell_h + m.gap)).floor() as usize;
    if col >= m.cols {
        return None;
    }
    let page = row.checked_mul(m.cols)?.checked_add(col)?;
    let &aspect = aspects.get(page)?;
    let (left, top, w, h) = page_rect(page, m, aspect, scroll_y);
    if w <= 0.0
        || h <= 0.0
        || point.0 < left
        || point.0 > left + w
        || point.1 < top
        || point.1 > top + h
    {
        return None;
    }
    Some((
        u32::try_from(page).ok()?,
        ((point.0 - left) / w, (point.1 - top) / h),
    ))
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum CatalogMode {
    #[default]
    Browse,
    Select,
}

#[derive(Clone, Debug, PartialEq)]
pub enum GestureOutcome {
    None,
    Activate(u32),
    LassoDone { page: u32, points: Vec<(f32, f32)> },
    Cancelled,
}

#[derive(Clone, Debug)]
struct Capture {
    page: u32,
    rect: (f32, f32, f32, f32),
    points: Vec<(f32, f32)>,
}

/// Routes one pointer gesture, retaining the starting page for selection.
#[derive(Clone, Debug, Default)]
pub struct GestureMachine {
    pub mode: CatalogMode,
    capture: Option<Capture>,
}

impl GestureMachine {
    pub fn new(mode: CatalogMode) -> Self {
        Self {
            mode,
            capture: None,
        }
    }

    pub fn on_down(
        &mut self,
        point: (f32, f32),
        scroll_y: f32,
        m: &GridMetrics,
        aspects: &[f32],
    ) -> GestureOutcome {
        self.capture = catalog_hit(point, scroll_y, m, aspects).map(|(page, local)| Capture {
            page,
            rect: page_rect(page as usize, m, aspects[page as usize], scroll_y),
            points: vec![local],
        });
        GestureOutcome::None
    }

    pub fn on_move(&mut self, point: (f32, f32)) -> GestureOutcome {
        if self.mode == CatalogMode::Select
            && let Some(capture) = &mut self.capture
        {
            let (x, y, w, h) = capture.rect;
            capture.points.push((
                ((point.0 - x) / w).clamp(0.0, 1.0),
                ((point.1 - y) / h).clamp(0.0, 1.0),
            ));
        }
        GestureOutcome::None
    }

    pub fn on_up(&mut self, point: (f32, f32)) -> GestureOutcome {
        self.on_move(point);
        match self.capture.take() {
            Some(capture) if self.mode == CatalogMode::Select => GestureOutcome::LassoDone {
                page: capture.page,
                points: capture.points,
            },
            Some(capture)
                if point.0 >= capture.rect.0
                    && point.0 <= capture.rect.0 + capture.rect.2
                    && point.1 >= capture.rect.1
                    && point.1 <= capture.rect.1 + capture.rect.3 =>
            {
                GestureOutcome::Activate(capture.page)
            }
            _ => GestureOutcome::None,
        }
    }

    pub fn on_key_enter(&self, page: u32) -> GestureOutcome {
        if self.mode == CatalogMode::Browse {
            GestureOutcome::Activate(page)
        } else {
            GestureOutcome::None
        }
    }

    pub fn on_escape(&mut self) -> GestureOutcome {
        if self.capture.take().is_some() {
            GestureOutcome::Cancelled
        } else {
            GestureOutcome::None
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn grid_hit_and_fit() {
        let m = grid_metrics(1000.0, 120.0, 8.0);
        assert_eq!(m.cols, 7);
        assert_eq!(catalog_hit((124.0, 80.0), 0.0, &m, &[0.75; 8]), None);
        assert_eq!(
            catalog_hit((60.0, 80.0), 0.0, &m, &[0.75]),
            Some((0, (0.5, 0.5)))
        );
        assert_eq!(catalog_hit((60.0, 5.0), 0.0, &m, &[1.0]), None);
        assert_eq!(fit_page(120.0, 160.0, 2.0), (0.0, 50.0, 120.0, 60.0));
    }

    #[test]
    fn browse_and_select_routing() {
        let m = grid_metrics(300.0, 120.0, 8.0);
        let mut g = GestureMachine::new(CatalogMode::Browse);
        assert_eq!(
            g.on_down((60.0, 80.0), 0.0, &m, &[0.75, 0.75]),
            GestureOutcome::None
        );
        assert_eq!(g.on_up((60.0, 80.0)), GestureOutcome::Activate(0));
        assert_eq!(g.on_key_enter(1), GestureOutcome::Activate(1));
        g.mode = CatalogMode::Select;
        g.on_down((60.0, 80.0), 0.0, &m, &[0.75, 0.75]);
        g.on_move((180.0, 80.0));
        assert!(matches!(
            g.on_up((180.0, 80.0)),
            GestureOutcome::LassoDone { page: 0, .. }
        ));
        assert_eq!(g.on_key_enter(0), GestureOutcome::None);
        g.on_down((60.0, 80.0), 0.0, &m, &[0.75]);
        assert_eq!(g.on_escape(), GestureOutcome::Cancelled);
        assert_eq!(g.on_up((60.0, 80.0)), GestureOutcome::None);
    }
}

/// Rows intersecting the viewport, with one row of overscan on each side.
pub fn visible_rows(
    scroll_y: f32,
    viewport_h: f32,
    m: &GridMetrics,
    page_count: usize,
) -> std::ops::Range<usize> {
    let rows = page_count.div_ceil(m.cols.max(1));
    if rows == 0 || viewport_h <= 0.0 {
        return 0..0;
    }
    let stride = (m.cell_h + m.gap).max(1.0);
    let start = ((scroll_y.max(0.0) / stride).floor() as usize).min(rows);
    let end = (((scroll_y.max(0.0) + viewport_h) / stride).ceil() as usize).min(rows);
    start.saturating_sub(1)..end.saturating_add(1).min(rows)
}

/// Convert page-local fractions to normalized page coordinates.
pub fn to_norm(frac: (f32, f32)) -> emaki_page_core::NormPt {
    emaki_page_core::NormPt::from_local(frac.0, frac.1, 1.0, 1.0)
}

#[cfg(test)]
mod catalog_tests {
    use super::*;
    #[test]
    fn catalog_rows_and_normalization() {
        let m = grid_metrics(120.0, 120.0, 0.0);
        assert_eq!(visible_rows(0.0, 160.0, &m, 10), 0..2);
        assert_eq!(visible_rows(480.0, 160.0, &m, 10), 2..5);
        assert_eq!(visible_rows(1440.0, 160.0, &m, 10), 8..10);
        assert_eq!(to_norm((0.0, 0.0)), emaki_page_core::NormPt { x: 0, y: 0 });
        assert_eq!(
            to_norm((1.0, 1.0)),
            emaki_page_core::NormPt { x: 10000, y: 10000 }
        );
        assert_eq!(grid_metrics(300.0, 50.0, 0.0).card, 120.0);
    }
}
