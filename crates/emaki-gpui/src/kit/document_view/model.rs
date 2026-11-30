//! Display-free stream indexing, search and scroll anchoring.
use emaki_core::{
    decor::{Mark, MarkStyle},
    editor::EditorEngine,
    palette::Rgba,
    stream::StreamState,
};

use crate::kit::layout::{LayoutInputs, SurfaceState};

#[derive(Debug, Clone)]
struct Block {
    id: u64,
    start: usize,
    first_line: usize,
    line_count: usize,
    text: String,
}

#[derive(Debug, Default)]
pub(super) struct BlockTable {
    blocks: Vec<Block>,
}

impl BlockTable {
    pub(super) fn from_stream(stream: &StreamState) -> (String, Self) {
        let mut text = String::new();
        let mut blocks = Vec::with_capacity(stream.entries.len());
        let mut line = 0;
        for entry in &stream.entries {
            if !blocks.is_empty() {
                text.push('\n');
            }
            let start = text.len();
            let line_count = entry.content.bytes().filter(|&b| b == b'\n').count() + 1;
            blocks.push(Block {
                id: entry.id,
                start,
                first_line: line,
                line_count,
                text: entry.content.clone(),
            });
            text.push_str(&entry.content);
            line += line_count;
        }
        (text, Self { blocks })
    }

    pub(super) fn block_of(&self, line: usize) -> Option<(u64, usize)> {
        self.blocks
            .iter()
            .find(|block| line >= block.first_line && line - block.first_line < block.line_count)
            .map(|block| (block.id, block.start))
    }

    pub(super) fn text(&self, id: u64) -> Option<&str> {
        self.blocks
            .iter()
            .find(|block| block.id == id)
            .map(|block| block.text.as_str())
    }

    pub(super) fn last_line(&self, id: u64) -> Option<usize> {
        self.blocks
            .iter()
            .find(|block| block.id == id)
            .map(|block| block.first_line + block.line_count - 1)
    }
}

#[derive(Debug, Clone, Copy)]
pub(super) struct ScrollAnchor {
    at_bottom: bool,
    line: usize,
    offset: f32,
    entry_line: Option<(u64, usize)>,
}

pub(super) fn capture_anchor(engine: &EditorEngine, table: &BlockTable) -> ScrollAnchor {
    let top = engine.scroll_top();
    let heights = engine.heightmap();
    let (line, _) = heights.line_at_height(top);
    ScrollAnchor {
        at_bottom: top + engine.viewport_height() >= heights.total_height() - 0.5,
        line,
        offset: top - heights.line_start(line),
        entry_line: table
            .blocks
            .iter()
            .find(|b| line >= b.first_line && line - b.first_line < b.line_count)
            .map(|b| (b.id, line - b.first_line)),
    }
}

pub(super) fn restore_anchor(engine: &mut EditorEngine, table: &BlockTable, anchor: ScrollAnchor) {
    let heights = engine.heightmap();
    let target = if anchor.at_bottom {
        heights.total_height() - engine.viewport_height()
    } else {
        let line = anchor
            .entry_line
            .and_then(|(id, relative)| {
                table
                    .blocks
                    .iter()
                    .find(|b| b.id == id)
                    .map(|b| b.first_line + relative.min(b.line_count - 1))
            })
            .unwrap_or(anchor.line);
        heights.line_start(line.min(heights.line_count().saturating_sub(1))) + anchor.offset
    };
    engine.scroll_to(target);
}

pub(super) fn search_marks(text: &str, query: &str) -> Vec<Mark> {
    if query.is_empty() {
        return Vec::new();
    }
    text.match_indices(query)
        .map(|(start, matched)| {
            Mark::new(
                start,
                start + matched.len(),
                MarkStyle {
                    background: Some(Rgba::from_u8(255, 214, 64, 128)),
                    ..Default::default()
                },
            )
        })
        .collect()
}

pub(super) fn revision_text(
    surface: &SurfaceState,
    live: &LayoutInputs,
    revision: u64,
    text: Option<&str>,
) -> Option<String> {
    surface
        .is_current(revision, live)
        .then(|| text.map(str::to_owned))
        .flatten()
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::kit::layout::IRect;
    use emaki_core::{
        editor::EditorConfig,
        stream::{StreamEntry, StreamRole},
    };

    #[test]
    fn stream_offsets_map_utf8_and_multiline_entries() {
        let stream = StreamState {
            entries: vec![
                StreamEntry {
                    id: 1,
                    role: StreamRole::User,
                    content: "ab".into(),
                    streaming: false,
                },
                StreamEntry {
                    id: 2,
                    role: StreamRole::Assistant,
                    content: "😀c\n猫".into(),
                    streaming: true,
                },
            ],
            ..Default::default()
        };
        let (text, table) = BlockTable::from_stream(&stream);
        assert_eq!(text, "ab\n😀c\n猫");
        assert_eq!(table.block_of(0), Some((1, 0)));
        assert_eq!(table.block_of(1), Some((2, 3)));
        assert_eq!(table.block_of(2), Some((2, 3)));
        assert_eq!(table.block_of(3), None);
        assert_eq!(table.text(2), Some("😀c\n猫"));
        assert_eq!(table.last_line(1), Some(0));
        assert_eq!(table.last_line(2), Some(2));
        assert_eq!(table.last_line(99), None);
    }

    #[test]
    fn stream_scroll_preserves_bottom_or_top_line() {
        let mut engine = EditorEngine::new(
            (0..20).map(|i| format!("{i}\n")).collect::<String>(),
            EditorConfig::default(),
        );
        engine.set_viewport_height(40.0);
        engine.scroll_to(f32::MAX);
        let table = BlockTable::default();
        let bottom = capture_anchor(&engine, &table);
        engine.set_doc((0..30).map(|i| format!("{i}\n")).collect::<String>());
        restore_anchor(&mut engine, &table, bottom);
        assert!(
            (engine.scroll_top() + engine.viewport_height() - engine.heightmap().total_height())
                .abs()
                < 0.01
        );
        engine.scroll_to(engine.heightmap().line_start(4) + 2.0);
        let top = engine.scroll_top();
        let anchor = capture_anchor(&engine, &table);
        engine.set_doc((0..35).map(|i| format!("{i}\n")).collect::<String>());
        restore_anchor(&mut engine, &table, anchor);
        assert_eq!(engine.scroll_top(), top);
    }

    #[test]
    fn anchor_follows_entry_after_earlier_entry_grows() {
        let mut stream = StreamState {
            entries: vec![
                StreamEntry {
                    id: 1,
                    role: StreamRole::Assistant,
                    content: "first".into(),
                    streaming: true,
                },
                StreamEntry {
                    id: 2,
                    role: StreamRole::User,
                    content: "visible\nsecond\nthird\nfourth".into(),
                    streaming: false,
                },
            ],
            ..Default::default()
        };
        let (text, table) = BlockTable::from_stream(&stream);
        let mut engine = EditorEngine::new(text, EditorConfig::default());
        engine.set_viewport_height(20.0);
        engine.scroll_to(engine.heightmap().line_start(1) + 2.0);
        let anchor = capture_anchor(&engine, &table);
        stream.entries[0].content.push_str("\nnew");
        let (text, table) = BlockTable::from_stream(&stream);
        engine.set_doc(text);
        restore_anchor(&mut engine, &table, anchor);
        assert_eq!(engine.scroll_top(), engine.heightmap().line_start(2) + 2.0);
    }

    #[test]
    fn bottom_anchor_reapplied_after_wrapped_height_changes() {
        let mut engine = EditorEngine::new("a\nb\nc", EditorConfig::default());
        engine.set_viewport_height(20.0);
        engine.scroll_to(f32::MAX);
        let table = BlockTable::default();
        let anchor = capture_anchor(&engine, &table);
        engine.set_doc("a\nb\nc a much longer line");
        restore_anchor(&mut engine, &table, anchor);
        engine.heightmap_mut().set_text_heights(&[(2, 80.0)]);
        restore_anchor(&mut engine, &table, anchor);
        assert_eq!(
            engine.scroll_top() + engine.viewport_height(),
            engine.heightmap().total_height()
        );
    }

    #[test]
    fn search_count_and_utf8_offsets() {
        let marks = search_marks("aXa猫a", "a");
        assert_eq!(
            marks.iter().map(|m| (m.from, m.to)).collect::<Vec<_>>(),
            vec![(0, 1), (2, 3), (6, 7)]
        );
        assert!(search_marks("text", "").is_empty());
    }

    #[test]
    fn stale_revision_rejects_block_text() {
        let live = LayoutInputs {
            doc_version: 0,
            scroll_y: 0,
            viewport: IRect {
                x: 0,
                y: 0,
                w: 10,
                h: 10,
            },
            wrap_width: 10,
            fold_version: 0,
            font_key: 0,
            ime_marked_range: None,
        };
        let mut surface = SurfaceState::default();
        let old = surface.publish(live.clone(), 0, vec![], vec![]);
        let current = surface.publish(live.clone(), 0, vec![], vec![]);
        assert_eq!(revision_text(&surface, &live, old, Some("猫")), None);
        assert_eq!(
            revision_text(&surface, &live, current, Some("猫")).as_deref(),
            Some("猫")
        );
        surface.invalidate();
        assert_eq!(revision_text(&surface, &live, current, Some("猫")), None);
    }
}
