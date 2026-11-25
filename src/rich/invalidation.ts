import { ChangeSet, type EditorState, type Text, type Transaction } from '@codemirror/state';
import type { RichBridge } from '../types';
import type { createRichStore } from './store';

type Store = ReturnType<typeof createRichStore>;
type Range = { from: number; to: number };

export function createInvalidationQueue() {
  let entries: Range[] = [];
  return {
    add(from: number, to: number): void { entries.push({ from, to }); },
    noteTransaction(tr: Transaction, store: Store): boolean {
      entries = entries.map(({ from, to }) => ({ from: tr.changes.mapPos(from, -1), to: tr.changes.mapPos(to, 1) }));
      if (tr.startState.field(store.field) === tr.state.field(store.field)) return false;
      const ranges = store.invalidationRanges(tr);
      entries.push(...ranges);
      return ranges.length > 0;
    },
    flush(doc: Text, state: EditorState, compositionRange: Range | null, bridge: RichBridge): void {
      if (!entries.length) return;
      let ranges = entries;
      if (doc !== state.doc) {
        if (!compositionRange) return;
        const { from, to } = compositionRange;
        const insertLen = doc.length - state.doc.length + to - from;
        const changes = ChangeSet.of({ from, to, insert: doc.sliceString(from, from + insertLen) }, state.doc.length);
        ranges = entries.map(range => ({ from: changes.mapPos(range.from, -1), to: changes.mapPos(range.to, 1) }));
      }
      const lines = ranges.map(({ from, to }) => ({
        from: doc.lineAt(from).number - 1,
        to: doc.lineAt(to).number - 1,
      })).sort((a, b) => a.from - b.from || a.to - b.to);
      const merged: Range[] = [];
      for (const line of lines) {
        const last = merged[merged.length - 1];
        if (last && line.from <= last.to + 1) last.to = Math.max(last.to, line.to);
        else merged.push({ ...line });
      }
      for (const range of merged) bridge.invalidateLines(range.from, range.to);
      entries = [];
    },
  };
}
