import { describe, expect, it } from 'vitest';
import { EditorCore } from '../../src/core/editor-core';
import { InputController } from '../../src/input/input';

describe('native fallback with element edges', () => {
  it.each([
    { edges: true, value: '\uFFFC\u0300', from: 1, to: 2 },
    { edges: true, value: 'x\u0301', from: 0, to: 1 },
    { edges: false, value: '\uFFFC\u0300', from: 0, to: 2 },
  ])('reconciles $value with edges=$edges', ({ edges, value, from, to }) => {
    const core = new EditorCore({ doc: '\uFFFC\u0301' });
    if (edges) core.setElementEdges(() => [0, 1]);
    const input = new InputController(core, document.createElement('div'));
    const changes: [number, number][] = [];
    core.onTransaction(tr => tr.changes.iterChanges((a, b) => changes.push([a, b])));
    input.accessibility.textarea.value = value;
    input.accessibility.textarea.dispatchEvent(new InputEvent('input', { inputType: 'insertText' }));
    expect(core.state.doc.toString()).toBe(value); expect(changes).toEqual([[from, to]]);
    input.dispose(); core.dispose();
  });
});
