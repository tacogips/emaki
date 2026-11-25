export type Vec3 = [number, number, number];
export type Quat = [number, number, number, number];
export type Mat4 = Float64Array;

export const add = (a: Vec3, b: Vec3): Vec3 => [a[0] + b[0], a[1] + b[1], a[2] + b[2]];
export const sub = (a: Vec3, b: Vec3): Vec3 => [a[0] - b[0], a[1] - b[1], a[2] - b[2]];
export const scale = (v: Vec3, s: number): Vec3 => [v[0] * s, v[1] * s, v[2] * s];
export const dot = (a: Vec3, b: Vec3): number => a[0] * b[0] + a[1] * b[1] + a[2] * b[2];
export const cross = (a: Vec3, b: Vec3): Vec3 => [a[1] * b[2] - a[2] * b[1], a[2] * b[0] - a[0] * b[2], a[0] * b[1] - a[1] * b[0]];
export const length = (v: Vec3): number => Math.hypot(...v);
export const normalize = (v: Vec3): Vec3 => scale(v, 1 / length(v));
export function quatNormalize(q: Quat): Quat {
  const n = Math.hypot(...q);
  if (!Number.isFinite(n) || n === 0) throw new RangeError('Invalid quaternion');
  return [q[0] / n, q[1] / n, q[2] / n, q[3] / n];
}
export function quatRotate(q: Quat, v: Vec3): Vec3 {
  const u: Vec3 = [q[0], q[1], q[2]];
  const t = scale(cross(u, v), 2);
  return add(v, add(scale(t, q[3]), cross(u, t)));
}
export function multiply(a: Mat4, b: Mat4): Mat4 {
  const out = new Float64Array(16);
  for (let col = 0; col < 4; col++) for (let row = 0; row < 4; row++)
    for (let k = 0; k < 4; k++) out[col * 4 + row] += a[k * 4 + row] * b[col * 4 + k];
  return out;
}
export function invert(m: Mat4): Mat4 | null {
  const rows = Array.from({ length: 4 }, (_, r) => Array.from({ length: 8 }, (_, c) => c < 4 ? m[c * 4 + r] : Number(c - 4 === r)));
  let determinant = 1;
  for (let col = 0; col < 4; col++) {
    let pivot = col;
    for (let r = col + 1; r < 4; r++) if (Math.abs(rows[r][col]) > Math.abs(rows[pivot][col])) pivot = r;
    if (rows[pivot][col] === 0) return null;
    if (pivot !== col) { [rows[pivot], rows[col]] = [rows[col], rows[pivot]]; determinant = -determinant; }
    const value = rows[col][col];
    determinant *= value;
    for (let c = 0; c < 8; c++) rows[col][c] /= value;
    for (let r = 0; r < 4; r++) if (r !== col) {
      const factor = rows[r][col];
      for (let c = 0; c < 8; c++) rows[r][c] -= factor * rows[col][c];
    }
  }
  if (Math.abs(determinant) < 1e-12) return null;
  return new Float64Array(Array.from({ length: 16 }, (_, i) => rows[i % 4][4 + Math.floor(i / 4)]));
}
export function lookAt(eye: Vec3, target: Vec3, up: Vec3): Mat4 {
  const back = normalize(sub(eye, target));
  const right = normalize(cross(up, back));
  const actualUp = cross(back, right);
  return new Float64Array([right[0], actualUp[0], back[0], 0, right[1], actualUp[1], back[1], 0, right[2], actualUp[2], back[2], 0, -dot(right, eye), -dot(actualUp, eye), -dot(back, eye), 1]);
}
export function perspective(fovYDeg: number, aspect: number, near: number, far: number): Mat4 {
  const f = 1 / Math.tan(fovYDeg * Math.PI / 360);
  return new Float64Array([f / aspect, 0, 0, 0, 0, f, 0, 0, 0, 0, (far + near) / (near - far), -1, 0, 0, 2 * far * near / (near - far), 0]);
}
export function orthographic(halfW: number, halfH: number, near: number, far: number): Mat4 {
  return new Float64Array([1 / halfW, 0, 0, 0, 0, 1 / halfH, 0, 0, 0, 0, -2 / (far - near), 0, 0, 0, -(far + near) / (far - near), 1]);
}
export function transform4(m: Mat4, v: [number, number, number, number]): [number, number, number, number] {
  return [0, 1, 2, 3].map(r => m[r] * v[0] + m[4 + r] * v[1] + m[8 + r] * v[2] + m[12 + r] * v[3]) as [number, number, number, number];
}
export function rayPlane(origin: Vec3, dir: Vec3, point: Vec3, normal: Vec3): number | null {
  const denominator = dot(dir, normal);
  return Math.abs(denominator) < 1e-6 ? null : dot(sub(point, origin), normal) / denominator;
}
export const toFloat32 = (m: Mat4): Float32Array => new Float32Array(m);
