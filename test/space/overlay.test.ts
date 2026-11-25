import { afterEach, describe, expect, it, vi } from 'vitest';
import { createEditor } from '../../src/editor';
import { wrapSharedGl } from '../../src/render/shared-gl';
import { DEFAULT_CAMERA } from '../../src/space/camera';
import { createOverlay, type OverlayFrame, type SpaceLayerSpec } from '../../src/space/overlay';
import { recordingGL, rasterizer } from '../support/recording-gl';

const identity = new Float32Array([1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]);
function frame(layers: SpaceLayerSpec[] = []): OverlayFrame {
  return { width: 100, height: 80, dpr: 1, frameMs: 10, camera: DEFAULT_CAMERA, view: identity, projection: identity, viewProjection: identity,
    project: () => null, planes: [], polylines: [], layers };
}
function setup() {
  const rec = recordingGL(4096); const gl = rec.gl;
  (gl as unknown as Record<string, unknown>).scissor = () => {};
  const source = document.createElement('canvas'); source.width = 200; source.height = 200;
  const shared = wrapSharedGl(source, gl, 'copy'); const parent = document.createElement('div'); document.body.append(parent);
  const presented = vi.fn(() => rec.calls.push({ name: 'present', args: [] }));
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(function (this: HTMLCanvasElement, kind: string) {
    return (kind === '2d' && (this.className === 'emaki-space-overlay' || this.className === 'emaki-canvas') ? { canvas: this, globalCompositeOperation: '', drawImage: presented } : null) as never;
  });
  const reportError = vi.fn(); const overlay = createOverlay({ parent, shared, reportError });
  return { rec, gl, source, shared, parent, overlay, reportError, presented };
}
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });

describe('space overlay', () => {
  it('creates an inert canvas and makes no GL calls without draw', () => {
    const { rec, overlay, parent } = setup();
    expect(rec.calls).toHaveLength(0); expect(parent.contains(overlay.canvas)).toBe(true);
    expect(overlay.canvas.style.pointerEvents).toBe('none'); overlay.dispose();
  });
  it('skips drawing with a null context', () => {
    const source = document.createElement('canvas'); const shared = wrapSharedGl(source, null, 'copy');
    const parent = document.createElement('div'); const overlay = createOverlay({ parent, shared, reportError: vi.fn() });
    expect(overlay.draw(frame())).toBe(false); expect(parent.contains(overlay.canvas)).toBe(true); overlay.dispose(); shared.dispose();
  });
  it('orders prepass, connectors, layers, reset, blit, presentation and final reset', () => {
    const { rec, gl, overlay, presented } = setup();
    const f = frame([{ draw() { rec.calls.push({ name: 'layer', args: [] }); return true; } }]);
    f.planes = [[[0, 0, 0], [1, 0, 0], [1, 1, 0], [0, 1, 0]], [[0, 0, 1], [1, 0, 1], [1, 1, 1], [0, 1, 1]]];
    f.polylines = [{ points: [[0, 0, 0], [1, 1, 0]], color: [1, 0, 0, 1], width: 2 }];
    expect(overlay.draw(f)).toBe(true);
    const calls = rec.calls; const at = (name: string, from = 0) => calls.findIndex((c, i) => i >= from && c.name === name);
    const clear = at('clear'), plane = at('drawArrays', clear), line = at('drawArrays', plane + 1), layer = at('layer', line), blit = at('blitFramebuffer', layer), present = at('present', blit);
    expect(clear).toBeGreaterThanOrEqual(0); expect(plane).toBeGreaterThan(clear); expect(line).toBeGreaterThan(plane);
    expect(layer).toBeGreaterThan(line); expect(blit).toBeGreaterThan(layer); expect(present).toBeGreaterThan(blit);
    expect(calls.slice(clear, plane).some(c => c.name === 'colorMask' && c.args.every(v => v === false))).toBe(true);
    expect(calls.slice(clear, plane).some(c => c.name === 'depthMask' && c.args[0] === true)).toBe(true);
    expect(calls.slice(plane, line).some(c => c.name === 'depthMask' && c.args[0] === false)).toBe(true);
    expect(calls.slice(plane, line).some(c => c.name === 'enable' && c.args[0] === gl.BLEND)).toBe(true);
    expect(calls.slice(layer, blit).some(c => c.name === 'disable' && c.args[0] === gl.RASTERIZER_DISCARD)).toBe(true);
    expect(calls[blit].args[5]).toBe(120); expect(presented).toHaveBeenCalledOnce();
    expect(calls.slice(present + 1).some(c => c.name === 'pixelStorei' && c.args[0] === gl.UNPACK_FLIP_Y_WEBGL && c.args[1] === false)).toBe(true);
    overlay.dispose();
  });
  it('presents empty frames and combines layer animation results', () => {
    const { rec, overlay, presented } = setup();
    expect(overlay.draw(frame([{ draw: () => false }, { draw: () => undefined }]))).toBe(false);
    expect(rec.calls.filter(c => c.name === 'drawArrays')).toHaveLength(0); expect(presented).toHaveBeenCalledOnce();
    expect(overlay.draw(frame([{ draw: () => true }]))).toBe(true); overlay.dispose();
  });
  it('reports layer exceptions and continues', () => {
    const { overlay, reportError } = setup(); const error = new Error('layer failed'); const later = vi.fn();
    expect(overlay.draw(frame([{ draw() { throw error; } }, { draw: later }]))).toBe(false);
    expect(reportError).toHaveBeenCalledOnce(); expect(reportError).toHaveBeenCalledWith(error); expect(later).toHaveBeenCalledOnce(); overlay.dispose();
  });
  it('recreates resources after context restoration and disposes idempotently', () => {
    const { rec, overlay, source, parent } = setup(); overlay.draw(frame());
    const before = [...rec.live.values()].filter(v => v === 'Program').length; expect(before).toBe(2);
    source.dispatchEvent(new Event('webglcontextlost', { cancelable: true })); rec.lose();
    source.dispatchEvent(new Event('webglcontextrestored')); expect(overlay.contextGeneration).toBe(1);
    overlay.draw(frame()); expect([...rec.live.values()].filter(v => v === 'Program')).toHaveLength(2);
    overlay.dispose(); expect(parent.contains(overlay.canvas)).toBe(false); expect(rec.deleted).toContain('Framebuffer'); expect(rec.deleted).toContain('Renderbuffer');
    const deleted = rec.deleted.length; overlay.dispose(); expect(rec.deleted).toHaveLength(deleted);
  });
  it.each([false, true])('restores shared state after a layer that throws=%s and lets an editor render', throws => {
    const { rec, gl, overlay, shared } = setup(); const buffer = gl.createBuffer()!;
    overlay.draw(frame([{ draw() {
      gl.enable(gl.RASTERIZER_DISCARD); gl.bindBuffer(gl.PIXEL_UNPACK_BUFFER, buffer);
      gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 1); gl.enable(gl.DEPTH_TEST);
      if (throws) throw new Error('failure');
    } }]));
    for (const cap of [gl.RASTERIZER_DISCARD, gl.DEPTH_TEST, gl.BLEND]) expect(rec.state.enabled.has(cap)).toBe(false);
    expect(rec.state.enabled.has(gl.DITHER)).toBe(true); expect(rec.state.buffers.get(gl.PIXEL_UNPACK_BUFFER)).toBeNull();
    expect(rec.state.pixelStore.get(gl.UNPACK_FLIP_Y_WEBGL)).toBe(false);
    let callback: FrameRequestCallback | undefined;
    const host = document.createElement('div'); document.body.append(host);
    host.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 100, bottom: 80, width: 100, height: 80, toJSON() {} });
    const editor = createEditor(host, { doc: 'Hello', sharedGl: shared, createCanvas: rasterizer().createCanvas,
      frameHost: { devicePixelRatio: 1, innerHeight: 800, requestAnimationFrame(cb) { callback = cb; return 1; }, cancelAnimationFrame() {} } });
    const start = rec.drawStates.length; callback?.(10); const draws = rec.drawStates.slice(start);
    expect(draws.some(d => d.name === 'drawArraysInstanced')).toBe(true);
    expect(draws.some(d => d.name === 'texSubImage2D')).toBe(true);
    expect(draws.every(d => !d.discard && d.unpackBuffer === null)).toBe(true);
    editor.destroy(); gl.deleteBuffer(buffer); overlay.dispose(); shared.dispose();
  });
});
