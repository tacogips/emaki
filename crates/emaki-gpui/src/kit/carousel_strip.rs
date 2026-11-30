//! Horizontal, virtualized host for heterogeneous GPUI panes.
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
    Custom,
}
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum SnapMode {
    Free,
    #[default]
    SnapToColumn,
}
#[derive(Clone, Debug)]
pub struct StripConfig {
    pub gap: u64,
    pub min_col_w: u64,
    pub center_mode: CenterMode,
    pub snap: SnapMode,
    pub overscan_cols: usize,
}
impl Default for StripConfig {
    fn default() -> Self {
        Self {
            gap: 8,
            min_col_w: 1,
            center_mode: CenterMode::Never,
            snap: SnapMode::default(),
            overscan_cols: 1,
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
