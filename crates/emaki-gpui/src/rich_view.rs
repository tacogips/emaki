//! Rich text + embedded media (Image, Video, Nodetto-style DrawingCanvas) view for GPUI Kit.

use emaki_core::{Document, ElementDisplay, ElementMetrics, MediaKind, Rgba, RichStore};
use gpui::{Context, Entity, Window, div, prelude::*, px};
use gpui_component::Sizable as _;
use gpui_component::button::{Button, ButtonVariants as _};
use gpui_component::input::{Editor, EditorState};

use crate::color::to_hsla;
use crate::draw_canvas::DrawCanvasView;

const INITIAL_RICH_DOC: &str = "# Emaki Rich Document\n\n\
Write formatted prose alongside embedded **images**, **videos**, and interactive **Nodetto-style drawing canvases**.\n\n\
Use the toolbar above to insert media blocks or sketch directly on the canvas below.\n";

/// Rich text editor view with GPUI Kit editor + embedded Image, Video, and Drawing Canvas blocks.
pub struct RichMediaView {
    editor_state: Entity<EditorState>,
    doc: Document,
    rich: RichStore,
    canvases: Vec<(u64, Entity<DrawCanvasView>)>,
    next_canvas_id: u64,
}

impl RichMediaView {
    pub fn new(window: &mut Window, cx: &mut Context<Self>) -> Self {
        let editor_state = cx.new(|cx| {
            EditorState::new(window, cx)
                .language("markdown")
                .line_number(false)
                .default_value(INITIAL_RICH_DOC)
        });
        let mut doc = Document::new(INITIAL_RICH_DOC);
        let mut rich = RichStore::new();

        // Seed with an Image block, a Video block, and a Nodetto-style Drawing Canvas block
        let at = doc.len();
        rich.insert_element(
            &mut doc,
            at,
            ElementDisplay::Block,
            MediaKind::Image {
                src: "assets/architecture-preview.png".to_string(),
                alt: "Embedded Image Block (U+FFFC anchor)".to_string(),
            },
            ElementMetrics::clamped(480.0, 140.0, 140.0),
        );
        let at = doc.len();
        rich.insert_element(
            &mut doc,
            at,
            ElementDisplay::Block,
            MediaKind::Video {
                src: "assets/emaki-demo.mp4".to_string(),
                poster: Some("Emaki GPUI Demo Reel".to_string()),
                duration_ms: 42_000,
                playing: false,
                position_ms: 12_500,
            },
            ElementMetrics::clamped(480.0, 120.0, 120.0),
        );
        let canvas_id = 1;
        let at = doc.len();
        rich.insert_element(
            &mut doc,
            at,
            ElementDisplay::Block,
            MediaKind::Canvas {
                canvas_id,
                title: "Architecture Sketch (Nodetto-style Canvas)".to_string(),
            },
            ElementMetrics::clamped(640.0, 280.0, 280.0),
        );
        let canvas_entity = cx.new(|_| DrawCanvasView::new(canvas_id, "Architecture Sketch"));

        Self {
            editor_state,
            doc,
            rich,
            canvases: vec![(canvas_id, canvas_entity)],
            next_canvas_id: 2,
        }
    }

    fn insert_image(&mut self, cx: &mut Context<Self>) {
        let count = self.rich.elements().len() + 1;
        let at = self.doc.len();
        self.rich.insert_element(
            &mut self.doc,
            at,
            ElementDisplay::Block,
            MediaKind::Image {
                src: format!("image-{count}.png"),
                alt: format!("Embedded Image #{count}"),
            },
            ElementMetrics::clamped(480.0, 140.0, 140.0),
        );
        cx.notify();
    }

    fn insert_video(&mut self, cx: &mut Context<Self>) {
        let count = self.rich.elements().len() + 1;
        let at = self.doc.len();
        self.rich.insert_element(
            &mut self.doc,
            at,
            ElementDisplay::Block,
            MediaKind::Video {
                src: format!("clip-{count}.mp4"),
                poster: Some(format!("Embedded Video #{count}")),
                duration_ms: 60_000,
                playing: false,
                position_ms: 0,
            },
            ElementMetrics::clamped(480.0, 120.0, 120.0),
        );
        cx.notify();
    }

    fn insert_canvas(&mut self, cx: &mut Context<Self>) {
        let id = self.next_canvas_id;
        self.next_canvas_id += 1;
        let title = format!("Drawing Canvas #{id}");
        let at = self.doc.len();
        self.rich.insert_element(
            &mut self.doc,
            at,
            ElementDisplay::Block,
            MediaKind::Canvas {
                canvas_id: id,
                title: title.clone(),
            },
            ElementMetrics::clamped(640.0, 280.0, 280.0),
        );
        let view = cx.new(|_| DrawCanvasView::new(id, title));
        self.canvases.push((id, view));
        cx.notify();
    }
}

impl Render for RichMediaView {
    fn render(&mut self, _window: &mut Window, cx: &mut Context<Self>) -> impl IntoElement {
        let card_bg = to_hsla(Rgba::new(0.08, 0.10, 0.14, 1.0));
        let border = to_hsla(Rgba::new(0.20, 0.26, 0.35, 1.0));
        let fg = to_hsla(Rgba::from_u8(216, 222, 233, 255));
        let muted = to_hsla(Rgba::from_u8(136, 148, 168, 255));
        let accent = to_hsla(Rgba::from_u8(136, 192, 208, 255));

        let elements = self.rich.elements().to_vec();

        div()
            .size_full()
            .flex()
            .flex_col()
            .gap(px(10.0))
            .p(px(12.0))
            .overflow_hidden()
            .child(
                // Rich formatting & media insertion toolbar
                div()
                    .flex()
                    .items_center()
                    .gap(px(8.0))
                    .child(
                        Button::new("rich-add-img")
                            .label("+ Image")
                            .xsmall()
                            .secondary()
                            .on_click(cx.listener(|this, _, _, cx| this.insert_image(cx))),
                    )
                    .child(
                        Button::new("rich-add-vid")
                            .label("+ Video")
                            .xsmall()
                            .secondary()
                            .on_click(cx.listener(|this, _, _, cx| this.insert_video(cx))),
                    )
                    .child(
                        Button::new("rich-add-canvas")
                            .label("+ Drawing Canvas")
                            .xsmall()
                            .primary()
                            .on_click(cx.listener(|this, _, _, cx| this.insert_canvas(cx))),
                    )
                    .child(
                        div()
                            .text_size(px(12.0))
                            .text_color(muted)
                            .child(format!("{} embedded rich block(s)", elements.len())),
                    ),
            )
            .child(
                // Rich prose editor (powered by GPUI Kit Editor)
                div()
                    .w_full()
                    .h(px(160.0))
                    .child(Editor::new(&self.editor_state).h(px(160.0))),
            )
            .child(
                // Embedded rich media & canvas blocks
                div()
                    .flex_1()
                    .w_full()
                    .flex()
                    .flex_col()
                    .gap(px(10.0))
                    .overflow_hidden()
                    .children(elements.into_iter().map(|el| {
                        match el.media {
                            MediaKind::Image { src, alt } => div()
                                .w_full()
                                .p(px(10.0))
                                .rounded(px(8.0))
                                .bg(card_bg)
                                .border_1()
                                .border_color(border)
                                .flex()
                                .items_center()
                                .justify_between()
                                .child(
                                    div()
                                        .flex()
                                        .flex_col()
                                        .gap(px(2.0))
                                        .child(
                                            div()
                                                .text_size(px(13.0))
                                                .text_color(fg)
                                                .child(format!("[IMG] {alt}")),
                                        )
                                        .child(div().text_size(px(11.0)).text_color(muted).child(
                                            format!(
                                                "src: {src}  |  {}x{} px  |  anchor offset: {}",
                                                el.metrics.width as u32,
                                                el.metrics.height as u32,
                                                el.pos
                                            ),
                                        )),
                                )
                                .child(
                                    div()
                                        .px(px(8.0))
                                        .py(px(4.0))
                                        .rounded(px(4.0))
                                        .bg(to_hsla(Rgba::new(0.14, 0.22, 0.30, 1.0)))
                                        .text_size(px(11.0))
                                        .text_color(accent)
                                        .child("Image Block"),
                                )
                                .into_any_element(),
                            MediaKind::Video {
                                src,
                                poster,
                                duration_ms,
                                playing,
                                position_ms,
                            } => {
                                let el_id = el.id;
                                let pct = if duration_ms > 0 {
                                    (position_ms as f32 / duration_ms as f32).clamp(0.0, 1.0)
                                } else {
                                    0.0
                                };
                                let label = poster.unwrap_or_else(|| src.clone());
                                div()
                                    .w_full()
                                    .p(px(10.0))
                                    .rounded(px(8.0))
                                    .bg(card_bg)
                                    .border_1()
                                    .border_color(border)
                                    .flex()
                                    .flex_col()
                                    .gap(px(6.0))
                                    .child(
                                        div()
                                            .flex()
                                            .items_center()
                                            .justify_between()
                                            .child(
                                                div()
                                                    .text_size(px(13.0))
                                                    .text_color(fg)
                                                    .child(format!("[VIDEO] {label} ({src})")),
                                            )
                                            .child(
                                                div()
                                                    .flex()
                                                    .items_center()
                                                    .gap(px(6.0))
                                                    .child(
                                                        Button::new(("vid-play", el_id))
                                                            .label(if playing {
                                                                "Pause"
                                                            } else {
                                                                "Play"
                                                            })
                                                            .xsmall()
                                                            .primary()
                                                            .on_click(cx.listener(
                                                                move |this, _, _, cx| {
                                                                    this.rich
                                                                        .toggle_video_playback(
                                                                            el_id,
                                                                        );
                                                                    cx.notify();
                                                                },
                                                            )),
                                                    )
                                                    .child(
                                                        Button::new(("vid-fwd", el_id))
                                                            .label("+5s")
                                                            .xsmall()
                                                            .ghost()
                                                            .on_click(cx.listener(
                                                                move |this, _, _, cx| {
                                                                    this.rich.seek_video(
                                                                        el_id,
                                                                        position_ms + 5_000,
                                                                    );
                                                                    cx.notify();
                                                                },
                                                            )),
                                                    ),
                                            ),
                                    )
                                    .child(
                                        // Timeline scrubber bar
                                        div()
                                            .w_full()
                                            .h(px(6.0))
                                            .rounded(px(3.0))
                                            .bg(to_hsla(Rgba::new(0.14, 0.18, 0.25, 1.0)))
                                            .child(
                                                div()
                                                    .h_full()
                                                    .w(px(pct * 400.0))
                                                    .rounded(px(3.0))
                                                    .bg(accent),
                                            ),
                                    )
                                    .child(div().text_size(px(11.0)).text_color(muted).child(
                                        format!(
                                            "{:.1}s / {:.1}s  |  {}",
                                            position_ms as f32 / 1000.0,
                                            duration_ms as f32 / 1000.0,
                                            if playing { "Playing" } else { "Paused" }
                                        ),
                                    ))
                                    .into_any_element()
                            }
                            MediaKind::Canvas { canvas_id, title } => {
                                let view = self
                                    .canvases
                                    .iter()
                                    .find(|(id, _)| *id == canvas_id)
                                    .map(|(_, v)| v.clone());
                                div()
                                    .w_full()
                                    .flex()
                                    .flex_col()
                                    .gap(px(4.0))
                                    .child(
                                        div()
                                            .text_size(px(12.0))
                                            .text_color(accent)
                                            .child(format!("[CANVAS] {title}")),
                                    )
                                    .children(view)
                                    .into_any_element()
                            }
                            MediaKind::Custom { kind, .. } => div().child(kind).into_any_element(),
                        }
                    })),
            )
    }
}
