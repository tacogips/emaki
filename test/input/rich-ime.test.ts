import { undoDepth } from '@codemirror/commands';
import { afterEach, expect, it, vi } from 'vitest';
import { createEditor } from '../../src/editor';
import { TextLayout } from '../../src/layout/layout';
import { richText } from '../../src/rich';
import { recordingGL, rasterizer } from '../support/recording-gl';

afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });

it('maps rich element and styled suffix through IME preedit, cancellation and commit', () => {
  let next = 0;
  const callbacks = new Map<number, FrameRequestCallback>();
  const frameHost = { devicePixelRatio: 1, innerHeight: 800,
    requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; },
    cancelAnimationFrame(id: number) { callbacks.delete(id); },
    step() { const item = callbacks.entries().next().value as [number, FrameRequestCallback] | undefined; if (item) { callbacks.delete(item[0]); item[1](10); } },
  };
  const host = document.createElement('div'); document.body.append(host);
  host.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 500, bottom: 300, width: 500, height: 300, toJSON() {} });
  const context = { font: '', fillStyle: '', strokeStyle: '', lineWidth: 1, scale() {}, clearRect() {}, fillRect() {}, beginPath() {}, moveTo() {}, lineTo() {}, stroke() {}, fillText() {}, measureText(text: string) { return { width: text.length * 8 }; } };
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => context as unknown as CanvasRenderingContext2D);
  const boxes = vi.spyOn(TextLayout.prototype, 'elementBoxes');
  const shapes = vi.spyOn(TextLayout.prototype, 'shape');
  const rich = richText();
  rich.defineInline('color', { style: () => ({ color: [1, 0, 0, 1] }) });
  rich.defineElement('image', { display: 'inline', measure: () => ({ width: 20, height: 16 }), content: () => ({ kind: 'canvas', draw: () => false }) });
  const editor = createEditor(host, { doc: 'ab\ufffccd', rich, gl: recordingGL().gl, frameHost, createCanvas: rasterizer().createCanvas });
  editor.dispatch({ selection: { anchor: 2 }, effects: [rich.effects.element('image', 2, true), rich.effects.inline('color', 3, 5, true)] });
  frameHost.step();
  const textarea = host.querySelector('textarea')!;
  const box = () => boxes.mock.results.at(-1)!.value[0];
  const styled = () => shapes.mock.results.flatMap(r => r.value?.runs ?? []).filter(r => r.text === 'c').at(-1)!;
  const initialLeft = box().left, initialSuffix = styled().x;
  const snapshot = rich.toJSON(editor.state), depth = undoDepth(editor.state);
  const event = (type: string, data: string) => textarea.dispatchEvent(new CompositionEvent(type, { data, bubbles: true }));
  event('compositionstart', ''); event('compositionupdate', 'XY'); frameHost.step();
  expect(box().left).toBeGreaterThan(initialLeft);
  expect(styled().x).toBeGreaterThan(initialSuffix);
  expect(styled().style?.color).toEqual([1, 0, 0, 1]);
  expect(rich.toJSON(editor.state)).toEqual(snapshot);
  expect(undoDepth(editor.state)).toBe(depth);
  event('compositionend', ''); frameHost.step();
  expect(box().left).toBe(initialLeft);
  expect(styled().x).toBe(initialSuffix);
  event('compositionstart', ''); event('compositionupdate', 'XY'); frameHost.step();
  const preeditLeft = box().left, preeditSuffix = styled().x;
  event('compositionend', 'XY'); frameHost.step();
  expect(box().left).toBe(preeditLeft);
  expect(styled().x).toBe(preeditSuffix);
  expect(editor.state.doc.toString()).toBe('abXY\ufffccd');
  expect(undoDepth(editor.state)).toBe(depth + 1);
  expect(rich.toJSON(editor.state)).toMatchObject({ elements: [{ pos: 4 }], inline: [{ from: 5, to: 7 }] });
  editor.destroy();
});
