import { EditorState, type TransactionSpec } from '@codemirror/state';
import { describe, expect, it, vi } from 'vitest';
import type { RichBridge } from '../../src/types';
import { createRichStore } from '../../src/rich/store';
import { createStyler } from '../../src/rich/styler';
import type { BlockFormatSpec, ElementSpec, InlineFormatSpec } from '../../src/rich/types';

function setup(doc = 'abcd') {
  const inline = new Map<string, InlineFormatSpec>(), block = new Map<string, BlockFormatSpec>(), element = new Map<string, ElementSpec>();
  const store = createRichStore({ isElementType: t => element.has(t), isInclusive: t => inline.get(t)?.inclusive ?? true });
  let state = EditorState.create({ doc, extensions: store.extension });
  let composition: { from: number; to: number } | null = null;
  const reportError = vi.fn(), readOnly = vi.fn(<T>(fn: () => T): T => fn());
  const bridge: RichBridge = { get state() { return state; }, dispatch(spec) { state = state.update(spec).state; }, onTransaction: () => () => {}, resetHistory() {}, compositionRange: () => composition, requestFrame() {}, setStyler() {}, setElementEdges() {}, invalidateLines() {}, readOnly: readOnly as RichBridge['readOnly'], reportError };
  const styler = createStyler({ store, bridge, inline, block, element });
  const effect = (e: TransactionSpec['effects']) => { state = state.update({ effects: e }).state; };
  return { inline, block, element, store, bridge, styler, effect, reportError, readOnly, setComposition: (r: typeof composition) => { composition = r; } };
}

describe('rich line styler', () => {
  it('splits overlaps in definition order and leaves block text separate', () => {
    const x = setup();
    x.inline.set('a', { style: () => ({ fontSize: 12, fontStyle: 'italic' }) });
    x.inline.set('b', { style: () => ({ fontSize: 30 }) });
    x.block.set('heading', { layout: () => ({ text: { fontSize: 28 }, spaceBefore: 8 }) });
    x.effect([x.store.effects.inline('a', 0, 3, true), x.store.effects.inline('b', 1, 4, true), x.store.effects.block('heading', 0, true)]);
    expect(x.styler.line(0, x.bridge.state.doc)).toMatchObject({ block: { text: { fontSize: 28 }, spaceBefore: 8 }, spans: [
      { from: 0, to: 1, style: { fontSize: 12, fontStyle: 'italic' } },
      { from: 1, to: 3, style: { fontSize: 30, fontStyle: 'italic' } },
      { from: 3, to: 4, style: { fontSize: 30 } },
    ] });
    expect(x.readOnly).toHaveBeenCalled();
  });
  it('skips undefined types, then resolves them, and reports thrown and invalid styles', () => {
    const x = setup();
    x.effect(x.store.effects.inline('future', 0, 2, true));
    expect(x.styler.line(0, x.bridge.state.doc).spans).toEqual([]);
    x.inline.set('future', { style: () => ({ fontSize: 18 }) });
    expect(x.styler.line(0, x.bridge.state.doc).spans).toHaveLength(1);
    x.inline.set('future', { style: () => { throw Error('bad'); } });
    expect(x.styler.line(0, x.bridge.state.doc).spans).toEqual([]);
    x.inline.set('future', { style: () => ({ fontSize: 0 }) });
    expect(x.styler.line(0, x.bridge.state.doc).spans).toEqual([]);
    expect(x.reportError).toHaveBeenCalledTimes(2);
  });
  it('validates measurements and defaults ascent', () => {
    const x = setup('\ufffc');
    const width = 20;
    x.element.set('image', { display: 'inline', measure: () => ({ width, height: 10 }), content: () => ({ kind: 'canvas', draw: () => false }) });
    x.effect(x.store.effects.element('image', 0, true));
    const e = x.styler.line(0, x.bridge.state.doc).elements[0];
    expect(e.measure(100)).toEqual({ width: 20, height: 10, ascent: 10 });
  });
  it('falls back on throwing measurements and reports once per element and definition', () => {
    const x = setup('\ufffc');
    const spec: ElementSpec = { display: 'inline', measure: () => { throw Error('bad measure'); }, content: () => ({ kind: 'canvas', draw: () => false }) };
    x.element.set('image', spec);
    x.effect(x.store.effects.element('image', 0, true));
    const measure = () => x.styler.line(0, x.bridge.state.doc).elements[0].measure(100);
    expect(measure()).toEqual({ width: 1, height: 1, ascent: 1 });
    expect(measure()).toEqual({ width: 1, height: 1, ascent: 1 });
    expect(x.reportError).toHaveBeenCalledTimes(1);
    x.element.set('image', { ...spec });
    expect(measure()).toEqual({ width: 1, height: 1, ascent: 1 });
    expect(x.reportError).toHaveBeenCalledTimes(2);
  });
  it('falls back and reports invalid element measurements', () => {
    const x = setup('\ufffc');
    x.element.set('image', { display: 'inline', measure: () => ({ width: 5000, height: 10 }), content: () => ({ kind: 'canvas', draw: () => false }) });
    x.effect(x.store.effects.element('image', 0, true));
    expect(x.styler.line(0, x.bridge.state.doc).elements[0].measure(100)).toEqual({ width: 1, height: 1, ascent: 1 });
    expect(x.reportError).toHaveBeenCalledTimes(1);
  });
  it('evaluates markers only for requested lines and reports interactive canvas once', () => {
    const x = setup('\ufffc\nb\nc');
    const marker = vi.fn((_value, ctx: { line: number }) => ({ text: `${ctx.line + 1}.` }));
    x.block.set('list', { marker });
    x.element.set('image', { display: 'inline', measure: () => ({ width: 1, height: 1 }), content: () => ({ kind: 'canvas', draw: () => false }), interactive: true });
    x.effect([x.store.effects.block('list', 0, true), x.store.effects.block('list', 2, true), x.store.effects.block('list', 4, true), x.store.effects.element('image', 0, true)]);
    expect(x.styler.markers(0, 1, x.bridge.state.doc).map(m => m.text)).toEqual(['1.', '2.']);
    expect(marker).toHaveBeenCalledTimes(2);
    const id = x.styler.line(0, x.bridge.state.doc).elements[0].id;
    expect(x.styler.elementContent(id)?.interactive).toBe(false);
    expect(x.styler.elementContent(id)?.interactive).toBe(false);
    expect(x.reportError).toHaveBeenCalledTimes(1);
  });
  it('maps composition transiently and leaves the stored element untouched', () => {
    const x = setup('a\ufffc');
    x.element.set('image', { display: 'inline', measure: () => ({ width: 1, height: 1 }), content: () => ({ kind: 'canvas', draw: () => false }) });
    x.effect(x.store.effects.element('image', 1, true));
    x.setComposition({ from: 1, to: 1 });
    const presentation = x.bridge.state.update({ changes: { from: 1, insert: 'xy' } }).state.doc;
    expect(x.styler.line(0, presentation).elements[0].pos).toBe(3);
    expect(x.bridge.state.field(x.store.field).elements[0].pos).toBe(1);
    expect(x.styler.elementEdges(0, 2)).toEqual([1, 2]);
  });
});
