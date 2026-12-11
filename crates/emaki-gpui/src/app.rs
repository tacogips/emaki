//! Demo workspace composed from public kit parts.
use emaki_core::{
    canvas::CanvasDoc,
    highlight::LanguageId,
    rich::RichStore,
    strip::{StripCommand, WidthSpec},
};
use emaki_diagram_core::model::DiagramDoc;
use emaki_gpui::kit::{
    CarouselStripView, CodeEditorConfig, CodeEditorEvent, CodeEditorPart, ComposerKind,
    CustomElementRegistry, DiagramCanvasPart, DocumentViewPart, DrawCanvasPart, FfmpegFrameSource,
    LassoOverlay, PaneKind, PdfEmbedRenderer, RichEditorPart, StreamComposer, StreamComposerEvent,
    StripConfig, StripPaneEntry, VimStatusTheme, VisibilityTier, markdown_document, vim_status_bar,
    widgets,
};
use emaki_page_core::PageSource;
use emaki_page_images::{ImagePageSource, ocr::parse_ocr_sidecar};
use emaki_pdf_gpui::reader_view::ReaderTool;
use emaki_pdf_gpui::{
    CacheConfig, PageBitmapCache, PageCatalogEvent, PageCatalogView, PageReaderEvent,
    PageReaderView, PdfSourceResolver,
};
use emaki_pdf_hayro::{HayroPdfSource, sample::demo_pdf};
use gpui::{Context, Entity, Render, Subscription, Window, div, prelude::*};
use std::{
    path::{Path, PathBuf},
    rc::Rc,
    sync::Arc,
    time::Duration,
};

const DEMO_MD: &str = "# PDF embeds\n\n![[demo.pdf#page=1&crop=0.1,0.1,0.9,0.5]]\n\n![[demo.pdf#pages=2-3&view=catalog]]\n\n![[demo.pdf#page=1&crop=-0.2,0.1,0.5,0.8]]\n\n![[demo.pdf#page=99]]\n\n```\n![[demo.pdf#page=1]]\n```\n";
const DEMO_DIAGRAM: &str = r#"{"cmd":"apply_ops","ops":[
    {"op":"add_element","id":"start","shape":"flowchart/rounded-rect","x":40,"y":40,"w":140,"h":70,"adj":{"adj":25000},"labels":{"main":"Start"}},
    {"op":"add_element","id":"input","shape":"flowchart/parallelogram","x":240,"y":40,"w":150,"h":70,"labels":{"main":"Read Input"}},
    {"op":"add_element","id":"valid","shape":"flowchart/diamond","x":450,"y":30,"w":140,"h":90,"labels":{"main":"Valid?"}},
    {"op":"add_element","id":"process","shape":"flowchart/rect","x":650,"y":40,"w":140,"h":70,"labels":{"main":"Process"}},
    {"op":"add_element","id":"save","shape":"flowchart/cylinder","x":650,"y":180,"w":140,"h":90,"labels":{"main":"Save DB"}},
    {"op":"add_element","id":"done","shape":"flowchart/ellipse","x":450,"y":190,"w":140,"h":70,"labels":{"main":"Done"}},
    {"op":"add_connector","from":{"el":"start","port":"e"},"to":{"el":"input","port":"w"},"routing":"straight"},
    {"op":"add_connector","from":{"el":"input","port":"e"},"to":{"el":"valid","port":"w"},"routing":"straight"},
    {"op":"add_connector","from":{"el":"valid","port":"e"},"to":{"el":"process","port":"w"},"routing":"orthogonal","label":"Yes"},
    {"op":"add_connector","from":{"el":"valid","port":"s"},"to":{"el":"done","port":"n"},"routing":"straight","label":"No"},
    {"op":"add_connector","from":{"el":"process","port":"s"},"to":{"el":"save","port":"n"},"routing":"orthogonal"},
    {"op":"add_connector","from":{"el":"save","port":"w"},"to":{"el":"done","port":"e"},"routing":"straight"}
]}"#;
struct DemoResolver(Option<Arc<dyn PageSource>>);
impl PdfSourceResolver for DemoResolver {
    fn resolve(&self, src: &str) -> Option<Arc<dyn PageSource>> {
        (src == "demo.pdf").then(|| self.0.clone()).flatten()
    }
}
macro_rules! lasso_pane {
    ($name:ident, $part:ty) => {
        struct $name {
            part: Entity<$part>,
            overlay: Entity<LassoOverlay<$part>>,
            enabled: bool,
        }
        impl Render for $name {
            fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
                div()
                    .size_full()
                    .flex()
                    .flex_col()
                    .child(
                        widgets::toggle_button("lasso", "Lasso", self.enabled).on_click(
                            cx.listener(|this, _, _, cx| {
                                this.enabled = !this.enabled;
                                cx.notify();
                            }),
                        ),
                    )
                    .child(
                        div()
                            .relative()
                            .flex_1()
                            .w_full()
                            .child(self.part.clone())
                            .when(self.enabled, |d| {
                                d.child(div().absolute().inset_0().child(self.overlay.clone()))
                            }),
                    )
            }
        }
    };
}
lasso_pane!(DocumentPane, DocumentViewPart);
lasso_pane!(RichPane, RichEditorPart);

struct VimEditorPane {
    editor: Entity<CodeEditorPart>,
    theme: VimStatusTheme,
    _subscription: Subscription,
}
impl VimEditorPane {
    fn new(editor: Entity<CodeEditorPart>, cx: &mut Context<Self>) -> Self {
        let subscription = cx.subscribe(&editor, |_, _, event, cx| {
            if matches!(event, CodeEditorEvent::VimStateChanged) {
                cx.notify();
            }
        });
        Self {
            editor,
            theme: VimStatusTheme::default(),
            _subscription: subscription,
        }
    }
}
impl Render for VimEditorPane {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let snapshot = self.editor.read(cx).vim_snapshot();
        div()
            .size_full()
            .flex()
            .flex_col()
            .child(div().flex_1().min_h_0().child(self.editor.clone()))
            .when_some(snapshot, |pane, snapshot| {
                pane.child(vim_status_bar(&snapshot, self.theme))
            })
    }
}

struct ReaderPane {
    reader: Entity<PageReaderView>,
    tool: ReaderTool,
}
impl Render for ReaderPane {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let mut bar = widgets::toolbar();
        for (id, label, tool) in [
            ("browse", "Browse", ReaderTool::Browse),
            ("text", "Text", ReaderTool::TextDrag),
            ("lasso", "Lasso", ReaderTool::Lasso),
        ] {
            bar = bar.child(
                widgets::toggle_button(id, label, self.tool == tool).on_click(cx.listener(
                    move |this, _, _, cx| {
                        this.tool = tool;
                        this.reader.update(cx, |v, _| v.set_tool(tool));
                        cx.notify();
                    },
                )),
            );
        }
        div()
            .size_full()
            .flex()
            .flex_col()
            .child(bar)
            .child(div().flex_1().w_full().child(self.reader.clone()))
    }
}

/// Opens a scanned-page deck from an image directory (png/jpg/jpeg/webp, sorted by
/// file name). An `<image stem>.ocr.json` sidecar next to an image is attached as
/// that page's text layer; unreadable sidecars are skipped with a warning.
fn open_scans(dir: &Path) -> Option<Arc<dyn PageSource>> {
    let mut paths: Vec<PathBuf> = std::fs::read_dir(dir)
        .ok()?
        .filter_map(|entry| entry.ok().map(|e| e.path()))
        .filter(|p| {
            p.extension().and_then(|e| e.to_str()).is_some_and(|e| {
                matches!(
                    e.to_ascii_lowercase().as_str(),
                    "png" | "jpg" | "jpeg" | "webp"
                )
            })
        })
        .collect();
    paths.sort();
    if paths.is_empty() {
        eprintln!("emaki: no page images found in {}", dir.display());
        return None;
    }
    let sidecars: Vec<PathBuf> = paths.iter().map(|p| p.with_extension("ocr.json")).collect();
    let mut deck = match ImagePageSource::from_paths(paths) {
        Ok(deck) => deck,
        Err(err) => {
            eprintln!("emaki: cannot open page images: {err}");
            return None;
        }
    };
    for (page, sidecar) in (0u32..).zip(sidecars) {
        let Ok(json) = std::fs::read_to_string(&sidecar) else {
            continue;
        };
        let attached = parse_ocr_sidecar(&json)
            .map_err(|e| e.to_string())
            .and_then(|layer| deck.attach_ocr(page, layer).map_err(|e| e.to_string()));
        if let Err(err) = attached {
            eprintln!("emaki: skipping OCR sidecar {}: {err}", sidecar.display());
        }
    }
    Some(Arc::new(deck))
}
pub struct EmakiWorkspace {
    strip: Entity<CarouselStripView>,
    _subscriptions: Vec<Subscription>,
}
impl EmakiWorkspace {
    // The demo accepts separate CLI options and GPUI construction contexts.
    #[allow(clippy::too_many_arguments)]
    pub fn new(
        text: String,
        language: LanguageId,
        video: Option<String>,
        images: Option<PathBuf>,
        focus: Option<String>,
        vim: bool,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let source: Option<Arc<dyn PageSource>> = HayroPdfSource::open(Arc::from(demo_pdf()))
            .ok()
            .map(|s| Arc::new(s) as Arc<dyn PageSource>);
        let cache =
            cx.new(|_| PageBitmapCache::new(window.window_handle(), CacheConfig::default()));
        let renderer = Rc::new(PdfEmbedRenderer::new(
            Rc::new(DemoResolver(source.clone())),
            cache.clone(),
            Rc::new(|_| Vec::new()),
        ));
        let customs = CustomElementRegistry::default();
        renderer.clone().register(&customs);
        let media = Arc::new(FfmpegFrameSource::default());
        let editor = cx.new(|cx| {
            CodeEditorPart::new(
                text,
                CodeEditorConfig {
                    language,
                    ..Default::default()
                },
                window,
                cx,
            )
        });
        if vim {
            // Intentionally leave config.vim stale to exercise the runtime toggle path.
            editor.update(cx, |part, cx| {
                part.update_engine(|engine| engine.set_vim_enabled(true), cx);
            });
        }
        let editor_pane = cx.new(|cx| VimEditorPane::new(editor.clone(), cx));
        let document = cx.new(|cx| {
            DocumentViewPart::new(
                markdown_document(DEMO_MD),
                media.clone(),
                customs.clone(),
                window,
                cx,
            )
        });
        let rich = cx.new(|cx| {
            RichEditorPart::new(
                "Rich text demo\n",
                RichStore::default(),
                media.clone(),
                customs.clone(),
                window,
                cx,
            )
        });
        rich.update(cx, |part, cx| {
            part.insert_custom("pdf-page", "demo.pdf#page=1", cx);
            part.insert_custom("pdf-page", "demo.pdf#page=99", cx);
            if let Some(path) = video {
                part.insert_video(path, None, cx);
            }
        });
        let doc_overlay = cx.new(|cx| LassoOverlay::new(document.clone(), cx));
        let rich_overlay = cx.new(|cx| LassoOverlay::new(rich.clone(), cx));
        let doc_pane = cx.new(|_| DocumentPane {
            part: document.clone(),
            overlay: doc_overlay,
            enabled: false,
        });
        let rich_pane = cx.new(|_| RichPane {
            part: rich.clone(),
            overlay: rich_overlay,
            enabled: false,
        });
        let canvas = cx.new(|cx| DrawCanvasPart::new(CanvasDoc::new(1, "Demo"), true, cx));
        let diagram = cx.new(|cx| {
            let path = PathBuf::from("crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl");
            let paths = if path.is_file() {
                vec![path]
            } else {
                Vec::new()
            };
            let mut part = DiagramCanvasPart::with_library_paths(
                DiagramDoc::new("demo", "Flowchart"),
                paths,
                true,
                cx,
            );
            if let Err(error) = part.execute_json(DEMO_DIAGRAM, cx) {
                eprintln!("Could not seed demo diagram: {}", error.message);
            }
            part
        });
        let stream = cx.new(|cx| {
            StreamComposer::new(
                ComposerKind::Code(CodeEditorConfig::default()),
                media,
                customs,
                window,
                cx,
            )
        });
        let scans = images.as_deref().and_then(open_scans);
        let scan_cache = cache.clone();
        let strip = cx.new(|cx| CarouselStripView::new(StripConfig::default(), cx));
        let width = WidthSpec::Proportion { num: 1, den: 2 };
        let mut subscriptions = Vec::new();
        strip.update(cx, |s, cx| {
            s.add_pane(
                StripPaneEntry {
                    kind: PaneKind::CodeEditor,
                    title: "Code".into(),
                    view: editor_pane.into(),
                    on_visibility: None,
                },
                width,
                window,
                cx,
            );
            let doc_renderer = renderer.clone();
            let doc_id = document.entity_id();
            s.add_pane(
                StripPaneEntry {
                    kind: PaneKind::DocumentView,
                    title: "Document".into(),
                    view: doc_pane.into(),
                    on_visibility: Some(Box::new(move |tier, _, cx| {
                        doc_renderer.set_host_visible(doc_id, tier != VisibilityTier::Offscreen, cx)
                    })),
                },
                width,
                window,
                cx,
            );
            let rich_renderer = renderer.clone();
            let rich_id = rich.entity_id();
            let rich_pane_id = s.add_pane(
                StripPaneEntry {
                    kind: PaneKind::RichEditor,
                    title: "Rich".into(),
                    view: rich_pane.into(),
                    on_visibility: Some(Box::new(move |tier, _, cx| {
                        rich_renderer.set_host_visible(
                            rich_id,
                            tier != VisibilityTier::Offscreen,
                            cx,
                        )
                    })),
                },
                width,
                window,
                cx,
            );
            if let Some(source) = source {
                let reader =
                    cx.new(|cx| PageReaderView::new(source.clone(), cache.clone(), window, cx));
                let catalog = cx.new(|cx| PageCatalogView::new(source, cache, window, cx));
                let reader_pane = cx.new(|_| ReaderPane {
                    reader: reader.clone(),
                    tool: ReaderTool::Browse,
                });
                let weak_reader = reader.downgrade();
                let reader_id = s.add_pane(
                    StripPaneEntry {
                        kind: PaneKind::PdfReader,
                        title: "Reader".into(),
                        view: reader_pane.into(),
                        on_visibility: Some(Box::new(move |tier, _, cx| {
                            if let Some(view) = weak_reader.upgrade() {
                                view.update(cx, |v, cx| {
                                    v.set_visible(tier != VisibilityTier::Offscreen, cx)
                                });
                            }
                        })),
                    },
                    width,
                    window,
                    cx,
                );
                let weak_catalog = catalog.downgrade();
                s.add_pane(
                    StripPaneEntry {
                        kind: PaneKind::PdfCatalog,
                        title: "Catalog".into(),
                        view: catalog.clone().into(),
                        on_visibility: Some(Box::new(move |tier, _, cx| {
                            if let Some(view) = weak_catalog.upgrade() {
                                view.update(cx, |v, cx| {
                                    v.set_visible(tier != VisibilityTier::Offscreen, cx)
                                });
                            }
                        })),
                    },
                    width,
                    window,
                    cx,
                );
                s.dispatch(StripCommand::FocusStep(-1), window, cx);
                s.dispatch(StripCommand::ConsumeRightIntoFocused, window, cx);
                let weak_reader = reader.downgrade();
                subscriptions.push(cx.subscribe_in(
                    &catalog,
                    window,
                    move |s, _, event, window, cx| {
                        if let PageCatalogEvent::PageActivated(page) = event {
                            if let Some(reader) = weak_reader.upgrade() {
                                reader.update(cx, |v, _| v.go_to_page(*page));
                            }
                            s.dispatch(
                                StripCommand::OpenAdjacent {
                                    pane: reader_id,
                                    width,
                                },
                                window,
                                cx,
                            );
                        }
                    },
                ));
                let weak_rich = rich.downgrade();
                subscriptions.push(cx.subscribe_in(
                    &reader,
                    window,
                    move |s, _, event, window, cx| {
                        if let PageReaderEvent::SelectionExtracted(selection) = event {
                            if let Some(rich) = weak_rich.upgrade() {
                                rich.update(cx, |v, cx| {
                                    v.insert_text(&format!("> {}\n", selection.expanded_text), cx)
                                });
                            }
                            s.dispatch(
                                StripCommand::OpenAdjacent {
                                    pane: rich_pane_id,
                                    width,
                                },
                                window,
                                cx,
                            );
                        }
                    },
                ));
            }
            if let Some(scans) = scans {
                let reader = cx.new(|cx| PageReaderView::new(scans, scan_cache, window, cx));
                let pane = cx.new(|_| ReaderPane {
                    reader: reader.clone(),
                    tool: ReaderTool::Browse,
                });
                let weak_reader = reader.downgrade();
                s.add_pane(
                    StripPaneEntry {
                        kind: PaneKind::PageImages,
                        title: "Scans".into(),
                        view: pane.into(),
                        on_visibility: Some(Box::new(move |tier, _, cx| {
                            if let Some(view) = weak_reader.upgrade() {
                                view.update(cx, |v, cx| {
                                    v.set_visible(tier != VisibilityTier::Offscreen, cx)
                                });
                            }
                        })),
                    },
                    width,
                    window,
                    cx,
                );
            }
            s.add_pane(
                StripPaneEntry {
                    kind: PaneKind::DrawCanvas,
                    title: "Canvas".into(),
                    view: canvas.into(),
                    on_visibility: None,
                },
                width,
                window,
                cx,
            );
            s.add_pane(
                StripPaneEntry {
                    kind: PaneKind::DiagramCanvas,
                    title: "Diagram".into(),
                    view: diagram.into(),
                    on_visibility: None,
                },
                width,
                window,
                cx,
            );
            subscriptions.push(cx.subscribe(&stream, |_, stream, event, cx| {
                let StreamComposerEvent::Submitted { text, .. } = event;
                let text = text.clone();
                let id = stream.update(cx, |part, cx| part.start_stream(cx));
                cx.spawn(async move |_, cx| {
                    cx.background_executor()
                        .timer(Duration::from_millis(300))
                        .await;
                    stream.update(cx, |part, cx| {
                        part.append_stream(id, &format!("Echo: {text}"), cx);
                        part.finish_stream(id, cx);
                    });
                })
                .detach();
            }));
            s.add_pane(
                StripPaneEntry {
                    kind: PaneKind::Custom,
                    title: "Stream".into(),
                    view: stream.into(),
                    on_visibility: None,
                },
                width,
                window,
                cx,
            );
            let column = focus
                .as_deref()
                .and_then(|title| {
                    let found = s.column_of_title(title);
                    if found.is_none() {
                        eprintln!("--focus: no pane titled {title:?}");
                    }
                    found
                })
                .unwrap_or(0);
            s.dispatch(StripCommand::FocusColumn(column), window, cx);
        });
        Self {
            strip,
            _subscriptions: subscriptions,
        }
    }
}
impl Render for EmakiWorkspace {
    fn render(&mut self, _: &mut Window, _: &mut Context<Self>) -> impl IntoElement {
        self.strip.clone()
    }
}
pub fn language_for_path(path: Option<&PathBuf>) -> LanguageId {
    path.and_then(|p| p.file_name())
        .map(|n| LanguageId::from_filename(&n.to_string_lossy()))
        .unwrap_or(LanguageId::Rust)
}

#[cfg(test)]
mod diagram_demo_tests {
    use super::DEMO_DIAGRAM;
    use emaki_diagram_core::{command::DiagramSession, model::DiagramDoc, shape::ShapeCatalog};
    use emaki_gpui::kit::diagram_canvas::watcher::BUNDLED_FLOWCHART_JSONL;

    #[test]
    fn demo_batch_populates_flowchart() {
        let mut catalog = ShapeCatalog::new();
        catalog.load_jsonl_str(BUNDLED_FLOWCHART_JSONL).unwrap();
        let mut session = DiagramSession::new(DiagramDoc::new("demo", "Flowchart"), catalog);
        session.execute_json(DEMO_DIAGRAM).unwrap();
        assert_eq!(session.doc().elements.len(), 6);
        assert_eq!(session.doc().connectors.len(), 6);
    }
}
