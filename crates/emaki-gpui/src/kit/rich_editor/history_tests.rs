use super::*;
use emaki_core::{
    doc::{Document, Selection},
    history::{History, HistoryEntry},
    rich::{BlockAlign, BlockLayout, ElementDisplay, ElementMetrics, MediaKind},
};

fn text_count(entries: &VecDeque<RichEntry>) -> usize {
    entries.iter().filter(|entry| entry.is_text()).count()
}

fn assert_depths(rich: &RichHistory, core: &History) {
    assert!(text_count(&rich.undo) <= core.undo_depth());
    assert!(text_count(&rich.redo) <= core.redo_depth());
}

fn push_text(
    rich: &mut RichHistory,
    core: &mut History,
    before_text: &str,
    after_text: &str,
    before: RichStore,
    after: RichStore,
    edit: &Edit,
) {
    assert!(edit_pushes_history(true, true, edit));
    core.push(HistoryEntry::new(
        before_text.into(),
        after_text.into(),
        Selection::cursor(0),
        Selection::cursor(0),
    ));
    rich.push(RichEntry::Text { before, after });
    rich.reconcile(core.undo_depth(), core.redo_depth());
    assert_depths(rich, core);
}

fn transition(
    rich: &mut RichHistory,
    core: &mut History,
    text: &mut String,
    store: &mut RichStore,
    undo: bool,
) -> bool {
    let entry = if undo {
        rich.undo.pop_back()
    } else {
        rich.redo.pop_back()
    };
    let Some(entry) = entry else { return false };
    if entry.is_text() {
        let core_entry = if undo { core.undo() } else { core.redo() }.expect("paired core entry");
        *text = if undo {
            core_entry.before_doc
        } else {
            core_entry.after_doc
        };
    }
    *store = if undo { entry.before() } else { entry.after() }.clone();
    if undo {
        rich.redo.push_back(entry)
    } else {
        rich.undo.push_back(entry)
    }
    rich.reconcile(core.undo_depth(), core.redo_depth());
    assert_depths(rich, core);
    true
}

#[test]
fn same_cost_eviction_keeps_latest_snapshot_even_when_depth_is_unchanged() {
    let mut rich = RichHistory::default();
    let mut core = History::new(160);
    let initial = RichStore::new();
    let mut anchored = initial.clone();
    let mut doc = Document::new("defgh");
    anchored.insert_element(
        &mut doc,
        0,
        ElementDisplay::Inline,
        MediaKind::Image {
            src: "image".into(),
            alt: "".into(),
        },
        ElementMetrics::clamped(10.0, 10.0, 10.0),
    );
    assert_eq!(doc.as_str(), "\u{fffc}defgh");
    let mut removed = anchored.clone();
    let b = Edit::new(0, 3, "abc");
    removed.map_through_edit(&b);
    assert!(removed.elements().is_empty());
    push_text(
        &mut rich,
        &mut core,
        "abcdefgh",
        doc.as_str(),
        initial,
        anchored.clone(),
        &Edit::new(0, 3, "\u{fffc}"),
    );
    push_text(
        &mut rich,
        &mut core,
        doc.as_str(),
        "abcdefgh",
        anchored,
        removed.clone(),
        &b,
    );
    assert_eq!(core.undo_depth(), 1);
    assert_eq!(core.total_bytes(), 144);
    push_text(
        &mut rich,
        &mut core,
        "abcdefgh",
        "abcdefgX",
        removed.clone(),
        removed.clone(),
        &Edit::new(7, 8, "X"),
    );
    assert_eq!(core.undo_depth(), 1);
    assert_eq!(core.total_bytes(), 144);
    assert_eq!(text_count(&rich.undo), 1);
    let mut text = "abcdefgX".to_string();
    let mut store = removed;
    assert!(transition(
        &mut rich, &mut core, &mut text, &mut store, true
    ));
    assert_eq!(text, "abcdefgh");
    assert!(store.elements().is_empty());
    assert!(!transition(
        &mut rich, &mut core, &mut text, &mut store, true
    ));
    assert_eq!(text, "abcdefgh");
    assert!(store.elements().is_empty());
    assert!(transition(
        &mut rich, &mut core, &mut text, &mut store, false
    ));
    assert_eq!(text, "abcdefgX");
    assert!(store.elements().is_empty());
    assert!(transition(
        &mut rich, &mut core, &mut text, &mut store, true
    ));
    assert_eq!(text, "abcdefgh");
    assert!(store.elements().is_empty());
}

#[test]
fn formatting_clears_rich_redo_without_replaying_core_redo() {
    let mut rich = RichHistory::default();
    let mut core = History::new(1000);
    let before = RichStore::new();
    push_text(
        &mut rich,
        &mut core,
        "word",
        "Xword",
        before.clone(),
        before.clone(),
        &Edit::new(0, 0, "X"),
    );
    let mut text = "Xword".into();
    let mut store = before.clone();
    assert!(transition(
        &mut rich, &mut core, &mut text, &mut store, true
    ));
    assert_eq!(core.redo_depth(), 1);
    store.set_block(
        0,
        BlockLayout {
            align: BlockAlign::Center,
            ..Default::default()
        },
    );
    rich.record_format(before, store.clone());
    assert!(rich.redo.is_empty());
    assert!(!transition(
        &mut rich, &mut core, &mut text, &mut store, false
    ));
    assert_eq!(text, "word");
    assert_eq!(core.redo_depth(), 1);
}

#[test]
fn rich_history_caps_format_entries() {
    let mut rich = RichHistory::default();
    for _ in 0..RICH_HISTORY_MAX_ENTRIES + 1 {
        rich.record_format(RichStore::new(), RichStore::new());
    }
    assert_eq!(rich.undo.len(), RICH_HISTORY_MAX_ENTRIES);
}
