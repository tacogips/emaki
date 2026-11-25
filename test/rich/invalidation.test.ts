import { EditorState, Text } from '@codemirror/state';
import { describe, expect, it, vi } from 'vitest';
import { createInvalidationQueue } from '../../src/rich/invalidation';
import { createRichStore } from '../../src/rich/store';
import type { RichBridge } from '../../src/types';

function setup(doc: string) {
  const store = createRichStore({ isElementType: () => false, isInclusive: () => true });
  const state = EditorState.create({ doc, extensions: store.extension });
  const queue = createInvalidationQueue();
  const invalidateLines = vi.fn();
  const bridge = { invalidateLines } as unknown as RichBridge;
  return { store, state, queue, invalidateLines, bridge };
}

describe('rich invalidation queue', () => {
  it('includes a trailing empty line in a whole-document invalidation', () => {
    const { state, queue, bridge, invalidateLines } = setup('a\n');
    queue.add(0, state.doc.length);
    queue.flush(state.doc, state, null, bridge);
    expect(invalidateLines).toHaveBeenCalledWith(0, 1);
  });
  it('maps pending entries through later edits without discarding them', () => {
    const { state, store, queue, bridge, invalidateLines } = setup('a\nb');
    queue.add(0, 1);
    const tr = state.update({ changes: { from: 2, insert: 'x' } });
    queue.noteTransaction(tr, store);
    queue.flush(tr.state.doc, tr.state, null, bridge);
    expect(invalidateLines).toHaveBeenCalledWith(0, 0);
    queue.flush(tr.state.doc, tr.state, null, bridge);
    expect(invalidateLines).toHaveBeenCalledTimes(1);
  });
  it('invalidates the line changed by a format-only transaction', () => {
    const { state, store, queue, bridge, invalidateLines } = setup('a\nb');
    const tr = state.update({ effects: store.effects.inline('color', 2, 3, 'red') });
    expect(queue.noteTransaction(tr, store)).toBe(true);
    queue.flush(tr.state.doc, tr.state, null, bridge);
    expect(invalidateLines).toHaveBeenCalledWith(1, 1);
  });
  it('uses new document coordinates for mixed text and format transactions', () => {
    const { state, store, queue, bridge, invalidateLines } = setup('a\nb');
    const tr = state.update({ changes: { from: 0, insert: '\n' }, effects: store.effects.inline('color', 3, 4, 'red') });
    queue.noteTransaction(tr, store);
    queue.flush(tr.state.doc, tr.state, null, bridge);
    expect(invalidateLines).toHaveBeenCalledWith(2, 2);
  });
  it('maps pending entries into composition and retains them without a range', () => {
    const { state, queue, bridge, invalidateLines } = setup('a\nb');
    queue.add(2, 3);
    const doc = Text.of(['a', 'x', 'b']);
    queue.flush(doc, state, null, bridge);
    expect(invalidateLines).not.toHaveBeenCalled();
    queue.flush(doc, state, { from: 2, to: 2 }, bridge);
    expect(invalidateLines).toHaveBeenCalledWith(1, 2);
  });
});
