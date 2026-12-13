//! Read-only document view source types.
//!
//! The intended layout approach is described in design-gpui-port.md §3.7 and
//! references gpui-pre examples/input.rs and gpui-base input/editor/display_map.

use emaki_core::{
    canvas::CanvasDoc,
    highlight::LanguageId,
    rich::{DocEnvelope, MediaKind, RichStore},
    stream::StreamState,
};

/// Content supplied to a document view.
pub enum DocumentSource {
    Text {
        text: String,
        language: LanguageId,
    },
    Rich {
        text: String,
        store: RichStore,
        canvases: Vec<CanvasDoc>,
    },
    Stream(StreamState),
}

impl From<DocEnvelope> for DocumentSource {
    fn from(envelope: DocEnvelope) -> Self {
        Self::Rich {
            text: envelope.text,
            store: envelope.store,
            canvases: envelope.canvases,
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn narrow_document_media_fit_preserves_aspect_ratio_without_upscaling() {
        assert_eq!(fitted_size(560., 320., Some(196.)), (196., 112.));
        assert_eq!(fitted_size(120., 48., Some(196.)), (120., 48.));
        assert_eq!(fitted_size(560., 320., None), (560., 320.));
    }

    #[test]
    fn envelope_preserves_canvas_documents() {
        let envelope = DocEnvelope {
            doc_format: "emaki-doc-v1".into(),
            language: None,
            text: "canvas".into(),
            store: RichStore::default(),
            canvases: vec![CanvasDoc::new(7, "drawing")],
        };
        let DocumentSource::Rich { text, canvases, .. } = envelope.into() else {
            panic!("expected rich source");
        };
        assert_eq!(text, "canvas");
        assert_eq!(canvases.len(), 1);
        assert_eq!(canvases[0].id, 7);
        assert_eq!(canvases[0].title, "drawing");
    }
}

mod blocks;
mod interaction;
mod model;
mod snapshot;
mod styles;

use std::sync::Arc;

use blocks::Blocks;
use emaki_core::{
    editor::{EditorConfig, EditorEngine},
    heightmap::BlockEntry,
    hop::HopSession,
};
use gpui::{
    App, Bounds, Context, ElementInputHandler, EventEmitter, FocusHandle, Focusable, MouseButton,
    Pixels, Render, Window, canvas, div, prelude::*, px,
};
use model::BlockTable;

use super::{
    custom_element::{CustomElementRegistry, HostDocument},
    lasso_surface::{LassoFrame, LassoSurface},
    layout::{IRect, SurfaceState},
    media::VideoFrameSource,
    pdf_embed::host_embeds::EmbedKey,
    text_element::{TextElement, TextHost},
};

/// Notifications emitted by the read-only view.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum DocumentViewEvent {
    SelectionChanged,
    Copied(String),
}

/// Read-only text, rich media, or streamed history view.
pub struct DocumentViewPart {
    source: DocumentSource,
    document_rev: u64,
    engine: EditorEngine,
    focus: FocusHandle,
    surface: SurfaceState,
    lasso_snapshot: snapshot::CombinedSnapshot,
    pending_anchor: Option<model::ScrollAnchor>,
    bounds: Option<Bounds<Pixels>>,
    fit_media: bool,
    drag_anchor: Option<usize>,
    hop: HopSession,
    table: BlockTable,
    media: Arc<dyn VideoFrameSource>,
    customs: CustomElementRegistry,
    blocks: Blocks,
    search_query: String,
}
impl EventEmitter<DocumentViewEvent> for DocumentViewPart {}
impl Focusable for DocumentViewPart {
    fn focus_handle(&self, _: &App) -> FocusHandle {
        self.focus.clone()
    }
}
impl DocumentViewPart {
    pub fn new(
        source: DocumentSource,
        media: Arc<dyn VideoFrameSource>,
        customs: CustomElementRegistry,
        _: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let (text, language, table) = Self::source_text(&source);
        let engine = EditorEngine::new(
            text,
            EditorConfig {
                language,
                read_only: true,
                line_numbers: false,
                vim_enabled: true,
                ..Default::default()
            },
        );
        let mut result = Self {
            source,
            document_rev: 0,
            engine,
            focus: cx.focus_handle(),
            surface: SurfaceState::default(),
            lasso_snapshot: snapshot::CombinedSnapshot::default(),
            pending_anchor: None,
            bounds: None,
            fit_media: false,
            drag_anchor: None,
            hop: HopSession::new(),
            table,
            media,
            customs,
            blocks: Blocks::default(),
            search_query: String::new(),
        };
        result.layout_blocks();
        result.apply_rich_styles();
        result.notify_document(cx);
        let host = cx.entity_id();
        cx.on_release(move |this, cx| this.customs.release_host(host, cx))
            .detach();
        result
    }
    fn notify_document(&self, cx: &mut Context<Self>) {
        let live = match &self.source {
            DocumentSource::Rich { store, .. } => store
                .elements()
                .iter()
                .filter_map(|element| {
                    if let MediaKind::Custom { kind, payload } = &element.media {
                        Some(EmbedKey {
                            element_id: element.id,
                            kind: kind.clone(),
                            payload: payload.clone(),
                        })
                    } else {
                        None
                    }
                })
                .collect(),
            _ => Vec::new(),
        };
        self.customs.notify_host_document(
            &HostDocument {
                host: cx.entity_id(),
                document_rev: self.document_rev,
                live,
            },
            cx,
        );
    }
    fn source_text(source: &DocumentSource) -> (String, LanguageId, BlockTable) {
        match source {
            DocumentSource::Text { text, language } => {
                (text.clone(), *language, BlockTable::default())
            }
            DocumentSource::Rich { text, .. } => {
                (text.clone(), LanguageId::PlainText, BlockTable::default())
            }
            DocumentSource::Stream(stream) => {
                let (text, table) = BlockTable::from_stream(stream);
                (text, LanguageId::PlainText, table)
            }
        }
    }
    /// Fit embedded media to narrow document panes without upscaling.
    #[must_use]
    pub fn fit_media_to_width(mut self, enabled: bool) -> Self {
        self.fit_media = enabled;
        self
    }

    fn media_size(&self, width: f32, height: f32) -> (f32, f32) {
        let available = self
            .bounds
            .filter(|_| self.fit_media)
            .map(|b| f32::from(b.size.width));
        fitted_size(width, height, available)
    }

    fn layout_blocks(&mut self) {
        let mut heights = std::collections::BTreeMap::<usize, f32>::new();
        if let DocumentSource::Rich { store, .. } = &self.source {
            for element in store.elements() {
                let line = self
                    .engine
                    .doc()
                    .line_at_offset(element.pos.min(self.engine.doc().len()));
                *heights.entry(line).or_default() += self
                    .media_size(element.metrics.width, element.metrics.height)
                    .1;
            }
        }
        let entries: Vec<_> = heights
            .into_iter()
            .map(|(line, below)| BlockEntry {
                line,
                above: 0.0,
                below,
                text_height: None,
            })
            .collect();
        self.engine.heightmap_mut().set_blocks(&entries);
    }
    fn apply_rich_styles(&mut self) {
        let marks = match &self.source {
            DocumentSource::Rich { store, .. } => {
                styles::rich_marks(store, self.engine.palette().text)
            }
            _ => Vec::new(),
        };
        let len = self.engine.doc().len();
        self.engine
            .decor_mut()
            .set_marks("document-rich", marks, len);
    }
    pub fn set_source(&mut self, source: DocumentSource, cx: &mut Context<Self>) {
        let (text, language, table) = Self::source_text(&source);
        self.source = source;
        self.document_rev = self.document_rev.saturating_add(1);
        self.table = table;
        self.engine.set_language(language);
        self.engine.set_doc(text);
        self.blocks = Blocks::default();
        self.search_query.clear();
        self.engine.decor_mut().clear_marks("document-search");
        self.layout_blocks();
        self.apply_rich_styles();
        self.pending_anchor = None;
        self.surface.invalidate();
        self.notify_document(cx);
        cx.notify();
    }
    pub fn stream(&self) -> Option<&StreamState> {
        match &self.source {
            DocumentSource::Stream(stream) => Some(stream),
            _ => None,
        }
    }
    pub fn update_stream<R>(
        &mut self,
        f: impl FnOnce(&mut StreamState) -> R,
        cx: &mut Context<Self>,
    ) -> R {
        let anchor = model::capture_anchor(&self.engine, &self.table);
        let selection = self.engine.selection();
        let DocumentSource::Stream(stream) = &mut self.source else {
            panic!("update_stream requires a stream source")
        };
        let result = f(stream);
        let (text, table) = BlockTable::from_stream(stream);
        self.engine.set_doc(text);
        self.engine.set_selection(selection);
        self.table = table;
        let marks = model::search_marks(self.engine.doc().as_str(), &self.search_query);
        let len = self.engine.doc().len();
        self.engine
            .decor_mut()
            .set_marks("document-search", marks, len);
        model::restore_anchor(&mut self.engine, &self.table, anchor);
        self.pending_anchor = Some(anchor);
        self.surface.invalidate();
        cx.notify();
        result
    }
    pub fn search(&mut self, query: &str, cx: &mut Context<Self>) -> usize {
        self.search_query = query.to_owned();
        let marks = model::search_marks(self.engine.doc().as_str(), query);
        let count = marks.len();
        let len = self.engine.doc().len();
        self.engine
            .decor_mut()
            .set_marks("document-search", marks, len);
        self.surface.invalidate();
        cx.notify();
        count
    }
    pub fn selected_text(&self) -> String {
        self.engine.selected_text().to_owned()
    }
}
impl TextHost for DocumentViewPart {
    fn engine(&self) -> &EditorEngine {
        &self.engine
    }
    fn engine_mut(&mut self) -> &mut EditorEngine {
        &mut self.engine
    }
    fn surface(&self) -> &SurfaceState {
        &self.surface
    }
    fn surface_mut(&mut self) -> &mut SurfaceState {
        &mut self.surface
    }
    fn gutter(&self) -> bool {
        false
    }
    fn wrap(&self) -> bool {
        true
    }
}
impl LassoSurface for DocumentViewPart {
    fn lasso_frame(&self, _: &App) -> Option<LassoFrame> {
        self.lasso_snapshot
            .frame(&self.surface, &self.live_inputs()?, |line| {
                self.table
                    .block_of(line)
                    .unwrap_or((line as u64, self.engine.doc().line_range(line).from))
            })
    }
    fn block_text(&self, id: u64, revision: u64, _: &App) -> Option<String> {
        let live = self.live_inputs()?;
        if !self
            .lasso_snapshot
            .is_current(&self.surface, &live, revision)
        {
            return None;
        }
        let text = match &self.source {
            DocumentSource::Stream(_) => self.table.text(id)?,
            _ => {
                let line = usize::try_from(id).ok()?;
                if line >= self.engine.doc().line_count() {
                    return None;
                }
                self.engine.doc().line_text(line)
            }
        };
        model::revision_text(
            &self.surface,
            &live,
            self.surface.snapshot()?.revision,
            Some(text),
        )
    }
}
impl DocumentViewPart {
    fn media_rects(&self, store: &RichStore) -> Vec<(u64, IRect)> {
        let mut offsets = std::collections::BTreeMap::<usize, f32>::new();
        store
            .elements()
            .iter()
            .map(|element| {
                let line = self
                    .engine
                    .doc()
                    .line_at_offset(element.pos.min(self.engine.doc().len()));
                let offset = offsets.entry(line).or_default();
                let y = self.engine.heightmap().line_top(line)
                    + self.engine.heightmap().text_height(line)
                    + *offset
                    - self.engine.scroll_top();
                let (width, height) =
                    self.media_size(element.metrics.width, element.metrics.height);
                *offset += height;
                (
                    element.id,
                    IRect {
                        x: 0,
                        y: y as i32,
                        w: width as i32,
                        h: height as i32,
                    },
                )
            })
            .collect()
    }
}
fn fitted_size(width: f32, height: f32, available: Option<f32>) -> (f32, f32) {
    if let Some(limit) = available
        && limit > 0.0
        && limit < width
    {
        (limit, (height * limit / width).max(1.0))
    } else {
        (width, height)
    }
}

impl Render for DocumentViewPart {
    fn render(&mut self, window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let entity = cx.entity();
        let bounds_owner = entity.clone();
        let focus = self.focus.clone();
        let rects = match &self.source {
            DocumentSource::Rich { store, .. } => self.media_rects(store),
            _ => Vec::new(),
        };
        let published_rects = rects.clone();
        let mut root = div()
            .relative()
            .size_full()
            .overflow_hidden()
            .track_focus(&self.focus)
            .on_mouse_down(MouseButton::Left, cx.listener(Self::mouse_down))
            .on_mouse_move(cx.listener(Self::mouse_move))
            .on_scroll(cx.listener(Self::scroll))
            .on_key_down(cx.listener(Self::key_down))
            // Read-only documents still paint selections and support keyboard
            // navigation, but a solid Vim caret would obscure the first glyph.
            .child(TextElement::new(entity.clone()).show_cursor(false))
            .child(
                canvas(
                    move |bounds, _, cx| {
                        bounds_owner.update(cx, |this, cx| {
                            let resized = this.fit_media
                                && this.bounds.map(|b| b.size.width) != Some(bounds.size.width);
                            this.bounds = Some(bounds);
                            if resized {
                                this.layout_blocks();
                                this.surface.invalidate();
                                cx.notify();
                                return;
                            }
                            if let Some(anchor) = this.pending_anchor {
                                let before = this.engine.scroll_top();
                                model::restore_anchor(&mut this.engine, &this.table, anchor);
                                if (before - this.engine.scroll_top()).abs() > f32::EPSILON {
                                    this.surface.invalidate();
                                    cx.notify();
                                    return;
                                }
                                this.pending_anchor = None;
                            }
                            this.lasso_snapshot.publish(&this.surface, &published_rects);
                        });
                    },
                    move |bounds, (), window, cx| {
                        window.handle_input(&focus, ElementInputHandler::new(bounds, entity), cx);
                    },
                )
                .absolute()
                .size_full(),
            );
        if let DocumentSource::Rich {
            store, canvases, ..
        } = &self.source
        {
            let blocks = self.blocks.render(
                store,
                &self.media,
                &self.customs,
                (canvases, self.document_rev, self.fit_media),
                window,
                cx,
            );
            for ((_, child), (_, rect)) in blocks.into_iter().zip(rects) {
                root = root.child(
                    div()
                        .absolute()
                        .left(px(rect.x as f32))
                        .top(px(rect.y as f32))
                        .w(px(rect.w as f32))
                        .h(px(rect.h as f32))
                        .child(child),
                );
            }
        }
        if let Some(live) = self.live_inputs() {
            for label in self.hop.labels() {
                if let Some(rect) = self.surface.ime_bounds(&live, label.pos..label.pos) {
                    root = root.child(
                        div()
                            .absolute()
                            .left(px(rect.x as f32))
                            .top(px(rect.y as f32))
                            .child(label.label.clone()),
                    );
                }
            }
        }
        if let DocumentSource::Stream(stream) = &self.source {
            for entry in stream.entries.iter().filter(|entry| entry.streaming) {
                if let Some(line) = self.table.last_line(entry.id) {
                    let y = self.engine.heightmap().line_top(line) - self.engine.scroll_top();
                    root = root.child(div().absolute().right(px(4.0)).top(px(y)).child("●"));
                }
            }
        }
        root
    }
}
