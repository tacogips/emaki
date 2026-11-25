import { afterEach, describe, expect, it, vi } from 'vitest';
import { createSpace, type SpaceOptions } from '../../src/space/index';
import { wrapSharedGl } from '../../src/render/shared-gl';
import { recordingGL, rasterizer } from '../support/recording-gl';

function setup(options: SpaceOptions = {}) {
  let next = 0; const callbacks = new Map<number, FrameRequestCallback>();
  const frameHost = { devicePixelRatio: 1, innerHeight: 600, requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; }, cancelAnimationFrame(id: number) { callbacks.delete(id); },
    step(time = 16) { const pending = [...callbacks.values()]; callbacks.clear(); pending.forEach(cb => cb(time)); }, get pending() { return callbacks.size; } };
  const rec = recordingGL(4096); const source = document.createElement('canvas'); source.width = 800; source.height = 600;
  const shared = wrapSharedGl(source, rec.gl, 'copy');
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(function (this: HTMLCanvasElement, kind: string) {
    return (kind === '2d' && (this.className === 'emaki-space-overlay' || this.className === 'emaki-canvas') ? { canvas: this, globalCompositeOperation: '', drawImage() {} } : null) as never;
  });
  const host = document.createElement('div'); document.body.append(host);
  const space = createSpace(host, { ...options, sharedGl: shared, editor: { gl: rec.gl, frameHost, createCanvas: rasterizer().createCanvas, ...options.editor } });
  space.element.getBoundingClientRect = () => ({ x: 100, y: 50, left: 100, top: 50, right: 900, bottom: 650, width: 800, height: 600, toJSON() {} });
  return { space, frameHost, rec, shared };
}
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); vi.useRealTimers(); });

describe('space core', () => {
  it('SPACE-D02 resets shared GL state between scene layers', () => {
    const { space, frameHost, rec, shared } = setup(); const gl = rec.gl; const observed: unknown[][] = [];
    space.renderLayer({ draw() { gl.enable(gl.RASTERIZER_DISCARD); gl.pixelStorei(gl.UNPACK_FLIP_Y_WEBGL, 1); } });
    space.renderLayer({ draw() { observed.push([rec.state.enabled.has(gl.RASTERIZER_DISCARD), rec.state.pixelStore.get(gl.UNPACK_FLIP_Y_WEBGL)]); } });
    frameHost.step(); expect(observed).toEqual([[false, false]]); expect(rec.state.enabled.has(gl.RASTERIZER_DISCARD)).toBe(false); space.destroy(); shared.dispose();
  });
  it('SPACE-D05 drags projected touch handles on a rotated editor', () => {
    const angle = Math.PI / 6; const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 0], width: 240, height: 100, orientation: [0, Math.sin(angle / 2), 0, Math.cos(angle / 2)], doc: 'abcdef\nghijkl\nmnopqr' }] });
    const item = space.getElement('a')!, body = item.element.querySelector<HTMLElement>('.emaki-space-element-body')!; Object.defineProperties(body, { offsetWidth: { value: 240 }, offsetHeight: { value: 100 } }); frameHost.step();
    item.editor.dispatch({ selection: { anchor: 1, head: 10 } });
    const point = (x: number, y: number) => space.project([(x - 120) * Math.cos(angle), 50 - y, -(x - 120) * Math.sin(angle)])!;
    const canvas = item.element.querySelector('canvas')!; const send = (type: string, x: number, y: number) => { const p = point(x, y); canvas.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, pointerId: 1, pointerType: 'touch', button: 0, isPrimary: true, clientX: p.x, clientY: p.y })); };
    send('pointerdown', 72, 36); send('pointermove', 88, 45); send('pointerup', 88, 45);
    expect(item.editor.state.selection.main.anchor).toBe(1); expect(item.editor.state.selection.main.head).toBe(19);
    send('pointerdown', 56, 0); send('pointermove', 80, 9); send('pointerup', 80, 9);
    expect(item.editor.state.selection.main.anchor).toBe(4); expect(item.editor.state.selection.main.head).toBe(19); space.destroy(); shared.dispose();
  });
  it('SPACE-D06 leaves a single touch tap on an editor to place its caret', () => {
    const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 0], doc: 'abcdef' }] }); const item = space.getElement('a')!;
    const body = item.element.querySelector<HTMLElement>('.emaki-space-element-body')!; Object.defineProperties(body, { offsetWidth: { value: 240 }, offsetHeight: { value: 48 } }); frameHost.step();
    const p = space.project([-48, 15, 0])!, canvas = body.querySelector('canvas')!;
    for (const type of ['pointerdown', 'pointerup']) canvas.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, pointerId: 1, pointerType: 'touch', button: 0, isPrimary: true, clientX: p.x, clientY: p.y }));
    expect(item.editor.state.selection.main.head).toBe(3); expect(space.active).toBe(item); space.destroy(); shared.dispose();
  });
  it.each([0, Math.PI / 6])('maps a projected pointer to character three and positions the textarea, rotation=%s', angle => {
    const orientation = angle === 0 ? 'billboard' as const : [0, Math.sin(angle / 2), 0, Math.cos(angle / 2)] as [number, number, number, number];
    const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 0], width: 240, height: 48, orientation, doc: 'abcdef' }] });
    const item = space.getElement('a')!, body = item.element.querySelector<HTMLElement>('.emaki-space-element-body')!;
    Object.defineProperties(body, { offsetWidth: { value: 240 }, offsetHeight: { value: 48 } }); frameHost.step();
    const p = space.project([-48 * Math.cos(angle), 15, 48 * Math.sin(angle)])!;
    item.element.querySelector('canvas')!.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, cancelable: true, pointerId: 1, pointerType: 'mouse', button: 0, isPrimary: true, clientX: p.x, clientY: p.y }));
    expect(item.editor.state.selection.main.head).toBe(3); expect(space.active).toBe(item); frameHost.step();
    const textarea = body.querySelector('textarea')!; expect(parseFloat(textarea.style.left)).toBeCloseTo(72); expect(parseFloat(textarea.style.top)).toBeCloseTo(0);
    space.destroy(); shared.dispose();
  });
  it('projects the CSS matrix corner to the same location as the camera', () => {
    const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 0], width: 200, height: 100 }] }); frameHost.step();
    const el = space.getElement('a')!.element;
    const m = el.style.transform.slice(9, -1).split(',').map(Number);
    const corner = space.project([-100, 50, 0])!;
    expect(m).toHaveLength(16); expect(m[12] / m[15]).toBeCloseTo(corner.x - 100, 6); expect(m[13] / m[15]).toBeCloseTo(corner.y - 50, 6);
    space.destroy(); shared.dispose();
  });
  it('SPACE-D01 reverses the displayed stack after orbiting the scene', () => {
    const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 100] }, { id: 'b', position: [0, 0, -100] }] }); frameHost.step();
    const a = space.getElement('a')!, b = space.getElement('b')!;
    expect(Number(a.element.style.zIndex)).toBeGreaterThan(Number(b.element.style.zIndex));
    space.orbit(180, 0); frameHost.step(); expect(Number(b.element.style.zIndex)).toBeGreaterThan(Number(a.element.style.zIndex));
    space.destroy(); shared.dispose();
  });
  it.each(['perspective', 'orthographic'] as const)('SPACE-D03 culls whole planes straddling near and far in %s', projection => {
    const angle = Math.PI / 4;
    const { space, frameHost, shared } = setup({ camera: { projection, near: 10, far: 2000 }, elements: [
      { id: 'inside', position: [0, 0, 0] }, { id: 'beyond', position: [0, 0, -1000] },
      { id: 'near', position: [0, 0, 1190], width: 100, orientation: [0, Math.sin(angle / 2), 0, Math.cos(angle / 2)] },
      { id: 'far', position: [0, 0, -800], width: 100, orientation: [0, Math.sin(angle / 2), 0, Math.cos(angle / 2)] },
    ] }); frameHost.step();
    expect(space.getElement('inside')!.element.dataset.emakiSpaceCulled).toBeUndefined();
    for (const id of ['beyond', 'near', 'far']) expect(space.getElement(id)!.element.dataset.emakiSpaceCulled).toBe('depth');
    space.destroy(); shared.dispose();
  });
  it('SPACE-D07 redraws connector overlay when a layer is added and removed', () => {
    const { space, frameHost, rec, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 0] }, { id: 'b', position: [100, 0, 0] }], connectors: [{ from: { element: 'a' }, to: { element: 'b' } }] });
    frameHost.step(); const draw = vi.fn(); const dispose = space.renderLayer({ draw }); rec.calls.length = 0; frameHost.step();
    expect(draw).toHaveBeenCalledTimes(1); expect(rec.calls.filter(c => c.name === 'drawArrays')).toHaveLength(2);
    dispose(); rec.calls.length = 0; frameHost.step(); expect(draw).toHaveBeenCalledTimes(1); expect(rec.calls.filter(c => c.name === 'drawArrays')).toHaveLength(2);
    expect(frameHost.pending).toBe(0); space.destroy(); shared.dispose();
  });
  it('orbits and pans by background dragging and consumes background wheel', () => {
    const { space, frameHost, shared } = setup(); frameHost.step(); const root = space.element;
    const send = (type: string, x: number, shiftKey = false) => root.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, pointerType: 'mouse', pointerId: 1, button: 0, clientX: x, clientY: 300, shiftKey }));
    send('pointerdown', 100); send('pointermove', 140); send('pointerup', 140); expect(space.camera.yaw).toBeCloseTo(10);
    const target = space.camera.target; send('pointerdown', 100, true); send('pointermove', 140, true); send('pointerup', 140, true);
    expect(space.camera.yaw).toBeCloseTo(10); expect(space.camera.target).not.toEqual(target);
    const distance = space.camera.distance; const wheel = new WheelEvent('wheel', { bubbles: true, cancelable: true, deltaY: 30 }); root.dispatchEvent(wheel);
    expect(wheel.defaultPrevented).toBe(true); expect(space.camera.distance).not.toBe(distance); space.destroy(); shared.dispose();
  });
  it('SPACE-D06 ignores a third touch during an active pinch', () => {
    const { space, frameHost, shared } = setup(); frameHost.step(); const root = space.element;
    const send = (type: string, pointerId: number, x: number) => root.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, pointerType: 'touch', pointerId, clientX: x, clientY: 300 }));
    send('pointerdown', 1, 100); send('pointerdown', 2, 200); send('pointerdown', 3, 400);
    send('pointerup', 1, 100); const distance = space.camera.distance; send('pointermove', 2, 250);
    expect(space.camera.distance).toBe(distance); space.destroy(); shared.dispose();
  });
  it('SPACE-D04 settles mapped LOD in batches of six, prioritizing the active editor, then becomes idle', () => {
    vi.useFakeTimers(); const { space, frameHost, shared } = setup({ elements: Array.from({ length: 8 }, (_, i) => ({ id: `e${i}`, position: [0, 0, 0] as [number, number, number], scale: 2 })) });
    frameHost.step(); const spies = space.elements.map(e => vi.spyOn(e.editor, 'setScale')); space.focus('e7');
    vi.advanceTimersByTime(140); frameHost.step(); expect(spies.filter(s => s.mock.calls.length).length).toBe(6); expect(spies[7]).toHaveBeenCalledOnce();
    const expected = 2 ** (Math.round(4 * Math.log2((300 / Math.tan(Math.PI / 8)) * 2 / 1200)) / 4);
    expect(spies[7]).toHaveBeenCalledWith(expected); expect(space.elements[7].editor.scale).toBe(1); frameHost.step(); expect(spies.filter(s => s.mock.calls.length).length).toBe(8);
    frameHost.step(); expect(frameHost.pending).toBe(0); space.destroy(); shared.dispose();
  });
  it('adds, updates, removes and skips occupied automatic IDs', () => {
    const { space, shared } = setup(); const events: string[] = []; space.onChange(e => events.push(e.type));
    space.addElement({ id: 'element-1', position: [0, 0, 0] }); const b = space.addElement({ position: [1, 2, 3] });
    expect(b.id).not.toBe('element-1'); b.update({ position: [2, 3, 4] }); expect(b.position).toEqual([2, 3, 4]);
    expect(space.removeElement(b.id)).toBe(true); b.update({ position: [0, 0, 0] }); b.remove();
    expect(space.getElement(b.id)).toBeUndefined(); expect(events).toEqual(['add', 'add', 'update', 'remove']); space.destroy(); shared.dispose();
  });
  it.each(['removeElement', 'handle.remove'] as const)('drops incident connectors after %s', method => {
    const { space, frameHost, rec, shared } = setup({ elements: [{ id: 'a', position: [-100, 0, 0] }, { id: 'b', position: [0, 0, 0] }, { id: 'c', position: [100, 0, 0] }],
      connectors: [{ id: 'ab', from: { element: 'a' }, to: { element: 'b' } }, { id: 'bc', from: { element: 'b' }, to: { element: 'c' } }] });
    frameHost.step(); if (method === 'removeElement') space.removeElement('b'); else space.getElement('b')!.remove();
    expect(space.connectors).toHaveLength(0); rec.calls.length = 0; frameHost.step();
    expect(rec.calls.filter(c => c.name === 'drawArrays')).toHaveLength(0);
    expect(() => space.setConnectors([{ from: { element: 'a' }, to: { element: 'c' } }])).not.toThrow(); space.destroy(); shared.dispose();
  });
  it('uses no overlay or framebuffer without connectors or layers', () => {
    const { space, frameHost, rec, shared } = setup(); frameHost.step();
    expect(space.element.querySelector('.emaki-space-overlay')).toBeNull();
    expect(rec.calls.some(c => c.name === 'createFramebuffer')).toBe(false); space.destroy(); shared.dispose();
  });
  it('SPACE-D07 redraws a layer on requestFrame and tears down the last layer', () => {
    const { space, frameHost, shared } = setup(); frameHost.step(); let color = 'blue'; const seen: string[] = [];
    const dispose = space.renderLayer({ draw() { seen.push(color); return false; } }); frameHost.step(); expect(seen).toEqual(['blue']);
    color = 'red'; space.requestFrame(); frameHost.step(); expect(seen).toEqual(['blue', 'red']);
    dispose(); expect(space.element.querySelector('.emaki-space-overlay')).toBeNull(); space.destroy(); shared.dispose();
  });
  it('SPACE-D07 draws the first layer once and returns to idle after disposal', () => {
    vi.useFakeTimers(); const { space, frameHost, shared } = setup(); frameHost.step(); vi.advanceTimersByTime(140); frameHost.step();
    expect(frameHost.pending).toBe(0); const draw = vi.fn(() => false); const dispose = space.renderLayer({ draw });
    expect(space.element.querySelector('.emaki-space-overlay')).not.toBeNull(); expect(frameHost.pending).toBe(1); frameHost.step();
    expect(draw).toHaveBeenCalledOnce(); expect(frameHost.pending).toBe(0); dispose();
    expect(space.element.querySelector('.emaki-space-overlay')).toBeNull(); expect(frameHost.pending).toBe(0); space.destroy(); shared.dispose();
  });
  it('prepass includes displayed planes only, then includes reshown elements', () => {
    const { space, frameHost, rec, shared } = setup({ camera: { far: 2000 }, elements: [
      { id: 'shown', position: [0, 0, 0] }, { id: 'hidden', position: [0, 0, 0], hidden: true },
      { id: 'side', position: [50000, 0, 0] }, { id: 'depth', position: [0, 0, -2000] },
    ] });
    space.renderLayer({ draw() {} }); rec.calls.length = 0; frameHost.step();
    expect(rec.calls.filter(c => c.name === 'drawArrays').map(c => c.args[2])).toEqual([6]);
    space.getElement('hidden')!.update({ hidden: false }); rec.calls.length = 0; frameHost.step();
    expect(rec.calls.filter(c => c.name === 'drawArrays').map(c => c.args[2])).toEqual([12]);
    space.getElement('depth')!.update({ position: [0, 0, 0] }); rec.calls.length = 0; frameHost.step();
    expect(rec.calls.filter(c => c.name === 'drawArrays').map(c => c.args[2])).toEqual([18]); space.destroy(); shared.dispose();
  });
  it.each([true, false])('SPACE-D06 pinch takeover cancels element touch regardless of landing order: element first=%s', elementFirst => {
    const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 0], doc: 'abcdef' }] }); frameHost.step();
    const canvas = space.getElement('a')!.element.querySelector('canvas')!; const cancel = vi.fn(); canvas.addEventListener('pointercancel', cancel);
    const send = (target: Element, type: string, pointerId: number, clientX: number) => target.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, pointerType: 'touch', pointerId, clientX, clientY: 350, isPrimary: pointerId === 1 }));
    if (elementFirst) { send(canvas, 'pointerdown', 1, 480); send(space.element, 'pointerdown', 2, 520); }
    else { send(space.element, 'pointerdown', 1, 520); send(canvas, 'pointerdown', 2, 480); }
    expect(cancel).toHaveBeenCalledOnce(); const before = space.camera.distance;
    send(space.element, 'pointermove', 2, 600); expect(space.camera.distance).not.toBe(before);
    send(space.element, 'pointerup', 1, 480); send(space.element, 'pointerup', 2, 600);
    expect(space.active).toBeNull(); expect(space.getElement('a')!.editor.state.selection.main.head).toBe(0); space.destroy(); shared.dispose();
  });
  it('SPACE-D09 draws connectors to side-culled elements but excludes hidden and depth-culled endpoints', () => {
    const { space, frameHost, rec, shared } = setup({ camera: { far: 2000 }, elements: [
      { id: 'a', position: [0, 0, 0] }, { id: 'b', position: [50000, 0, 0] },
    ], connectors: [{ from: { element: 'a' }, to: { element: 'b' } }] });
    frameHost.step(); expect(space.getElement('b')!.element.dataset.emakiSpaceCulled).toBe('side');
    expect(rec.calls.filter(c => c.name === 'drawArrays')).toHaveLength(2);
    const b = space.getElement('b')!; b.update({ hidden: true }); rec.calls.length = 0; frameHost.step();
    expect(rec.calls.filter(c => c.name === 'drawArrays')).toHaveLength(1);
    b.update({ hidden: false, position: [0, 0, -2000] }); rec.calls.length = 0; frameHost.step();
    expect(b.element.dataset.emakiSpaceCulled).toBe('depth'); expect(rec.calls.filter(c => c.name === 'drawArrays')).toHaveLength(1);
    space.destroy(); shared.dispose();
  });

  it('continues frame hooks only while requested', () => {
    const { space, frameHost, shared } = setup(); frameHost.step(); let count = 0;
    const off = space.onFrame(() => ++count < 3); frameHost.step(100); frameHost.step(116); frameHost.step(132);
    expect(count).toBe(3); expect(frameHost.pending).toBe(0); off(); space.destroy(); shared.dispose();
  });
  it('routes focus and clears it when an active element is hidden', () => {
    const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 0] }] }); frameHost.step();
    space.focus('a'); expect(space.active?.id).toBe('a'); space.getElement('a')!.update({ hidden: true }); frameHost.step();
    expect(space.active).toBeNull(); expect(document.activeElement).toBe(space.element); space.destroy(); shared.dispose();
  });
  it('dollies on background wheel and preserves plain wheel on the active editor', () => {
    const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [0, 0, 0], doc: Array(40).fill('line').join('\n') }] }); frameHost.step(); space.focus('a');
    const item = space.getElement('a')!; const body = item.element.querySelector('.emaki-space-element-body')!;
    const captureStates: boolean[] = []; const capture = vi.fn((e: Event) => captureStates.push(e.defaultPrevented)); const bubble = vi.fn();
    space.element.addEventListener('wheel', capture, { capture: true }); space.element.addEventListener('wheel', bubble);
    const before = space.camera.distance; const scrollBefore = item.editor.scrollTop;
    body.dispatchEvent(new WheelEvent('wheel', { bubbles: true, cancelable: true, deltaY: 30 }));
    expect(capture).toHaveBeenCalledOnce(); expect(captureStates).toEqual([false]); expect(bubble).toHaveBeenCalledOnce(); expect(space.camera.distance).toBe(before); expect(item.editor.scrollTop).toBeGreaterThan(scrollBefore);
    const scrollAfter = item.editor.scrollTop; const ctrl = new WheelEvent('wheel', { bubbles: true, cancelable: true, deltaY: 30, ctrlKey: true }); body.dispatchEvent(ctrl);
    expect(ctrl.defaultPrevented).toBe(true); expect(space.camera.distance).not.toBe(before); expect(item.editor.scrollTop).toBe(scrollAfter); expect(bubble).toHaveBeenCalledOnce(); space.destroy(); shared.dispose();
  });
  it('flyTo finishes and interruptions resolve the previous promise false', async () => {
    const { space, frameHost, shared } = setup({ elements: [{ id: 'a', position: [10, 20, 30] }] }); frameHost.step();
    const interrupted = space.flyTo({ yaw: 90 }, { duration: 100 }); frameHost.step(100);
    const finished = space.flyTo({ element: 'a' }, { duration: 100 }); expect(await interrupted).toBe(false);
    frameHost.step(200); frameHost.step(300); expect(await finished).toBe(true); expect(space.camera.target).toEqual([10, 20, 30]); expect(space.camera.distance).toBeCloseTo(300 / Math.tan(Math.PI / 8));
    const gestureCancelled = space.flyTo({ yaw: 30 }); space.element.dispatchEvent(new PointerEvent('pointerdown', { bubbles: true, pointerId: 4, pointerType: 'mouse', button: 0 })); expect(await gestureCancelled).toBe(false);
    const cancelled = space.flyTo({ yaw: 30 }); space.destroy(); expect(await cancelled).toBe(false); shared.dispose();
  });

});
