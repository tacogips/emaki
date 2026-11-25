import { describe, expect, it } from 'vitest';
import { EditorSelection } from '@codemirror/state';
import { EditorCore } from '../../src/core/editor-core';
import { KeyboardController } from '../../src/input/keyboard';
import { PointerController } from '../../src/input/pointer';

const key = (keyboard: KeyboardController, name: string, shiftKey = false) => keyboard.handle(new KeyboardEvent('keydown', { key: name, shiftKey, cancelable: true }));

describe('element edges and rich input geometry', () => {
  it('deletes and moves through an element before its combining mark', () => {
    const core = new EditorCore({ doc: '\uFFFC\u0301x' });
    core.setElementEdges(() => [0, 1]);
    const keyboard = new KeyboardController(core);
    key(keyboard, 'ArrowRight'); expect(core.state.selection.main.head).toBe(1);
    core.dispatch({ selection: { anchor: 0 } }); key(keyboard, 'Delete');
    expect(core.state.doc.toString()).toBe('\u0301x');
    expect(core.undo()).toBe(true); core.dispatch({ selection: { anchor: 1 } }); key(keyboard, 'Backspace');
    expect(core.state.doc.toString()).toBe('\u0301x'); core.dispose();
  });
  it('keeps legacy grapheme behavior without edges', () => {
    const core = new EditorCore({ doc: '\uFFFC\u0301x' }), keyboard = new KeyboardController(core);
    key(keyboard, 'ArrowRight'); expect(core.state.selection.main.head).toBe(2);
    core.dispatch({ selection: { anchor: 0 } }); key(keyboard, 'Delete'); expect(core.state.doc.toString()).toBe('x'); core.dispose();
  });
  it('uses vertical targets, selection association, null edges and legacy fallback', () => {
    const core = new EditorCore({ doc: 'abcdef\nabcdef' }), keyboard = new KeyboardController(core);
    let target: { pos: number; side: -1 | 1 } | null | undefined = { pos: 5, side: -1 };
    core.attachBridge({ focus() {}, coordsAtPos: () => null, posAtCoords: () => 3, verticalTarget: () => target });
    expect(core.hitAt({ x: 0, y: 0 })).toEqual({ pos: 3, side: 1 });
    key(keyboard, 'ArrowDown'); expect(core.state.selection.main.head).toBe(5); expect(core.state.selection.main.assoc).toBe(-1);
    core.dispatch({ selection: EditorSelection.cursor(1) }); key(keyboard, 'ArrowDown', true);
    expect(core.state.selection.main.anchor).toBe(1); expect(core.state.selection.main.head).toBe(5);
    target = null; key(keyboard, 'ArrowDown'); expect(core.state.selection.main.head).toBe(5);
    target = undefined; core.dispatch({ selection: { anchor: 2 } }); key(keyboard, 'ArrowDown'); expect(core.state.selection.main.head).toBe(9);
    core.dispose();
  });
  it('preserves side on clicks and allows event interception', () => {
    const core = new EditorCore({ doc: 'abcdef' }), element = document.createElement('div');
    core.attachBridge({ focus() {}, coordsAtPos: () => null, posAtCoords: () => 0, hitAt: () => ({ pos: 3, side: -1 }) });
    let consume = false;
    const pointer = new PointerController(core, element, { intercept: type => type === 'pointerdown' && consume });
    const event = () => new MouseEvent('pointerdown', { button: 0, cancelable: true });
    element.dispatchEvent(event()); expect(core.state.selection.main.head).toBe(3); expect(core.state.selection.main.assoc).toBe(-1);
    core.dispatch({ selection: { anchor: 1 } }); consume = true;
    const blocked = event(); element.dispatchEvent(blocked); expect(blocked.defaultPrevented).toBe(true); expect(core.state.selection.main.head).toBe(1);
    const menu = new MouseEvent('contextmenu', { cancelable: true }); element.dispatchEvent(menu); expect(menu.defaultPrevented).toBe(false);
    pointer.dispose(); core.dispose();
  });
});
