import { describe, expect, it } from 'vitest';
import { containsPoint, convexIntersection, depthsTie, inDepthRange, pickTop, polygonArea, polygonCentroid, stackOrder, type DepthItem } from '../../src/space/depth';

const rect = (x1: number, y1: number, x2: number, y2: number): [number, number][] => [[x1, y1], [x2, y1], [x2, y2], [x1, y2]];
const item = (index: number, screen: [number, number][], centerDepth: number, depthAt: (x: number, y: number) => number): DepthItem => ({ index, screen, centerDepth, depthAt });
const square = rect(0, 0, 1, 1);

describe('depth geometry', () => {
  it('uses inclusive finite depth ranges and depth-only ties', () => {
    expect(inDepthRange([10, 50, 100], 10, 100)).toBe(true);
    for (const depths of [[9.999, 50], [50, 100.001], [NaN], [Infinity]]) expect(inDepthRange(depths, 10, 100)).toBe(false);
    expect(depthsTie(960, 980)).toBe(false);
    expect(depthsTie(1000, 1000 + 1e-7)).toBe(true);
    expect(depthsTie.length).toBe(2);
  });
  it('clips and finds centroids in both windings, including degeneracy', () => {
    const other = rect(.5, .5, 1.5, 1.5);
    for (const a of [square, [...square].reverse()]) for (const b of [other, [...other].reverse()]) {
      const overlap = convexIntersection(a, b);
      expect(Math.abs(polygonArea(overlap))).toBeCloseTo(.25);
      const [x, y] = polygonCentroid(overlap);
      expect(x).toBeCloseTo(.75); expect(y).toBeCloseTo(.75);
      expect(convexIntersection(a, rect(2, 2, 3, 3))).toEqual([]);
      expect(containsPoint(a, 0, .5)).toBe(true);
      expect(containsPoint(a, 2, .5)).toBe(false);
    }
    expect(polygonCentroid([[0, 0], [2, 0]])).toEqual([1, 0]);
  });
  it('places the overlap winner above the nearer centre and picks by stack', () => {
    const a = item(12, rect(-100, -10, 100, 10), 1000, x => 1000 - .5 * x);
    const b = item(3, rect(70, -10, 90, 10), 980, () => 980);
    for (const far of [100000, 1e9]) {
      expect(inDepthRange([960, 980], 10, far)).toBe(true);
      expect(stackOrder([a, b])).toEqual([3, 12]);
      expect(stackOrder([b, a])).toEqual([3, 12]);
    }
    expect(pickTop([a, b], [3, 12], 80, 0)).toBe(12);
    expect(pickTop([a, b], [3, 12], 0, 0)).toBe(12);
    expect(pickTop([a, b], [3, 12], 101, 0)).toBeNull();
  });
  it('orders billboards, reversals, ties, and disjoint items', () => {
    const a = item(9, square, 500, () => 500), b = item(4, square, 800, () => 800);
    expect(stackOrder([a, b])).toEqual([4, 9]);
    expect(stackOrder([{ ...a, centerDepth: 800, depthAt: () => 800 }, { ...b, centerDepth: 500, depthAt: () => 500 }])).toEqual([9, 4]);
    const tied = [{ ...a, centerDepth: 900, depthAt: () => 700 }, { ...b, centerDepth: 700, depthAt: () => 700 }];
    expect(stackOrder(tied)).toEqual([9, 4]);
    const equal = tied.map(v => ({ ...v, centerDepth: 700 }));
    expect(stackOrder(equal)).toEqual([4, 9]);
    expect(pickTop(equal, [9, 4], .5, .5)).toBe(4);
    expect(stackOrder([{ ...a, screen: rect(2, 2, 3, 3) }, b])).toEqual([4, 9]);
  });
  it('breaks cycles deterministically across input permutations', () => {
    const a = item(10, rect(0, 0, 4, 4), 30, (x, y) => y - x);
    const b = item(20, rect(2, 0, 6, 4), 20, () => 0);
    const c = item(30, rect(1, 2, 5, 6), 10, x => 4 * x - 10);
    // Pairwise overlaps: A above B, B above C, C above A.
    expect(stackOrder([a, b, c])).toEqual([10, 30, 20]);
    for (const items of [[b, c, a], [c, a, b]]) expect(stackOrder(items)).toEqual([10, 30, 20]);
    expect(pickTop([a, b, c], [10, 30, 20], 3, 3)).toBe(20);
  });
});
