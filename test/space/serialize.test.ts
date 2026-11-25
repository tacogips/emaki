import { afterEach, describe, expect, it, vi } from 'vitest';
import { createSpace, type SpaceOptions } from '../../src/space/index';
import * as sharedGlModule from '../../src/render/shared-gl';
import { recordingGL, rasterizer } from '../support/recording-gl';

function options(): SpaceOptions {
  return { sharedGl: false, editor: { gl: recordingGL().gl, createCanvas: rasterizer().createCanvas } };
}
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });

describe('space snapshots', () => {
  it('round trips JSON including camera, elements and normalized connectors', () => {
    const host = document.createElement('div'), host2 = document.createElement('div'); document.body.append(host, host2);
    const first = createSpace(host, { ...options(), camera: { projection: 'orthographic', yaw: 20 }, elements: [
      { id: 'a', position: [1, 2, 3], orientation: [0, 0.2, 0, 0.98], hidden: true, readOnly: true, doc: 'alpha' },
      { id: 'b', position: [4, 5, 6], doc: 'beta' },
    ], connectors: [{ from: { element: 'a' }, to: { element: 'b' } }] });
    const snapshot = JSON.parse(JSON.stringify(first.snapshot()));
    const second = createSpace(host2, { ...options(), ...snapshot });
    expect(second.snapshot()).toEqual(snapshot);
    first.destroy(); second.destroy();
  });
  it('restored connectors accept an appended id-less connector without collision', () => {
    const host = document.createElement('div'), host2 = document.createElement('div'); document.body.append(host, host2);
    const link = { from: { element: 'a' }, to: { element: 'b' } };
    const first = createSpace(host, { ...options(), elements: [{ id: 'a', position: [0, 0, 0] }, { id: 'b', position: [100, 0, 0] }], connectors: [link] });
    const second = createSpace(host2, { ...options(), ...JSON.parse(JSON.stringify(first.snapshot())) });
    const original = second.connectors[0].id;
    expect(() => second.setConnectors([...second.connectors, link])).not.toThrow();
    expect(second.connectors).toHaveLength(2); expect(second.connectors[0].id).toBe(original);
    expect(new Set(second.connectors.map(c => c.id)).size).toBe(2);
    first.destroy(); second.destroy();
  });
  it.each([false, true])('allocates around explicit connector IDs and rejects explicit duplicates: id-less first=%s', idlessFirst => {
    const host = document.createElement('div'); document.body.append(host);
    const space = createSpace(host, { ...options(), elements: [{ id: 'a', position: [0, 0, 0] }, { id: 'b', position: [100, 0, 0] }] });
    const link = { from: { element: 'a' }, to: { element: 'b' } }, explicit = { ...link, id: 'connector-1' };
    expect(() => space.setConnectors(idlessFirst ? [link, explicit] : [explicit, link])).not.toThrow();
    expect(new Set(space.connectors.map(c => c.id)).size).toBe(2); expect(space.connectors.map(c => c.id)).toContain('connector-1');
    expect(() => space.setConnectors([explicit, explicit])).toThrow(RangeError); space.destroy();
  });
  it.each([
    ['version', { version: 2 }],
    ['duplicate id', { elements: [{ id: 'a', position: [0, 0, 0] }, { id: 'a', position: [1, 0, 0] }] }],
    ['unknown connector', { connectors: [{ from: { element: 'missing' }, to: { point: [0, 0, 0] } }] }],
    ['camera near', { camera: { near: 0 } }],
    ['non-finite position', { elements: [{ position: [Infinity, 0, 0] }] }],
  ])('rejects %s and rolls back DOM', (_name, invalid) => {
    const host = document.createElement('div'); document.body.append(host);
    expect(() => createSpace(host, { ...options(), ...invalid } as SpaceOptions)).toThrow(RangeError);
    expect(host.children).toHaveLength(0);
  });
  it('disposes the owned SharedGl but leaves a supplied SharedGl to its host', () => {
    const owned = sharedGlModule.wrapSharedGl(document.createElement('canvas'), recordingGL().gl, 'copy');
    const ownedDispose = vi.spyOn(owned, 'dispose'); vi.spyOn(sharedGlModule, 'createSharedGl').mockReturnValue(owned);
    const host = document.createElement('div'); document.body.append(host);
    const first = createSpace(host, { ...options(), sharedGl: true, elements: [{ position: [0, 0, 0] }] });
    first.destroy(); expect(ownedDispose).toHaveBeenCalledOnce();
    const supplied = sharedGlModule.wrapSharedGl(document.createElement('canvas'), recordingGL().gl, 'copy');
    const suppliedDispose = vi.spyOn(supplied, 'dispose');
    const second = createSpace(host, { ...options(), sharedGl: supplied, elements: [{ position: [0, 0, 0] }] });
    second.destroy(); expect(suppliedDispose).not.toHaveBeenCalled(); supplied.dispose();
  });
});
