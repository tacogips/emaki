import { describe, expect, it, vi } from 'vitest';
import { EditorCore } from '../../src/core/editor-core';
import { TextLayout } from '../../src/layout/layout';
import { ResourceLedger } from '../../src/render/resources';
import { ViewHost } from '../../src/view/view-host';
import { WidgetLayer } from '../../src/view/widget-layer';
import { LayerCanvas } from '../../src/view/layer-canvas';

const view = { width: 100, height: 40, scrollLeft: 0, scrollTop: 0, gutter: 0 };
function layout(text: string, rich = false) {
  const l = new TextLayout({ font: '', measureText: s => ({ width: s.length * 8 }) }, { font: '16px mono', lineHeight: 20, baseline: 15 });
  l.setDocument(text);
  if (rich) l.setStyler({ line: () => ({ block: null, spans: [], elements: [] }), block: () => null, markers: () => [], elementContent: () => null });
  return l;
}
function host(text: string, rich: boolean, notify: () => void = () => {}) {
  const core = new EditorCore({ doc: text }), l = layout(text, rich);
  const h = new ViewHost(document.createElement('div'), core, l, { requestAnimationFrame: () => 0, cancelAnimationFrame: () => {}, devicePixelRatio: 1, innerHeight: 100 }, notify, false);
  h.setViewport({ width: 100, height: 40, dpr: 1, keyboardInset: 0 });
  return { core, l, h };
}
describe('rich view C7', () => {
  it('keeps plain fallback and defers rich caret until flush', () => {
    const text = Array(10).fill('abc').join('\n');
    const plain = host(text, false); expect(plain.core.verticalTarget(0, 1, 1)).toBeUndefined();
    expect(plain.core.hitAt({ x: 0, y: 0 })).toEqual({ pos: 0, side: 1 });
    plain.core.dispatch({ selection: { anchor: text.length } }); expect(plain.h.scrollPosition.top).toBeGreaterThan(0);
    const rich = host(text, true); rich.core.dispatch({ selection: { anchor: text.length } });
    expect(rich.h.scrollPosition.top).toBe(0); rich.h.flushCaret(); expect(rich.h.scrollPosition.top).toBeGreaterThan(0);
    plain.h.dispose(); rich.h.dispose();
  });
  it('positions and retains inline DOM, guards canvas callbacks and disables canvas interaction', () => {
    const ctx = { scale: vi.fn(), clearRect: vi.fn() } as unknown as CanvasRenderingContext2D;
    const spy = vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(ctx);
    const layer = new WidgetLayer(document.createElement('div'), layout('abc'), new ResourceLedger());
    const mount = vi.fn(() => () => {}), draw = vi.fn(() => false), guardSpy = vi.fn();
    const guard = <T>(fn: () => T): T => { guardSpy(); return fn(); };
    const dom = { id: 'rich:1', box: { left: 12, top: 4, width: 10, height: 10 }, content: { kind: 'dom' as const, mount }, interactive: true, selected: true };
    const canvas = { id: 'rich:2', box: { left: 24, top: 4, width: 10, height: 10 }, content: { kind: 'canvas' as const, draw, version: () => 1 }, interactive: true, selected: false };
    const update = () => layer.update({ view, dpr: 1, frameMs: 0, blocks: [], eols: [], inlines: [dom, canvas], guard });
    update(); const wrappers = layer.container.querySelectorAll<HTMLElement>('.emaki-widget');
    expect(wrappers[0]!.style.pointerEvents).toBe('auto'); expect(wrappers[0]!.classList.contains('emaki-selected')).toBe(true);
    expect(wrappers[0]!.style.transform).toBe('translate(12px, 4px)'); expect(wrappers[1]!.style.pointerEvents).toBe('none'); expect(guardSpy).toHaveBeenCalled(); expect(draw).toHaveBeenCalledOnce();
    dom.box.left = 20; update(); expect(layer.container.firstElementChild).toBe(wrappers[0]); expect(mount).toHaveBeenCalledOnce();
    layer.dispose(); spy.mockRestore();
  });
  it('lazily allocates, redraws and releases render layers', () => {
    const ctx = { setTransform: vi.fn(), clearRect: vi.fn() } as unknown as CanvasRenderingContext2D;
    const spy = vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(ctx);
    const node = document.createElement('div'), before = document.createElement('div'); node.append(before);
    const ledger = new ResourceLedger(), layer = new LayerCanvas(node, ledger, before); let version = 0, animate = false;
    const draw = vi.fn(() => animate); const update = (count: number) => layer.update({ view, dpr: 1, key: 'k', count, versions: [version], draw });
    update(0); expect(node.querySelector('canvas')).toBeNull(); update(1); expect(node.firstElementChild?.tagName).toBe('CANVAS');
    update(1); expect(draw).toHaveBeenCalledOnce(); version++; update(1); expect(draw).toHaveBeenCalledTimes(2);
    animate = true; version++; update(1); update(1); expect(draw).toHaveBeenCalledTimes(4);
    update(0); expect(node.querySelector('canvas')).toBeNull(); expect(ledger.usedBytes).toBe(0); spy.mockRestore();
  });
  it('hits wrapped row edges and crosses lines with vertical movement', () => {
    const x = host('abcd\nef', true); x.l.setWrapWidth(16);
    expect(x.core.hitAt({ x: 16, y: 5 })).toEqual({ pos: 2, side: -1 });
    expect(x.core.verticalTarget(2, -1, 1)).toEqual({ pos: 4, side: 1 });
    expect(x.core.verticalTarget(4, 1, 1)).toEqual({ pos: 7, side: 1 }); x.h.dispose();
  });
  it('anchors height corrections above the visible line', () => {
    const x = host(Array(20).fill('a').join('\n'), true); x.h.scrollBy(0, 100);
    x.h.applyHeightCorrections([{ line: 0, delta: 30 }]); expect(x.h.scrollPosition.top).toBe(130);
    x.h.applyHeightCorrections([{ line: 9, delta: 30 }]); expect(x.h.scrollPosition.top).toBe(130); x.h.dispose();
  });
  it('clamps fixed wrap overflow after viewport resize', () => {
    const x = host('a'.repeat(100), true); x.l.setWrapWidth(800);
    x.h.setViewport({ width: 400, height: 40, dpr: 1, keyboardInset: 0 }); x.l.visible(x.h.viewport);
    x.h.scrollBy(10000, 0); expect(x.h.scrollPosition.left).toBe(400);
    x.h.setViewport({ width: 900, height: 40, dpr: 1, keyboardInset: 0 }); expect(x.h.scrollPosition.left).toBe(0); x.h.dispose();
  });
  it('positions a below-line block using rich line height', () => {
    const l = layout('abc', true); vi.spyOn(l, 'lineHeight').mockReturnValue(60);
    const layer = new WidgetLayer(document.createElement('div'), l, new ResourceLedger());
    layer.update({ view: { ...view, height: 100 }, dpr: 1, frameMs: 0, eols: [], blocks: [{ id: 'b', key: 'b', pos: 0, line: 0, side: 'below', height: 10, content: { kind: 'dom', mount: () => () => {} } }] });
    expect((layer.container.firstElementChild as HTMLElement).style.transform).toBe('translate(0px, 60px)'); layer.dispose();
  });
  it('moves vertically across block spaceAfter to the next line', () => {
    const x = host('ab\ncd', true);
    x.l.setStyler({ line: () => ({ block: { spaceAfter: 30 }, spans: [], elements: [] }), block: () => ({ spaceAfter: 30 }), markers: () => [], elementContent: () => null });
    expect(x.core.verticalTarget(1, 1, 1)).toEqual({ pos: 4, side: 1 });
    x.h.dispose();
  });
  it('places end-of-line widgets on the last wrapped row', () => {
    const l = layout('abcd', true); l.setWrapWidth(16);
    const layer = new WidgetLayer(document.createElement('div'), l, new ResourceLedger());
    layer.update({ view: { ...view, height: 100 }, dpr: 1, frameMs: 0, blocks: [], eols: [{ id: 'e', key: 'e', pos: 4, line: 0, width: 10, content: { kind: 'dom', mount: () => () => {} } }] });
    const el = layer.container.firstElementChild as HTMLElement;
    expect(el.style.transform).toBe('translate(calc(17px + 1ch), 20px)'); expect(el.style.height).toBe('20px'); layer.dispose();
  });
  it('preserves the plain horizontal scroll clamp on resize', () => {
    const x = host('a'.repeat(100), false); x.l.setWrapWidth(800);
    x.h.setViewport({ width: 400, height: 40, dpr: 1, keyboardInset: 0 }); x.l.visible(x.h.viewport);
    x.h.scrollBy(10000, 0); expect(x.h.scrollPosition.left).toBe(400);
    x.h.setViewport({ width: 900, height: 40, dpr: 1, keyboardInset: 0 }); expect(x.h.scrollPosition.left).toBe(0); x.h.dispose();
  });
  it('notifies once for effective height corrections and not for corrections below the viewport', () => {
    const notify = vi.fn(), x = host(Array(20).fill('a').join('\n'), true, notify); x.h.scrollBy(0, 100); notify.mockClear();
    x.h.applyHeightCorrections([{ line: 0, delta: 10 }, { line: 1, delta: 20 }]);
    expect(x.h.scrollPosition.top).toBe(130); expect(notify).toHaveBeenCalledTimes(1);
    x.h.applyHeightCorrections([{ line: 9, delta: 30 }]); expect(notify).toHaveBeenCalledTimes(1); x.h.dispose();
  });
  it('plain block and EOL interactive canvas widgets retain pointer events', () => {
    const ctx = { scale: vi.fn(), clearRect: vi.fn() } as unknown as CanvasRenderingContext2D;
    const spy = vi.spyOn(HTMLCanvasElement.prototype, 'getContext').mockReturnValue(ctx);
    const layer = new WidgetLayer(document.createElement('div'), layout('abc'), new ResourceLedger());
    const content = { kind: 'canvas' as const, draw: () => false };
    layer.update({ view: { ...view, height: 100 }, dpr: 1, frameMs: 0,
      blocks: [{ id: 'b', key: 'b', pos: 0, line: 0, side: 'below', height: 10, content, interactive: true }],
      eols: [{ id: 'e', key: 'e', pos: 3, line: 0, width: 10, content, interactive: true }] });
    const wrappers = layer.container.querySelectorAll<HTMLElement>('.emaki-widget');
    expect(wrappers).toHaveLength(2);
    expect(wrappers[0]!.style.pointerEvents).toBe('auto'); expect(wrappers[1]!.style.pointerEvents).toBe('auto');
    layer.dispose(); spy.mockRestore();
  });
});
