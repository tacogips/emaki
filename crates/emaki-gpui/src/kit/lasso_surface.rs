//! Surface attachment contract; see design-gpui-port.md §3.6.
use emaki_core::lasso::LassoTarget;

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LassoFrame {
    pub revision: u64,
    pub targets: Vec<LassoTarget>,
}

pub trait LassoSurface {
    fn lasso_frame(&self, cx: &gpui::App) -> Option<LassoFrame>;
    fn block_text(&self, block_id: u64, revision: u64, cx: &gpui::App) -> Option<String>;
}
