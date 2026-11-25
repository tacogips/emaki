import { afterEach, describe, expect, it, vi } from 'vitest';
import { MindMap } from '../../examples/mind-map-3d/model';
import { layout, linkTangents } from '../../examples/mind-map-3d/layout';
import { createMindMapScene } from '../../examples/mind-map-3d/scene';
import { createSharedGl } from '../../src/space/index';
import { recordingGL, rasterizer } from '../support/recording-gl';

function setup() {
  let next = 0; const callbacks = new Map<number, FrameRequestCallback>();
  const frames = { devicePixelRatio: 1, innerHeight: 600,
    requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; },
    cancelAnimationFrame(id: number) { callbacks.delete(id); },
    step(time: number) { const pending = [...callbacks.values()]; callbacks.clear(); pending.forEach(cb => cb(time)); },
  };
  const gl = recordingGL(4096);
  vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(() => null);
  const host = document.createElement('div'); document.body.append(host);
  const map = new MindMap();
  const scene = createMindMapScene(host, map, { sharedGl: false, editor: { gl: gl.gl, frameHost: frames, createCanvas: rasterizer().createCanvas } });
  scene.space.element.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 800, bottom: 600, width: 800, height: 600, toJSON() {} });
  return { scene, frames };
}
afterEach(() => { document.body.replaceChildren(); vi.restoreAllMocks(); });

function key(scene: ReturnType<typeof createMindMapScene>, keyName: string, modifiers: KeyboardEventInit = {}) {
  const textarea = scene.space.active!.element.querySelector('textarea')!;
  textarea.dispatchEvent(new KeyboardEvent('keydown', { key: keyName, bubbles: true, cancelable: true, ...modifiers }));
}
const mod = () => /Mac|iP/.test(navigator.platform) ? { metaKey: true } : { ctrlKey: true };

describe('3D mind map model and layout', () => {
  it('manages siblings, subtrees, collapse and root protection', () => {
    const map = new MindMap(), root = map.rootId;
    const a = map.addChild(root), b = map.addChild(root), c = map.addChild(root), sibling = map.addSibling(a);
    expect(map.nodes.get(root)!.children).toEqual([a, sibling, b, c]);
    const rootChild = map.addSibling(root); expect(map.nodes.get(rootChild)!.parent).toBe(root);
    const grandchild = map.addChild(b); map.toggleCollapse(b);
    expect(map.visible().map(n => n.id)).not.toContain(grandchild);
    map.toggleCollapse(b); expect(map.visible().map(n => n.id)).toContain(grandchild);
    expect(map.remove(b)).toBe(sibling); expect(map.nodes.has(grandchild)).toBe(false);
    const count = map.nodes.size; expect(map.remove(root)).toBeNull(); expect(map.nodes.size).toBe(count);
  });
  it('round trips JSON and rejects malformed trees and versions', () => {
    const map = new MindMap(); const child = map.addChild(map.rootId); map.setText(child, 'branch');
    const saved = JSON.parse(JSON.stringify(map.toJSON({ target: [0, 0, 0] })));
    expect(MindMap.fromJSON(saved).map.toJSON(saved.camera)).toEqual(saved);
    expect(() => MindMap.fromJSON({ ...saved, version: 2 })).toThrow();
    expect(() => MindMap.fromJSON({ ...saved, nodes: [...saved.nodes, { id: 'other', text: '', parent: null, children: [], collapsed: false }] })).toThrow();
    expect(() => MindMap.fromJSON({ ...saved, nodes: saved.nodes.map((n: { id: string }) => n.id === child ? { ...n, parent: 'missing' } : n) })).toThrow();
  });
  it('places visible nodes deterministically with separated siblings and cubic tangents', () => {
    const map = new MindMap(), root = map.rootId;
    const a = map.addChild(root), b = map.addChild(root), c = map.addChild(root); const nested = map.addChild(a);
    const positions = layout(map); expect(layout(map)).toEqual(positions); expect(positions.get(root)).toEqual([0, 0, 0]);
    for (const id of [a, b, c]) expect(positions.get(id)![0]).toBe(320);
    expect(positions.get(nested)![0]).toBe(640);
    for (const [left, right] of [[a, b], [a, c], [b, c]]) {
      const p = positions.get(left!)!, q = positions.get(right!)!;
      expect(Math.hypot(p[1] - q[1], p[2] - q[2])).toBeGreaterThan(40);
    }
    expect(linkTangents([0, 0, 0], [320, 10, 5])).toEqual([[160, 0, 0], [160, 0, 0]]);
    map.toggleCollapse(a); expect(layout(map).has(nested)).toBe(false);
  });
});

describe('3D mind map scene', () => {
  it('creates editors and cubic connectors, collapses without destroying editors, and restores them', () => {
    const { scene, frames } = setup(); const root = scene.map.rootId;
    const child = scene.addChild(root), grandchild = scene.addChild(child); frames.step(1);
    const element = scene.space.getElement(grandchild)!;
    expect(scene.space.elements).toHaveLength(3); expect(scene.space.connectors).toHaveLength(2);
    expect(scene.space.connectors[0]!.curve).toBeDefined();
    scene.toggleCollapse(child); frames.step(300);
    expect(element.hidden).toBe(true); expect(scene.space.connectors).toHaveLength(1);
    scene.toggleCollapse(child); frames.step(600);
    expect(scene.space.getElement(grandchild)).toBe(element); expect(element.hidden).toBe(false); expect(scene.space.connectors).toHaveLength(2);
    scene.destroy();
  });
  it('draws the ground grid with the camera matrix and rebuilds it after context restoration', () => {
    let next = 0; const callbacks = new Map<number, FrameRequestCallback>();
    const frames = { devicePixelRatio: 1, innerHeight: 600,
      requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; },
      cancelAnimationFrame(id: number) { callbacks.delete(id); },
      step(time: number) { const pending = [...callbacks.values()]; callbacks.clear(); pending.forEach(cb => cb(time)); },
    };
    const rec = recordingGL(4096); Object.assign(rec.gl, { LINES: 1 });
    vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockImplementation(function (this: HTMLCanvasElement, kind: string) {
      if (kind === 'webgl2') return rec.gl as never;
      if (kind === '2d' && (this.className === 'emaki-space-overlay' || this.className === 'emaki-canvas')) return { canvas: this, globalCompositeOperation: '', drawImage() {} } as never;
      return null;
    });
    const shared = createSharedGl(document, { mode: 'copy' });
    const host = document.createElement('div'); document.body.append(host);
    const scene = createMindMapScene(host, new MindMap(), { sharedGl: shared, editor: { frameHost: frames, createCanvas: rasterizer().createCanvas } });
    scene.space.element.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 800, bottom: 600, width: 800, height: 600, toJSON() {} });
    frames.step(1);
    expect(rec.calls.some(c => c.name === 'drawArrays' && c.args[0] === rec.gl.LINES && c.args[2] === 84)).toBe(true);
    const matrices = () => rec.calls.filter(c => c.name === 'uniformMatrix4fv' && (c.args[0] as { name?: string })?.name === 'matrix');
    const first = Array.from(matrices().at(-1)!.args[2] as Float32Array); expect(first).toHaveLength(16); expect(first.some(n => n !== 0)).toBe(true);
    scene.space.orbit(30, 0); frames.step(2);
    expect(Array.from(matrices().at(-1)!.args[2] as Float32Array)).not.toEqual(first);
    rec.calls.length = 0;
    shared.canvas.dispatchEvent(new Event('webglcontextlost', { cancelable: true }));
    shared.canvas.dispatchEvent(new Event('webglcontextrestored'));
    scene.space.requestFrame(); frames.step(3);
    expect(rec.calls.filter(c => c.name === 'createProgram').length).toBeGreaterThanOrEqual(3);
    expect(rec.calls.some(c => c.name === 'drawArrays' && c.args[0] === rec.gl.LINES && c.args[2] === 84)).toBe(true);
    scene.destroy(); shared.dispose();
  });
  it('navigates the tree with Alt arrows and orbits by dragging the background', () => {
    const { scene, frames } = setup(); const root = scene.map.rootId;
    const first = scene.addChild(root), second = scene.addChild(root); scene.focusNode(second);
    key(scene, 'ArrowUp', { altKey: true }); expect(scene.space.active!.id).toBe(first);
    key(scene, 'ArrowDown', { altKey: true }); expect(scene.space.active!.id).toBe(second);
    key(scene, 'ArrowLeft', { altKey: true }); expect(scene.space.active!.id).toBe(root);
    key(scene, 'ArrowRight', { altKey: true }); expect(scene.space.active!.id).toBe(first);
    frames.step(1); const yaw = scene.space.camera.yaw;
    for (const [type, x] of [['pointerdown', 100], ['pointermove', 140], ['pointerup', 140]] as const)
      scene.space.element.dispatchEvent(new PointerEvent(type, { bubbles: true, cancelable: true, pointerType: 'mouse', pointerId: 1, button: 0, clientX: x, clientY: 300 }));
    expect(scene.space.camera.yaw).not.toBe(yaw); scene.destroy();
  });
  it('runs editing shortcuts, focus, single-line input and JSON restoration', () => {
    const { scene, frames } = setup(); const root = scene.map.rootId; scene.focusNode(root);
    key(scene, 'Tab'); const first = scene.space.active!.id; expect(scene.map.nodes.get(first)!.parent).toBe(root);
    key(scene, 'Enter'); const second = scene.space.active!.id; expect(scene.map.nodes.get(root)!.children).toEqual([first, second]);
    key(scene, 'Backspace', mod()); expect(scene.map.nodes.has(second)).toBe(false); expect(scene.space.active!.id).toBe(first);
    key(scene, '.', mod()); expect(scene.map.nodes.get(first)!.collapsed).toBe(true);
    key(scene, '.', mod());
    const editor = scene.space.active!.editor; editor.dispatch({ changes: { from: 0, insert: 'line\nbreak' } });
    expect(editor.state.doc.toString()).not.toContain('\n'); expect(scene.map.nodes.get(first)!.text).toBe(editor.state.doc.toString());
    const width = scene.space.active!.width; editor.dispatch({ changes: { from: 0, insert: 'a very long piece of text' } }); expect(scene.space.active!.width).toBeGreaterThan(width);
    scene.space.active!.element.querySelector('textarea')!.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertLineBreak' }));
    expect(editor.state.doc.toString()).not.toContain('\n');
    key(scene, 'Enter', { altKey: true }); frames.step(1); frames.step(1000);
    expect(scene.space.camera.target).toEqual(scene.space.getElement(first)!.position);
    const saved = scene.save(), expected = JSON.parse(saved); scene.addChild(first); scene.load(saved);
    expect(JSON.parse(scene.save())).toEqual(expected); expect(scene.map.visible().map(n => n.id)).toEqual(expected.nodes.map((n: { id: string }) => n.id));
    scene.destroy();
  });
});

describe('public entry boundary', () => {
  it('uses only public emaki entry imports in the example and its test', async () => {
    interface NodeFs { readdirSync(path: string): string[]; readFileSync(path: string, encoding: 'utf8'): string }
    const spec: string = 'node:fs'; const fs = await import(/* @vite-ignore */ spec) as NodeFs;
    const files = fs.readdirSync('examples/mind-map-3d').filter(name => /\.(?:ts|html)$/.test(name)).map(name => `examples/mind-map-3d/${name}`);
    files.push('test/examples/mind-map-3d.test.ts');
    const allowed = new Set(['src/index', 'src/space/index', 'src/language/registry']);
    for (const file of files) {
      const text = fs.readFileSync(file, 'utf8');
      const imports = [...text.matchAll(/\b(?:import\s*(?:[^'";]*?\sfrom\s*)?|export\s+[^'";]*?\sfrom\s*|import\s*\(\s*)['"]([^'"]+)['"]/g)].map(m => m[1]!);
      for (const name of imports) {
        if (!name.startsWith('.')) { expect(['@codemirror/state', 'vitest']).toContain(name); continue; }
        const parts = file.split('/').slice(0, -1);
        for (const part of name.split('/')) { if (part === '..') parts.pop(); else if (part !== '.') parts.push(part); }
        const target = parts.join('/').replace(/\.ts$/, '');
        expect(allowed.has(target) || target.startsWith('examples/mind-map-3d/') || (file.startsWith('test/') && target.startsWith('test/support/'))).toBe(true);
      }
    }
  });
});
