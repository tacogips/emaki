import type { EditorState, TransactionSpec } from '@codemirror/state';
import type { DecorationStore } from '../decor/store';
import type { EmakiPlugin, PluginHost, PluginInstance, PluginUpdate, PluginViewport, Rect } from '../types';
import type { CommandContext, CommandHandler, EditorEventMap, RenderLayerInfo, RenderLayerSpec } from '../types';
import type { WidgetSet } from './widgets';

interface Options {
  store: DecorationStore; widgets: WidgetSet; getState(): EditorState; requestFrame(): void;
  coordsAtPos(pos: number): Rect | null; lineTop(line: number): number;
  dispatch?(spec: TransactionSpec): void; focus?(): void; isDispatching?(): boolean;
  addKeymap?(bindings: readonly { key: string; run(): boolean }[], precedence: 'highest' | 'default'): () => void;
  lineHeight?(line: number): number;
  viewport(): PluginViewport; theme(): PluginHost['theme']; onError?(plugin: string, error: unknown): void;
}
interface Entry { instance?: PluginInstance; active: boolean; remove(): void; report(error: unknown): void }

export class PluginRuntime {
  private entries: Entry[] = [];
  private commands = new Map<string, { owner: Entry; run: CommandHandler }>();
  private listeners: { type: keyof EditorEventMap; entry: Entry; listener: (event: never) => boolean | void }[] = [];
  private layers: { entry: Entry; spec: RenderLayerSpec }[] = [];
  private readOnlyDepth = 0;
  private revision = 0;
  get layerCount(): number { return this.layers.length; }
  get layerRevision(): number { return this.revision; }
  readOnly<T>(fn: () => T): T { this.readOnlyDepth++; try { return fn(); } finally { this.readOnlyDepth--; } }
  runCommand(id: string, args?: unknown): boolean { return this.invokeCommand(id, args, 'host'); }
  private invokeCommand(id: string, args: unknown, caller: string): boolean {
    const command = this.commands.get(id); if (!command) return false;
    if (this.readOnlyDepth > 0 || this.options.isDispatching?.()) {
      this.options.onError?.(caller, new Error(`Command rejected during a read-only phase: ${id}`)); return false;
    }
    let active = true; const options = this.options;
    const context: CommandContext = {
      get state() { return options.getState(); },
      dispatch(spec) { if (!active) throw new Error('Command context expired'); if (!options.dispatch) throw new Error('Commands cannot dispatch without an editor'); options.dispatch(spec); },
      focus() { options.focus?.(); },
    };
    try { return Boolean(command.run(context, args)); }
    catch (error) { command.owner.report(error); command.owner.remove(); return false; }
    finally { active = false; }
  }
  emit<K extends keyof EditorEventMap>(type: K, event: EditorEventMap[K]): boolean {
    for (const item of [...this.listeners]) {
      if (item.type !== type || !this.listeners.includes(item)) continue;
      try { if (item.listener(event as never) === true) return true; }
      catch (error) { item.entry.report(error); item.entry.remove(); }
    }
    return false;
  }
  hasListeners(type: keyof EditorEventMap): boolean { return this.listeners.some(item => item.type === type); }
  drawLayers(ctx: CanvasRenderingContext2D, info: RenderLayerInfo): boolean {
    return this.readOnly(() => { let animating = false;
      for (const layer of [...this.layers]) { if (!this.layers.includes(layer)) continue;
        try { if (layer.spec.draw(ctx, info) === true) animating = true; }
        catch (error) { layer.entry.report(error); layer.entry.remove(); }
      } return animating;
    });
  }
  layerVersions(): readonly unknown[] {
    return this.readOnly(() => { const versions: unknown[] = [];
      for (const layer of [...this.layers]) { if (!this.layers.includes(layer)) continue;
        try { versions.push(layer.spec.version?.()); }
        catch (error) { layer.entry.report(error); layer.entry.remove(); }
      } return versions;
    });
  }
  private nextOwnerNamespace = 0;
  private lastViewport: PluginViewport | undefined;
  constructor(private readonly options: Options) {}
  add(plugin: EmakiPlugin): () => void {
    const owners = new Set<string>(); const animated = new Set<() => void>(); const cleanups = new Set<() => void>();
    const namespace = this.nextOwnerNamespace++;
    let removed = false; let reported = false;
    const entry: Entry = { active: false, report: error => report(error), remove: () => {
      if (removed) return; removed = true;
      this.entries = this.entries.filter(item => item !== entry);
      try { this.readOnly(() => entry.instance?.destroy?.()); } catch (error) { report(error); }
      for (const owner of owners) { this.options.store.marks(owner).clear(); this.options.store.lineFormats(owner).clear(); this.options.widgets.clear(owner); }
      for (const dispose of [...cleanups]) dispose();
      for (const dispose of animated) dispose(); animated.clear(); this.options.requestFrame();
    } };
    const report = (error: unknown): void => { if (!reported) { reported = true; this.options.onError?.(plugin.name, error); } };
    const owner = (name: string): string => { const key = `${namespace}:${plugin.name}:${name}`; owners.add(key); return key; };
    const options = this.options;
    const own = (dispose: () => void): (() => void) => {
      let live = true; const remove = () => { if (!live) return; live = false; cleanups.delete(remove); dispose(); };
      cleanups.add(remove); return remove;
    };
    const host: PluginHost = {
      get state() { return options.getState(); },
      marks: name => { const set = options.store.marks(owner(name)); return { set: marks => { set.set(marks); options.requestFrame(); }, clear: () => { set.clear(); options.requestFrame(); } }; },
      lineFormats: name => { const set = options.store.lineFormats(owner(name)); return { set: formats => { set.set(formats); options.requestFrame(); }, clear: () => { set.clear(); options.requestFrame(); } }; },
      widgets: name => { const key = owner(name); return { set: (blocks, eol) => { options.widgets.set(key, blocks, eol); options.requestFrame(); }, clear: () => { options.widgets.clear(key); options.requestFrame(); } }; },
      animatedMarks: provider => { const dispose = options.store.addAnimated(ms => { try { return this.readOnly(() => provider(ms)); } catch (error) { report(error); entry.remove(); return []; } }); animated.add(dispose); return () => { dispose(); animated.delete(dispose); }; },
      requestFrame: () => options.requestFrame(), setActive: active => { entry.active = active; if (active) options.requestFrame(); },
      coordsAtPos: pos => options.coordsAtPos(pos), lineTop: line => options.lineTop(line),
      command: (id, run) => {
        if (typeof id !== 'string' || !id.length || id.length > 128 || this.commands.has(id)) throw new RangeError('Invalid or duplicate command id');
        const command = { owner: entry, run }; this.commands.set(id, command);
        return own(() => { if (this.commands.get(id) === command) this.commands.delete(id); });
      },
      runCommand: (id, args) => this.invokeCommand(id, args, plugin.name),
      keymap: (bindings, precedence = 'default') => own(options.addKeymap?.(bindings.map(binding => ({ key: binding.key, run: () => this.runCommand(binding.command, binding.args) })), precedence) ?? (() => {})),
      on: (type, listener) => {
        const item = { type, entry, listener: listener as (event: never) => boolean | void }; this.listeners.push(item);
        return own(() => { this.listeners = this.listeners.filter(value => value !== item); });
      },
      renderLayer: spec => {
        const layer = { entry, spec }; this.layers.push(layer); this.revision++; options.requestFrame();
        return own(() => { this.layers = this.layers.filter(value => value !== layer); this.revision++; options.requestFrame(); });
      },
      lineHeight: line => options.lineHeight?.(line) ?? 0,
      get viewport() { return options.viewport(); }, get theme() { return options.theme(); }, reportError: report,
    };
    this.entries.push(entry);
    try { const instance = plugin.attach(host); if (instance) entry.instance = instance; } catch (error) { report(error); entry.remove(); }
    return entry.remove;
  }
  private call(entry: Entry, run: (instance: PluginInstance) => void): void {
    try { if (entry.instance) this.readOnly(() => run(entry.instance!)); } catch (error) { entry.report(error); entry.remove(); }
  }
  docChanged(update: PluginUpdate): void {
    this.options.store.map(update.changes); this.options.widgets.map(update.changes);
    for (const entry of [...this.entries]) this.call(entry, instance => instance.docChanged?.(update));
  }
  viewportChanged(viewport: PluginViewport): void {
    const old = this.lastViewport;
    if (old && old.fromLine === viewport.fromLine && old.toLine === viewport.toLine && old.top === viewport.top && old.height === viewport.height) return;
    this.lastViewport = { ...viewport };
    for (const entry of [...this.entries]) this.call(entry, instance => instance.viewportChanged?.(viewport));
  }
  frame(frameMs: number): boolean {
    let active = false;
    for (const entry of [...this.entries]) { this.call(entry, instance => { if (instance.frame?.(frameMs)) active = true; }); if (entry.active) active = true; }
    return active;
  }
  destroy(): void { for (const entry of [...this.entries]) entry.remove(); }
}
