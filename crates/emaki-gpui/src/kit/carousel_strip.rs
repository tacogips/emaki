//! Horizontal, virtualized host for heterogeneous GPUI panes.
pub mod gesture;
mod input;
pub mod overview;
pub mod spring;
pub mod stack;
pub mod tiers;
mod view;

use emaki_core::strip::{CenterMode, StripEvent};
use gpui::{AnyView, App, SharedString, Window, actions};
use tiers::VisibilityTier;
pub use view::CarouselStripView;

actions!(
    carousel_strip,
    [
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
        ToggleOverview
    ]
);

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PaneKind {
    CodeEditor,
    DocumentView,
    RichEditor,
    PdfReader,
    PdfCatalog,
    PageImages,
    DrawCanvas,
    DiagramCanvas,
    Custom,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SnapMode {
    Free,
    #[default]
    SnapToColumn,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum PanButton {
    Left,
    Right,
    Middle,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct PanModifiers {
    pub alt: bool,
    pub shift: bool,
    pub control: bool,
    pub platform: bool,
}
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct PanTrigger {
    pub button: PanButton,
    pub modifiers: PanModifiers,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum PanRelease {
    #[default]
    Free,
    SnapToColumn,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum WheelDirection {
    #[default]
    System,
    Inverted,
}
#[derive(Clone, Debug)]
pub struct StripConfig {
    pub gap: u64,
    pub min_col_w: u64,
    pub center_mode: CenterMode,
    pub snap: SnapMode,
    pub overscan_cols: usize,
    /// Drag-pan triggers, defaulting to Right and Alt+Left; modifiers must match exactly.
    /// An empty list disables drag-pan.
    pub pan_triggers: Vec<PanTrigger>,
    /// Movement in logical pixels needed to start drag-panning; defaults to 4.0.
    pub pan_threshold: f32,
    /// Drag-pan release behavior, defaulting to Free; wheel scrolling uses `snap`.
    pub pan_release: PanRelease,
    /// Wheel and trackpad direction, defaulting to System; drag-pan is always natural.
    pub wheel_direction: WheelDirection,
}
impl Default for StripConfig {
    fn default() -> Self {
        Self {
            gap: 8,
            min_col_w: 1,
            center_mode: CenterMode::Never,
            snap: SnapMode::default(),
            overscan_cols: 1,
            pan_triggers: vec![
                PanTrigger {
                    button: PanButton::Right,
                    modifiers: PanModifiers::default(),
                },
                PanTrigger {
                    button: PanButton::Left,
                    modifiers: PanModifiers {
                        alt: true,
                        ..PanModifiers::default()
                    },
                },
            ],
            pan_threshold: 4.0,
            pan_release: PanRelease::Free,
            wheel_direction: WheelDirection::System,
        }
    }
}
pub type VisibilityCallback = Box<dyn Fn(VisibilityTier, &mut Window, &mut App)>;
pub struct StripPaneEntry {
    pub kind: PaneKind,
    pub title: SharedString,
    pub view: AnyView,
    pub on_visibility: Option<VisibilityCallback>,
}
#[derive(Clone, Debug)]
pub enum CarouselStripEvent {
    Strip(StripEvent),
}
pub fn bind_default_keys(cx: &mut App) {
    input::bind_default_keys(cx);
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn config_defaults_preserve_scroll_and_define_pan() {
        let config = StripConfig::default();
        assert_eq!(config.gap, 8);
        assert_eq!(config.min_col_w, 1);
        assert_eq!(config.center_mode, CenterMode::Never);
        assert_eq!(config.snap, SnapMode::SnapToColumn);
        assert_eq!(config.overscan_cols, 1);
        assert_eq!(
            config.pan_triggers,
            vec![
                PanTrigger {
                    button: PanButton::Right,
                    modifiers: PanModifiers::default()
                },
                PanTrigger {
                    button: PanButton::Left,
                    modifiers: PanModifiers {
                        alt: true,
                        ..PanModifiers::default()
                    },
                },
            ]
        );
        assert_eq!(config.pan_threshold, 4.0);
        assert_eq!(config.pan_release, PanRelease::Free);
        assert_eq!(config.wheel_direction, WheelDirection::System);
    }

    #[test]
    fn struct_update_can_disable_pan() {
        let config = StripConfig {
            pan_triggers: vec![],
            ..Default::default()
        };
        assert!(config.pan_triggers.is_empty());
    }
}
