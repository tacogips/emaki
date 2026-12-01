//! Integer carousel strip state and reducer, corresponding to the Lean model.
#[cfg(test)]
mod command_tests;
mod geometry;
pub use geometry::{
    col_left, col_right, col_width, resolve_width, strip_width, target_camera_x, visible_columns,
};

pub type PaneId = u64;
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum WidthSpec {
    Proportion { num: u32, den: u32 },
    Fixed(u64),
}
pub const WIDTH_PRESETS: [WidthSpec; 4] = [
    WidthSpec::Proportion { num: 1, den: 3 },
    WidthSpec::Proportion { num: 1, den: 2 },
    WidthSpec::Proportion { num: 2, den: 3 },
    WidthSpec::Proportion { num: 1, den: 1 },
];
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Column {
    pub panes: Vec<PaneId>,
    pub active_pane: usize,
    pub width: WidthSpec,
    pub maximized: bool,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum CenterMode {
    #[default]
    Never,
    Always,
    OnOverflow,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StripMode {
    Normal,
    Overview { zoom_pct: u32 },
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct StripState {
    pub columns: Vec<Column>,
    pub focused_col: usize,
    pub camera_x: u64,
    pub gap: u64,
    pub min_col_w: u64,
    pub center_mode: CenterMode,
    pub mode: StripMode,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum StripCommand {
    InsertColumnAfter { pane: PaneId, width: WidthSpec },
    ClosePane(PaneId),
    FocusStep(i64),
    FocusColumn(usize),
    FocusPaneStep(i64),
    SwapColumns { right: bool },
    CycleWidthPreset,
    ToggleMaximize,
    ConsumeRightIntoFocused,
    ExpelActiveFromFocused,
    SetCenterMode(CenterMode),
    ToggleOverview { zoom_pct: u32 },
    SetCameraX(u64),
    OpenAdjacent { pane: PaneId, width: WidthSpec },
}
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum StripEvent {
    FocusChanged { col: usize, pane: Option<PaneId> },
    LayoutChanged,
    CameraTarget(u64),
    ModeChanged(StripMode),
    PaneRemoved(PaneId),
}
fn shifted(index: usize, delta: i64, len: usize) -> usize {
    (index as i128 + i128::from(delta)).clamp(0, len.saturating_sub(1) as i128) as usize
}
impl StripState {
    pub fn is_wf(&self) -> bool {
        self.min_col_w > 0
            && self
                .columns
                .iter()
                .all(|c| !c.panes.is_empty() && c.active_pane < c.panes.len())
            && (self.columns.is_empty() || self.focused_col < self.columns.len())
    }
    fn focused_pane(&self) -> Option<PaneId> {
        self.columns
            .get(self.focused_col)
            .and_then(|c| c.panes.get(c.active_pane))
            .copied()
    }
    fn insert(&mut self, pane: PaneId, width: WidthSpec) {
        let pos = if self.columns.is_empty() {
            0
        } else {
            (self.focused_col + 1).min(self.columns.len())
        };
        self.columns.insert(
            pos,
            Column {
                panes: vec![pane],
                active_pane: 0,
                width,
                maximized: false,
            },
        );
        self.focused_col = pos;
    }
    pub fn apply(&mut self, cmd: StripCommand, viewport_w: u64) -> Vec<StripEvent> {
        let before = self.clone();
        match cmd {
            StripCommand::InsertColumnAfter { pane, width } => self.insert(pane, width),
            StripCommand::ClosePane(pane) => {
                if let Some(i) = self.columns.iter().position(|c| c.panes.contains(&pane)) {
                    let c = &mut self.columns[i];
                    let j = c.panes.iter().position(|p| *p == pane).unwrap();
                    c.panes.remove(j);
                    if c.panes.is_empty() {
                        let last = i + 1 == self.columns.len();
                        self.columns.remove(i);
                        if i < self.focused_col || (i == self.focused_col && last) {
                            self.focused_col = self.focused_col.saturating_sub(1);
                        }
                        self.focused_col =
                            self.focused_col.min(self.columns.len().saturating_sub(1));
                    } else {
                        c.active_pane = c
                            .active_pane
                            .saturating_sub(usize::from(j < c.active_pane))
                            .min(c.panes.len() - 1);
                    }
                }
            }
            StripCommand::FocusStep(d) => {
                if !self.columns.is_empty() {
                    self.focused_col = shifted(self.focused_col, d, self.columns.len());
                }
            }
            StripCommand::FocusColumn(i) => {
                if !self.columns.is_empty() {
                    self.focused_col = i.min(self.columns.len() - 1);
                }
            }
            StripCommand::FocusPaneStep(d) => {
                if let Some(c) = self.columns.get_mut(self.focused_col) {
                    c.active_pane = shifted(c.active_pane, d, c.panes.len());
                }
            }
            StripCommand::SwapColumns { right } => {
                let i = self.focused_col;
                let other = if right {
                    i.checked_add(1).filter(|j| *j < self.columns.len())
                } else {
                    i.checked_sub(1).filter(|_| i < self.columns.len())
                };
                if let Some(j) = other {
                    self.columns.swap(i, j);
                    self.focused_col = j;
                }
            }
            StripCommand::CycleWidthPreset => {
                if let Some(c) = self.columns.get_mut(self.focused_col) {
                    c.width = match c.width {
                        WidthSpec::Proportion { num, den }
                            if den != 0 && u64::from(num) * 3 == u64::from(den) =>
                        {
                            WIDTH_PRESETS[1]
                        }
                        WidthSpec::Proportion { num, den }
                            if den != 0 && u64::from(num) * 2 == u64::from(den) =>
                        {
                            WIDTH_PRESETS[2]
                        }
                        WidthSpec::Proportion { num, den }
                            if den != 0 && u64::from(num) * 3 == u64::from(den) * 2 =>
                        {
                            WIDTH_PRESETS[3]
                        }
                        _ => WIDTH_PRESETS[0],
                    };
                    c.maximized = false;
                }
            }
            StripCommand::ToggleMaximize => {
                if let Some(c) = self.columns.get_mut(self.focused_col) {
                    c.maximized = !c.maximized;
                }
            }
            StripCommand::ConsumeRightIntoFocused => {
                let i = self.focused_col;
                if i < self.columns.len()
                    && i + 1 < self.columns.len()
                    && !self.columns[i + 1].panes.is_empty()
                {
                    let p = self.columns[i + 1].panes.remove(0);
                    if self.columns[i + 1].panes.is_empty() {
                        self.columns.remove(i + 1);
                    } else {
                        let c = &mut self.columns[i + 1];
                        c.active_pane = c.active_pane.min(c.panes.len() - 1);
                    }
                    let c = &mut self.columns[i];
                    c.active_pane = c.panes.len();
                    c.panes.push(p);
                }
            }
            StripCommand::ExpelActiveFromFocused => {
                if let Some(c) = self.columns.get_mut(self.focused_col)
                    && c.panes.len() >= 2
                    && c.active_pane < c.panes.len()
                {
                    let p = c.panes.remove(c.active_pane);
                    c.active_pane = c.active_pane.min(c.panes.len() - 1);
                    let width = c.width;
                    self.insert(p, width);
                }
            }
            StripCommand::SetCenterMode(m) => self.center_mode = m,
            StripCommand::ToggleOverview { zoom_pct } => {
                self.mode = match self.mode {
                    StripMode::Normal => StripMode::Overview {
                        zoom_pct: zoom_pct.clamp(20, 100),
                    },
                    StripMode::Overview { .. } => StripMode::Normal,
                }
            }
            StripCommand::SetCameraX(x) => {
                self.camera_x = x.min(
                    strip_width(&self.columns, viewport_w, self.min_col_w, self.gap)
                        .saturating_sub(viewport_w),
                )
            }
            StripCommand::OpenAdjacent { pane, width } => {
                if let Some(i) = self.columns.iter().position(|c| c.panes.contains(&pane)) {
                    self.focused_col = i;
                    self.columns[i].active_pane = self.columns[i]
                        .panes
                        .iter()
                        .position(|p| *p == pane)
                        .unwrap();
                } else {
                    self.insert(pane, width);
                }
            }
        }
        if !matches!(
            cmd,
            StripCommand::ToggleOverview { .. } | StripCommand::SetCameraX(_)
        ) && !self.columns.is_empty()
        {
            let l = col_left(
                &self.columns,
                viewport_w,
                self.min_col_w,
                self.gap,
                self.focused_col,
            );
            let r = col_right(
                &self.columns,
                viewport_w,
                self.min_col_w,
                self.gap,
                self.focused_col,
            );
            self.camera_x = target_camera_x(self.center_mode, l, r, viewport_w, self.camera_x);
        }
        debug_assert!(self.is_wf());
        let mut events = Vec::new();
        if before.columns != self.columns {
            events.push(StripEvent::LayoutChanged);
        }
        if before.focused_col != self.focused_col || before.focused_pane() != self.focused_pane() {
            events.push(StripEvent::FocusChanged {
                col: self.focused_col,
                pane: self.focused_pane(),
            });
        }
        if before.camera_x != self.camera_x {
            events.push(StripEvent::CameraTarget(self.camera_x));
        }
        if before.mode != self.mode {
            events.push(StripEvent::ModeChanged(self.mode));
        }
        if let StripCommand::ClosePane(p) = cmd
            && before
                .columns
                .iter()
                .map(|c| c.panes.iter().filter(|id| **id == p).count())
                .sum::<usize>()
                > self
                    .columns
                    .iter()
                    .map(|c| c.panes.iter().filter(|id| **id == p).count())
                    .sum::<usize>()
        {
            events.push(StripEvent::PaneRemoved(p));
        }
        events
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    fn state() -> StripState {
        StripState {
            columns: vec![],
            focused_col: 0,
            camera_x: 0,
            gap: 0,
            min_col_w: 1,
            center_mode: CenterMode::Never,
            mode: StripMode::Normal,
        }
    }
    #[test]
    fn overview_exit_and_edges() {
        let mut s = state();
        for pane in 0..3 {
            s.apply(
                StripCommand::InsertColumnAfter {
                    pane,
                    width: WidthSpec::Fixed(600),
                },
                1200,
            );
        }
        s.apply(StripCommand::FocusColumn(0), 1200);
        s.apply(StripCommand::ToggleOverview { zoom_pct: 45 }, 1200);
        s.apply(StripCommand::ToggleOverview { zoom_pct: 45 }, 1200);
        s.apply(StripCommand::FocusColumn(2), 1200);
        assert_eq!(s.camera_x, 600);
        assert_eq!(
            visible_columns(&s.columns, 1200, 1, 0, 600, 1800),
            vec![1, 2]
        );
        assert_eq!(
            visible_columns(&s.columns, 1200, 1, 10, 600, 610),
            Vec::<usize>::new()
        );
    }
    #[test]
    fn presets_focus_and_stack() {
        let mut s = state();
        let e = s.apply(
            StripCommand::InsertColumnAfter {
                pane: 1,
                width: WidthSpec::Fixed(1),
            },
            1200,
        );
        assert!(e.contains(&StripEvent::LayoutChanged));
        assert!(e.contains(&StripEvent::FocusChanged {
            col: 0,
            pane: Some(1)
        }));
        assert!(s.apply(StripCommand::FocusStep(1), 1200).is_empty());
        for expected in [
            WIDTH_PRESETS[0],
            WIDTH_PRESETS[1],
            WIDTH_PRESETS[2],
            WIDTH_PRESETS[3],
            WIDTH_PRESETS[0],
        ] {
            s.apply(StripCommand::CycleWidthPreset, 1200);
            assert_eq!(s.columns[0].width, expected);
        }
        s.apply(StripCommand::ToggleMaximize, 1200);
        s.apply(StripCommand::ToggleMaximize, 1200);
        assert_eq!(s.columns[0].width, WIDTH_PRESETS[0]);
        s.apply(
            StripCommand::InsertColumnAfter {
                pane: 2,
                width: WidthSpec::Fixed(5),
            },
            1200,
        );
        s.apply(StripCommand::FocusColumn(0), 1200);
        s.apply(StripCommand::ConsumeRightIntoFocused, 1200);
        assert_eq!(s.columns[0].panes, vec![1, 2]);
        s.apply(StripCommand::ExpelActiveFromFocused, 1200);
        assert_eq!(s.focused_col, 1);
        s.apply(StripCommand::ClosePane(2), 1200);
        assert_eq!(s.focused_col, 0);
        assert_eq!(resolve_width(WidthSpec::Fixed(1), 100, 10), 10);
    }
    #[test]
    fn seeded_sequences_preserve_invariants_and_visibility() {
        let mut seed = 0x123456789abcdef_u64;
        for _ in 0..1000 {
            let mut s = state();
            for _ in 0..32 {
                seed ^= seed << 13;
                seed ^= seed >> 7;
                seed ^= seed << 17;
                let n = (seed >> 8) % 12;
                let cmd = match seed % 14 {
                    0 => StripCommand::InsertColumnAfter {
                        pane: n,
                        width: WidthSpec::Fixed(100 + n * 50),
                    },
                    1 => StripCommand::ClosePane(n),
                    2 => StripCommand::FocusStep(n as i64 - 6),
                    3 => StripCommand::FocusColumn(n as usize),
                    4 => StripCommand::FocusPaneStep(n as i64 - 6),
                    5 => StripCommand::SwapColumns {
                        right: n.is_multiple_of(2),
                    },
                    6 => StripCommand::CycleWidthPreset,
                    7 => StripCommand::ToggleMaximize,
                    8 => StripCommand::ConsumeRightIntoFocused,
                    9 => StripCommand::ExpelActiveFromFocused,
                    10 => StripCommand::SetCenterMode(
                        [
                            CenterMode::Never,
                            CenterMode::Always,
                            CenterMode::OnOverflow,
                        ][n as usize % 3],
                    ),
                    11 => StripCommand::ToggleOverview {
                        zoom_pct: n as u32 * 12,
                    },
                    12 => StripCommand::SetCameraX(n * 200),
                    _ => StripCommand::OpenAdjacent {
                        pane: n,
                        width: WidthSpec::Fixed(400),
                    },
                };
                s.apply(cmd, 1200);
                assert!(s.is_wf());
                if !s.columns.is_empty()
                    && !matches!(
                        cmd,
                        StripCommand::SetCameraX(_) | StripCommand::ToggleOverview { .. }
                    )
                {
                    let left = col_left(&s.columns, 1200, s.min_col_w, s.gap, s.focused_col);
                    let right = col_right(&s.columns, 1200, s.min_col_w, s.gap, s.focused_col);
                    if right - left <= 1200 {
                        assert!(s.camera_x <= left && right <= s.camera_x + 1200);
                    }
                }
            }
        }
    }
}
