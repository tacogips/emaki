import type { Rgba } from '../types';

export type Point3 = readonly [number, number, number];
export type Rgba4 = readonly [number, number, number, number];
export type SpaceAnchor = { element: string; at?: [number, number] } | { point: [number, number, number] };
export interface SpaceConnectorSpec {
  id?: string;
  from: SpaceAnchor;
  to: SpaceAnchor;
  curve?: 'straight' | { tangents: [[number, number, number], [number, number, number]] };
  color?: Rgba;
  width?: number;
}
export interface ElementFrame { center: Point3; right: Point3; up: Point3; width: number; height: number; scale: number }
export const DEFAULT_CONNECTOR_COLOR: Rgba = [0.63, 0.68, 0.75, 1];
export const CUBIC_SEGMENTS = 24;

function finiteTuple(value: readonly number[], length: number, name: string): void {
  if (!Array.isArray(value) || value.length !== length || !value.every(Number.isFinite)) throw new RangeError(`Invalid connector ${name}`);
}
function normalizeAnchor(anchor: SpaceAnchor, hasElement: (id: string) => boolean): SpaceAnchor {
  if ('element' in anchor) {
    if (!hasElement(anchor.element)) throw new RangeError(`Unknown connector element: ${anchor.element}`);
    const at = anchor.at ?? [0.5, 0.5];
    finiteTuple(at, 2, 'anchor');
    return { element: anchor.element, at: [at[0], at[1]] };
  }
  finiteTuple(anchor.point, 3, 'point');
  return { point: [anchor.point[0], anchor.point[1], anchor.point[2]] };
}
export function normalizeConnectors(specs: readonly SpaceConnectorSpec[], hasElement: (id: string) => boolean, nextId: () => string): Required<SpaceConnectorSpec>[] {
  const ids = new Set<string>();
  return specs.map(spec => {
    const id = spec.id ?? nextId();
    if (ids.has(id)) throw new RangeError(`Duplicate connector id: ${id}`);
    ids.add(id);
    const from = normalizeAnchor(spec.from, hasElement), to = normalizeAnchor(spec.to, hasElement);
    const inputCurve = spec.curve ?? 'straight';
    let curve: Required<SpaceConnectorSpec>['curve'] = 'straight';
    if (inputCurve !== 'straight') {
      if (!inputCurve || !Array.isArray(inputCurve.tangents) || inputCurve.tangents.length !== 2) throw new RangeError('Invalid connector tangents');
      const [a, b] = inputCurve.tangents;
      finiteTuple(a, 3, 'tangent');
      finiteTuple(b, 3, 'tangent');
      curve = { tangents: [[a[0], a[1], a[2]], [b[0], b[1], b[2]]] };
    }
    const color = spec.color ?? DEFAULT_CONNECTOR_COLOR;
    finiteTuple(color, 4, 'color');
    const width = spec.width ?? 2;
    if (!Number.isFinite(width) || width <= 0 || width > 32) throw new RangeError('Invalid connector width');
    return { id, from, to, curve, color: [color[0], color[1], color[2], color[3]], width };
  });
}
export function anchorPoint(frame: ElementFrame, at: readonly [number, number]): [number, number, number] {
  const x = (at[0] - 0.5) * frame.width * frame.scale, y = (0.5 - at[1]) * frame.height * frame.scale;
  return [0, 1, 2].map(i => frame.center[i] + frame.right[i] * x + frame.up[i] * y) as [number, number, number];
}
export function tessellate(p0: Point3, p1: Point3, curve: Required<SpaceConnectorSpec>['curve']): [number, number, number][] {
  const start: [number, number, number] = [p0[0], p0[1], p0[2]], end: [number, number, number] = [p1[0], p1[1], p1[2]];
  if (curve === 'straight') return [start, end];
  const points: [number, number, number][] = [start];
  for (let i = 1; i < CUBIC_SEGMENTS; i++) {
    const t = i / CUBIC_SEGMENTS, s = 1 - t;
    points.push([0, 1, 2].map(j => s ** 3 * p0[j] + 3 * s ** 2 * t * (p0[j] + curve.tangents[0][j]) + 3 * s * t ** 2 * (p1[j] - curve.tangents[1][j]) + t ** 3 * p1[j]) as [number, number, number]);
  }
  points.push(end);
  return points;
}
