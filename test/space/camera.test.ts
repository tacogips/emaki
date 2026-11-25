// @vitest-environment node
import { describe, expect, it } from 'vitest';
import { invert, lookAt, multiply, orthographic, perspective, quatNormalize, quatRotate, rayPlane, toFloat32, transform4 } from '../../src/space/math';
import type { Vec3 } from '../../src/space/math';
import { cameraEye, DEFAULT_CAMERA, dolly, easeInOutCubic, focalLength, interpolateCamera, normalizeCamera, orbit, pan, projectPoint, rayAt } from '../../src/space/camera';
import type { SpaceCamera } from '../../src/space/camera';

const limits = { minDistance: 50, maxDistance: 50000 };
const camera = (patch: Partial<SpaceCamera> = {}): SpaceCamera => normalizeCamera(patch, DEFAULT_CAMERA, limits);
const close = (a: number, b: number): void => { expect(a).toBeCloseTo(b, 8); };

describe('space math', () => {
  it('uses right-handed view and WebGL projection matrices', () => {
    expect(transform4(lookAt([0, 0, 10], [0, 0, 0], [0, 1, 0]), [0, 0, 0, 1])).toEqual([0, 0, -10, 1]);
    for (const z of [-1, -100]) {
      const p = transform4(perspective(90, 1, 1, 100), [1, 0, z, 1]);
      close(p[2] / p[3], z === -1 ? -1 : 1);
      if (z === -1) close(p[0] / p[3], 1);
      const o = transform4(orthographic(1, 1, 1, 100), [0, 0, z, 1]);
      close(o[2], z === -1 ? -1 : 1);
    }
  });
  it('inverts column-major matrices and rejects singular or tiny determinants', () => {
    const m = new Float64Array([2, 1, 0, 0, 0, 3, 1, 0, 1, 0, 4, 0, 5, 6, 7, 1]);
    const inv = invert(m)!;
    const product = multiply(m, inv);
    const result = invert(product)!;
    for (let i = 0; i < 16; i++) close(result[i], i % 5 === 0 ? 1 : 0);
    expect(invert(new Float64Array(16))).toBeNull();
    expect(invert(new Float64Array([1e-13, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]))).toBeNull();
    expect(toFloat32(m)).toBeInstanceOf(Float32Array);
  });
  it('handles quaternions and parallel rays', () => {
    expect(() => quatNormalize([0, 0, 0, 0])).toThrow('Invalid quaternion');
    expect(() => quatNormalize([Infinity, 0, 0, 1])).toThrow('Invalid quaternion');
    const v = quatRotate(quatNormalize([0, 0, 1, 1]), [1, 0, 0]);
    close(v[0], 0); close(v[1], 1);
    expect(rayPlane([0, 0, 1], [1, 0, 0], [0, 0, 0], [0, 0, 1])).toBeNull();
    expect(rayPlane([0, 0, 1], [0, 0, -1], [0, 0, 0], [0, 0, 1])).toBe(1);
  });
});
describe('camera', () => {
  it('projects the default target and computes focal length', () => {
    const p = projectPoint(DEFAULT_CAMERA, 800, 600, [0, 0, 0])!;
    close(p.x, 400); close(p.y, 300); close(p.depth, 1200);
    expect(focalLength(DEFAULT_CAMERA, 600)).toBeCloseTo(724.264, 2);
  });
  for (const projection of ['perspective', 'orthographic'] as const) {
    it(`${projection} rays round trip and near/far clipping is inclusive`, () => {
      const c = camera({ projection, yaw: 25, pitch: -20 });
      const points: Vec3[] = [[0, 0, 0], [100, 50, 30], [-200, 80, -70], [30, -100, 200], [15, 70, -300]];
      for (const point of points) {
        const p = projectPoint(c, 800, 600, point)!;
        const ray = rayAt(c, 800, 600, p);
        const delta = point.map((x, i) => x - ray.origin[i]);
        const t = delta.reduce((sum, x, i) => sum + x * ray.direction[i], 0);
        expect(Math.hypot(...delta.map((x, i) => x - t * ray.direction[i]))).toBeLessThan(1e-6);
      }
      const straight = camera({ projection });
      for (const depth of [straight.near, straight.far]) expect(projectPoint(straight, 800, 600, [0, 0, straight.distance - depth])).not.toBeNull();
      for (const depth of [straight.near - 1e-6, straight.far + 1e-6]) expect(projectPoint(straight, 800, 600, [0, 0, straight.distance - depth])).toBeNull();
    });
  }
  it('validates and clamps camera fields', () => {
    for (const [patch, field] of [[{ near: 0 }, 'near'], [{ fov: 0 }, 'fov'], [{ fov: 171 }, 'fov'], [{ distance: NaN }, 'distance'], [{ far: 1 }, 'far'], [{ target: [0, 1] }, 'target'], [{ projection: 'bad' }, 'projection']] as const) {
      expect(() => camera(patch as Partial<SpaceCamera>)).toThrow(new RegExp(field));
    }
    const c = camera({ distance: 1, pitch: 120, yaw: 190 });
    expect(c.distance).toBe(50); expect(c.pitch).toBe(89); expect(c.yaw).toBe(-170);
    expect(camera({ distance: 1e6 }).distance).toBe(50000);
    expect(c.target).not.toBe(DEFAULT_CAMERA.target);
  });
  it('orbits, pans with content, and dollies', () => {
    const eye = cameraEye(orbit(DEFAULT_CAMERA, 90, 0));
    close(eye[0], 1200); close(eye[2], 0);
    const moved = pan(DEFAULT_CAMERA, 100, 0, 600);
    const k = 2 * 1200 * Math.tan(Math.PI / 8) / 600;
    close(moved.target[0], -100 * k);
    close(projectPoint(moved, 800, 600, [0, 0, 0])!.x, 500);
    expect(dolly(DEFAULT_CAMERA, 2, limits).distance).toBe(2400);
    expect(dolly(DEFAULT_CAMERA, 100, limits).distance).toBe(50000);
  });
  it('interpolates the short yaw arc and logarithmic distance', () => {
    const from = camera({ distance: 100, yaw: 170 });
    const to = camera({ distance: 400, yaw: -170, target: [10, 20, 30], projection: 'orthographic' });
    const mid = interpolateCamera(from, to, 0.5);
    close(mid.distance, 200); expect(mid.yaw).toBe(180); expect(mid.target).toEqual([5, 10, 15]);
    expect(mid.projection).toBe('orthographic'); expect(interpolateCamera(from, to, 0).projection).toBe('perspective');
    expect([easeInOutCubic(-1), easeInOutCubic(0.5), easeInOutCubic(2)]).toEqual([0, 0.5, 1]);
  });
});
