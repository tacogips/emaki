import { describe, expect, it, vi } from 'vitest';
import { EditorState, type Transaction, type TransactionSpec } from '@codemirror/state';
import type { RichBridge } from '../../src/types';
import { richText } from '../../src/rich';

function setup(doc = 'one\ntwo') {
  const rich = richText();
  let state = EditorState.create({ doc, extensions: [rich.extension] });
  let listener: ((tr: Transaction) => void) | undefined;
  const invalidateLines = vi.fn(), resetHistory = vi.fn(), requestFrame = vi.fn();
  const dispatch = vi.fn((spec: TransactionSpec) => { const tr = state.update(spec); state = tr.state; listener?.(tr); });
  const bridge: RichBridge = {
    get state() { return state; }, dispatch, resetHistory, requestFrame, invalidateLines,
    onTransaction(cb) { listener = cb; return () => { listener = undefined; }; },
    compositionRange: () => null, setStyler: () => {}, setElementEdges: () => {},
    readOnly: fn => fn(), reportError: () => {},
  };
  return { rich, bridge, dispatch, resetHistory, invalidateLines, requestFrame };
}
describe('richText API', () => {
  it('defaults, attachment, and attach guard', () => {
    const { rich, bridge } = setup();
    expect(rich.wrap).toBe(true); expect(richText({ wrap: 800 }).wrap).toBe(800); expect(rich.attachment).toBe(rich);
    expect(() => rich.set('a', 0, 1, true)).toThrow('Rich text is not attached');
    rich.attach(bridge); expect(() => rich.attach(bridge)).toThrow('Rich text is already attached'); rich.detach();
  });
  it('rejects duplicate active definitions and invalidates on define and dispose', () => {
    const { rich, bridge, invalidateLines } = setup(); rich.attach(bridge);
    const spec = { style: () => ({ fontSize: 20 }) };
    const dispose = rich.defineInline('a', spec);
    expect(() => rich.defineInline('a', spec)).toThrow(RangeError);
    rich.flushInvalidations(bridge.state.doc); expect(invalidateLines).toHaveBeenCalledWith(0, 1);
    invalidateLines.mockClear(); dispose(); rich.flushInvalidations(bridge.state.doc);
    expect(invalidateLines).toHaveBeenCalledWith(0, 1); expect(() => rich.defineInline('a', spec)).not.toThrow();
  });
  it('validates load before dispatch and resets history after dispatch', () => {
    const { rich, bridge, dispatch, resetHistory } = setup(); rich.attach(bridge);
    expect(() => rich.load({ version: 1, inline: [{ type: 'x', from: 0, to: 100, value: true }], elements: [], block: [] })).toThrow();
    expect(dispatch).not.toHaveBeenCalled(); expect(resetHistory).not.toHaveBeenCalled();
    rich.load({ version: 1, inline: [], elements: [], block: [] });
    expect(dispatch).toHaveBeenCalledOnce(); expect(resetHistory).toHaveBeenCalledOnce();
    expect(dispatch.mock.invocationCallOrder[0]).toBeLessThan(resetHistory.mock.invocationCallOrder[0]);
  });
});
