import { add, cross, dot, lookAt, normalize, orthographic, perspective, scale, sub, transform4 } from './math';
import type { Mat4, Vec3 } from './math';

export interface SpaceCamera { projection: 'perspective' | 'orthographic'; target: Vec3; distance: number; yaw: number; pitch: number; fov: number; near: number; far: number }
export interface CameraLimits { minDistance: number; maxDistance: number }
export const DEFAULT_CAMERA: SpaceCamera = { projection: 'perspective', target: [0, 0, 0], distance: 1200, yaw: 0, pitch: 0, fov: 45, near: 10, far: 100000 };
const clamp = (n: number, min: number, max: number): number => Math.max(min, Math.min(max, n));
const yawAngle = (n: number): number => ((n % 360 + 540) % 360) - 180 || 0;
const normalizedYaw = (n: number): number => yawAngle(n) === -180 ? 180 : yawAngle(n);
const radians = (degrees: number): number => degrees * Math.PI / 180;
export function normalizeCamera(patch: Partial<SpaceCamera>, base: SpaceCamera, limits: CameraLimits): SpaceCamera {
  const c = { ...base, ...patch };
  if (c.projection !== 'perspective' && c.projection !== 'orthographic') throw new RangeError('Invalid camera.projection');
  if (!Array.isArray(c.target) || c.target.length !== 3 || !c.target.every(Number.isFinite)) throw new RangeError('Invalid camera.target');
  for (const key of ['distance', 'yaw', 'pitch', 'fov', 'near', 'far'] as const) if (!Number.isFinite(c[key])) throw new RangeError(`Invalid camera.${key}`);
  if (c.fov < 1 || c.fov > 170) throw new RangeError('Invalid camera.fov');
  if (c.near <= 0) throw new RangeError('Invalid camera.near');
  if (c.far <= c.near) throw new RangeError('Invalid camera.far');
  return { ...c, target: [...c.target], distance: clamp(c.distance, limits.minDistance, limits.maxDistance), pitch: clamp(c.pitch, -89, 89), yaw: normalizedYaw(c.yaw) };
}
export function cameraEye(c: SpaceCamera): Vec3 {
  const p = radians(c.pitch), y = radians(c.yaw);
  return add(c.target, scale([Math.cos(p) * Math.sin(y), Math.sin(p), Math.cos(p) * Math.cos(y)], c.distance));
}
export function cameraBasis(c: SpaceCamera): { right: Vec3; up: Vec3; back: Vec3 } {
  const back = normalize(sub(cameraEye(c), c.target));
  const right = normalize(cross([0, 1, 0], back));
  return { right, up: cross(back, right), back };
}
export const viewMatrix = (c: SpaceCamera): Mat4 => lookAt(cameraEye(c), c.target, [0, 1, 0]);
export function projectionMatrix(c: SpaceCamera, width: number, height: number): Mat4 {
  const halfH = c.distance * Math.tan(radians(c.fov) / 2);
  return c.projection === 'perspective' ? perspective(c.fov, width / height, c.near, c.far) : orthographic(halfH * width / height, halfH, c.near, c.far);
}
export const viewportMatrix = (width: number, height: number): Mat4 => new Float64Array([width / 2, 0, 0, 0, 0, -height / 2, 0, 0, 0, 0, 1, 0, width / 2, height / 2, 0, 1]);
export const focalLength = (c: SpaceCamera, height: number): number => height / 2 / Math.tan(radians(c.fov) / 2);
export const viewDepth = (c: SpaceCamera, world: Vec3): number => dot(sub(cameraEye(c), world), cameraBasis(c).back);
export function projectPoint(c: SpaceCamera, width: number, height: number, world: Vec3): { x: number; y: number; depth: number } | null {
  const depth = viewDepth(c, world);
  if (depth < c.near || depth > c.far) return null;
  const v = transform4(viewMatrix(c), [...world, 1]);
  const p = transform4(projectionMatrix(c, width, height), v);
  return { x: (p[0] / p[3] + 1) * width / 2, y: (1 - p[1] / p[3]) * height / 2, depth };
}
export function rayAt(c: SpaceCamera, width: number, height: number, local: { x: number; y: number }): { origin: Vec3; direction: Vec3 } {
  const basis = cameraBasis(c), eye = cameraEye(c);
  const halfH = Math.tan(radians(c.fov) / 2) * (c.projection === 'perspective' ? c.near : c.distance);
  const offset = add(scale(basis.right, (2 * local.x / width - 1) * halfH * width / height), scale(basis.up, (1 - 2 * local.y / height) * halfH));
  const nearPoint = add(add(eye, scale(basis.back, -c.near)), offset);
  return c.projection === 'perspective' ? { origin: eye, direction: normalize(sub(nearPoint, eye)) } : { origin: nearPoint, direction: scale(basis.back, -1) };
}
export function orbit(c: SpaceCamera, dYaw: number, dPitch: number): SpaceCamera {
  return normalizeCamera({ yaw: c.yaw + dYaw, pitch: c.pitch + dPitch }, c, { minDistance: -Infinity, maxDistance: Infinity });
}
export function pan(c: SpaceCamera, dx: number, dy: number, height: number): SpaceCamera {
  const { right, up } = cameraBasis(c), k = 2 * c.distance * Math.tan(radians(c.fov) / 2) / height;
  // Move the target opposite the drag so content follows the pointer.
  return { ...c, target: add(c.target, add(scale(right, -dx * k), scale(up, dy * k))) };
}
export function dolly(c: SpaceCamera, factor: number, limits: CameraLimits): SpaceCamera { return normalizeCamera({ distance: c.distance * factor }, c, limits); }
export function interpolateCamera(from: SpaceCamera, to: SpaceCamera, t: number): SpaceCamera {
  const lerp = (a: number, b: number): number => a + (b - a) * t;
  return { projection: t > 0 ? to.projection : from.projection, target: [lerp(from.target[0], to.target[0]), lerp(from.target[1], to.target[1]), lerp(from.target[2], to.target[2])], distance: Math.exp(lerp(Math.log(from.distance), Math.log(to.distance))), yaw: normalizedYaw(from.yaw + normalizedYaw(to.yaw - from.yaw) * t), pitch: lerp(from.pitch, to.pitch), fov: lerp(from.fov, to.fov), near: lerp(from.near, to.near), far: lerp(from.far, to.far) };
}
export function easeInOutCubic(t: number): number { t = clamp(t, 0, 1); return t < 0.5 ? 4 * t ** 3 : 1 - (-2 * t + 2) ** 3 / 2; }
