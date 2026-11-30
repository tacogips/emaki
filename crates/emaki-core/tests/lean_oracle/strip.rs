use super::compare;
use emaki_core::strip::{
    CenterMode, Column, StripCommand, StripMode, StripState, WidthSpec, visible_columns,
};

#[derive(Clone, Copy)]
struct Op(u64, u64, u64, u64, u64);

fn width(tag: u64, a: u64, b: u64) -> WidthSpec {
    if tag == 1 {
        WidthSpec::Fixed(a)
    } else {
        WidthSpec::Proportion {
            num: a as u32,
            den: b as u32,
        }
    }
}

fn center(n: u64) -> CenterMode {
    match n {
        1 => CenterMode::Always,
        2 => CenterMode::OnOverflow,
        _ => CenterMode::Never,
    }
}

fn command(Op(op, x, y, z, w): Op) -> Option<StripCommand> {
    Some(match op {
        0 => StripCommand::InsertColumnAfter {
            pane: x,
            width: width(y, z, w),
        },
        1 => StripCommand::ClosePane(x),
        2 => StripCommand::FocusStep(x as i64 - y as i64),
        3 => StripCommand::FocusColumn(x as usize),
        4 => StripCommand::FocusPaneStep(x as i64 - y as i64),
        5 => StripCommand::SwapColumns { right: x != 0 },
        6 => StripCommand::CycleWidthPreset,
        7 => StripCommand::ToggleMaximize,
        8 => StripCommand::ConsumeRightIntoFocused,
        9 => StripCommand::ExpelActiveFromFocused,
        10 => StripCommand::SetCenterMode(center(x)),
        11 => StripCommand::ToggleOverview { zoom_pct: x as u32 },
        12 => StripCommand::SetCameraX(x),
        13 => StripCommand::OpenAdjacent {
            pane: x,
            width: width(y, z, w),
        },
        _ => return None,
    })
}

fn column_tokens(c: &Column) -> Vec<String> {
    let mut out = vec![c.panes.len().to_string()];
    out.extend(c.panes.iter().map(ToString::to_string));
    out.push(c.active_pane.to_string());
    match c.width {
        WidthSpec::Fixed(a) => out.extend(["1".into(), a.to_string(), "0".into()]),
        WidthSpec::Proportion { num, den } => {
            out.extend(["0".into(), num.to_string(), den.to_string()])
        }
    }
    out.push(u8::from(c.maximized).to_string());
    out
}

fn mode_id(mode: CenterMode) -> u8 {
    match mode {
        CenterMode::Never => 0,
        CenterMode::Always => 1,
        CenterMode::OnOverflow => 2,
    }
}

fn dump(state: &StripState, vw: u64) -> String {
    let (mt, zoom) = match state.mode {
        StripMode::Normal => (0, 0),
        StripMode::Overview { zoom_pct } => (1, zoom_pct),
    };
    let mut out = vec![
        state.focused_col.to_string(),
        state.camera_x.to_string(),
        mode_id(state.center_mode).to_string(),
        mt.to_string(),
        zoom.to_string(),
        state.columns.len().to_string(),
    ];
    for col in &state.columns {
        out.extend(column_tokens(col));
    }
    let visible = visible_columns(
        &state.columns,
        vw,
        state.min_col_w,
        state.gap,
        state.camera_x,
        state.camera_x + vw,
    );
    out.push("V".into());
    out.push(visible.len().to_string());
    out.extend(visible.iter().map(ToString::to_string));
    out.join(" ")
}

fn case(mut state: StripState, vw: u64, ops: &[Op]) -> (String, String) {
    let (mt, zoom) = match state.mode {
        StripMode::Normal => (0, 0),
        StripMode::Overview { zoom_pct } => (1, zoom_pct),
    };
    let mut input = vec![
        vw.to_string(),
        state.gap.to_string(),
        state.min_col_w.to_string(),
        mode_id(state.center_mode).to_string(),
        state.columns.len().to_string(),
    ];
    for c in &state.columns {
        input.extend(column_tokens(c));
    }
    input.extend([
        state.focused_col.to_string(),
        state.camera_x.to_string(),
        mt.to_string(),
        zoom.to_string(),
        ops.len().to_string(),
    ]);
    let mut output = Vec::new();
    for &op in ops {
        input.extend([op.0, op.1, op.2, op.3, op.4].map(|n| n.to_string()));
        if let Some(cmd) = command(op) {
            state.apply(cmd, vw);
        }
        output.push(dump(&state, vw));
    }
    (input.join(" "), output.join(" ; "))
}

fn empty(mode: CenterMode) -> StripState {
    StripState {
        columns: vec![],
        focused_col: 0,
        camera_x: 0,
        gap: 0,
        min_col_w: 1,
        center_mode: mode,
        mode: StripMode::Normal,
    }
}

#[test]
fn strip() {
    let mut cases = Vec::new();
    for mode in [
        CenterMode::Never,
        CenterMode::Always,
        CenterMode::OnOverflow,
    ] {
        let ops = [
            Op(0, 1, 1, 600, 0),
            Op(0, 2, 1, 600, 0),
            Op(0, 3, 1, 600, 0),
            Op(11, 45, 0, 0, 0),
            Op(11, 45, 0, 0, 0),
            Op(3, 2, 0, 0, 0),
            Op(1, 3, 0, 0, 0),
            Op(8, 0, 0, 0, 0),
            Op(9, 0, 0, 0, 0),
            Op(6, 0, 0, 0, 0),
            Op(6, 0, 0, 0, 0),
            Op(6, 0, 0, 0, 0),
            Op(6, 0, 0, 0, 0),
            Op(6, 0, 0, 0, 0),
            Op(99, 0, 0, 0, 0),
        ];
        cases.push(case(empty(mode), 1200, &ops));
    }
    let overview = [
        Op(0, 1, 1, 600, 0),
        Op(0, 2, 1, 600, 0),
        Op(0, 3, 1, 600, 0),
        Op(3, 0, 0, 0, 0),
        Op(11, 45, 0, 0, 0),
        Op(11, 45, 0, 0, 0),
        Op(3, 2, 0, 0, 0),
    ];
    let fixture = case(empty(CenterMode::Never), 1200, &overview);
    assert!(
        fixture
            .1
            .rsplit(" ; ")
            .next()
            .unwrap()
            .starts_with("2 600 ")
    );
    assert!(fixture.1.ends_with("V 2 1 2"));
    cases.push(fixture);
    cases.push(case(
        empty(CenterMode::Never),
        1200,
        &[Op(1, 1, 0, 0, 0), Op(0, 1, 1, 100, 0), Op(1, 1, 0, 0, 0)],
    ));
    // Malformed input produces an empty result line, including between valid lines.
    cases.push(("bad input".into(), String::new()));
    cases.push(("".into(), String::new()));
    let mut seed = 0x0123_4567_89ab_cdef_u64;
    for _ in 0..240 {
        let mut ops = Vec::new();
        for _ in 0..32 {
            seed ^= seed << 13;
            seed ^= seed >> 7;
            seed ^= seed << 17;
            let op = seed % 15;
            let x = (seed >> 8)
                % if op == 12 {
                    3000
                } else if op == 11 {
                    150
                } else {
                    8
                };
            let y = (seed >> 20) % 4;
            let z = (seed >> 28) % 8;
            let w = (seed >> 36) % 5;
            ops.push(Op(op, x, y, z, w));
        }
        cases.push(case(empty(center(seed % 3)), 1200, &ops));
    }
    compare("strip", &cases);
}
