import { describe, expect, it } from 'vitest';
import { anchorPoint, CUBIC_SEGMENTS, DEFAULT_CONNECTOR_COLOR, normalizeConnectors, tessellate, type ElementFrame, type SpaceConnectorSpec } from '../../src/space/connectors';

const normalize = (specs: SpaceConnectorSpec[]) => {
  let n = 0;
  return normalizeConnectors(specs, id => id === 'a', () => `connector-${++n}`);
};
const base: SpaceConnectorSpec = { from: { element: 'a' }, to: { point: [1, 2, 3] } };

describe('connector normalization', () => {
  it('fills defaults and copies default color', () => {
    const [result] = normalize([base]);
    expect(result).toEqual({ id: 'connector-1', from: { element: 'a', at: [0.5, 0.5] }, to: { point: [1, 2, 3] }, curve: 'straight', color: DEFAULT_CONNECTOR_COLOR, width: 2 });
    expect(result.color).not.toBe(DEFAULT_CONNECTOR_COLOR);
  });
  it('rejects unknown elements and duplicate ids including generated ids', () => {
    expect(() => normalize([{ ...base, from: { element: 'missing' } }])).toThrow('Unknown connector element: missing');
    expect(() => normalize([{ ...base, id: 'connector-1' }, base])).toThrow('Duplicate connector id: connector-1');
  });
  it('validates dimensions and finite values while allowing anchors outside the element', () => {
    for (const width of [0, 33, Infinity, NaN]) expect(() => normalize([{ ...base, width }])).toThrow(RangeError);
    for (const spec of [
      { ...base, from: { element: 'a', at: [NaN, 0] } },
      { ...base, to: { point: [1, Infinity, 3] } },
      { ...base, color: [1, 1, NaN, 1] },
      { ...base, curve: { tangents: [[0, 0, 0], [0, Infinity, 0]] } },
    ] as SpaceConnectorSpec[]) expect(() => normalize([spec])).toThrow(RangeError);
    expect(normalize([{ ...base, from: { element: 'a', at: [-1, 2] }, width: 32 }])[0].from).toEqual({ element: 'a', at: [-1, 2] });
  });
  it('copies every input array', () => {
    const spec: SpaceConnectorSpec = { from: { element: 'a', at: [0, 1] }, to: { point: [1, 2, 3] }, curve: { tangents: [[4, 5, 6], [7, 8, 9]] }, color: [0, 0.1, 0.2, 1] };
    const [result] = normalize([spec]);
    if ('element' in spec.from) spec.from.at![0] = 10;
    if ('point' in spec.to) spec.to.point[0] = 10;
    if (spec.curve && spec.curve !== 'straight') spec.curve.tangents[0][0] = 10;
    spec.color![0] = 10;
    expect(result.from).toEqual({ element: 'a', at: [0, 1] });
    expect(result.to).toEqual({ point: [1, 2, 3] });
    expect(result.curve).toEqual({ tangents: [[4, 5, 6], [7, 8, 9]] });
    expect(result.color).toEqual([0, 0.1, 0.2, 1]);
  });
});

describe('connector geometry', () => {
  const frame: ElementFrame = { center: [0, 0, 0], right: [1, 0, 0], up: [0, 1, 0], width: 200, height: 40, scale: 1 };
  it('resolves anchors in the oriented and scaled element frame', () => {
    expect(anchorPoint(frame, [1, 0.5])).toEqual([100, 0, 0]);
    expect(anchorPoint(frame, [0, 0])).toEqual([-100, 20, 0]);
    expect(anchorPoint({ ...frame, right: [0, 0, -1], width: 100 }, [1, 0.5])).toEqual([0, 0, -50]);
    expect(anchorPoint({ ...frame, scale: 2 }, [0, 0])).toEqual([-200, 40, 0]);
  });
  it('copies straight endpoints and samples cubic tangents with exact endpoints', () => {
    const p0: [number, number, number] = [0, 0, 0], p1: [number, number, number] = [300, 100, 0];
    const straight = tessellate(p0, p1, 'straight');
    expect(straight).toEqual([p0, p1]);
    expect(straight[0]).not.toBe(p0);
    expect(straight[1]).not.toBe(p1);
    const cubic = tessellate(p0, p1, { tangents: [[100, 0, 0], [100, 0, 0]] });
    expect(cubic).toHaveLength(CUBIC_SEGMENTS + 1);
    expect(cubic[0]).toEqual(p0);
    expect(cubic[24]).toEqual(p1);
    expect(cubic[12][0]).toBeCloseTo(150, 9);
    expect(cubic[12][1]).toBeCloseTo(50, 9);
    expect(cubic[6][0]).toBeCloseTo(75, 9);
  });
});
