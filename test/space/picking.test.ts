import { afterEach, describe, expect, it, vi } from 'vitest';
import { createSpace, type SpaceOptions } from '../../src/space/index';
import * as editorModule from '../../src/editor';
import { convexIntersection, polygonCentroid } from '../../src/space/depth';
import { add, cross, quatRotate, rayPlane, scale, type Quat, type Vec3 } from '../../src/space/math';
import { viewDepth } from '../../src/space/camera';
import { recordingGL, rasterizer } from '../support/recording-gl';

function setup(options: SpaceOptions = {}) {
  let next = 0, top = 50; const callbacks = new Map<number, FrameRequestCallback>();
  const frameHost = { devicePixelRatio: 1, innerHeight: 600, requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; }, cancelAnimationFrame(id: number) { callbacks.delete(id); },
    step(time = 16) { const pending = [...callbacks.values()]; callbacks.clear(); pending.forEach(cb => cb(time)); } };
  const host = document.createElement('div'); document.body.append(host);
  const space = createSpace(host, { ...options, sharedGl: false, editor: { gl: recordingGL().gl, frameHost, createCanvas: rasterizer().createCanvas } });
  space.element.getBoundingClientRect = () => ({ x: 100, y: top, left: 100, top, right: 900, bottom: top + 600, width: 800, height: 600, toJSON() {} });
  frameHost.step();
  return { space, frameHost, moveTop(value: number) { top = value; } };
}
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });

describe('space picking', () => {
  it.each([100000, 1e9])('SPACE-D01 overlap depth, rather than center depth, determines pick with far=%s', far => {
    const angle = -Math.atan(0.5);
    const { space } = setup({ camera: { projection: 'orthographic', far }, elements: [
      { id: 'a', position: [0, 0, 200], width: 200 / Math.cos(angle), height: 100, orientation: [0, Math.sin(angle / 2), 0, Math.cos(angle / 2)] },
      { id: 'b', position: [80, 0, 220], width: 20, height: 100 },
    ] });
    const p = space.project([80, 0, 240])!; const a = space.getElement('a')!, b = space.getElement('b')!;
    expect(space.pick(p)?.element).toBe(a); expect(Number(a.element.style.zIndex)).toBeGreaterThan(Number(b.element.style.zIndex)); space.destroy();
  });
  it('SPACE-D01 tie picks the same element as the DOM stack', () => {
    const { space } = setup({ elements: [{ id: 'a', position: [0, 0, 0] }, { id: 'b', position: [0, 0, 0] }] });
    const a = space.getElement('a')!, b = space.getElement('b')!, p = space.project([0, 0, 0])!;
    const top = Number(a.element.style.zIndex) > Number(b.element.style.zIndex) ? a : b;
    expect(space.pick(p)?.element).toBe(top); space.destroy();
  });
  it('SPACE-D01 cycle of real rotated elements picks the displayed top element', () => {
    const q = (xSlope: number, ySlope: number): Quat => {
      const n = Math.hypot(xSlope, ySlope, 1), nx = -xSlope / n, ny = -ySlope / n, nz = 1 / n;
      const len = Math.hypot(-ny, nx, 1 + nz); return [-ny / len, nx / len, 0, (1 + nz) / len];
    };
    const specs = [
      { id: 'a', position: [-100, 100, 0] as Vec3, orientation: q(.1, .1), width: 402, height: 402 },
      { id: 'b', position: [100, 100, 0] as Vec3, orientation: q(0, 0), width: 400, height: 400 },
      { id: 'c', position: [0, -100, -20] as Vec3, orientation: q(-.4, 0), width: 431, height: 400 },
    ];
    const { space } = setup({ camera: { projection: 'orthographic' }, elements: specs });
    const planes = specs.map(s => {
      const right = quatRotate(s.orientation, [1, 0, 0]), up = quatRotate(s.orientation, [0, 1, 0]);
      const screen = [[-1, -1], [1, -1], [1, 1], [-1, 1]].map(([x, y]) => {
        const p = space.project(add(s.position, add(scale(right, x * s.width / 2), scale(up, y * s.height / 2))))!; return [p.x, p.y] as [number, number];
      });
      return { ...s, screen, normal: cross(right, up) };
    });
    const depth = (i: number, x: number, y: number) => {
      const ray = space.ray({ x, y }), t = rayPlane(ray.origin, ray.direction, planes[i].position, planes[i].normal)!;
      return viewDepth(space.camera, add(ray.origin, scale(ray.direction, t)));
    };
    for (const [front, back] of [[0, 1], [1, 2], [2, 0]]) {
      const overlap = convexIntersection(planes[front].screen, planes[back].screen); expect(overlap.length).toBeGreaterThan(2);
      const [x, y] = polygonCentroid(overlap); expect(depth(front, x, y)).toBeLessThan(depth(back, x, y));
    }
    const triple = convexIntersection(convexIntersection(planes[0].screen, planes[1].screen), planes[2].screen);
    expect(triple.length).toBeGreaterThan(2); const [x, y] = polygonCentroid(triple);
    const top = space.elements.reduce((a, b) => Number(a.element.style.zIndex) > Number(b.element.style.zIndex) ? a : b);
    expect(space.pick({ x, y })?.element).toBe(top); space.destroy();
  });
  it('SPACE-D03 excludes hidden and depth-culled elements', () => {
    const { space } = setup({ camera: { far: 2000 }, elements: [{ id: 'hidden', position: [0, 0, 0], hidden: true }, { id: 'far', position: [0, 0, -2000] }] });
    expect(space.pick({ x: 500, y: 350 })).toBeNull(); space.destroy();
  });
  it('returns body-local coordinates for a rotated plane', () => {
    const angle = Math.PI / 6, { space } = setup({ elements: [{ id: 'a', position: [0, 0, 0], width: 200, height: 100, orientation: [0, Math.sin(angle / 2), 0, Math.cos(angle / 2)] }] });
    const p = space.project([20 * Math.cos(angle), 10, -20 * Math.sin(angle)])!;
    const hit = space.pick(p)!; expect(hit.element.id).toBe('a'); expect(hit.local.x).toBeCloseTo(120, 6); expect(hit.local.y).toBeCloseTo(40, 6); space.destroy();
  });
  it('SPACE-D03 and SPACE-D10 map rotated body coordinates and reject depth-culled planes', () => {
    const create = vi.spyOn(editorModule, 'createEditor');
    const angle = Math.PI / 6;
    const { space, frameHost } = setup({ camera: { far: 2000 }, elements: [{ id: 'a', position: [0, 0, 0], width: 200, height: 100, orientation: [0, Math.sin(angle / 2), 0, Math.cos(angle / 2)] }] });
    const mapper = create.mock.calls[0][1]!.clientMapper!;
    const local = { x: 120, y: 40 }; const client = mapper.toClient(local)!; const mapped = mapper.toLocal(client)!;
    expect(mapped.x).toBeCloseTo(local.x, 6); expect(mapped.y).toBeCloseTo(local.y, 6);
    const outside = { x: 90, y: 350 }; expect(space.pick(outside)).toBeNull(); expect(mapper.toLocal(outside)).not.toBeNull();
    space.getElement('a')!.update({ position: [0, 0, -2000] }); frameHost.step();
    expect(mapper.toClient(local)).toBeNull(); expect(mapper.toLocal(client)).toBeNull(); space.destroy();
  });
  it('SPACE-D08 reads the root rect once when picking or mapping a dirty scene', () => {
    const create = vi.spyOn(editorModule, 'createEditor');
    const { space } = setup({ elements: [{ id: 'a', position: [0, 0, 0] }] });
    const mapper = create.mock.calls[0][1]!.clientMapper!; const read = vi.spyOn(space.element, 'getBoundingClientRect');
    space.getElement('a')!.update({ position: [1, 0, 0] }); space.pick({ x: 500, y: 350 }); expect(read).toHaveBeenCalledOnce();
    read.mockClear(); space.getElement('a')!.update({ position: [2, 0, 0] }); const client = mapper.toClient({ x: 100, y: 20 })!; expect(read).toHaveBeenCalledOnce();
    read.mockClear(); space.getElement('a')!.update({ position: [3, 0, 0] }); expect(mapper.toLocal(client)).not.toBeNull(); expect(read).toHaveBeenCalledOnce(); space.destroy();
  });
  it('SPACE-D08 uses the new origin in the same callback', () => {
    const { space, moveTop } = setup({ elements: [{ id: 'a', position: [0, 0, 0] }] });
    expect(space.project([0, 0, 0])!.y).toBeCloseTo(350); moveTop(150);
    const p = space.project([0, 0, 0])!; expect(p.y).toBeCloseTo(450); expect(space.pick(p)?.element.id).toBe('a'); space.destroy();
  });
  it('SPACE-D10 clips pick to the root while preserving rays outside', () => {
    const worldPerPixel = 1200 * Math.tan(Math.PI / 8) / 300;
    const { space } = setup({ camera: { projection: 'orthographic' }, elements: [{ id: 'a', position: [-400 * worldPerPixel, 100 * worldPerPixel, 0], width: 60 * worldPerPixel, height: 40 * worldPerPixel }] });
    expect(space.pick({ x: 110, y: 250 })?.element.id).toBe('a'); expect(space.pick({ x: 90, y: 250 })).toBeNull();
    expect(space.ray({ x: 90, y: 250 }).direction).toHaveLength(3); space.destroy();
  });
});
