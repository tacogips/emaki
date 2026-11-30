//! Demo workspace composed from public kit parts.
use emaki_core::{canvas::CanvasDoc, highlight::LanguageId, rich::RichStore};
use emaki_gpui::kit::{
    CodeEditorConfig, CodeEditorPart, ComposerKind, CustomElementRegistry, DocumentSource,
    DocumentViewPart, DrawCanvasPart, FfmpegFrameSource, LassoEvent, LassoOverlay, RichEditorPart,
    StreamComposer, StreamComposerEvent, widgets,
};
use gpui::{Context, Entity, KeyDownEvent, Subscription, Window, div, prelude::*, px};
use std::{path::PathBuf, sync::Arc, time::Duration};

#[derive(Clone, Copy, PartialEq, Eq)]
enum Mode {
    Code,
    Document,
    Rich,
    Canvas,
    Stream,
}

pub struct EmakiWorkspace {
    mode: Mode,
    editors: [Entity<CodeEditorPart>; 2],
    document: Entity<DocumentViewPart>,
    rich: Entity<RichEditorPart>,
    canvas: Entity<DrawCanvasPart>,
    stream: Entity<StreamComposer>,
    doc_lasso: Entity<LassoOverlay<DocumentViewPart>>,
    rich_lasso: Entity<LassoOverlay<RichEditorPart>>,
    lasso: bool,
    status: String,
    _subscriptions: Vec<Subscription>,
}
impl EmakiWorkspace {
    pub fn new(
        text: String,
        language: LanguageId,
        video: Option<String>,
        window: &mut Window,
        cx: &mut Context<Self>,
    ) -> Self {
        let media = Arc::new(FfmpegFrameSource::default());
        let customs = CustomElementRegistry::default();
        let config = CodeEditorConfig {
            language,
            ..Default::default()
        };
        let editors = [
            cx.new(|cx| CodeEditorPart::new(text.clone(), config.clone(), window, cx)),
            cx.new(|cx| CodeEditorPart::new(text.clone(), config, window, cx)),
        ];
        let document = cx.new(|cx| {
            DocumentViewPart::new(
                DocumentSource::Text {
                    text: text.clone(),
                    language,
                },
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
        if let Some(path) = video {
            rich.update(cx, |editor, cx| editor.insert_video(path, None, cx));
        }
        let canvas = cx.new(|cx| DrawCanvasPart::new(CanvasDoc::new(1, "Demo"), true, cx));
        let stream = cx.new(|cx| {
            StreamComposer::new(
                ComposerKind::Code(CodeEditorConfig::default()),
                media,
                customs,
                window,
                cx,
            )
        });
        let doc_lasso = cx.new(|cx| LassoOverlay::new(document.clone(), cx));
        let rich_lasso = cx.new(|cx| LassoOverlay::new(rich.clone(), cx));
        let mut subscriptions = Vec::new();
        subscriptions.push(cx.subscribe(&doc_lasso, |this, _, event, cx| {
            if let LassoEvent::SelectionExtracted(selection) = event {
                this.status = format!("Selection: {selection:?}");
                cx.notify();
            }
        }));
        subscriptions.push(cx.subscribe(&rich_lasso, |this, _, event, cx| {
            if let LassoEvent::SelectionExtracted(selection) = event {
                this.status = format!("Selection: {selection:?}");
                cx.notify();
            }
        }));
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
        Self {
            mode: Mode::Code,
            editors,
            document,
            rich,
            canvas,
            stream,
            doc_lasso,
            rich_lasso,
            lasso: false,
            status: "Cmd+1–5: modes; toggle Lasso to select".into(),
            _subscriptions: subscriptions,
        }
    }
    fn key(&mut self, event: &KeyDownEvent, _: &mut Window, cx: &mut Context<Self>) {
        if event.keystroke.modifiers.platform || event.keystroke.modifiers.control {
            self.mode = match event.keystroke.key.as_str() {
                "1" => Mode::Code,
                "2" => Mode::Document,
                "3" => Mode::Rich,
                "4" => Mode::Canvas,
                "5" => Mode::Stream,
                _ => return,
            };
            cx.notify();
        }
    }
}
impl Render for EmakiWorkspace {
    fn render(&mut self, _: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let mut bar = widgets::toolbar();
        for (id, label, mode) in [
            ("code", "1 Code", Mode::Code),
            ("doc", "2 Document", Mode::Document),
            ("rich", "3 Rich", Mode::Rich),
            ("canvas", "4 Canvas", Mode::Canvas),
            ("stream", "5 Stream", Mode::Stream),
        ] {
            bar = bar.child(
                widgets::toggle_button(id, label, self.mode == mode).on_click(cx.listener(
                    move |this, _, _, cx| {
                        this.mode = mode;
                        cx.notify();
                    },
                )),
            );
        }
        bar = bar.child(
            widgets::toggle_button("lasso", "Lasso", self.lasso).on_click(cx.listener(
                |this, _, _, cx| {
                    this.lasso = !this.lasso;
                    cx.notify();
                },
            )),
        );
        let content = match self.mode {
            Mode::Code => div()
                .size_full()
                .flex()
                .child(div().flex_1().h_full().child(self.editors[0].clone()))
                .child(div().flex_1().h_full().child(self.editors[1].clone()))
                .into_any_element(),
            Mode::Document => div()
                .relative()
                .size_full()
                .child(self.document.clone())
                .when(self.lasso, |d| {
                    d.child(div().absolute().inset_0().child(self.doc_lasso.clone()))
                })
                .into_any_element(),
            Mode::Rich => div()
                .relative()
                .size_full()
                .child(self.rich.clone())
                .when(self.lasso, |d| {
                    d.child(div().absolute().inset_0().child(self.rich_lasso.clone()))
                })
                .into_any_element(),
            Mode::Canvas => self.canvas.clone().into_any_element(),
            Mode::Stream => self.stream.clone().into_any_element(),
        };
        div()
            .size_full()
            .flex()
            .flex_col()
            .on_key_down(cx.listener(Self::key))
            .child(bar)
            .child(div().flex_1().w_full().overflow_hidden().child(content))
            .child(div().p(px(4.)).child(self.status.clone()))
    }
}
pub fn language_for_path(path: Option<&PathBuf>) -> LanguageId {
    path.and_then(|p| p.file_name())
        .map(|n| LanguageId::from_filename(&n.to_string_lossy()))
        .unwrap_or(LanguageId::Rust)
}
