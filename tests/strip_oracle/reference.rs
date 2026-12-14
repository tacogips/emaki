// Compile next to the archived strip module. Each case starts from a fresh,
// reachable state, so an event mismatch cannot cascade into later cases.
mod strip;
use strip::{CenterMode, StripCommand::*, StripEvent::*, StripMode, StripState, WidthSpec};

fn main() {
    let centers = [CenterMode::Never, CenterMode::Always, CenterMode::OnOverflow];
    let widths = [
        WidthSpec::Fixed(93),
        WidthSpec::Proportion { num: 1, den: 3 },
        WidthSpec::Proportion { num: 2, den: 4 },
        WidthSpec::Proportion { num: 2, den: 3 },
    ];
    for fixture in 0usize..320 {
        let viewport = [1, 73, 177, 320, 1001][fixture % 5];
        let n = fixture / 5 % 8;
        let gap = [0, 7][fixture / 40 % 2];
        let min = [1, 42][fixture / 80 % 2];
        let mut base = StripState {
            columns: vec![], focused_col: 0, camera_x: 0,
            gap, min_col_w: min, center_mode: centers[fixture % 3], mode: StripMode::Normal,
        };
        for p in 1..=n {
            base.apply(InsertColumnAfter { pane: p as u64, width: widths[(p + fixture) % 4] }, viewport);
        }
        base.apply(FocusColumn(fixture % n.max(1)), viewport);
        if fixture >= 160 {
            base.apply(ConsumeRightIntoFocused, viewport);
            base.apply(ToggleOverview { zoom_pct: 55 }, viewport);
        }
        let step = [i64::MIN, -1, 0, 1, i64::MAX][fixture / 8 % 5];
        let pane = (fixture % 9 + 1) as u64;
        let width = widths[fixture % 4];
        let commands = [
            InsertColumnAfter { pane: 99, width }, ClosePane(pane), FocusStep(step),
            FocusColumn(fixture % 10), FocusPaneStep(step), SwapColumns { right: fixture % 2 == 1 },
            CycleWidthPreset, ToggleMaximize, ConsumeRightIntoFocused, ExpelActiveFromFocused,
            SetCenterMode(centers[(fixture + 1) % 3]),
            ToggleOverview { zoom_pct: [1, 47, 130][fixture % 3] },
            SetCameraX([0, 71, 5000][fixture % 3]), OpenAdjacent { pane, width },
        ];
        for (op, command) in commands.into_iter().enumerate() {
            let mut s = base.clone();
            let events = s.apply(command, viewport);
            assert!(s.is_wf());
            let zoom = |mode| match mode { StripMode::Normal => 0, StripMode::Overview {zoom_pct} => zoom_pct };
            let c = &s.columns;
            let visible = strip::visible_columns(c, viewport, min, gap, s.camera_x, s.camera_x + viewport);
            print!("{fixture} {op} {} {} {} {} {}", s.focused_col, s.camera_x,
                   s.center_mode as u8, zoom(s.mode), strip::strip_width(c, viewport, min, gap));
            for (i, col) in c.iter().enumerate() {
                let w = if col.maximized { viewport.max(min) } else {
                    strip::resolve_width(col.width, viewport, min)
                };
                assert_eq!(strip::col_width(col, viewport, min), w);
                print!(" C:{}:{}:{}:{}:{}", col.active_pane, col.maximized as u8,
                       strip::col_left(c, viewport, min, gap, i),
                       strip::col_right(c, viewport, min, gap, i), visible.contains(&i) as u8);
                for p in &col.panes { print!("/{p}"); }
            }
            for e in events {
                match e {
                    LayoutChanged => print!(" L"),
                    FocusChanged {col, pane} => print!(" F:{col}:{}", pane.unwrap_or(0)),
                    CameraTarget(x) => print!(" X:{x}"),
                    ModeChanged(m) => print!(" M:{}", zoom(m)),
                    PaneRemoved(p) => print!(" R:{p}"),
                }
            }
            println!();
        }
    }
}
