type Point = readonly [number, number];
type Polygon = readonly Point[];

export interface DepthItem {
  index: number;
  screen: Polygon;
  centerDepth: number;
  depthAt(x: number, y: number): number;
}

export function inDepthRange(cornerDepths: readonly number[], near: number, far: number): boolean {
  return cornerDepths.every(depth => Number.isFinite(depth) && depth >= near && depth <= far);
}

export function depthsTie(a: number, b: number): boolean {
  return Math.abs(a - b) <= 1e-9 * Math.max(1, Math.abs(a), Math.abs(b));
}

export function polygonArea(p: Polygon): number {
  let sum = 0;
  for (let i = 0; i < p.length; i++) {
    const a = p[i], b = p[(i + 1) % p.length];
    sum += a[0] * b[1] - b[0] * a[1];
  }
  return sum / 2;
}

export function polygonCentroid(p: Polygon): [number, number] {
  if (!p.length) return [0, 0];
  const area = polygonArea(p);
  if (Math.abs(area) < 1e-9) {
    return [p.reduce((s, v) => s + v[0], 0) / p.length, p.reduce((s, v) => s + v[1], 0) / p.length];
  }
  let x = 0, y = 0;
  for (let i = 0; i < p.length; i++) {
    const a = p[i], b = p[(i + 1) % p.length];
    const cross = a[0] * b[1] - b[0] * a[1];
    x += (a[0] + b[0]) * cross;
    y += (a[1] + b[1]) * cross;
  }
  return [x / (6 * area), y / (6 * area)];
}

function side(a: Point, b: Point, p: Point): number {
  return (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]);
}

export function convexIntersection(a: Polygon, b: Polygon): [number, number][] {
  if (a.length < 3 || b.length < 3 || polygonArea(b) === 0) return [];
  const orientation = Math.sign(polygonArea(b));
  let output: [number, number][] = a.map(p => [p[0], p[1]]);
  for (let i = 0; i < b.length && output.length; i++) {
    const start = b[i], end = b[(i + 1) % b.length];
    const input = output;
    output = [];
    let previous = input[input.length - 1];
    let prevSide = orientation * side(start, end, previous);
    for (const current of input) {
      const currSide = orientation * side(start, end, current);
      if ((currSide >= 0) !== (prevSide >= 0)) {
        const t = prevSide / (prevSide - currSide);
        output.push([previous[0] + t * (current[0] - previous[0]), previous[1] + t * (current[1] - previous[1])]);
      }
      if (currSide >= 0) output.push(current);
      previous = current;
      prevSide = currSide;
    }
  }
  return output;
}

export function containsPoint(screen: Polygon, x: number, y: number): boolean {
  if (screen.length < 3 || polygonArea(screen) === 0) return false;
  const orientation = Math.sign(polygonArea(screen));
  return screen.every((p, i) => orientation * side(p, screen[(i + 1) % screen.length], [x, y]) >= 0);
}

export function stackOrder(items: readonly DepthItem[]): number[] {
  const edges = items.map(() => new Set<number>());
  const incoming = items.map(() => 0);
  const boxes = items.map(({ screen }) => ({
    minX: Math.min(...screen.map(p => p[0])), maxX: Math.max(...screen.map(p => p[0])),
    minY: Math.min(...screen.map(p => p[1])), maxY: Math.max(...screen.map(p => p[1])),
  }));
  for (let i = 0; i < items.length; i++) for (let j = i + 1; j < items.length; j++) {
    const a = boxes[i], b = boxes[j];
    if (a.maxX < b.minX || b.maxX < a.minX || a.maxY < b.minY || b.maxY < a.minY) continue;
    const overlap = convexIntersection(items[i].screen, items[j].screen);
    if (Math.abs(polygonArea(overlap)) <= 1e-6) continue;
    const [x, y] = polygonCentroid(overlap);
    const da = items[i].depthAt(x, y), db = items[j].depthAt(x, y);
    if (!Number.isFinite(da) || !Number.isFinite(db) || depthsTie(da, db)) continue;
    const lower = da > db ? i : j, upper = da > db ? j : i;
    edges[lower].add(upper);
    incoming[upper]++;
  }
  const remaining = new Set(items.map((_, i) => i));
  const result: number[] = [];
  const compare = (a: number, b: number) => items[b].centerDepth - items[a].centerDepth || items[a].index - items[b].index;
  while (remaining.size) {
    const ready = [...remaining].filter(i => incoming[i] === 0).sort(compare);
    const next = ready[0] ?? [...remaining].sort(compare)[0];
    remaining.delete(next);
    result.push(items[next].index);
    for (const upper of edges[next]) if (remaining.has(upper)) incoming[upper]--;
  }
  return result;
}

export function pickTop(items: readonly DepthItem[], order: readonly number[], x: number, y: number): number | null {
  const byIndex = new Map(items.map(item => [item.index, item]));
  for (let i = order.length - 1; i >= 0; i--) {
    const item = byIndex.get(order[i]);
    if (item && containsPoint(item.screen, x, y)) return item.index;
  }
  return null;
}
