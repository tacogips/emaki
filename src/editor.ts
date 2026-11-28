import { EditorState, Transaction, type Extension, type TransactionSpec } from '@codemirror/state';
import { EditorCore, type EditorUpdate } from './core/editor-core';
import { DecorationStore } from './decor/store';
import { InputController } from './input/input';
import { PointerController, type SelectionHandle } from './input/pointer';
import { IncrementalHighlighter } from './language/incremental';
import { createMeasureContext } from './layout/advances';
import { TextLayout } from './layout/layout';
import { PluginRuntime } from './plugin/runtime';
import { WidgetSet } from './plugin/widgets';
import { FrameScheduler, type FrameHost } from './render/frame';
import { FALLBACK_PALETTE, type Palette } from './render/palette';
import { CanvasRenderer } from './render/renderer';
import { ResourceLedger } from './render/resources';
import type { SharedGl } from './render/shared-gl';
import { ViewHost } from './view/view-host';
import { WidgetLayer } from './view/widget-layer';
import { LayerCanvas } from './view/layer-canvas';
import { renderEditorFrame } from './editor-frame';
import type { EmakiPlugin, LanguageProvider, ModalKeyHook, Rgba, RichAttachment, LineStyler, PointerHit, ClientMapper, CursorShape } from './types';

export interface EditorOptions {
  doc?: string; language?: LanguageProvider; plugins?: readonly EmakiPlugin[]; rich?: RichAttachment;
  theme?: { palette?: Partial<Palette>; tokens?: Record<string, Rgba> };
  font?: { family: string; size: number; lineHeight: number; baseline: number };
  readOnly?: boolean; lineNumbers?: boolean; extensions?: Extension; modalKeys?: ModalKeyHook;
  gl?: WebGL2RenderingContext; frameHost?: FrameHost; createCanvas?: () => HTMLCanvasElement;
  /** Render through a context shared with other editors (`createSharedGl`), avoiding the per-page WebGL context cap. */
  sharedGl?: SharedGl;
  /** Initial CSS scale applied to the host by its ancestors; see `EditorHandle.setScale`. */
  scale?: number;
  /** Map between viewport coordinates and untransformed host-local coordinates. */
  clientMapper?: ClientMapper;
  /**
   * Where the hidden input element is positioned. `'viewport'` (default) uses fixed positioning; use `'host'`
   * when an ancestor has a CSS transform, because fixed positioning is then relative to that ancestor.
   */
  inputAnchor?: 'viewport' | 'host';
}
export interface PresentSample { frameStart: number; frameEnd: number; workMs: number; revision: number; visibleComplete: boolean }
/**
 * One handled `keydown` or `beforeinput`. `revisionBefore` is the presentation revision when the event
 * started: a keydown and the beforeinput it produces share it, so callers can combine their work.
 */
export interface InputSample { type: 'keydown' | 'beforeinput'; eventTimeStamp: number; start: number; end: number; workMs: number; revisionBefore: number; revisionAfter: number }
export interface EditorHandle {
  readonly state: EditorState; dispatch(spec: TransactionSpec): void; undo(): boolean; redo(): boolean; setDoc(text: string): void;
  onUpdate(cb: (update: EditorUpdate) => void): () => void; onScroll(cb: (top: number) => void): () => void;
  readonly scrollTop: number; scrollTo(target: { top: number } | { pos: number }): void;
  lineTop(line: number): number; lineAtHeight(y: number): number; addPlugin(plugin: EmakiPlugin): () => void;
  focus(): void; requestFrame(): void; runCommand(id: string, args?: unknown): boolean; lineHeight(line: number): number;
  /**
   * Tell the editor that its host is displayed at this CSS scale (an ancestor `transform: scale()`, as on a
   * zoomable board). Pointer hit testing and reported coordinates follow immediately. Glyphs are re-rasterized
   * at the new scale unless `rasterize` is false; pass false during a zoom gesture and call again when it settles.
   */
  readonly scale: number; setScale(scale: number, options?: { rasterize?: boolean }): void;
  /** Tell the editor that its host moved on screen without a scroll or resize event (for example by a CSS transform). */
  notifyMoved(): void;
  setClientMapper(mapper: ClientMapper | null): void;
  /** Show or hide the text cursor and choose its shape (default: visible bar). Selection and editing are unaffected. */
  setCursorStyle(style: { visible?: boolean; shape?: CursorShape }): void;
  readonly revision: number; readonly stats: Readonly<Record<string, number>>;
  readonly perf: { onPresent(cb: (sample: PresentSample) => void): () => void; onInput(cb: (sample: InputSample) => void): () => void };
  destroy(): void;
}
export function createEditor(host: HTMLElement, options: EditorOptions = {}): EditorHandle {
  const doc = host.ownerDocument; const win = doc.defaultView;
  if (!win) throw new Error('Editor requires a window');
  const reportError = (error: unknown) => { if (typeof win.reportError === 'function') win.reportError(error); else console.error(error); };
  const rich = options.rich; let richAttached = false; let styler: LineStyler | null = null;
  const frameHost = options.frameHost ?? win as unknown as FrameHost;
  const font = options.font ?? { family: 'ui-monospace, SFMono-Regular, Menlo, monospace', size: 13, lineHeight: 18, baseline: 14 };
  const palette: Palette = { ...FALLBACK_PALETTE, ...options.theme?.palette,
    token: { ...FALLBACK_PALETTE.token, ...options.theme?.palette?.token, ...options.theme?.tokens } };
  const core = new EditorCore({ doc: options.doc ?? '', extensions: [options.extensions ?? [], ...(rich ? [rich.extension] : []), ...(options.readOnly ? [
    EditorState.readOnly.of(true), EditorState.transactionFilter.of(tr => tr.docChanged && /^(input|delete)(\.|$)/.test(tr.annotation(Transaction.userEvent) ?? '') ? [] : tr),
  ] : [])] });
  const previousPosition = host.style.position;
  if (win.getComputedStyle(host).position === 'static') host.style.position = 'relative';
  const canvas = doc.createElement('canvas'); canvas.className = 'emaki-canvas'; canvas.setAttribute('aria-hidden', 'true');
  Object.assign(canvas.style, { display: 'block', width: '100%', height: '100%' });
  const bridge = doc.createElement('div'); bridge.className = 'emaki-input-bridge'; host.append(canvas, bridge);
  const metrics = createMeasureContext(doc) ?? { font: '', measureText: (text: string) => ({ width: text.length * 8 }) };
  const layout = new TextLayout(metrics, { font: `${font.size}px ${font.family}`, lineHeight: font.lineHeight, baseline: font.baseline });
  layout.setText(core.state.doc);
  let requestGpuFrame: (() => void) | undefined; let gpuKind: string | undefined;
  const ledger = new ResourceLedger(); const renderer = new CanvasRenderer(canvas, layout, { ledger, palette,
    ...(options.sharedGl ? { shared: options.sharedGl } : {}),
    // A restored context has nothing on screen until the next frame; idle editors would otherwise stay blank.
    // Only a change of kind matters: the effective DPR also changes the status, during a frame that is already drawing.
    onStatus: status => { if (status.kind !== gpuKind) { gpuKind = status.kind; requestGpuFrame?.(); } },
    ...(options.gl ? { gl: options.gl } : {}), ...(options.createCanvas ? { createCanvas: options.createCanvas } : {}) });
  const widgets = new WidgetSet(core.state.doc.length); const store = new DecorationStore(() => core.state.doc.length);
  const layer = new WidgetLayer(host, layout, ledger); const layers = new LayerCanvas(host, ledger, layer.container);
  let scheduler: FrameScheduler | undefined; let revision = 0; let presentationRevision = 0; let disposed = false; let widgetRevision = -1; let dpr = 1;
  let scale = 1, renderScale = 1;
  let mapper = options.clientMapper ?? null;
  const cursorStyle: { visible: boolean; shape?: CursorShape } = { visible: true };
  let handles: readonly SelectionHandle[] = []; const updates = new Set<(u: EditorUpdate) => void>(); const scrolls = new Set<(top: number) => void>();
  const presents = new Set<(s: PresentSample) => void>(); const inputs = new Set<(s: InputSample) => void>();
  const view = new ViewHost(host, core, layout, frameHost, () => { scheduler?.invalidateText('view'); for (const cb of scrolls) cb(view.scrollPosition.top); }, options.lineNumbers !== false);
  view.setClientMapper(mapper);
  if (options.scale !== undefined) { view.setScale(options.scale); scale = renderScale = options.scale; }
  const input = new InputController(core, bridge, { scrollCaret: () => view.scrollCaret(),
    ...(options.inputAnchor === 'host' ? { caretBox: () => view.localCaret() } : {}), onPresentation: p => {
    layout.setText(p.doc, p.changes); if (rich && richAttached) { rich.flushInvalidations(p.doc); view.flushCaret(); } presentationRevision++; scheduler?.invalidateText('doc');
  } });
  input.setModalHook(options.modalKeys ?? null); view.setFocus(() => input.focus());
  const pointer = new PointerController(core, canvas, { focus: () => input.focus(), scrollBy: (x, y) => view.scrollBy(x, y),
    localBounds: () => mapper ? { toLocal: p => view.toLocal(p), width: view.viewport.width, height: view.viewport.height } : null,
    intercept: (type, event, hit) => {
      if (!runtime.hasListeners(type)) return false;
      const payload: PointerHit = { event, ...hit };
      if (rich && styler && hit.pos !== null) {
        const v = view.viewport, line = input.presentation.doc.lineAt(hit.pos).number - 1;
        const local = view.toLocal({ x: event.clientX, y: event.clientY });
        if (!local) return runtime.emit(type, payload);
        const { x, y } = local;
        const box = layout.elementBoxes(line, line, { ...v, left: 0, top: 0 }).find(b => x >= b.left && x < b.left + b.width && y >= b.top && y < b.top + b.height);
        if (box) { const content = styler.elementContent(box.id); if (content) payload.element = { id: box.id, type: content.type, pos: content.pos, value: content.value, box, x: x - box.left, y: y - box.top }; }
      }
      return runtime.emit(type, payload);
    },
    onHandles: next => { handles = next; scheduler?.invalidateText('selection'); }, composing: () => input.isComposing });
  const language = options.language; const highlighter = language?.kind === 'lines' ? new IncrementalHighlighter(language) : undefined;
  highlighter?.setDoc(core.state.doc);
  const runtime = new PluginRuntime({ store, widgets, getState: () => core.state, requestFrame: () => scheduler?.invalidateText('annotations'),
    coordsAtPos: pos => core.coordsAtPos(pos), lineTop: line => layout.heightmap.lineTop(line),
    viewport: () => { const v = view.viewport; return { fromLine: layout.heightmap.lineAtHeight(v.scrollTop).line,
      toLine: layout.heightmap.lineAtHeight(v.scrollTop + v.height).line + 1, top: v.scrollTop, height: v.height }; },
    theme: () => ({ palette, tokens: palette.token }), onError: (_, error) => reportError(error),
    dispatch: spec => core.dispatch(spec), focus: () => input.focus(), isDispatching: () => core.isDispatching,
    addKeymap: (bindings, precedence) => core.addKeymap(bindings, precedence), lineHeight: line => layout.lineHeight(line) });
  if (rich) rich.attach({ get state() { return core.state; }, dispatch: spec => core.dispatch(spec),
    onTransaction: cb => core.onTransaction(cb), resetHistory: () => core.resetHistory(), compositionRange: () => core.compositionRange,
    requestFrame: () => scheduler?.invalidateText('annotations'), setStyler: value => { styler = value; layout.setStyler(value); },
    setElementEdges: fn => { core.setElementEdges(fn); layout.setElementEdges(fn); },
    invalidateLines: (from, to) => layout.invalidateLines(from, to), readOnly: fn => runtime.readOnly(fn), reportError });
  richAttached = Boolean(rich);
  const onFocus = () => { if (runtime.hasListeners('focus')) runtime.emit('focus', {}); };
  const onBlur = () => { if (runtime.hasListeners('blur')) runtime.emit('blur', {}); };
  input.accessibility.textarea.addEventListener('focus', onFocus); input.accessibility.textarea.addEventListener('blur', onBlur);
  const stopUpdate = core.subscribe(update => {
    if (update.docChanged) { revision++; runtime.docChanged(update); layout.setText(update.state.doc, update.changes);
      highlighter?.applyChanges(update.changes, update.state.doc); if (language?.kind === 'spans') language.noteChanges?.(update.changes, update.state); }
    scheduler?.invalidateText(update.docChanged ? 'doc' : 'selection'); for (const cb of updates) cb(update);
  });
  language?.kind === 'spans' && language.setInvalidate?.(() => scheduler?.invalidateText('syntax'));
  scheduler = new FrameScheduler(frameHost, doc, host, { scale: () => scale, mapped: () => mapper !== null, onViewport(info) { dpr = info.dpr; view.setViewport(info); if (rich) layout.setWrapWidth(rich.wrap === true ? Math.max(1, info.width - (view.viewport.gutter ?? 0)) : typeof rich.wrap === 'number' ? rich.wrap : null); }, onFrame(ctx) {
    const start = performance.now(); const result = renderEditorFrame({ core, layout, renderer, view, input, widgets, layer, layers, store, runtime, ...(rich ? { rich, styler } : {}),
      ...(language ? { language } : {}), ...(highlighter ? { highlighter } : {}), scheduler: scheduler!, handles, revision: presentationRevision, frameMs: ctx.frameMs, dpr: dpr * renderScale, widgetRevision, cursor: cursorStyle });
    widgetRevision = result.widgetRevision; const end = performance.now();
    if (result.rendered) for (const cb of presents) cb({ frameStart: start, frameEnd: end, workMs: end - start, revision, visibleComplete: result.visibleComplete });
  } });
  requestGpuFrame = () => scheduler?.invalidateText('gpu');
  const starts = new WeakMap<Event, { start: number; revision: number }>();
  const capture = (event: Event) => { starts.set(event, { start: performance.now(), revision }); };
  const bubble = (event: Event) => { const end = performance.now(), begun = starts.get(event) ?? { start: end, revision };
    const type = event.type === 'keydown' ? 'keydown' : 'beforeinput';
    for (const cb of inputs) cb({ type, eventTimeStamp: event.timeStamp, start: begun.start, end, workMs: end - begun.start, revisionBefore: begun.revision, revisionAfter: revision }); };
  for (const name of ['keydown', 'beforeinput']) { host.addEventListener(name, capture, true); host.addEventListener(name, bubble); }
  for (const plugin of options.plugins ?? []) runtime.add(plugin);
  scheduler.invalidateText('doc');
  return {
    get state() { return core.state; }, dispatch: spec => core.dispatch(spec), undo: () => core.undo(), redo: () => core.redo(),
    setDoc: text => { core.dispatch({ changes: { from: 0, to: core.state.doc.length, insert: text }, annotations: Transaction.addToHistory.of(false) }); layout.resetWidestShaped(); },
    onUpdate: cb => { updates.add(cb); return () => { updates.delete(cb); }; }, onScroll: cb => { scrolls.add(cb); return () => { scrolls.delete(cb); }; },
    get scrollTop() { return view.scrollPosition.top; }, scrollTo: target => { const top = 'top' in target ? target.top : layout.heightmap.lineTop(core.state.doc.lineAt(target.pos).number - 1); view.scrollBy(0, top - view.scrollPosition.top); },
    lineTop: line => layout.heightmap.lineTop(line), lineAtHeight: y => layout.heightmap.lineAtHeight(y).line,
    runCommand: (id, args) => runtime.runCommand(id, args), lineHeight: line => layout.lineHeight(line),
    addPlugin: plugin => runtime.add(plugin), focus: () => input.focus(), requestFrame: () => scheduler?.request(),
    get scale() { return scale; },
    notifyMoved() { view.invalidateRect(); input.accessibility.markPositionDirty(); },
    setClientMapper(next) {
      if (disposed) return;
      const previous = mapper; mapper = next; view.setClientMapper(next);
      input.accessibility.markPositionDirty(); scheduler?.invalidateViewport(); scheduler?.invalidateText('view');
      if (previous && !next) { renderScale = scale; scheduler?.invalidateText('gpu'); }
    },
    setScale(next, opts) {
      if (disposed) return;
      if (!Number.isFinite(next) || next <= 0) throw new RangeError('Invalid scale');
      if (mapper) { if (opts?.rasterize !== false && renderScale !== next) { renderScale = next; scheduler?.invalidateText('gpu'); } return; }
      if (next !== scale) { view.setScale(next); scale = next; input.accessibility.markPositionDirty(); }
      if (opts?.rasterize !== false && renderScale !== next) { renderScale = next; scheduler?.invalidateText('gpu'); }
    },
    setCursorStyle(style) {
      if (disposed) return;
      if (style.visible !== undefined) cursorStyle.visible = style.visible;
      if (style.shape !== undefined) cursorStyle.shape = style.shape;
      scheduler?.invalidateText('selection');
    },
    get revision() { return revision; }, get stats() { return renderer.stats; },
    perf: { onPresent: cb => { presents.add(cb); return () => { presents.delete(cb); }; }, onInput: cb => { inputs.add(cb); return () => { inputs.delete(cb); }; } },
    destroy() { if (disposed) return; disposed = true; scheduler?.dispose(); rich?.detach(); layers.dispose(); input.accessibility.textarea.removeEventListener('focus', onFocus); input.accessibility.textarea.removeEventListener('blur', onBlur); runtime.destroy(); stopUpdate(); pointer.dispose(); input.dispose(); layer.dispose(); renderer.dispose(); view.dispose(); core.dispose();
      if (language?.kind === 'spans') language.dispose?.(); for (const name of ['keydown', 'beforeinput']) { host.removeEventListener(name, capture, true); host.removeEventListener(name, bubble); }
      canvas.remove(); bridge.remove(); host.style.position = previousPosition; updates.clear(); scrolls.clear(); presents.clear(); inputs.clear(); },
  };
}
