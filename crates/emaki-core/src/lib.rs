//! Zero-dependency core engine for emaki, ported from the Lean 4 specifications in `proofs/Emaki/`.

pub mod canvas;
pub mod charts;
pub mod decor;
pub mod diff;
pub mod doc;
pub mod editor;
pub mod format;
pub mod heightmap;
pub mod highlight;
pub mod history;
pub mod hop;
pub mod justify;
pub mod lasso;
pub mod machine;
pub mod palette;
pub mod protocol;
pub mod rich;
pub mod stream;
pub mod strip;
pub mod term;
pub mod typography;
pub mod vim;

pub use canvas::{BBox, CanvasCamera, CanvasDoc, DrawTool, Pt, Shape, ShapeKind};
pub use decor::{
    DecorationStore, FontStyle, FontWeight, LineFormat, LineFormatStyle, Mark, MarkStyle,
};
pub use diff::{DiffOp, Hunk, SplitHunkAlignment, align_hunk, apply_diff, myers_diff};
pub use doc::{Assoc, Document, Edit, Range, Selection, UserEvent, allow_transaction};
pub use editor::{EditorConfig, EditorEngine};
pub use format::{format_document, format_json};
pub use heightmap::{BlockEntry, Heightmap, LineRegion};
pub use highlight::{IncrementalHighlighter, LanguageId, LineToken, TokenSpan};
pub use history::{DEFAULT_HISTORY_BYTES, History, HistoryEntry};
pub use hop::{HopKind, HopLabel, HopSession, HopStep, assign_labels, collect_hop_targets};
pub use justify::{
    Ending as JustifyEnding, Invalid as JustifyInvalid, Layout as JustifyLayout,
    Line as JustifyLine, LineCount as JustifyLineCount, Mode as JustifyMode,
    Options as JustifyOptions, Paragraph as JustifyParagraph, PrettyOptions, pretty_breaks,
    solve as solve_justify,
};
pub use lasso::{HitBox, LassoTarget, SelectionExtracted, SurfacePt, TargetKind};
pub use machine::{Attempt, Effects, Seq};
pub use palette::{Palette, Rgba, default_token_colors};
pub use rich::{
    BlockAlign, BlockLayout, ElementDisplay, ElementMetrics, MediaKind, OBJECT_REPLACEMENT_CHAR,
    RichElement, RichSpan, RichStore,
};
pub use stream::{StreamEntry, StreamRole, StreamState};
pub use strip::{StripCommand, StripEvent, StripState};
pub use term::{AnsiSpan, TermShell};
pub use typography::{
    FontSlot, TextDirection, TextStyleSpec, TypographyScale, collapse_whitespace,
    collapse_whitespace_owned, first_strong_direction, is_whitespace_collapsed,
    parse_font_family_list,
};
pub use vim::{CursorShape, PromptKind, VimController, VimEffect, VimMode, VimSnapshot};
