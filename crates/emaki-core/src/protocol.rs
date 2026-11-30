//! Deterministic direct and line-wire protocol for core engines.
use crate::{
    canvas::{CanvasDoc, Pt, ShapeKind},
    doc::{Document, Edit, Selection, UserEvent},
    editor::{EditorConfig, EditorEngine},
    lasso::{self, LassoTarget, SelectionExtracted, SurfacePt},
    rich::{ElementDisplay, ElementMetrics, MediaKind, RichStore},
    stream::StreamState,
};
mod wire;
pub use wire::{decode, encode};
#[cfg(test)]
mod tests;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MediaKindWire {
    Image {
        src: String,
        alt: String,
    },
    Video {
        src: String,
        poster: Option<String>,
        duration_ms: u64,
        playing: bool,
        position_ms: u64,
    },
    Custom {
        kind: String,
        payload: String,
    },
}
impl From<MediaKindWire> for MediaKind {
    fn from(value: MediaKindWire) -> Self {
        match value {
            MediaKindWire::Image { src, alt } => Self::Image { src, alt },
            MediaKindWire::Video {
                src,
                poster,
                duration_ms,
                playing,
                position_ms,
            } => Self::Video {
                src,
                poster,
                duration_ms,
                playing,
                position_ms,
            },
            MediaKindWire::Custom { kind, payload } => Self::Custom { kind, payload },
        }
    }
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum FrontendCommand {
    InsertText(String),
    DeleteBackward,
    DeleteForward,
    SetSelection {
        anchor: usize,
        head: usize,
    },
    Undo,
    Redo,
    ScrollTo(i64),
    InsertElement {
        anchor: usize,
        media: MediaKindWire,
    },
    SeekVideo {
        id: u64,
        t_ms: u64,
    },
    CanvasAddRect {
        x0: i32,
        y0: i32,
        x1: i32,
        y1: i32,
    },
    CanvasDelete(u64),
    CanvasUndo,
    CanvasRedo,
    ComposerInsert(String),
    Submit,
    StartStream,
    AppendStream {
        id: u64,
        chunk: String,
    },
    FinishStream(u64),
    NavigateHistory(usize),
    LassoSelect {
        poly: Vec<SurfacePt>,
        targets: Vec<LassoTarget>,
    },
}
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum StatePatch {
    None,
    DocChanged { revision: u64 },
    SelectionChanged,
    StreamChanged,
    CanvasChanged,
    LassoSelected,
}
#[derive(Debug, PartialEq, Eq)]
pub struct RenderFrame {
    pub text: String,
    pub selection: (usize, usize),
    pub revision: u64,
    pub stream_entries: Vec<(u64, String, bool)>,
    pub canvas_shape_ids: Vec<u64>,
    pub last_selection_text: Option<String>,
}
pub struct BackendEngine {
    editor: EditorEngine,
    rich: RichStore,
    canvas: CanvasDoc,
    stream: StreamState,
    last_selection: Option<SelectionExtracted>,
    rich_done: Vec<RichStore>,
    rich_undone: Vec<RichStore>,
}
impl BackendEngine {
    pub fn new(initial_text: &str) -> Self {
        Self {
            editor: EditorEngine::new(initial_text, EditorConfig::default()),
            rich: RichStore::new(),
            canvas: CanvasDoc::new(0, ""),
            stream: StreamState::default(),
            last_selection: None,
            rich_done: Vec::new(),
            rich_undone: Vec::new(),
        }
    }
    pub fn snapshot(&self) -> RenderFrame {
        let sel = self.editor.selection();
        RenderFrame {
            text: self.editor.doc().as_str().to_owned(),
            selection: (sel.anchor, sel.head),
            revision: self.editor.revision(),
            stream_entries: self
                .stream
                .entries
                .iter()
                .map(|e| (e.id, e.content.clone(), e.streaming))
                .collect(),
            canvas_shape_ids: self.canvas.shapes().iter().map(|s| s.id).collect(),
            last_selection_text: self
                .last_selection
                .as_ref()
                .map(|s| s.expanded_text.clone()),
        }
    }
    pub fn dispatch(&mut self, cmd: FrontendCommand) -> StatePatch {
        use FrontendCommand as C;
        let sel = self.editor.selection();
        let rich_edit = match &cmd {
            C::InsertText(text) => Some(Edit::new(sel.from(), sel.to(), text)),
            C::DeleteBackward => Some(Edit::new(
                if sel.is_empty() {
                    self.editor.doc().prev_char_boundary(sel.head)
                } else {
                    sel.from()
                },
                sel.to(),
                "",
            )),
            C::DeleteForward => Some(Edit::new(
                sel.from(),
                if sel.is_empty() {
                    self.editor.doc().next_char_boundary(sel.head)
                } else {
                    sel.to()
                },
                "",
            )),
            _ => None,
        };
        let before_text = self.editor.doc().as_str().to_owned();
        let before_rich = self.rich.clone();
        let is_undo = matches!(cmd, C::Undo);
        let is_redo = matches!(cmd, C::Redo);
        let is_insert_element = matches!(cmd, C::InsertElement { .. });
        let pushes_history = is_insert_element
            || rich_edit
                .as_ref()
                .is_some_and(|edit| edit.from != edit.to || !edit.insert.is_empty());
        let changed = match cmd {
            C::InsertText(s) => self.editor.insert_text(&s),
            C::DeleteBackward => self.editor.delete_backward(),
            C::DeleteForward => self.editor.delete_forward(),
            C::Undo => self.editor.undo(),
            C::Redo => self.editor.redo(),
            C::SetSelection { anchor, head } => {
                let old = self.editor.selection();
                self.editor.set_selection(Selection::new(anchor, head));
                return if old == self.editor.selection() {
                    StatePatch::None
                } else {
                    StatePatch::SelectionChanged
                };
            }
            C::ScrollTo(top) => {
                self.editor.scroll_to(top as f32);
                return StatePatch::None;
            }
            C::InsertElement { anchor, media } => {
                let pos = self.editor.doc().clamp_char_boundary(anchor);
                let mut doc = Document::new(self.editor.doc().as_str());
                self.rich.insert_element(
                    &mut doc,
                    pos,
                    ElementDisplay::Inline,
                    media.into(),
                    ElementMetrics::clamped(1.0, 1.0, 1.0),
                );
                self.editor.apply_edit(
                    Edit::new(pos, pos, "\u{fffc}"),
                    Selection::cursor(pos + '\u{fffc}'.len_utf8()),
                    UserEvent::InputType,
                    true,
                )
            }
            C::SeekVideo { id, t_ms } => {
                if !self
                    .rich
                    .elements()
                    .iter()
                    .any(|e| e.id == id && matches!(e.media, MediaKind::Video { .. }))
                {
                    return StatePatch::None;
                }
                self.rich.seek_video(id, t_ms);
                return StatePatch::DocChanged {
                    revision: self.editor.revision(),
                };
            }
            C::CanvasAddRect { x0, y0, x1, y1 } => {
                self.canvas.add_shape(
                    ShapeKind::Rect {
                        a: Pt::new(x0 as f32, y0 as f32),
                        b: Pt::new(x1 as f32, y1 as f32),
                    },
                    None,
                );
                return StatePatch::CanvasChanged;
            }
            C::CanvasDelete(id) => {
                return if self.canvas.delete_shape(id) {
                    StatePatch::CanvasChanged
                } else {
                    StatePatch::None
                };
            }
            C::CanvasUndo => {
                return if self.canvas.undo() {
                    StatePatch::CanvasChanged
                } else {
                    StatePatch::None
                };
            }
            C::CanvasRedo => {
                return if self.canvas.redo() {
                    StatePatch::CanvasChanged
                } else {
                    StatePatch::None
                };
            }
            C::ComposerInsert(s) => {
                let from = self.stream.selection.from();
                let to = self.stream.selection.to();
                let next = from.saturating_add(s.len());
                self.stream
                    .edit_composer(&Edit::new(from, to, s), Selection::cursor(next));
                return StatePatch::StreamChanged;
            }
            C::Submit => {
                return if self.stream.submit_composer().is_some() {
                    StatePatch::StreamChanged
                } else {
                    StatePatch::None
                };
            }
            C::StartStream => {
                self.stream.start_stream();
                return StatePatch::StreamChanged;
            }
            C::AppendStream { id, chunk } => {
                let old = self.stream.clone();
                self.stream.append_stream_by_id(id, &chunk);
                return if old == self.stream {
                    StatePatch::None
                } else {
                    StatePatch::StreamChanged
                };
            }
            C::FinishStream(id) => {
                let old = self.stream.clone();
                self.stream.finish_stream_by_id(id);
                return if old == self.stream {
                    StatePatch::None
                } else {
                    StatePatch::StreamChanged
                };
            }
            C::NavigateHistory(idx) => {
                let old = self.stream.clone();
                self.stream.navigate_history(idx);
                return if old == self.stream {
                    StatePatch::None
                } else {
                    StatePatch::StreamChanged
                };
            }
            C::LassoSelect { poly, targets } => {
                let text = self.editor.doc().as_str();
                self.last_selection =
                    lasso::select(&poly, &targets, |id| (id == 0).then(|| text.to_owned()));
                return if self.last_selection.is_some() {
                    StatePatch::LassoSelected
                } else {
                    StatePatch::None
                };
            }
        };
        if changed {
            if is_undo {
                if let Some(previous) = self.rich_done.pop() {
                    self.rich_undone.push(before_rich);
                    self.rich = previous;
                }
            } else if is_redo {
                if let Some(next) = self.rich_undone.pop() {
                    self.rich_done.push(before_rich);
                    self.rich = next;
                }
            } else if pushes_history {
                self.rich_done.push(before_rich);
                self.rich_undone.clear();
                if before_text != self.editor.doc().as_str()
                    && !is_insert_element
                    && let Some(edit) = rich_edit
                {
                    self.rich.map_through_edit(&edit);
                }
            }
            StatePatch::DocChanged {
                revision: self.editor.revision(),
            }
        } else {
            StatePatch::None
        }
    }
}
pub fn run_direct(engine: &mut BackendEngine, cmds: &[FrontendCommand]) -> Vec<StatePatch> {
    cmds.iter().cloned().map(|c| engine.dispatch(c)).collect()
}
pub fn run_via_wire(
    engine: &mut BackendEngine,
    cmds: &[FrontendCommand],
) -> Option<Vec<StatePatch>> {
    cmds.iter()
        .map(|c| decode(&encode(c)).map(|c| engine.dispatch(c)))
        .collect()
}
