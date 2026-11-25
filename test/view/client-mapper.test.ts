import { afterEach, describe, expect, it, vi } from 'vitest';
import { createEditor } from '../../src/editor';
import { richText } from '../../src/rich/index';
import { CanvasRenderer } from '../../src/render/renderer';
import type { ClientMapper, PluginHost } from '../../src/types';
import { recordingGL, rasterizer } from '../support/recording-gl';

function setup(options: Parameters<typeof createEditor>[1] = {}) {
  let next = 0; const callbacks = new Map<number, FrameRequestCallback>();
  const frameHost = { devicePixelRatio: 1, innerHeight: 800, requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; }, cancelAnimationFrame(id: number) { callbacks.delete(id); }, step() { const item = callbacks.entries().next().value as [number, FrameRequestCallback] | undefined; if (item) { callbacks.delete(item[0]); item[1](10); } } };
  const host = document.createElement('div'); document.body.append(host);
  let width = 675; host.getBoundingClientRect = () => ({ x: 40, y: 20, left: 40, top: 20, right: 40 + width, bottom: 470, width, height: 450, toJSON() {} });
  Object.defineProperties(host, { offsetWidth: { value: 300 }, offsetHeight: { value: 200 } });
  const raster = rasterizer(), gl = recordingGL();
  const editor = createEditor(host, { doc: 'abcdef\nghijkl\nmnopqr', gl: gl.gl, frameHost, createCanvas: raster.createCanvas, ...options });
  const canvas = host.querySelector('canvas')!;
  const pointer = (type: string, x: number, y: number, pointerType = 'mouse') => canvas.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, pointerId: 1, pointerType, button: 0, isPrimary: true, clientX: x, clientY: y }));
  return { host, editor, frameHost, pointer, setWidth: (n: number) => { width = n; } };
}
const angle = Math.PI / 4, c = Math.cos(angle), s = Math.sin(angle);
const rotation: ClientMapper = { toClient: p => ({ x: 200 + c * p.x - s * p.y, y: 100 + s * p.x + c * p.y }), toLocal: p => ({ x: c * (p.x - 200) + s * (p.y - 100), y: -s * (p.x - 200) + c * (p.y - 100) }) };
const perspective: ClientMapper = { toClient: p => ({ x: (p.x + 100) / (1 + p.x / 1000), y: (p.y + 50) / (1 + p.x / 1000) }), toLocal: p => { const x = (p.x - 100) / (1 - p.x / 1000); return { x, y: p.y * (1 + x / 1000) - 50 }; } };
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });
describe('client mapper', () => {
  for (const mapper of [rotation, perspective]) it('maps pointer clicks and drags', () => {
    const { editor, frameHost, pointer } = setup({ clientMapper: mapper }); frameHost.step();
    const a = mapper.toClient({ x: 72, y: 27 })!, b = mapper.toClient({ x: 88, y: 45 })!;
    pointer('pointerdown', a.x, a.y); expect(editor.state.selection.main.head).toBe(10);
    pointer('pointermove', b.x, b.y); expect(editor.state.selection.main.anchor).toBe(10); expect(editor.state.selection.main.head).toBe(19);
    pointer('pointerup', b.x, b.y); editor.destroy();
  });
  it('measures on attach and detach without a resize', () => {
    const calls: { width: number; dpr: number | undefined }[] = []; const original = CanvasRenderer.prototype.setViewport;
    vi.spyOn(CanvasRenderer.prototype, 'setViewport').mockImplementation(function (this: CanvasRenderer, view, dpr) { calls.push({ width: view.width, dpr }); return original.call(this, view, dpr); });
    const { editor, frameHost, setWidth } = setup({ scale: 1.5 }); frameHost.step(); expect(calls.at(-1)?.width).toBe(450);
    editor.setClientMapper(rotation); frameHost.step(); expect(calls.at(-1)?.width).toBe(300);
    editor.setClientMapper(null); frameHost.step(); expect(calls.at(-1)?.width).toBe(450);
    setWidth(900); editor.setClientMapper(null); frameHost.step(); expect(calls.at(-1)?.width).toBe(600); editor.destroy();
  });
  it('retains coordinate scale while changing raster scale and resets on detach', () => {
    const calls: (number | undefined)[] = []; const original = CanvasRenderer.prototype.setViewport;
    vi.spyOn(CanvasRenderer.prototype, 'setViewport').mockImplementation(function (this: CanvasRenderer, view, dpr) { calls.push(dpr); return original.call(this, view, dpr); });
    const { editor, frameHost, pointer } = setup({ scale: 2 }); frameHost.step(); editor.setClientMapper(rotation); editor.setScale(4); frameHost.step();
    expect(editor.scale).toBe(2); expect(calls.at(-1)).toBe(4);
    editor.setScale(3, { rasterize: false }); frameHost.step(); expect(calls.at(-1)).toBe(4);
    const p = rotation.toClient({ x: 72, y: 27 })!; pointer('pointerdown', p.x, p.y); expect(editor.state.selection.main.head).toBe(10); pointer('pointerup', p.x, p.y);
    editor.setClientMapper(null); frameHost.step(); expect(editor.scale).toBe(2); expect(calls.at(-1)).toBe(2);
    pointer('pointerdown', 40 + 72 * 2, 20 + 27 * 2); expect(editor.state.selection.main.head).toBe(10); editor.destroy();
  });
  it('returns mapped bounding boxes and rejects unmappable input', () => {
    let plugin!: PluginHost; const { editor, frameHost, pointer } = setup({ clientMapper: rotation, plugins: [{ name: 'test', attach(host) { plugin = host; } }] }); frameHost.step();
    const box = plugin.coordsAtPos(10)!; const corners = [{ x: 72, y: 18 }, { x: 73, y: 18 }, { x: 72, y: 36 }, { x: 73, y: 36 }].map(p => rotation.toClient(p)!);
    expect(box.left).toBeCloseTo(Math.min(...corners.map(p => p.x))); expect(box.bottom).toBeCloseTo(Math.max(...corners.map(p => p.y)));
    editor.setClientMapper({ toClient: () => null, toLocal: () => null }); expect(plugin.coordsAtPos(10)).toBeNull(); pointer('pointerdown', 200, 100); expect(editor.state.selection.main.head).toBe(0); editor.destroy();
  });
  it('moves each rotated touch handle while retaining the other end', () => {
    const { editor, frameHost, pointer } = setup({ clientMapper: rotation }); frameHost.step();
    editor.dispatch({ selection: { anchor: 1, head: 10 } });
    let p = rotation.toClient({ x: 72, y: 36 })!, q = rotation.toClient({ x: 88, y: 45 })!;
    pointer('pointerdown', p.x, p.y, 'touch'); pointer('pointermove', q.x, q.y, 'touch'); pointer('pointerup', q.x, q.y, 'touch');
    expect(editor.state.selection.main.anchor).toBe(1); expect(editor.state.selection.main.head).toBe(19);
    p = rotation.toClient({ x: 56, y: 0 })!; q = rotation.toClient({ x: 80, y: 9 })!;
    pointer('pointerdown', p.x, p.y, 'touch'); pointer('pointermove', q.x, q.y, 'touch'); pointer('pointerup', q.x, q.y, 'touch');
    expect(editor.state.selection.main.anchor).toBe(4); expect(editor.state.selection.main.head).toBe(19); editor.destroy();
  });
  it('does not grab a handle whose mapped anchor is invisible', () => {
    const mapper: ClientMapper = { toLocal: rotation.toLocal, toClient: () => null };
    const { editor, frameHost, pointer } = setup({ clientMapper: mapper }); frameHost.step();
    editor.dispatch({ selection: { anchor: 1, head: 10 } });
    const p = rotation.toClient({ x: 72, y: 36 })!;
    pointer('pointerdown', p.x, p.y, 'touch'); pointer('pointerup', p.x, p.y, 'touch');
    expect(editor.state.selection.main.empty).toBe(true); editor.destroy();
  });
  it('uses unscaled wheel deltas while mapped', () => {
    const { host, editor, frameHost } = setup({ clientMapper: rotation, scale: 2, doc: Array(100).fill('text').join('\n') }); frameHost.step();
    host.dispatchEvent(new WheelEvent('wheel', { deltaY: 40, bubbles: true, cancelable: true })); expect(editor.scrollTop).toBe(40); editor.destroy();
  });
  it('reports rich element hit coordinates in local space', () => {
    const rich = richText(); rich.defineElement('item', { display: 'inline', measure: () => ({ width: 32, height: 18 }), content: () => ({ kind: 'dom', mount: () => () => {} }) });
    let hit: import('../../src/types').PointerHit | undefined;
    const { editor, frameHost, pointer } = setup({ doc: '\ufffcabc', rich, clientMapper: rotation, plugins: [{ name: 'hit', attach(host) { host.on('pointerdown', e => { hit = e; }); } }] });
    rich.setElement('item', 0, 'value'); frameHost.step();
    const p = rotation.toClient({ x: 55, y: 9 })!; pointer('pointerdown', p.x, p.y);
    expect(hit?.element).toEqual(expect.objectContaining({ type: 'item', value: 'value' })); expect(hit!.element!.x).toBeCloseTo(7); expect(hit!.element!.y).toBeCloseTo(9); editor.destroy();
  });

});
