//! Rich text editor model with inline styles, block layouts, and embedded media elements
//! (Image, Video, Nodetto-style DrawingCanvas) anchored at U+FFFC placeholders.
//! Ported from `proofs/Emaki/Rich.lean` and `src/rich/*`.

use std::collections::BTreeMap;

use crate::doc::{Assoc, Document, Edit};
use crate::palette::Rgba;

mod persist;
mod playback;
pub use persist::{DocEnvelope, PersistError, from_json, to_json};
pub use playback::{MediaPlayback, PlaybackState};

/// Object Replacement Character U+FFFC used as anchor for embedded rich elements.
pub const OBJECT_REPLACEMENT_CHAR: char = '\u{FFFC}';

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ElementDisplay {
    Inline,
    Block,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum MediaKind {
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
    Canvas {
        canvas_id: u64,
        title: String,
    },
    Custom {
        kind: String,
        payload: String,
    },
}

/// Element dimensions clamped to `README.md` §emaki/rich bounds (`1..=4000` x `1..=10000`).
#[derive(Debug, Clone, Copy, PartialEq)]
pub struct ElementMetrics {
    pub width: f32,
    pub height: f32,
    pub ascent: f32,
}

impl ElementMetrics {
    pub fn clamped(width: f32, height: f32, ascent: f32) -> Self {
        let w = width.clamp(1.0, 4000.0);
        let h = height.clamp(1.0, 10000.0);
        let a = ascent.clamp(0.0, h);
        Self {
            width: w,
            height: h,
            ascent: a,
        }
    }
}

/// Inline rich style span over byte range `[from, to)`.
#[derive(Debug, Clone, PartialEq)]
pub struct RichSpan {
    pub from: usize,
    pub to: usize,
    pub inclusive: bool,
    pub bold: Option<bool>,
    pub italic: Option<bool>,
    pub underline: Option<bool>,
    pub strike: Option<bool>,
    pub font_size: Option<f32>,
    pub color: Option<Rgba>,
    pub highlight: Option<Rgba>,
}

impl RichSpan {
    pub fn map_through(&self, edit: &Edit) -> Option<Self> {
        let from = edit.map_pos(Assoc::After, self.from);
        let to_assoc = if self.inclusive {
            Assoc::After
        } else {
            Assoc::Before
        };
        let to = edit.map_pos(to_assoc, self.to);
        if from >= to {
            return None;
        }
        Some(Self {
            from,
            to,
            ..self.clone()
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub enum BlockAlign {
    #[default]
    Left,
    Center,
    Right,
    Justify,
}

#[derive(Debug, Clone, Copy, PartialEq)]
pub struct BlockLayout {
    pub align: BlockAlign,
    pub indent: f32,
    pub space_before: f32,
    pub space_after: f32,
    pub heading_level: u8,
    pub background: Option<Rgba>,
}

impl Default for BlockLayout {
    fn default() -> Self {
        Self {
            align: BlockAlign::Left,
            indent: 0.0,
            space_before: 0.0,
            space_after: 0.0,
            heading_level: 0,
            background: None,
        }
    }
}

impl BlockLayout {
    pub fn clamped(self) -> Self {
        Self {
            align: self.align,
            indent: self.indent.clamp(0.0, 4000.0),
            space_before: self.space_before.clamp(0.0, 4000.0),
            space_after: self.space_after.clamp(0.0, 4000.0),
            heading_level: self.heading_level.min(6),
            background: self.background,
        }
    }
}

#[derive(Debug, Clone, PartialEq)]
pub struct RichElement {
    pub id: u64,
    pub pos: usize,
    pub display: ElementDisplay,
    pub media: MediaKind,
    pub metrics: ElementMetrics,
}

impl RichElement {
    pub fn map_through(&self, edit: &Edit) -> Option<Self> {
        if edit.from <= self.pos && self.pos < edit.to {
            return None;
        }
        Some(Self {
            pos: edit.map_pos(Assoc::After, self.pos),
            ..self.clone()
        })
    }
}

/// Rich document store tracking inline spans, block layouts, and embedded media elements.
#[derive(Debug, Clone, Default)]
pub struct RichStore {
    spans: Vec<RichSpan>,
    blocks: BTreeMap<usize, BlockLayout>,
    elements: Vec<RichElement>,
    next_id: u64,
    playback: BTreeMap<u64, MediaPlayback>,
}

impl RichStore {
    pub fn new() -> Self {
        Self {
            spans: Vec::new(),
            blocks: BTreeMap::new(),
            elements: Vec::new(),
            next_id: 1,
            playback: BTreeMap::new(),
        }
    }

    pub fn spans(&self) -> &[RichSpan] {
        &self.spans
    }

    pub fn block(&self, line: usize) -> BlockLayout {
        self.blocks.get(&line).copied().unwrap_or_default()
    }

    pub fn elements(&self) -> &[RichElement] {
        &self.elements
    }

    pub fn playback(&self, id: u64) -> Option<&MediaPlayback> {
        self.playback.get(&id)
    }

    pub fn playback_mut(&mut self, id: u64) -> Option<&mut MediaPlayback> {
        self.playback.get_mut(&id)
    }

    pub fn elements_mut(&mut self) -> &mut Vec<RichElement> {
        &mut self.elements
    }

    pub fn add_span(&mut self, mut span: RichSpan, doc_len: usize) {
        if span.from < span.to && span.to <= doc_len {
            if let Some(sz) = span.font_size {
                span.font_size = Some(sz.clamp(1.0, 400.0));
            }
            self.spans.push(span);
        }
    }

    pub fn set_block(&mut self, line: usize, layout: BlockLayout) {
        self.blocks.insert(line, layout.clamped());
    }

    /// Insert an embedded media element at `pos` (inserting U+FFFC into `doc`).
    pub fn insert_element(
        &mut self,
        doc: &mut Document,
        pos: usize,
        display: ElementDisplay,
        media: MediaKind,
        metrics: ElementMetrics,
    ) -> u64 {
        let pos = doc.clamp_char_boundary(pos);
        let placeholder = OBJECT_REPLACEMENT_CHAR.to_string();
        let edit = Edit::new(pos, pos, placeholder);
        doc.apply_edit(&edit);
        self.map_through_edit(&edit);
        let id = self.next_id;
        self.next_id += 1;
        if matches!(media, MediaKind::Video { .. }) {
            self.playback.insert(id, MediaPlayback::default());
        }
        self.elements.push(RichElement {
            id,
            pos,
            display,
            media,
            metrics,
        });
        id
    }

    pub fn map_through_edit(&mut self, edit: &Edit) {
        self.spans = self
            .spans
            .iter()
            .filter_map(|s| s.map_through(edit))
            .collect();
        self.elements = self
            .elements
            .iter()
            .filter_map(|el| el.map_through(edit))
            .collect();
        self.playback
            .retain(|id, _| self.elements.iter().any(|el| el.id == *id));
    }

    /// Toggle play/pause on an embedded video element.
    pub fn toggle_video_playback(&mut self, element_id: u64) -> bool {
        for el in &mut self.elements {
            if el.id == element_id
                && let MediaKind::Video { playing, .. } = &mut el.media
            {
                *playing = !*playing;
                return *playing;
            }
        }
        false
    }

    /// Seek an embedded video element to `position_ms`.
    pub fn seek_video(&mut self, element_id: u64, position_ms: u64) {
        for el in &mut self.elements {
            if el.id == element_id
                && let MediaKind::Video {
                    duration_ms,
                    position_ms: pos,
                    ..
                } = &mut el.media
            {
                *pos = position_ms.min(*duration_ms);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn rich_video_playback_side_table_tracks_removal() {
        let mut store = RichStore::new();
        let mut doc = Document::new("");
        let id = store.insert_element(
            &mut doc,
            0,
            ElementDisplay::Inline,
            MediaKind::Video {
                src: "v".into(),
                poster: None,
                duration_ms: 100,
                playing: false,
                position_ms: 0,
            },
            ElementMetrics::clamped(10.0, 10.0, 5.0),
        );
        assert_eq!(store.playback(id).unwrap().state, PlaybackState::Unloaded);
        store.playback_mut(id).unwrap().loaded(100, 10);
        store.map_through_edit(&Edit::new(
            0,
            OBJECT_REPLACEMENT_CHAR.len_utf8(),
            String::new(),
        ));
        assert!(store.playback(id).is_none());
    }

    #[test]
    fn rich_elements_anchor_at_ufffc_and_map_through_edits() {
        let mut doc = Document::new("Hello world\n");
        let mut rich = RichStore::new();
        let img_id = rich.insert_element(
            &mut doc,
            6,
            ElementDisplay::Block,
            MediaKind::Image {
                src: "diagram.png".into(),
                alt: "Architecture".into(),
            },
            ElementMetrics::clamped(320.0, 200.0, 200.0),
        );
        let el = rich.elements().iter().find(|e| e.id == img_id).unwrap();
        assert_eq!(
            doc.as_str()[el.pos..].chars().next(),
            Some(OBJECT_REPLACEMENT_CHAR)
        );

        // Insert text before the placeholder -> anchor shifts right
        let edit = Edit::new(0, 0, "Prefix: ");
        doc.apply_edit(&edit);
        rich.map_through_edit(&edit);
        let el = rich.elements().iter().find(|e| e.id == img_id).unwrap();
        assert_eq!(el.pos, 14);
        assert_eq!(
            doc.as_str()[el.pos..].chars().next(),
            Some(OBJECT_REPLACEMENT_CHAR)
        );
    }
}
