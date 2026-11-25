import { afterEach, describe, expect, it, vi } from 'vitest';
import { createEditor } from '../../src/index';
import { richText } from '../../src/rich/index';
import { TextLayout } from '../../src/layout/layout';
import { CanvasRenderer } from '../../src/render/renderer';
import { recordingGL, rasterizer } from '../support/recording-gl';
import { registerFormats } from '../../examples/rich-text/formats';
import { registerElements } from '../../examples/rich-text/elements';
import { commandsPlugin } from '../../examples/rich-text/commands';

function setup(doc = 'alpha beta\nsecond\nthird') {
  let next = 0, layout!: TextLayout;
  const callbacks = new Map<number, FrameRequestCallback>();
  const frameHost = { devicePixelRatio: 1, innerHeight: 800,
    requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; },
    cancelAnimationFrame(id: number) { callbacks.delete(id); },
    step(time: number) { const entry = callbacks.entries().next().value as [number, FrameRequestCallback] | undefined;
      if (entry) { callbacks.delete(entry[0]); entry[1](time); } },
  };
  const original = TextLayout.prototype.setStyler;
  vi.spyOn(TextLayout.prototype, 'setStyler').mockImplementation(function (this: TextLayout, styler) { layout = this; return original.call(this, styler); });
  const render = vi.spyOn(CanvasRenderer.prototype, 'render');
  const host = document.createElement('div'); document.body.append(host);
  host.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 500, bottom: 300, width: 500, height: 300, toJSON() {} });
  const context = { font: '', fillStyle: '', strokeStyle: '', lineWidth: 1,
    save() {}, restore() {}, scale() {}, setTransform() {}, clearRect() {}, fillRect() {}, beginPath() {}, moveTo() {}, stroke() {}, fillText() {}, lineTo() {},
    measureText(text: string) { return { width: text.length * 8 }; } };
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => context as unknown as CanvasRenderingContext2D);
  const gl = recordingGL(), raster = rasterizer(), rich = richText();
  registerFormats(rich); registerElements(rich);
  const editor = createEditor(host, { doc, rich, plugins: [commandsPlugin(rich)], lineNumbers: false, gl: gl.gl, frameHost, createCanvas: raster.createCanvas });
  return { host, editor, rich, frameHost, gl, render, layout: () => layout };
}
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });

function select(editor: ReturnType<typeof createEditor>, from: number, to: number) {
  editor.dispatch({ selection: { anchor: from, head: to } });
}

describe('rich text example', () => {
  it('applies inline styles, renders underline, and undoes a toggle', () => {
    const { editor, rich, frameHost, gl, layout } = setup();
    frameHost.step(1); const base = layout().shape(0).runs[0]!.box!;
    const baseSize = Number.parseFloat(/([\d.]+)px/.exec(layout().font.font)![1]!);
    select(editor, 0, 5); expect(editor.runCommand('format.toggle', 'bold')).toBe(true);
    expect(editor.runCommand('format.toggle', 'italic')).toBe(true);
    expect(editor.runCommand('format.toggle', 'underline')).toBe(true);
    rich.set('size', 0, 5, 32); rich.set('color', 0, 5, [1, 0, 0, 1]); frameHost.step(2);
    const run = layout().shape(0).runs.find(item => item.from === 0)!;
    expect(run.font).toContain('700'); expect(run.font).toContain('italic');
    expect(run.box).toBeCloseTo(base * 32 / baseSize); expect(run.style?.color).toEqual([1, 0, 0, 1]);
    expect(gl.draws.some(item => item.layer === 'overlay' && item.rect[2]! > 1 && item.rect[3]! <= 3)).toBe(true);
    expect(editor.runCommand('format.toggle', 'bold')).toBe(true);
    expect(rich.inlineAt(editor.state, 1).some(item => item.type === 'bold')).toBe(false);
    expect(editor.undo()).toBe(true);
    expect(rich.inlineAt(editor.state, 1).some(item => item.type === 'bold')).toBe(true);
    editor.destroy();
  });
  it('lays out headings, alignment and consecutive list markers', () => {
    const { editor, frameHost, render, layout } = setup('heading\none\ntwo\nthree');
    frameHost.step(1); const base = editor.lineHeight(0);
    select(editor, 0, 0); expect(editor.runCommand('block.set', { type: 'heading', value: 1 })).toBe(true);
    expect(editor.runCommand('block.set', { type: 'align', value: 'center' })).toBe(true);
    select(editor, 8, 15); expect(editor.runCommand('block.set', { type: 'list', value: { kind: 'ordered' } })).toBe(true);
    select(editor, 16, 16); expect(editor.runCommand('block.set', { type: 'list', value: { kind: 'bullet' } })).toBe(true);
    frameHost.step(2);
    expect(editor.lineHeight(0)).toBeGreaterThan(base);
    expect(layout().shape(0).rows![0]!.x).toBeGreaterThan(0);
    expect(render.mock.calls.at(-1)![0]!.markers).toEqual(expect.arrayContaining([
      expect.objectContaining({ line: 1, text: '1.' }), expect.objectContaining({ line: 2, text: '2.' }),
      expect.objectContaining({ line: 3, text: '•' }),
    ]));
    editor.destroy();
  });
  it('inserts an image and moves atomically across its placeholder', () => {
    const { editor, host, frameHost } = setup('ab');
    select(editor, 1, 1);
    expect(editor.runCommand('insert.image', { src: 'https://example.com/image.png', width: 40, height: 20 })).toBe(true);
    frameHost.step(1); expect(host.querySelector('.emaki-widget img')).not.toBeNull();
    expect(editor.state.doc.toString()).toBe('a\ufffcb');
    select(editor, 1, 1);
    host.querySelector('textarea')!.dispatchEvent(new KeyboardEvent('keydown', { key: 'ArrowRight', bubbles: true, cancelable: true }));
    expect(editor.state.selection.main.head).toBe(2); editor.destroy();
  });
  it('lays out the separator on its own row', () => {
    const { editor, frameHost, layout } = setup('ab'); select(editor, 1, 1);
    expect(editor.runCommand('insert.separator')).toBe(true); frameHost.step(1);
    const line = layout().shape(0), element = line.runs.find(run => run.element?.type === 'separator')!;
    const after = line.runs.find(run => run.from === 2)!;
    expect(line.rows![element.row!]!.top).not.toBe(line.rows![after.row!]!.top); editor.destroy();
  });
  it('runs the host bold command via Mod-b and round-trips formats', () => {
    const { editor, rich, host, frameHost } = setup(); select(editor, 0, 5); frameHost.step(1);
    const apple = /Mac|iP/.test(navigator.platform);
    host.querySelector('textarea')!.dispatchEvent(new KeyboardEvent('keydown', { key: 'b', ctrlKey: !apple, metaKey: apple, bubbles: true, cancelable: true }));
    expect(rich.inlineAt(editor.state, 1).some(item => item.type === 'bold')).toBe(true);
    const saved = rich.toJSON(editor.state), text = editor.state.doc.toString();
    editor.setDoc(text); rich.load(saved); expect(rich.toJSON(editor.state)).toEqual(saved); editor.destroy();
  });
});
