import { history, invertedEffects, undo } from '@codemirror/commands';
import { EditorState, StateEffect, Transaction, type ChangeDesc, type TransactionSpec } from '@codemirror/state';
import { describe, expect, it } from 'vitest';
import { createHistoryAdapter } from '../../src/rich/history-adapter';

describe('rich history adapter', () => {
  it('maps a stored inverse through an excluded insertion', () => {
    type Snapshot = { pos: number };
    let adapter: ReturnType<typeof createHistoryAdapter<Snapshot>>;
    const restore = StateEffect.define<Snapshot>({
      map: (value, mapping) => adapter.mapRestore(value, mapping),
    });
    adapter = createHistoryAdapter(
      (effect): effect is StateEffect<Snapshot> => effect.is(restore),
      (value, mapping: ChangeDesc) => ({ pos: mapping.mapPos(value.pos, 1) }),
    );
    let state = EditorState.create({
      doc: 'a',
      extensions: [history(), invertedEffects.of(tr => tr.docChanged ? [restore.of({ pos: 1 })] : [])],
    });
    function dispatch(tr: Transaction) { state = tr.state; adapter.noteTransaction(tr); }
    dispatch(state.update({ changes: { from: 0, to: 1 } }));
    dispatch(state.update({ changes: { from: 0, insert: 'z' }, annotations: Transaction.addToHistory.of(false) }));
    let restored: Snapshot | undefined;
    expect(undo({ state, dispatch: tr => {
      restored = tr.effects.find(effect => effect.is(restore))?.value;
      dispatch(tr);
    } })).toBe(true);
    expect(state.doc.toString()).toBe('za');
    expect(restored).toEqual({ pos: 2 });
  });

  it('rejects an unsupported history layout', () => {
    const adapter = createHistoryAdapter<object>((_effect): _effect is StateEffect<object> => false, value => value);
    const tr = { state: { field: () => ({ done: [], undone: null }) } } as unknown as Transaction;
    expect(() => adapter.noteTransaction(tr)).toThrow('Unsupported CodeMirror history layout');
  });
});

import { ChangeSet } from '@codemirror/state';
import { undoDepth, redoDepth, historyField } from '@codemirror/commands';
import { EditorCore } from '../../src/core/editor-core';
import { createRichStore } from '../../src/rich/store';
import type { Json } from '../../src/rich/types';

const registry = { isElementType: (type: string) => type === 'image', isInclusive: (type: string) => type !== 'exclusive' };
function setup(doc: string) {
  const store = createRichStore(registry);
  const core = new EditorCore({ doc, extensions: store.extension });
  core.onTransaction(tr => store.noteTransaction(tr));
  const dispatch = (effects: ReturnType<typeof store.effects.inline> | ReturnType<typeof store.effects.element> | ReturnType<typeof store.effects.block> | (ReturnType<typeof store.effects.inline> | ReturnType<typeof store.effects.element> | ReturnType<typeof store.effects.block>)[]) => core.dispatch({ effects });
  const initial = (effects: Parameters<typeof dispatch>[0]) => core.dispatch({ effects, annotations: Transaction.addToHistory.of(false) });
  const formats = () => store.toJSON(core.state);
  return { store, core, dispatch, initial, formats };
}
const rich = (type: string, from: number, to: number, value: Json = true) => ({ type, from, to, value });

describe('RichStore inline formats', () => {
  it('sets, splits, merges and removes ranges, and sorts queries and JSON', () => {
    const { store, core, dispatch, formats } = setup('abcd');
    dispatch(store.effects.inline('bold', 0, 4, true));
    dispatch(store.effects.inline('bold', 1, 3, false));
    expect(formats().inline).toEqual([rich('bold', 0, 1), rich('bold', 1, 3, false), rich('bold', 3, 4)]);
    dispatch(store.effects.inline('bold', 1, 3, true));
    expect(formats().inline).toEqual([rich('bold', 0, 4)]);
    dispatch(store.effects.inline('bold', 1, 3, null));
    dispatch(store.effects.inline('color', 0, 1, 'red'));
    expect(formats().inline).toEqual([rich('bold', 0, 1), rich('color', 0, 1, 'red'), rich('bold', 3, 4)]);
    expect(store.inlineIn(core.state, 0, 1)).toEqual([rich('bold', 0, 1), rich('color', 0, 1, 'red')]);
    expect(store.inlineAt(core.state, 1)).toEqual([rich('bold', 0, 1), rich('color', 0, 1, 'red')]);
  });
  it('maps inclusive and non-inclusive typing at the end', () => {
    const { store, core, initial, formats } = setup('a');
    initial([store.effects.inline('bold', 0, 1, true), store.effects.inline('exclusive', 0, 1, true)]);
    core.dispatch({ changes: { from: 1, insert: 'x' } });
    expect(formats().inline).toEqual([rich('bold', 0, 2), rich('exclusive', 0, 1)]);
    expect(core.undo()).toBe(true);
    expect(formats().inline).toEqual([rich('bold', 0, 1), rich('exclusive', 0, 1)]);
  });
  it('freezes a deep copy and rejects non-JSON values', () => {
    const { store, core, dispatch } = setup('a');
    const value = { nested: [1] };
    dispatch(store.effects.inline('color', 0, 1, value));
    value.nested.push(2);
    const saved = store.inlineAt(core.state, 0)[0].value;
    expect(saved).toEqual({ nested: [1] });
    expect(Object.isFrozen(saved)).toBe(true);
    expect(Object.isFrozen((saved as { nested: number[] }).nested)).toBe(true);
    expect(() => dispatch(store.effects.inline('bad', 0, 1, Infinity))).toThrow(RangeError);
  });
});

describe('RichStore elements RT-D01', () => {
  it('keeps adjacent equal images separate with distinct ids', () => {
    const { store, core, dispatch } = setup('\ufffc\ufffc');
    dispatch([store.effects.element('image', 0, 'same'), store.effects.element('image', 1, 'same')]);
    const elements = store.elementsIn(core.state, 0, 2);
    expect(elements).toHaveLength(2);
    expect(elements[0].id).not.toBe(elements[1].id);
  });
  it.each(['x', '\ufffc'])('replacing a placeholder with %s drops only its own record', insert => {
    const { store, core, initial } = setup('\ufffc\ufffc');
    initial([store.effects.element('image', 0, 'a'), store.effects.element('image', 1, 'b')]);
    const second = store.elementAt(core.state, 1);
    core.dispatch({ changes: { from: 0, to: 1, insert } });
    expect(store.elementAt(core.state, 0)).toBeNull();
    expect(store.elementAt(core.state, 1)).toEqual(second);
  });
  it.each([0, 1])('insertion at edge %i preserves element id', pos => {
    const { store, core, initial } = setup('\ufffc');
    initial(store.effects.element('image', 0, 'x'));
    const id = store.elementAt(core.state, 0)?.id;
    core.dispatch({ changes: { from: pos, insert: 'x' } });
    expect(store.elementAt(core.state, pos === 0 ? 1 : 0)?.id).toBe(id);
  });
  it('the last element set at one position wins', () => {
    const { store, core, dispatch } = setup('\ufffc');
    dispatch([store.effects.element('image', 0, 'a'), store.effects.element('image', 0, 'b')]);
    expect(store.elementsIn(core.state, 0, 1)).toHaveLength(1);
    expect(store.elementAt(core.state, 0)?.value).toBe('b');
  });
  it('rejects inline effects for elements and elements on ordinary text', () => {
    const { store, dispatch } = setup('a');
    expect(() => dispatch(store.effects.inline('image', 0, 1, true))).toThrow(RangeError);
    expect(() => dispatch(store.effects.element('image', 0, true))).toThrow('Element must be placed on U+FFFC');
  });
  it('load rejects duplicate element positions', () => {
    const { store, core } = setup('\ufffc');
    expect(() => store.loadSpec(core.state, { version: 1, inline: [], block: [], elements: [{ pos: 0, type: 'image', value: 1 }, { pos: 0, type: 'image', value: 2 }] })).toThrow(RangeError);
  });
});

describe('RichStore load and history RT-D02', () => {
  it('round trips unknown types and a second load clears history when caller resets it', () => {
    const { store, core, formats } = setup('a\ufffc');
    const data = { version: 1 as const, inline: [rich('unknown', 0, 1, 'v')], elements: [{ pos: 1, type: 'unknown-element', value: 'e' }], block: [{ line: 0, type: 'unknown-block', value: 4 }] };
    core.dispatch(store.loadSpec(core.state, data)); core.resetHistory();
    expect(formats()).toEqual(data);
    core.dispatch({ effects: store.effects.inline('bold', 0, 1, true) });
    core.dispatch(store.loadSpec(core.state, data)); core.resetHistory();
    expect(core.undo()).toBe(false); expect(core.redo()).toBe(false); expect(formats()).toEqual(data);
  });
  it('a rejected load leaves state and undo and redo depths unchanged', () => {
    const { store, core, dispatch } = setup('a');
    dispatch(store.effects.inline('bold', 0, 1, true));
    const before = core.state, ud = undoDepth(before), rd = redoDepth(before);
    expect(() => store.loadSpec(before, { version: 1, inline: [], block: [], elements: [{ pos: 0, type: 'image', value: true }] })).toThrow(RangeError);
    expect(core.state).toBe(before); expect(undoDepth(core.state)).toBe(ud); expect(redoDepth(core.state)).toBe(rd);
  });
  it('deleting formatted text restores it on undo and removes it on redo', () => {
    const { store, core, initial, formats } = setup('a'); initial(store.effects.inline('bold', 0, 1, true));
    core.dispatch({ changes: { from: 0, to: 1 } }); expect(formats().inline).toEqual([]);
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('a'); expect(formats().inline).toEqual([rich('bold', 0, 1)]);
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe(''); expect(formats().inline).toEqual([]);
  });
  it('mixed insert-and-format undoes to plain a and redoes bold b', () => {
    const { store, core, formats } = setup('a');
    core.dispatch({ changes: { from: 1, insert: 'b' }, effects: store.effects.inline('bold', 1, 2, true) });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('a'); expect(formats().inline).toEqual([]);
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe('ab'); expect(formats().inline).toEqual([rich('bold', 1, 2)]);
  });
  it('element deletion undo restores the same id', () => {
    const { store, core, initial } = setup('\ufffc'); initial(store.effects.element('image', 0, true));
    const id = store.elementAt(core.state, 0)?.id; core.dispatch({ changes: { from: 0, to: 1 } });
    expect(core.undo()).toBe(true); expect(store.elementAt(core.state, 0)?.id).toBe(id);
  });
  it('excluded insertion after a recorded deletion preserves z and bold a', () => {
    const { store, core, initial, formats } = setup('a'); initial(store.effects.inline('bold', 0, 1, true));
    core.dispatch({ changes: { from: 0, to: 1 } }); core.dispatch({ changes: { from: 0, insert: 'z' }, annotations: Transaction.addToHistory.of(false) });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('za'); expect(formats().inline).toEqual([rich('bold', 1, 2)]);
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe('z'); expect(formats().inline).toEqual([]);
  });
  it('excluded insertion with italic survives repeated undo and redo', () => {
    const { store, core, initial, formats } = setup('a'); initial(store.effects.inline('bold', 0, 1, true));
    core.dispatch({ changes: { from: 0, to: 1 } });
    core.dispatch({ changes: { from: 0, insert: 'z' }, effects: store.effects.inline('italic', 0, 1, true), annotations: Transaction.addToHistory.of(false) });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('za'); expect(formats().inline).toEqual([rich('italic', 0, 1), rich('bold', 1, 2)]);
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe('z'); expect(formats().inline).toEqual([rich('italic', 0, 1)]);
    expect(core.undo()).toBe(true); expect(formats().inline).toEqual([rich('italic', 0, 1), rich('bold', 1, 2)]);
  });
  it('excluded write over historical coverage preserves its value on surviving characters', () => {
    const { store, core, initial, formats } = setup('abc'); initial(store.effects.inline('bold', 0, 3, 'v1'));
    core.dispatch({ changes: { from: 1, to: 2 } });
    core.dispatch({ effects: store.effects.inline('bold', 0, 2, 'v2'), annotations: Transaction.addToHistory.of(false) });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('abc');
    expect(formats().inline).toEqual([rich('bold', 0, 1, 'v2'), rich('bold', 1, 2, 'v1'), rich('bold', 2, 3, 'v2')]);
  });
  it.each([false, true])('excluded color clear %s retains the correct undo and redo values', clear => {
    const { store, core, initial, dispatch, formats } = setup('a'); initial(store.effects.inline('color', 0, 1, 'red'));
    dispatch(store.effects.inline('color', 0, 1, 'blue')); const depth = undoDepth(core.state);
    if (clear) core.dispatch({ effects: store.effects.inline('color', 0, 1, null), annotations: Transaction.addToHistory.of(false) });
    expect(undoDepth(core.state)).toBe(depth);
    expect(core.undo()).toBe(true); expect(formats().inline).toEqual(clear ? [] : [rich('color', 0, 1, 'red')]);
    expect(core.redo()).toBe(true); expect(formats().inline).toEqual(clear ? [] : [rich('color', 0, 1, 'blue')]);
    expect(core.undo()).toBe(true); expect(formats().inline).toEqual(clear ? [] : [rich('color', 0, 1, 'red')]);
  });
  it('partial bold isolated deletion restores exact coverage repeatedly', () => {
    const { store, core, initial, formats } = setup('ab'); initial(store.effects.inline('bold', 0, 1, true));
    core.dispatch({ changes: { from: 1, to: 2 } });
    const hist = core.state.field(historyField) as unknown as { done: { effects: unknown[] }[] };
    expect(hist.done.at(-1)?.effects).toHaveLength(1);
    expect(core.undo()).toBe(true); expect(formats().inline).toEqual([rich('bold', 0, 1)]);
    expect(core.redo()).toBe(true); expect(formats().inline).toEqual([rich('bold', 0, 1)]);
    expect(core.undo()).toBe(true); expect(formats().inline).toEqual([rich('bold', 0, 1)]);
  });
  it('a no-touch edit records no restore effect', () => {
    const { store, core, initial } = setup('abcd'); initial(store.effects.inline('bold', 0, 1, true));
    core.dispatch({ changes: { from: 3, to: 4 } });
    const hist = core.state.field(historyField) as unknown as { done: { effects: unknown[] }[] };
    expect(hist.done.at(-1)?.effects).toHaveLength(0);
  });
  it.each([false, true])('grouped backspaces preserve partial bold=%s', partial => {
    const { store, core, initial, formats } = setup('ab'); initial(store.effects.inline('bold', 0, partial ? 1 : 2, true));
    core.dispatch({ changes: { from: 1, to: 2 }, annotations: Transaction.userEvent.of('delete.backward') });
    core.dispatch({ changes: { from: 0, to: 1 }, annotations: Transaction.userEvent.of('delete.backward') });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('ab'); expect(formats().inline).toEqual([rich('bold', 0, partial ? 1 : 2)]);
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe(''); expect(formats().inline).toEqual([]);
  });
  it('grouped then excluded insertion restores exact text and formatting', () => {
    const { store, core, initial, formats } = setup('ab'); initial(store.effects.inline('bold', 0, 2, true));
    core.dispatch({ changes: { from: 1, to: 2 }, annotations: Transaction.userEvent.of('delete.backward') });
    core.dispatch({ changes: { from: 0, to: 1 }, annotations: Transaction.userEvent.of('delete.backward') });
    core.dispatch({ changes: { from: 0, insert: 'z' }, annotations: Transaction.addToHistory.of(false) });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('zab'); expect(formats().inline).toEqual([rich('bold', 1, 3)]);
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe('z'); expect(formats().inline).toEqual([]);
  });
});

describe('RichStore blocks RT-D03', () => {
  it('true join keeps the earlier heading and undo restores both blocks', () => {
    const { store, core, initial } = setup('a\nb');
    initial([store.effects.block('heading', 0, 1), store.effects.block('list', 2, 'bullet')]);
    core.dispatch({ changes: { from: 1, to: 2 } });
    expect(core.state.doc.toString()).toBe('ab'); expect(store.blockAt(core.state, 0)).toEqual({ heading: 1 });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('a\nb');
    expect(store.blockAt(core.state, 0)).toEqual({ heading: 1 }); expect(store.blockAt(core.state, 1)).toEqual({ list: 'bullet' });
    expect(core.redo()).toBe(true); expect(store.blockAt(core.state, 0)).toEqual({ heading: 1 });
  });
  it('list-only join drops the list and undo restores it', () => {
    const { store, core, initial } = setup('a\nb'); initial(store.effects.block('list', 2, true));
    core.dispatch({ changes: { from: 1, to: 2 } }); expect(store.blockAt(core.state, 0)).toEqual({});
    expect(core.undo()).toBe(true); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
  });
  it.each([
    ['middle', 1, '\n', 0], ['end', 2, '\n', 0], ['start', 0, '\n', 1], ['typing at start', 0, 'x', 0],
  ])('Enter or typing at %s preserves the expected line', (_name, from, insert, line) => {
    const { store, core, initial } = setup('ab'); initial(store.effects.block('heading', 0, 1));
    core.dispatch({ changes: { from, insert } });
    expect(store.blockAt(core.state, line)).toEqual({ heading: 1 });
    if (insert === '\n') expect(store.blockAt(core.state, line === 0 ? 1 : 0)).toEqual({});
  });
  it('replacement with a newline keeps the following line through undo and redo', () => {
    const { store, core, initial } = setup('a\nb'); initial(store.effects.block('list', 2, true));
    core.dispatch({ changes: { from: 0, to: 2, insert: 'long\n' } });
    expect(core.state.doc.toString()).toBe('long\nb'); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('a\nb'); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe('long\nb'); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
  });
  it.each([
    ['single deletion', 'abc', 0, 1, '', 'bc', 0],
    ['single replacement', 'abc', 0, 1, 'A', 'Abc', 0],
    ['middle deletion', 'x\nabc', 2, 3, '', 'x\nbc', 1],
    ['middle replacement', 'x\nabc', 2, 3, 'A', 'x\nAbc', 1],
  ])('first-character %s keeps heading on undo and redo', (_name, doc, from, to, insert, result, line) => {
    const { store, core, initial } = setup(doc); initial(store.effects.block('heading', from, 1));
    core.dispatch({ changes: { from, to, insert } });
    expect(core.state.doc.toString()).toBe(result); expect(store.blockAt(core.state, line)).toEqual({ heading: 1 });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe(doc); expect(store.blockAt(core.state, line)).toEqual({ heading: 1 });
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe(result); expect(store.blockAt(core.state, line)).toEqual({ heading: 1 });
  });
  it('select-all deletion on a single line keeps the heading', () => {
    const { store, core, initial } = setup('abc'); initial(store.effects.block('heading', 0, 1));
    core.dispatch({ changes: { from: 0, to: 3 } }); expect(core.state.doc.toString()).toBe(''); expect(store.blockAt(core.state, 0)).toEqual({ heading: 1 });
  });
  it('whole middle-line deletion keeps the following line format', () => {
    const { store, core, initial } = setup('a\nb\nc'); initial([store.effects.block('list', 2, true), store.effects.block('heading', 4, 1)]);
    core.dispatch({ changes: { from: 2, to: 4 } }); expect(core.state.doc.toString()).toBe('a\nc'); expect(store.blockAt(core.state, 1)).toEqual({ heading: 1 });
  });
  it('typing into an empty heading line preserves its format', () => {
    const { store, core, initial } = setup('\nb'); initial(store.effects.block('heading', 0, 1));
    core.dispatch({ changes: { from: 0, insert: 'x' } }); expect(store.blockAt(core.state, 0)).toEqual({ heading: 1 });
  });
  it('joining an empty line with the next keeps the next line format', () => {
    const { store, core, initial } = setup('\nb'); initial(store.effects.block('list', 1, true));
    core.dispatch({ changes: { from: 0, to: 1 } }); expect(core.state.doc.toString()).toBe('b'); expect(store.blockAt(core.state, 0)).toEqual({ list: true });
  });
  it('excluded block clear on a surviving line wins on repeated undo and redo', () => {
    const { store, core, initial } = setup('a\nbc'); initial(store.effects.block('list', 2, true));
    core.dispatch({ changes: { from: 2, to: 3 } }); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
    const depth = undoDepth(core.state);
    core.dispatch({ effects: store.effects.block('list', 2, null), annotations: Transaction.addToHistory.of(false) });
    expect(undoDepth(core.state)).toBe(depth);
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('a\nbc'); expect(store.blockAt(core.state, 1)).toEqual({});
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe('a\nc'); expect(store.blockAt(core.state, 1)).toEqual({});
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('a\nbc'); expect(store.blockAt(core.state, 1)).toEqual({});
  });
  it.each([
    ['whole line', 'a\nb\nc', 2, 4, 'a\nc'], ['true join', 'a\nb', 1, 2, 'ab'],
  ])('recreated %s restores list on repeated undo', (_name, doc, from, to, after) => {
    const { store, core, initial } = setup(doc); initial(store.effects.block('list', 2, true));
    core.dispatch({ changes: { from, to } }); expect(core.state.doc.toString()).toBe(after);
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe(doc); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe(after);
    expect(core.undo()).toBe(true); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
  });
  it('excluded join after a historical edit keeps the joined line unformatted', () => {
    const { store, core, initial } = setup('a\nb'); initial(store.effects.block('list', 2, true));
    core.dispatch({ changes: { from: 2, to: 3, insert: 'B' } });
    core.dispatch({ changes: { from: 1, to: 2 }, annotations: Transaction.addToHistory.of(false) });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('ab'); expect(store.blockAt(core.state, 0)).toEqual({});
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe('aB'); expect(store.blockAt(core.state, 0)).toEqual({});
  });
  it('excluded prefix on a surviving line retains its list through repeated undo and redo', () => {
    const { store, core, initial } = setup('a\nb'); initial(store.effects.block('list', 2, true));
    core.dispatch({ changes: { from: 2, to: 3, insert: 'B' } });
    core.dispatch({ changes: { from: 2, insert: 'x' }, annotations: Transaction.addToHistory.of(false) });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('a\nxb'); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
    expect(core.redo()).toBe(true); expect(core.state.doc.toString()).toBe('a\nxB'); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
    expect(core.undo()).toBe(true); expect(core.state.doc.toString()).toBe('a\nxb'); expect(store.blockAt(core.state, 1)).toEqual({ list: true });
  });
});

describe('RichStore presentation mapping', () => {
  it('maps preedit before an element and extends inclusive end without changing ids', () => {
    const { store, core, initial } = setup('a\ufffc');
    initial([store.effects.inline('bold', 0, 1, true), store.effects.element('image', 1, true)]);
    const id = store.elementAt(core.state, 1)?.id;
    const changes = ChangeSet.of({ from: 1, insert: 'x' }, core.state.doc.length);
    const mapped = store.mapForPresentation(core.state.field(store.field), changes, changes.apply(core.state.doc));
    expect(mapped.inline).toEqual([rich('bold', 0, 2)]); expect(mapped.elements[0].pos).toBe(2); expect(mapped.elements[0].id).toBe(id);
    expect(store.elementAt(core.state, 1)?.id).toBe(id);
  });
});

describe('rich history adapter mapping pin', () => {
  it('uses the same post-undo descriptor as CodeMirror startSelection mapping', () => {
    type Snapshot = { pos: number };
    let observed: ChangeDesc | undefined;
    let adapter: ReturnType<typeof createHistoryAdapter<Snapshot>>;
    const restore = StateEffect.define<Snapshot>({ map: (value, mapping) => adapter.mapRestore(value, mapping) });
    adapter = createHistoryAdapter(
      (effect): effect is StateEffect<Snapshot> => effect.is(restore),
      (value, mapping) => { observed = mapping; return { pos: mapping.mapPos(value.pos, 1) }; },
    );
    let state = EditorState.create({ doc: 'a', extensions: [history(), invertedEffects.of(tr => tr.docChanged ? [restore.of({ pos: 1 })] : [])] });
    const deletion = state.update({ changes: { from: 0, to: 1 } }); state = deletion.state; adapter.noteTransaction(deletion);
    type Event = { changes: ChangeSet; startSelection: typeof state.selection };
    const before = (state.field(historyField) as unknown as { done: Event[] }).done.at(-1)!;
    const insertion = state.update({ changes: { from: 0, insert: 'z' }, annotations: Transaction.addToHistory.of(false) });
    const expected = insertion.changes.desc.mapDesc(before.changes.desc, true);
    state = insertion.state;
    const after = (state.field(historyField) as unknown as { done: Event[] }).done.at(-1)!;
    expect(observed?.toJSON()).toEqual(expected.toJSON());
    expect(after.startSelection.eq(before.startSelection.map(expected))).toBe(true);
  });
  it.each([
    ['changes', { effects: [], startSelection: {} }],
    ['effects', { changes: ChangeSet.empty(1), startSelection: {} }],
  ])('rejects a history event missing %s', (_missing, event) => {
    const adapter = createHistoryAdapter<object>((_effect): _effect is StateEffect<object> => false, value => value);
    const tr = { state: { field: () => ({ done: [event], undone: [] }) } } as unknown as Transaction;
    expect(() => adapter.noteTransaction(tr)).toThrow('Unsupported CodeMirror history layout');
  });
});

describe('RichStore input validation', () => {
  it.each([[0, 0], [1, 0], [-1, 1], [0, 2]])('rejects inline range [%i,%i)', (from, to) => {
    const { store, dispatch } = setup('a');
    expect(() => dispatch(store.effects.inline('bold', from, to, true))).toThrow(RangeError);
  });
  it('rejects duplicate block type on a line before returning a load spec', () => {
    const { store, core } = setup('a');
    const before = core.state;
    expect(() => store.loadSpec(before, { version: 1, inline: [], elements: [], block: [{ line: 0, type: 'heading', value: 1 }, { line: 0, type: 'heading', value: 2 }] })).toThrow(RangeError);
    expect(core.state).toBe(before);
  });
  it('rejects a non-JSON load value before changing state', () => {
    const { store, core } = setup('a');
    const before = core.state;
    expect(() => store.loadSpec(before, { version: 1, inline: [{ type: 'bold', from: 0, to: 1, value: Infinity }], elements: [], block: [] })).toThrow(RangeError);
    expect(core.state).toBe(before);
  });
});

describe('RichStore load and invalidation regressions', () => {
  it('round trips a loaded null JSON value', () => {
    const { store, core } = setup('a');
    const json = { version: 1 as const, inline: [{ type: 'unknown', from: 0, to: 1, value: null }], elements: [], block: [] };
    core.dispatch(store.loadSpec(core.state, json));
    expect(store.toJSON(core.state)).toEqual(json);
  });
  it('invalidates the resulting line when a formatted line is removed', () => {
    const { store, core, initial } = setup('a\nb\nc');
    initial(store.effects.block('list', 2, true));
    const tr = core.state.update({ changes: { from: 2, to: 4 } });
    expect(store.invalidationRanges(tr)).toContainEqual({ from: 2, to: 3 });
  });
});

describe('RichStore large block invalidation', () => {
  it('reports exact ranges for unchanged, changed, joined and entered blocks', () => {
    const store = createRichStore(registry);
    let state = EditorState.create({ doc: Array(3000).fill('a').join('\n'), extensions: store.extension });
    state = state.update(store.loadSpec(state, {
      version: 1, inline: [], elements: [],
      block: Array.from({ length: 3000 }, (_, line) => ({ line, type: 'list', value: 'bullet' })),
    })).state;
    const ranges = (spec: TransactionSpec) => store.invalidationRanges(state.update(spec));
    expect(ranges({ changes: { from: 1, insert: 'y' } })).toEqual([]);
    expect(ranges({ effects: store.effects.block('list', 0, 'other') })).toEqual([
      { from: 0, to: 1 }, { from: 0, to: 1 }, { from: 0, to: 1 },
    ]);
    expect(ranges({ changes: { from: 1, to: 2 } })).toEqual([{ from: 0, to: 2 }]);
    expect(ranges({ changes: { from: 1, insert: '\n' }, effects: store.effects.block('list', 2, 'bullet') })).toEqual([
      { from: 2, to: 3 }, { from: 2, to: 2 },
    ]);
  });
});
