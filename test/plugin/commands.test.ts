import { ChangeSet, EditorState } from '@codemirror/state';
import { describe, expect, it, vi } from 'vitest';
import { DecorationStore } from '../../src/decor/store';
import { WidgetSet } from '../../src/plugin/widgets';
import { PluginRuntime } from '../../src/plugin/runtime';
import { FALLBACK_PALETTE } from '../../src/render/palette';
import type { CommandContext, PluginHost, RenderLayerInfo } from '../../src/types';

function setup(withHeight = true) {
  const state = EditorState.create({ doc: 'abcd' }); const store = new DecorationStore(() => state.doc.length);
  const dispatch = vi.fn(); const onError = vi.fn(); const isDispatching = vi.fn(() => false); const keyDispose = vi.fn();
  const addKeymap = vi.fn((_bindings: readonly { key: string; run(): boolean }[], _precedence: 'highest' | 'default') => keyDispose);
  const runtime = new PluginRuntime({ store, widgets: new WidgetSet(state.doc.length), getState: () => state, requestFrame: () => {},
    coordsAtPos: () => null, lineTop: () => 0, viewport: () => ({ fromLine: 0, toLine: 1, top: 0, height: 18 }),
    theme: () => ({ palette: FALLBACK_PALETTE, tokens: {} }), dispatch, onError, isDispatching, addKeymap,
    ...(withHeight ? { lineHeight: (line: number) => line + 10 } : {}) });
  return { runtime, state, store, dispatch, onError, isDispatching, addKeymap, keyDispose };
}
function register(runtime: PluginRuntime, attach: (host: PluginHost) => void) { return runtime.add({ name: 'test', attach }); }
const hit = { event: {} as MouseEvent, pos: 0, side: 1 as const };
const info = {} as RenderLayerInfo; const canvas = {} as CanvasRenderingContext2D;

describe('plugin extension points', () => {
  it('runs commands with live state and dispatch, expires context, and ignores unknown ids', () => {
    const s = setup(); let saved!: CommandContext; const handler = vi.fn((ctx: CommandContext, args?: unknown) => { saved = ctx; expect(ctx.state).toBe(s.state); ctx.dispatch({ changes: { from: 0, insert: 'a' } }); return args === 1; });
    register(s.runtime, host => { host.command('x', handler); });
    expect(s.runtime.runCommand('missing')).toBe(false); expect(s.onError).not.toHaveBeenCalled();
    expect(s.runtime.runCommand('x', 1)).toBe(true); expect(s.dispatch).toHaveBeenCalledOnce(); expect(() => saved.dispatch({})).toThrow('Command context expired');
  });
  it('validates ids, rejects duplicates and permits re-registration after disposal', () => {
    const s = setup(); let dispose!: () => void;
    register(s.runtime, host => { expect(() => host.command('', () => true)).toThrow(RangeError); expect(() => host.command('x'.repeat(129), () => true)).toThrow(RangeError); dispose = host.command('x', () => true); });
    register(s.runtime, host => { expect(() => host.command('x', () => true)).toThrow(RangeError); dispose(); host.command('x', () => true); });
    expect(s.runtime.runCommand('x')).toBe(true);
  });
  it('removes the owner and decorations on a throwing command', () => {
    const s = setup(); register(s.runtime, host => { host.marks('a').set([{ from: 0, to: 1, style: {} }]); host.command('x', () => { throw Error('bad'); }); });
    expect(s.runtime.runCommand('x')).toBe(false); expect(s.onError).toHaveBeenCalledOnce(); expect(s.store.collect(0, s.state.doc).marks).toHaveLength(0); expect(s.runtime.runCommand('x')).toBe(false);
  });
  it('rejects commands in hooks and during dispatch without removing plugins', () => {
    const s = setup(); const run = vi.fn(() => true); register(s.runtime, host => { host.command('x', run); });
    const results: boolean[] = []; register(s.runtime, host => { const call = () => { results.push(host.runCommand('x')); }; return { frame: () => { call(); return false; }, viewportChanged: call, docChanged: call }; });
    s.runtime.frame(0); s.runtime.viewportChanged({ fromLine: 0, toLine: 1, top: 0, height: 18 }); s.runtime.docChanged({ state: s.state, changes: ChangeSet.empty(4), docChanged: false, selectionSet: false });
    s.isDispatching.mockReturnValue(true); expect(s.runtime.runCommand('x')).toBe(false); s.isDispatching.mockReturnValue(false);
    expect(results).toEqual([false, false, false]); expect(run).not.toHaveBeenCalled(); expect(s.onError).toHaveBeenCalledTimes(4); expect(s.onError.mock.calls[0]![1]).toEqual(Error('Command rejected during a read-only phase: x')); expect(s.runtime.runCommand('x')).toBe(true);
  });
  it('maps key bindings and disposes them with the plugin', () => {
    const s = setup(); const run = vi.fn((_ctx: CommandContext, _args?: unknown) => true); const remove = register(s.runtime, host => { host.command('x', run); host.keymap([{ key: 'Mod-b', command: 'x', args: 2 }]); });
    const [bindings, precedence] = s.addKeymap.mock.calls[0]!; expect(precedence).toBe('default'); expect(bindings[0]!.key).toBe('Mod-b'); expect(bindings[0]!.run()).toBe(true); expect(run.mock.calls[0]![1]).toBe(2); remove(); expect(s.keyDispose).toHaveBeenCalledOnce();
  });
  it('orders and disposes event listeners and isolates errors', () => {
    const s = setup(); const next = vi.fn(() => false); let dispose!: () => void;
    register(s.runtime, host => { dispose = host.on('pointerdown', () => true); }); register(s.runtime, host => { host.on('pointerdown', next); });
    expect(s.runtime.hasListeners('pointerdown')).toBe(true); expect(s.runtime.emit('pointerdown', hit)).toBe(true); expect(next).not.toHaveBeenCalled(); dispose(); expect(s.runtime.emit('pointerdown', hit)).toBe(false); expect(next).toHaveBeenCalledOnce();
    const other = setup(); const after = vi.fn(() => false); register(other.runtime, host => { host.on('pointerdown', () => { throw Error('bad'); }); }); const remove = register(other.runtime, host => { host.on('pointerdown', after); });
    expect(other.runtime.emit('pointerdown', hit)).toBe(false); expect(after).toHaveBeenCalledOnce(); expect(other.onError).toHaveBeenCalledOnce(); remove(); expect(other.runtime.hasListeners('pointerdown')).toBe(false);
  });
  it('draws layers in order, tracks revisions, guards commands and isolates failures', () => {
    const s = setup(); const order: number[] = []; let dispose!: () => void; const run = vi.fn(() => true);
    register(s.runtime, host => { host.command('x', run); dispose = host.renderLayer({ draw: (ctx, value) => { expect(ctx).toBe(canvas); expect(value).toBe(info); order.push(1); expect(host.runCommand('x')).toBe(false); return true; }, version: () => 7 }); });
    register(s.runtime, host => { host.renderLayer({ draw: () => { order.push(2); throw Error('bad'); } }); });
    expect(s.runtime.layerCount).toBe(2); expect(s.runtime.layerRevision).toBe(2); expect(s.runtime.layerVersions()).toEqual([7, undefined]); expect(s.runtime.drawLayers(canvas, info)).toBe(true); expect(order).toEqual([1, 2]); expect(run).not.toHaveBeenCalled(); expect(s.runtime.layerCount).toBe(1); dispose(); expect(s.runtime.layerRevision).toBe(4);
  });
  it('delegates line height and defaults to zero', () => {
    for (const enabled of [true, false]) { const s = setup(enabled); let height = -1; register(s.runtime, host => { height = host.lineHeight(3); }); expect(height).toBe(enabled ? 13 : 0); expect(s.onError).not.toHaveBeenCalled(); }
  });
});
