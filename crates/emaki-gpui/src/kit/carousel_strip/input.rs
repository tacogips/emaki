//! Keyboard bindings and their reducer commands.
use emaki_core::strip::StripCommand;
use gpui::{App, KeyBinding};

use super::{
    ConsumeIntoColumn, CycleColumnWidth, ExpelFromColumn, FocusLeft, FocusPaneDown, FocusPaneUp,
    FocusRight, MoveColumnLeft, MoveColumnRight, ToggleMaximizeColumn, ToggleOverview,
    WheelDirection,
};

pub(super) fn wheel_delta(d: f32, direction: WheelDirection) -> f32 {
    match direction {
        WheelDirection::System => d,
        WheelDirection::Inverted => -d,
    }
}

#[derive(Clone, Copy, Debug)]
pub(super) enum Action {
    FocusLeft,
    FocusRight,
    FocusPaneUp,
    FocusPaneDown,
    MoveColumnLeft,
    MoveColumnRight,
    CycleColumnWidth,
    ToggleMaximizeColumn,
    ConsumeIntoColumn,
    ExpelFromColumn,
    ToggleOverview,
}

pub(super) fn command(action: Action) -> StripCommand {
    match action {
        Action::FocusLeft => StripCommand::FocusStep(-1),
        Action::FocusRight => StripCommand::FocusStep(1),
        Action::FocusPaneUp => StripCommand::FocusPaneStep(-1),
        Action::FocusPaneDown => StripCommand::FocusPaneStep(1),
        Action::MoveColumnLeft => StripCommand::SwapColumns { right: false },
        Action::MoveColumnRight => StripCommand::SwapColumns { right: true },
        Action::CycleColumnWidth => StripCommand::CycleWidthPreset,
        Action::ToggleMaximizeColumn => StripCommand::ToggleMaximize,
        Action::ConsumeIntoColumn => StripCommand::ConsumeRightIntoFocused,
        Action::ExpelFromColumn => StripCommand::ExpelActiveFromFocused,
        Action::ToggleOverview => StripCommand::ToggleOverview { zoom_pct: 45 },
    }
}

pub(super) fn bind_default_keys(cx: &mut App) {
    let context = Some("CarouselStrip");
    cx.bind_keys([
        KeyBinding::new("cmd-h", FocusLeft, context),
        KeyBinding::new("cmd-left", FocusLeft, context),
        KeyBinding::new("cmd-l", FocusRight, context),
        KeyBinding::new("cmd-right", FocusRight, context),
        KeyBinding::new("cmd-k", FocusPaneUp, context),
        KeyBinding::new("cmd-j", FocusPaneDown, context),
        KeyBinding::new("cmd-shift-h", MoveColumnLeft, context),
        KeyBinding::new("cmd-shift-l", MoveColumnRight, context),
        KeyBinding::new("cmd-r", CycleColumnWidth, context),
        KeyBinding::new("cmd-f", ToggleMaximizeColumn, context),
        KeyBinding::new("cmd-,", ConsumeIntoColumn, context),
        KeyBinding::new("cmd-.", ExpelFromColumn, context),
        KeyBinding::new("cmd-o", ToggleOverview, context),
    ]);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn wheel_delta_table() {
        let cases = [
            (3.0, WheelDirection::System, 3.0),
            (-3.0, WheelDirection::System, -3.0),
            (3.0, WheelDirection::Inverted, -3.0),
            (-3.0, WheelDirection::Inverted, 3.0),
        ];
        for (delta, direction, expected) in cases {
            assert_eq!(wheel_delta(delta, direction), expected);
        }
    }

    #[test]
    fn action_command_table() {
        let cases = [
            (Action::FocusLeft, StripCommand::FocusStep(-1)),
            (Action::FocusRight, StripCommand::FocusStep(1)),
            (Action::FocusPaneUp, StripCommand::FocusPaneStep(-1)),
            (Action::FocusPaneDown, StripCommand::FocusPaneStep(1)),
            (
                Action::MoveColumnLeft,
                StripCommand::SwapColumns { right: false },
            ),
            (
                Action::MoveColumnRight,
                StripCommand::SwapColumns { right: true },
            ),
            (Action::CycleColumnWidth, StripCommand::CycleWidthPreset),
            (Action::ToggleMaximizeColumn, StripCommand::ToggleMaximize),
            (
                Action::ConsumeIntoColumn,
                StripCommand::ConsumeRightIntoFocused,
            ),
            (
                Action::ExpelFromColumn,
                StripCommand::ExpelActiveFromFocused,
            ),
            (
                Action::ToggleOverview,
                StripCommand::ToggleOverview { zoom_pct: 45 },
            ),
        ];
        for (action, expected) in cases {
            assert_eq!(command(action), expected);
        }
    }
}
