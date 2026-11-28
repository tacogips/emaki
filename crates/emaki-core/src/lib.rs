//! Zero-dependency core engine for emaki, ported from the Lean 4 specifications in `proofs/Emaki/`.

pub mod canvas;
pub mod decor;
pub mod diff;
pub mod doc;
pub mod editor;
pub mod format;
pub mod heightmap;
pub mod highlight;
pub mod history;
pub mod hop;
pub mod palette;
pub mod rich;
pub mod term;
pub mod vim;

pub use canvas::{BBox, CanvasCamera, CanvasDoc, DrawTool, Pt, Shape, ShapeKind};
pub use decor::{
    DecorationStore, FontStyle, FontWeight, LineFormat, LineFormatStyle, Mark, MarkStyle,
};
pub use diff::{align_hunk, apply_diff, myers_diff, DiffOp, Hunk, SplitHunkAlignment};
pub use doc::{allow_transaction, Assoc, Document, Edit, Range, Selection, UserEvent};
pub use editor::{EditorConfig, EditorEngine};
pub use format::{format_document, format_json};
pub use heightmap::{BlockEntry, Heightmap, LineRegion};
pub use highlight::{IncrementalHighlighter, LanguageId, LineToken, TokenSpan};
pub use history::{History, HistoryEntry, DEFAULT_HISTORY_BYTES};
pub use hop::{assign_labels, collect_hop_targets, HopKind, HopLabel, HopSession, HopStep};
pub use palette::{default_token_colors, Palette, Rgba};
pub use rich::{
    BlockAlign, BlockLayout, ElementDisplay, ElementMetrics, MediaKind, RichElement, RichSpan,
    RichStore, OBJECT_REPLACEMENT_CHAR,
};
pub use term::{AnsiSpan, TermShell};
pub use vim::{CursorShape, PromptKind, VimController, VimEffect, VimMode, VimSnapshot};
