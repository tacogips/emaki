import { afterEach, describe, expect, it, vi } from 'vitest';
import { createEditor } from '../../src/editor';
import { wrapSharedGl, type SharedGl } from '../../src/render/shared-gl';
import { recordingGL, rasterizer } from '../support/recording-gl';

function frames() {
  let next = 0; const callbacks = new Map<number, FrameRequestCallback>();
  return { devicePixelRatio: 1, innerHeight: 800, requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; },
    cancelAnimationFrame(id: number) { callbacks.delete(id); }, step() { const pending = [...callbacks.values()]; callbacks.clear(); for (const cb of pending) cb(10); } };
}
function fakeShared(mode: SharedGl['mode']) {
  const recording = recordingGL(4096); const gl = recording.gl as unknown as Record<string, unknown>;
  gl.SCISSOR_TEST = 99; const scissors: number[][] = []; gl.scissor = (...args: number[]) => { scissors.push(args); };
  const bitmaps: object[] = [];
  const canvas = Object.assign(document.createElement('canvas'), { transferToImageBitmap: () => { const bitmap = { width: canvas.width, height: canvas.height }; bitmaps.push(bitmap); return bitmap; } });
  canvas.width = 1; canvas.height = 1;
  const shared = wrapSharedGl(canvas, recording.gl, mode);
  return { shared, recording, scissors, bitmaps };
}
function mount(shared: SharedGl, size: { width: number; height: number }, frameHost: ReturnType<typeof frames>) {
  const host = document.createElement('div'); document.body.append(host);
  host.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: size.width, bottom: size.height, ...size, toJSON() {} });
  const presented: unknown[][] = [];
  const context = { globalCompositeOperation: '', drawImage: (...args: unknown[]) => { presented.push(args); }, transferFromImageBitmap: (bitmap: unknown) => { presented.push([bitmap]); } };
  const kinds: string[] = [];
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(function (this: HTMLCanvasElement, kind: string) {
    if (this.className !== 'emaki-canvas') return null as never;
    kinds.push(kind);
    if (kind === '2d') { const { transferFromImageBitmap: _omit, ...rest } = context; return rest as never; }
    return (kind === 'bitmaprenderer' ? context : null) as never;
  });
  const editor = createEditor(host, { doc: 'a\nb', sharedGl: shared, frameHost, createCanvas: rasterizer().createCanvas });
  return { host, editor, presented, kinds };
}
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });

describe('shared WebGL context', () => {
  it('renders two editors through one context and copies each frame into its own canvas', () => {
    const { shared, recording, scissors } = fakeShared('copy'); const frameHost = frames();
    const big = mount(shared, { width: 500, height: 300 }, frameHost), small = mount(shared, { width: 200, height: 100 }, frameHost);
    frameHost.step();
    expect(big.kinds).toContain('2d'); expect(big.kinds).not.toContain('webgl2');
    expect(shared.canvas.width).toBe(500); expect(shared.canvas.height).toBe(300);
    // The smaller target sits in the top-left corner of the shared buffer: its GL origin is 200 rows up.
    expect(scissors).toEqual([[0, 0, 500, 300], [0, 200, 200, 100]]);
    const viewports = recording.calls.filter(call => call.name === 'viewport').map(call => call.args);
    expect(viewports).toEqual([[0, 0, 500, 300], [0, 200, 200, 100]]);
    expect(big.presented).toEqual([[shared.canvas, 0, 0, 500, 300, 0, 0, 500, 300]]);
    expect(small.presented.at(-1)).toEqual([shared.canvas, 0, 0, 200, 100, 0, 0, 200, 100]);
    expect(big.editor.stats.frames).toBe(1); expect(small.editor.stats.frames).toBe(1);
    big.editor.destroy(); small.editor.destroy();
  });
  it('transfers frames as bitmaps when the shared canvas supports it', () => {
    const { shared, bitmaps } = fakeShared('bitmap'); const frameHost = frames();
    const { editor, presented, kinds } = mount(shared, { width: 320, height: 200 }, frameHost);
    frameHost.step();
    expect(kinds).toContain('bitmaprenderer');
    expect(bitmaps).toEqual([{ width: 320, height: 200 }]); expect(presented).toEqual([[bitmaps[0]]]);
    editor.destroy();
  });
  it('releases only its own GPU objects on destroy', () => {
    const { shared, recording } = fakeShared('copy'); const frameHost = frames();
    const first = mount(shared, { width: 300, height: 200 }, frameHost), second = mount(shared, { width: 300, height: 200 }, frameHost);
    frameHost.step(); const live = recording.live.size;
    first.editor.destroy(); expect(recording.live.size).toBeLessThan(live); expect(recording.live.size).toBeGreaterThan(0);
    second.editor.dispatch({ changes: { from: 0, insert: 'x' } }); frameHost.step();
    expect(second.editor.stats.frames).toBe(2);
    second.editor.destroy(); shared.dispose(); expect(recording.live.size).toBe(0);
  });
  it('repaints idle editors after the shared context is restored', () => {
    const { shared } = fakeShared('copy'); const frameHost = frames();
    const first = mount(shared, { width: 300, height: 200 }, frameHost), second = mount(shared, { width: 300, height: 200 }, frameHost);
    frameHost.step(); frameHost.step();
    shared.canvas.dispatchEvent(new Event('webglcontextlost', { cancelable: true }));
    shared.canvas.dispatchEvent(new Event('webglcontextrestored'));
    frameHost.step();
    expect(first.editor.stats.frames).toBe(2); expect(second.editor.stats.frames).toBe(2);
    expect(first.presented).toHaveLength(2); expect(second.presented).toHaveLength(2);
    first.editor.destroy(); second.editor.destroy(); shared.dispose();
  });
  it('keeps the copy buffer near the size of its targets', () => {
    const { shared } = fakeShared('copy');
    expect(shared.begin(3000, 200)).toBe(0); expect(shared.begin(200, 1000)).toBe(0);
    expect([shared.canvas.width, shared.canvas.height]).toEqual([3000, 1000]);
    // Keeping both maxima would now need 24 million pixels for a 1.6 million pixel target.
    expect(shared.begin(200, 8000)).toBe(0); expect([shared.canvas.width, shared.canvas.height]).toEqual([200, 8000]);
    expect(shared.begin(100, 100)).toBe(7900);
    shared.dispose();
  });
  it('copies frames when the target has no bitmap renderer', () => {
    const { shared } = fakeShared('bitmap'); const draws: unknown[][] = [];
    const target = document.createElement('canvas'); target.width = 40; target.height = 30;
    vi.spyOn(target, 'getContext').mockImplementation(((kind: string) => kind === '2d' ? { drawImage: (...args: unknown[]) => { draws.push(args); } } : null) as never);
    const present = shared.presenter(target); expect(present).not.toBeNull();
    shared.begin(40, 30); present!();
    expect(draws).toEqual([[shared.canvas, 0, 0, 40, 30, 0, 0, 40, 30]]);
    shared.dispose();
  });
  it('does not serve a glyph cell to an editor with different line metrics', () => {
    const { shared } = fakeShared('copy'); const atlas = shared.atlas(rasterizer().createCanvas);
    const request = (lineHeight: number, baseline: number) => atlas.cell({ kind: 'mask', text: 'a', dpr: 1, width: 8, font: { font: '13px monospace', lineHeight, baseline } })!;
    const compact = request(18, 14), loose = request(24, 19);
    expect(loose).not.toBe(compact); expect(loose.height).toBe(24); expect(request(18, 14)).toBe(compact);
    shared.dispose();
  });
  it('shares one glyph atlas, so text shown by two editors is rasterized once', () => {
    const { shared } = fakeShared('copy'); const frameHost = frames();
    const first = mount(shared, { width: 300, height: 200 }, frameHost);
    frameHost.step(); const uploads = shared.atlas().stats.uploads; expect(uploads).toBeGreaterThan(0);
    const second = mount(shared, { width: 300, height: 200 }, frameHost);
    frameHost.step();
    expect(second.editor.stats.frames).toBe(1); expect(shared.atlas().stats.uploads).toBe(uploads);
    // A different raster scale adds cells without evicting the first editor's.
    const evictions = shared.atlas().stats.evictions;
    second.editor.setScale(2); frameHost.step();
    expect(shared.atlas().stats.uploads).toBeGreaterThan(uploads); expect(shared.atlas().stats.evictions).toBe(evictions);
    first.editor.destroy(); second.editor.destroy(); shared.dispose();
  });
});
