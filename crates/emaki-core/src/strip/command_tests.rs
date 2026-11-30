use super::*;

fn col(panes: &[u64], active: usize) -> Column {
    Column {
        panes: panes.to_vec(),
        active_pane: active,
        width: WidthSpec::Fixed(100),
        maximized: false,
    }
}

fn initial(mode: CenterMode) -> StripState {
    StripState {
        columns: vec![col(&[1], 0), col(&[2, 3], 0), col(&[4, 5], 1)],
        focused_col: 1,
        camera_x: 0,
        gap: 0,
        min_col_w: 1,
        center_mode: mode,
        mode: StripMode::Normal,
    }
}

#[test]
fn command_table_all_center_modes() {
    for mode in [
        CenterMode::Never,
        CenterMode::Always,
        CenterMode::OnOverflow,
    ] {
        let base = initial(mode);
        let mut rows = Vec::new();
        let mut expected = base.clone();
        expected.columns.insert(2, col(&[6], 0));
        expected.focused_col = 2;
        rows.push((
            StripCommand::InsertColumnAfter {
                pane: 6,
                width: WidthSpec::Fixed(100),
            },
            expected,
        ));
        let mut expected = base.clone();
        expected.columns[1] = col(&[3], 0);
        rows.push((StripCommand::ClosePane(2), expected));
        let mut expected = base.clone();
        expected.focused_col = 2;
        rows.push((StripCommand::FocusStep(100), expected));
        let mut expected = base.clone();
        expected.focused_col = 0;
        rows.push((StripCommand::FocusColumn(0), expected));
        let mut expected = base.clone();
        expected.columns[1].active_pane = 1;
        rows.push((StripCommand::FocusPaneStep(100), expected));
        let mut expected = base.clone();
        expected.columns = vec![col(&[1], 0), col(&[4, 5], 1), col(&[2, 3], 0)];
        expected.focused_col = 2;
        rows.push((StripCommand::SwapColumns { right: true }, expected));
        let mut expected = base.clone();
        expected.columns[1].width = WIDTH_PRESETS[0];
        rows.push((StripCommand::CycleWidthPreset, expected));
        let mut expected = base.clone();
        expected.columns[1].maximized = true;
        expected.camera_x = 100;
        rows.push((StripCommand::ToggleMaximize, expected));
        let mut expected = base.clone();
        expected.columns[1] = col(&[2, 3, 4], 2);
        expected.columns[2] = col(&[5], 0);
        rows.push((StripCommand::ConsumeRightIntoFocused, expected));
        let mut expected = base.clone();
        expected.columns = vec![col(&[1], 0), col(&[3], 0), col(&[2], 0), col(&[4, 5], 1)];
        expected.focused_col = 2;
        rows.push((StripCommand::ExpelActiveFromFocused, expected));
        let mut expected = base.clone();
        expected.center_mode = CenterMode::Never;
        rows.push((StripCommand::SetCenterMode(CenterMode::Never), expected));
        let mut expected = base.clone();
        expected.mode = StripMode::Overview { zoom_pct: 100 };
        rows.push((StripCommand::ToggleOverview { zoom_pct: 150 }, expected));
        rows.push((StripCommand::SetCameraX(500), base.clone()));
        let mut expected = base.clone();
        expected.focused_col = 2;
        expected.columns[2].active_pane = 0;
        rows.push((
            StripCommand::OpenAdjacent {
                pane: 4,
                width: WidthSpec::Fixed(100),
            },
            expected,
        ));
        for (cmd, expected) in rows {
            let mut actual = base.clone();
            actual.apply(cmd, 1200);
            assert_eq!(actual, expected, "mode={mode:?}, command={cmd:?}");
            assert!(actual.is_wf());
        }
    }
}

#[test]
fn camera_modes_and_visible_boundaries() {
    for (mode, camera) in [
        (CenterMode::Never, 200),
        (CenterMode::Always, 250),
        (CenterMode::OnOverflow, 250),
    ] {
        assert_eq!(target_camera_x(mode, 300, 400, 200, 0), camera);
    }
    for mode in [CenterMode::Never, CenterMode::OnOverflow] {
        assert_eq!(target_camera_x(mode, 100, 200, 300, 50), 50);
    }
    assert_eq!(
        resolve_width(WidthSpec::Proportion { num: 1, den: 0 }, 300, 20),
        300
    );
    assert_eq!(resolve_width(WidthSpec::Fixed(3), 300, 20), 20);
    let cols = vec![col(&[1], 0), col(&[2], 0)];
    assert_eq!(
        visible_columns(&cols, 300, 1, 10, 100, 110),
        Vec::<usize>::new()
    );
    assert_eq!(visible_columns(&cols, 300, 1, 10, 110, 210), vec![1]);
    assert_eq!(visible_columns(&cols, 300, 1, 10, 0, 110), vec![0]);
}

#[test]
fn focus_repair_stack_edges_and_events() {
    for mode in [
        CenterMode::Never,
        CenterMode::Always,
        CenterMode::OnOverflow,
    ] {
        let mut s = initial(mode);
        s.focused_col = 2;
        let events = s.apply(StripCommand::ClosePane(1), 1200);
        assert_eq!(s.focused_col, 1);
        assert!(events.contains(&StripEvent::PaneRemoved(1)));
        s.apply(StripCommand::ClosePane(4), 1200);
        s.apply(StripCommand::ClosePane(5), 1200);
        assert_eq!(s.focused_col, 0);
        assert_eq!(s.columns.len(), 1);
        s.apply(StripCommand::ClosePane(2), 1200);
        s.apply(StripCommand::ClosePane(3), 1200);
        assert_eq!(s.focused_col, 0);
        assert!(s.columns.is_empty());
        assert!(
            s.apply(StripCommand::ConsumeRightIntoFocused, 1200)
                .is_empty()
        );
        assert!(
            s.apply(StripCommand::ExpelActiveFromFocused, 1200)
                .is_empty()
        );
        let events = s.apply(
            StripCommand::OpenAdjacent {
                pane: 9,
                width: WidthSpec::Fixed(100),
            },
            1200,
        );
        assert!(events.contains(&StripEvent::LayoutChanged));
        assert!(events.contains(&StripEvent::FocusChanged {
            col: 0,
            pane: Some(9)
        }));
        assert!(s.apply(StripCommand::FocusStep(1), 1200).is_empty());
    }
}

#[test]
fn preset_cycle_maximize_and_overview_clamping() {
    for mode in [
        CenterMode::Never,
        CenterMode::Always,
        CenterMode::OnOverflow,
    ] {
        let mut s = initial(mode);
        for width in [
            WIDTH_PRESETS[0],
            WIDTH_PRESETS[1],
            WIDTH_PRESETS[2],
            WIDTH_PRESETS[3],
            WIDTH_PRESETS[0],
        ] {
            s.apply(StripCommand::CycleWidthPreset, 1200);
            assert_eq!(s.columns[1].width, width);
        }
        s.apply(StripCommand::ToggleMaximize, 1200);
        s.apply(StripCommand::ToggleMaximize, 1200);
        assert_eq!(s.columns[1].width, WIDTH_PRESETS[0]);
        s.apply(StripCommand::ToggleOverview { zoom_pct: 0 }, 1200);
        assert_eq!(s.mode, StripMode::Overview { zoom_pct: 20 });
        s.apply(StripCommand::ToggleOverview { zoom_pct: 150 }, 1200);
        assert_eq!(s.mode, StripMode::Normal);
    }
}
