import { afterEach, describe, expect, it, vi } from 'vitest';
import { createEditor } from '../../src/index';
import { richText } from '../../src/rich';
import { TextLayout } from '../../src/layout/layout';
import { ViewHost } from '../../src/view/view-host';
import { EditorCore } from '../../src/core/editor-core';
import { recordingGL, rasterizer } from '../support/recording-gl';

function setup(rich = richText(), doc = 'abc\ndef', plain = false) {
  let next = 0;
  const callbacks = new Map<number, FrameRequestCallback>();
  const frameHost = { devicePixelRatio: 1, innerHeight: 800,
    requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; },
    cancelAnimationFrame(id: number) { callbacks.delete(id); },
    step(time: number) { const entry = callbacks.entries().next().value as [number, FrameRequestCallback] | undefined;
      if (entry) { callbacks.delete(entry[0]); entry[1](time); } },
  };
  const host = document.createElement('div'); document.body.append(host);
  host.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 500, bottom: 300, width: 500, height: 300, toJSON() {} });
  const context = { font: '', fillStyle: '', strokeStyle: '', lineWidth: 1,
    scale() {}, setTransform() {}, clearRect() {}, fillRect() {}, beginPath() {}, moveTo() {}, stroke() {}, fillText() {}, lineTo() {},
    measureText(text: string) { return { width: text.length * 8 }; } };
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => context as unknown as CanvasRenderingContext2D);
  const gl = recordingGL(), raster = rasterizer();
  const editor = createEditor(host, { doc, ...(plain ? {} : { rich }), gl: gl.gl, frameHost, createCanvas: raster.createCanvas });
  return { editor, rich, host, frameHost };
}
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });

describe('rich editor integration', () => {
  it('repaints a warmed layout for format-only changes and undo', () => {
    let layout!: TextLayout; const original = TextLayout.prototype.setStyler;
    vi.spyOn(TextLayout.prototype, 'setStyler').mockImplementation(function (this: TextLayout, styler) { layout = this; return original.call(this, styler); });
    const line = vi.spyOn(TextLayout.prototype, 'shape');
    const { editor, rich, frameHost } = setup();
    rich.defineInline('color', { style: () => ({ color: [1, 0, 0, 1] }) });
    frameHost.step(1); line.mockClear();
    rich.set('color', 0, 3, true); frameHost.step(2);
    expect(rich.inlineAt(editor.state, 1)).toEqual(expect.arrayContaining([expect.objectContaining({ type: 'color' })]));
    expect(layout.shape(0).runs[0]!.style?.color).toEqual([1, 0, 0, 1]);
    expect(line).toHaveBeenCalled();
    expect(editor.undo()).toBe(true); frameHost.step(3);
    expect(rich.inlineAt(editor.state, 1)).toEqual([]);
    expect(layout.shape(0).runs[0]!.style?.color).toBeUndefined();
    editor.destroy();
  });
  it('updates alignment and height without changing text or selection', () => {
    let layout: TextLayout | undefined;
    const original = TextLayout.prototype.setStyler;
    const capture = vi.spyOn(TextLayout.prototype, 'setStyler');
    capture.mockImplementation(function (this: TextLayout, styler) { layout = this; return original.call(this, styler); });
    const { editor, rich, frameHost } = setup();
    rich.defineBlock('heading', { layout: () => ({ text: { fontSize: 30 } }) });
    rich.defineBlock('align', { layout: () => ({ align: 'center' }) });
    frameHost.step(1); const before = layout!.shape(0).rows![0]!.x;
    const height = editor.lineHeight(0); rich.setBlock('align', 0, true); frameHost.step(2);
    expect(layout!.shape(0).rows![0]!.x).toBeGreaterThan(before);
    rich.setBlock('heading', 0, true); frameHost.step(3);
    expect(editor.lineHeight(0)).toBeGreaterThan(height);
    expect(editor.state.doc.toString()).toBe('abc\ndef'); editor.destroy();
  });
  it('runs commands and rejects reentrant commands during updates', () => {
    const { editor, frameHost } = setup(); const handler = vi.fn(({ dispatch }) => { dispatch({ changes: { from: 0, insert: 'x' } }); return true; });
    const report = vi.fn(); vi.stubGlobal('reportError', report);
    editor.addPlugin({ name: 'commands', attach(host) { host.command('x', handler); } });
    let nested: boolean | undefined;
    const stop = editor.onUpdate(() => { nested = editor.runCommand('x'); });
    editor.dispatch({ selection: { anchor: 1 } });
    expect(nested).toBe(false); expect(handler).not.toHaveBeenCalled();
    expect(editor.state.doc.toString()).toBe('abc\ndef');
    expect(report).toHaveBeenCalledWith(expect.objectContaining({ message: 'Command rejected during a read-only phase: x' }));
    stop(); expect(editor.runCommand('x')).toBe(true);
    expect(editor.state.doc.toString()).toBe('xabc\ndef'); frameHost.step(1); editor.destroy();
  });
  it('rejects commands from a plugin frame without detaching it', () => {
    const report = vi.fn(); vi.stubGlobal('reportError', report);
    const { editor, frameHost } = setup(); const handler = vi.fn(() => true); const results: boolean[] = [];
    editor.addPlugin({ name: 'frame command', attach(host) { host.command('x', handler); return { frame() { results.push(host.runCommand('x')); return false; } }; } });
    frameHost.step(1); expect(results).toEqual([false]); expect(handler).not.toHaveBeenCalled();
    expect(report).toHaveBeenCalledWith(expect.objectContaining({ message: 'Command rejected during a read-only phase: x' }));
    expect(editor.runCommand('x')).toBe(true); expect(handler).toHaveBeenCalledOnce(); editor.destroy();
  });
  it('keeps plain editors at the default font height without an overlay canvas', () => {
    const { editor, host, frameHost } = setup(richText(), 'plain', true);
    frameHost.step(1); expect(editor.lineHeight(0)).toBe(18); expect(host.querySelectorAll('canvas')).toHaveLength(1); editor.destroy();
  });
  it('draws a registered layer and supplies current line height', () => {
    const { editor, host, frameHost } = setup(); const draw = vi.fn();
    frameHost.step(1); expect(host.querySelectorAll('canvas')).toHaveLength(1);
    editor.addPlugin({ name: 'layer', attach(plugin) { plugin.renderLayer({ draw(_ctx, info) { draw(info.lineHeight(0)); } }); } });
    frameHost.step(2); expect(draw).toHaveBeenCalledWith(editor.lineHeight(0));
    expect(host.querySelectorAll('canvas')).toHaveLength(2); editor.destroy();
  });
  it('routes a keymap and contextmenu through the editor', () => {
    const { editor, host, frameHost } = setup(); const menu = vi.fn();
    editor.addPlugin({ name: 'events', attach(plugin) {
      plugin.command('insert', ({ dispatch }) => { dispatch({ changes: { from: 0, insert: '!' } }); return true; });
      plugin.keymap([{ key: 'Mod-b', command: 'insert' }]); plugin.on('contextmenu', menu);
    } });
    frameHost.step(1);
    const apple = /Mac|iP/.test(navigator.platform);
    host.querySelector('textarea')!.dispatchEvent(new KeyboardEvent('keydown', { key: 'b', ctrlKey: !apple, metaKey: apple, bubbles: true, cancelable: true }));
    expect(editor.state.doc.toString()).toBe('!abc\ndef');
    host.querySelector('.emaki-canvas')!.dispatchEvent(new MouseEvent('contextmenu', { clientX: 50, clientY: 4, bubbles: true }));
    expect(menu).toHaveBeenCalledWith(expect.objectContaining({ event: expect.any(MouseEvent), pos: expect.any(Number) }));
    editor.destroy();
  });
  it('lets an element listener dispatch a toggle command and preserves native DOM clicks', () => {
    const { editor, rich, host, frameHost } = setup(richText(), '\ufffc\ufffc');
    const click = vi.fn(), listener = vi.fn();
    rich.defineElement('toggle', { display: 'inline', measure: () => ({ width: 24, height: 18 }), content: () => ({ kind: 'canvas', draw: () => false }) });
    rich.defineElement('button', { display: 'inline', interactive: true, measure: () => ({ width: 24, height: 18 }), content: () => ({ kind: 'dom', mount(el) {
      const button = document.createElement('button'); button.addEventListener('click', click); el.append(button); return () => button.remove();
    } }) });
    rich.setElement('toggle', 0, false); rich.setElement('button', 1, true);
    editor.addPlugin({ name: 'pointer', attach(plugin) {
      plugin.command('toggle', ({ dispatch }, pos) => { dispatch({ effects: rich.effects.element('toggle', pos as number, true) }); return true; });
      plugin.on('pointerdown', hit => { listener(hit); if (hit.element?.type === 'toggle' && hit.element.x < 12) return plugin.runCommand('toggle', hit.element.pos); return false; });
    } });
    frameHost.step(1);
    const canvas = host.querySelector('.emaki-canvas')!;
    canvas.dispatchEvent(new MouseEvent('pointerdown', { clientX: 50, clientY: 5, bubbles: true, cancelable: true }));
    expect(listener).toHaveBeenCalledWith(expect.objectContaining({ element: expect.objectContaining({ type: 'toggle', pos: 0 }) }));
    expect(rich.elementAt(editor.state, 0)?.value).toBe(true);
    listener.mockClear(); const button = host.querySelector('button')!; expect(button).not.toBeNull();
    button.dispatchEvent(new MouseEvent('click', { bubbles: true })); expect(click).toHaveBeenCalledOnce(); expect(listener).not.toHaveBeenCalled();
    editor.destroy();
  });
  it('maps a simultaneous line insertion and format effect through undo and redo', () => {
    let layout!: TextLayout; let core!: EditorCore; const lines: number[] = [];
    const original = TextLayout.prototype.setStyler, attach = EditorCore.prototype.attachBridge;
    vi.spyOn(EditorCore.prototype, 'attachBridge').mockImplementation(function (this: EditorCore, bridge) { core = this; return attach.call(this, bridge); });
    vi.spyOn(TextLayout.prototype, 'setStyler').mockImplementation(function (this: TextLayout, styler) {
      layout = this; if (styler) { const line = styler.line.bind(styler); vi.spyOn(styler, 'line').mockImplementation((n, doc) => { lines.push(n); return line(n, doc); }); }
      return original.call(this, styler);
    });
    const { editor, rich, frameHost } = setup(richText(), 'a\nb\nc');
    rich.defineInline('color', { style: () => ({ color: [1, 0, 0, 1] }) });
    frameHost.step(1); layout.shape(2); lines.length = 0;
    editor.dispatch({ changes: { from: 0, insert: '\n' }, effects: rich.effects.inline('color', 3, 4, true) });
    frameHost.step(2);
    expect(editor.state.doc.toString()).toBe('\na\nb\nc');
    expect(rich.inlineAt(editor.state, 3)).toEqual(expect.arrayContaining([expect.objectContaining({ type: 'color' })]));
    expect(layout.shape(3).from).toBe(5); expect(lines).not.toContain(3);
    const rect = core.coordsAtPos(5)!; expect(rect.top).toBeGreaterThanOrEqual(editor.lineTop(3));
    expect(rect.top).toBeLessThan(editor.lineTop(3) + editor.lineHeight(3));
    expect([5, 6]).toContain(core.hitAt({ x: rect.left + 2, y: rect.top + 1 })!.pos);
    expect(editor.undo()).toBe(true); expect(editor.state.doc.toString()).toBe('a\nb\nc');
    expect(editor.redo()).toBe(true); expect(editor.state.doc.toString()).toBe('\na\nb\nc');
    expect(rich.inlineAt(editor.state, 3)).toEqual(expect.arrayContaining([expect.objectContaining({ type: 'color' })]));
    editor.destroy();
  });
  it('retains an element remeasure across an unrelated edit', () => {
    let layout!: TextLayout; const original = TextLayout.prototype.setStyler;
    vi.spyOn(TextLayout.prototype, 'setStyler').mockImplementation(function (this: TextLayout, styler) { layout = this; return original.call(this, styler); });
    const { editor, rich, frameHost } = setup(richText(), 'a\n\ufffc'); let width = 20;
    rich.defineElement('image', { display: 'inline', measure: () => ({ width, height: 18 }), content: () => ({ kind: 'canvas', draw: () => false }) });
    rich.setElement('image', 2, true); frameHost.step(1);
    const view = { width: 500, height: 300, scrollTop: 0, scrollLeft: 0, gutter: 48, left: 0, top: 0 };
    expect(layout.elementBoxes(0, 1, view)[0]!.width).toBe(20);
    width = 40; rich.invalidate(2, 3); editor.dispatch({ changes: { from: 0, insert: 'x' } }); frameHost.step(2);
    expect(layout.elementBoxes(0, 1, view)[0]!.width).toBe(40); editor.destroy();
  });
  it('flushes rich geometry before updating caret visibility', () => {
    const attachment = richText(); const flush = vi.spyOn(attachment, 'flushInvalidations');
    const caret = vi.spyOn(ViewHost.prototype, 'flushCaret');
    const { editor, rich, frameHost } = setup(attachment, Array(50).fill('line').join('\n'));
    rich.defineBlock('heading', { layout: () => ({ text: { fontSize: 48 } }) }); frameHost.step(1);
    flush.mockClear(); caret.mockClear();
    editor.dispatch({ changes: { from: 0, insert: 'title\n' }, selection: { anchor: 200 }, effects: rich.effects.block('heading', 0, true) });
    expect(flush).toHaveBeenCalled(); expect(caret).toHaveBeenCalled();
    expect(flush.mock.invocationCallOrder[0]!).toBeLessThan(caret.mock.invocationCallOrder[0]!);
    expect(editor.scrollTop).toBeGreaterThan(0); editor.destroy();
  });
  it('falls back for interactive canvas elements and reports the problem once', () => {
    const report = vi.fn(); vi.stubGlobal('reportError', report);
    const { editor, rich, host, frameHost } = setup(richText(), '\ufffc');
    rich.defineElement('toggle', { display: 'inline', interactive: true, measure: () => ({ width: 24, height: 18 }), content: () => ({ kind: 'canvas', draw: () => false }) });
    rich.setElement('toggle', 0, false);
    const listener = vi.fn((hit: { element?: { x: number } }) => (hit.element?.x ?? 99) < 12);
    editor.addPlugin({ name: 'events', attach(plugin) { plugin.on('pointerdown', listener); } });
    frameHost.step(1); editor.requestFrame(); frameHost.step(2);
    const wrapper = host.querySelector('.emaki-widget') as HTMLElement; expect(wrapper.style.pointerEvents).toBe('none');
    expect(report).toHaveBeenCalledTimes(1); expect(String(report.mock.calls[0]![0])).toContain('interactive applies to dom element content only');
    const canvas = host.querySelector('.emaki-canvas')!;
    canvas.dispatchEvent(new MouseEvent('pointerdown', { clientX: 50, clientY: 5, bubbles: true, cancelable: true }));
    expect(listener).toHaveReturnedWith(true); expect(editor.state.selection.main.head).toBe(0);
    canvas.dispatchEvent(new MouseEvent('pointerdown', { clientX: 70, clientY: 5, bubbles: true, cancelable: true }));
    expect(listener).toHaveReturnedWith(false); expect(editor.state.selection.main.head).toBe(1);
    editor.destroy();
  });
  it('hits a wrapped element after scrolling with coordinates local to its box', () => {
    let layout!: TextLayout; const original = TextLayout.prototype.setStyler;
    vi.spyOn(TextLayout.prototype, 'setStyler').mockImplementation(function (this: TextLayout, styler) { layout = this; return original.call(this, styler); });
    const prefix = 'line\n'.repeat(25), text = prefix + 'abcdefgh\ufffc' + '\nline'.repeat(25), pos = prefix.length + 8;
    const { editor, rich, host, frameHost } = setup(richText({ wrap: 35 }), text);
    host.getBoundingClientRect = () => ({ x: 30, y: 50, left: 30, top: 50, right: 530, bottom: 350, width: 500, height: 300, toJSON() {} });
    editor.notifyMoved();
    rich.defineElement('toggle', { display: 'inline', measure: () => ({ width: 24, height: 18 }), content: () => ({ kind: 'canvas', draw: () => false }) });
    rich.setElement('toggle', pos, false);
    const listener = vi.fn((hit: { element?: { x: number; pos: number } }) => hit.element?.x !== undefined && hit.element.x < 12);
    editor.addPlugin({ name: 'events', attach(plugin) { plugin.on('pointerdown', listener); } });
    frameHost.step(1); editor.scrollTo({ pos }); frameHost.step(2);
    expect(editor.scrollTop).toBeGreaterThan(0); expect(layout.shape(25).rows!.length).toBeGreaterThan(1);
    const box = layout.elementBoxes(25, 25, { width: 500, height: 300, scrollTop: editor.scrollTop, scrollLeft: 0, gutter: 48, left: 30, top: 50 })[0]!;
    const canvas = host.querySelector('.emaki-canvas')!;
    canvas.dispatchEvent(new MouseEvent('pointerdown', { clientX: box.left + 3, clientY: box.top + 3, bubbles: true, cancelable: true }));
    expect(listener).toHaveBeenLastCalledWith(expect.objectContaining({ element: expect.objectContaining({ pos, x: 3 }) }));
    expect(listener).toHaveLastReturnedWith(true); expect(editor.state.selection.main.head).toBe(0);
    canvas.dispatchEvent(new MouseEvent('pointerdown', { clientX: box.left + 20, clientY: box.top + 3, bubbles: true, cancelable: true }));
    expect(listener).toHaveLastReturnedWith(false); expect(editor.state.selection.main.head).toBe(pos + 1);
    editor.destroy();
  });
});
