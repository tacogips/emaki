import type { EditorCore } from './core/editor-core';
import type { DecorationStore } from './decor/store';
import type { InputController } from './input/input';
import type { SelectionHandle } from './input/pointer';
import type { IncrementalHighlighter } from './language/incremental';
import type { TextLayout } from './layout/layout';
import type { PluginRuntime } from './plugin/runtime';
import type { WidgetSet } from './plugin/widgets';
import type { FrameScheduler } from './render/frame';
import type { CanvasRenderer } from './render/renderer';
import type { LanguageProvider, RichAttachment, LineStyler } from './types';
import type { LayerCanvas } from './view/layer-canvas';
import type { ViewHost } from './view/view-host';
import type { WidgetLayer } from './view/widget-layer';

export interface FrameParts {
  core: EditorCore; layout: TextLayout; renderer: CanvasRenderer; view: ViewHost; input: InputController;
  widgets: WidgetSet; layer: WidgetLayer; layers: LayerCanvas; rich?: RichAttachment; styler?: LineStyler | null; store: DecorationStore; runtime: PluginRuntime;
  language?: LanguageProvider; highlighter?: IncrementalHighlighter<unknown>; scheduler: FrameScheduler;
  handles: readonly SelectionHandle[]; revision: number; frameMs: number; dpr: number; widgetRevision: number;
  cursor?: { visible: boolean; shape?: import('./types').CursorShape };
}
export function renderEditorFrame(p: FrameParts): { rendered: boolean; visibleComplete: boolean; widgetRevision: number } {
  p.rich?.flushInvalidations(p.input.presentation.doc);
  p.view.applyHeightCorrections(p.layout.takeHeightCorrections());
  p.input.flushBridge();
  const doc = p.core.state.doc;
  if (p.widgetRevision !== p.widgets.revision) {
    p.layout.heightmap.setBlocks(p.widgets.entries(doc)); p.widgetRevision = p.widgets.revision;
  }
  const view = p.view.viewport;
  const first = p.layout.heightmap.lineAtHeight(Math.max(0, view.scrollTop - view.height)).line;
  const last = Math.min(doc.lines, p.layout.heightmap.lineAtHeight(view.scrollTop + view.height * 2).line + 1);
  p.runtime.viewportChanged({ fromLine: first, toLine: last, top: view.scrollTop, height: view.height });
  const activePlugins = p.runtime.frame(p.frameMs);
  if (p.widgetRevision !== p.widgets.revision) {
    p.layout.heightmap.setBlocks(p.widgets.entries(doc)); p.widgetRevision = p.widgets.revision;
  }
  const decor = p.store.collect(p.frameMs, doc);
  let tokens: readonly import('./types').TokenSpan[] = []; let visibleComplete = true;
  if (p.highlighter) { tokens = p.highlighter.tokens(first, last); visibleComplete = !p.highlighter.approximate; }
  else if (p.language?.kind === 'spans') {
    const result = p.language.spans(p.core.state, doc.line(first + 1).from, doc.line(Math.max(1, last)).to, 16384);
    tokens = result.spans; visibleComplete = !result.truncated;
  }
  const presentation = p.input.presentation; const selection = p.core.state.selection.main;
  p.renderer.setViewport(view, p.dpr);
  const rendered = p.renderer.render({ textRevision: p.revision, decorationsKey: `${decor.key}:${selection.anchor}:${selection.head}:${p.revision}`,
    tokens, selection: selection.empty ? [] : [{ from: selection.from, to: selection.to }],
    composition: presentation.annotations, marks: decor.marks, animatedMarks: decor.animatedMarks,
    lineFormats: decor.lineFormats, cursor: presentation.cursor, cursorVisible: p.cursor?.visible ?? true, ...(p.cursor?.shape ? { cursorShape: p.cursor.shape } : {}), handles: p.handles,
    ...(p.styler ? { markers: p.styler.markers(first, last - 1, presentation.doc), cursorSide: selection.assoc < 0 ? -1 as const : 1 as const } : {}) });
  const inlines = p.styler ? p.layout.elementBoxes(first, last - 1, { ...view, left: 0, top: 0 }).flatMap(box => {
    const content = p.styler!.elementContent(box.id); if (!content) return [];
    return [{ id: `rich:${box.id}`, box, content: content.content, interactive: content.interactive, label: content.label,
      selected: !selection.empty && selection.from <= box.pos && box.pos + 1 <= selection.to }];
  }) : [];
  const activeWidgets = p.layer.update({ view, dpr: p.dpr, frameMs: p.frameMs, blocks: p.widgets.blocks(doc), eols: p.widgets.eols(doc), inlines, guard: fn => p.runtime.readOnly(fn) }).animating;
  const info = { width: view.width, height: view.height, dpr: p.dpr, frameMs: p.frameMs, scrollTop: view.scrollTop, scrollLeft: view.scrollLeft, gutter: view.gutter ?? 0,
    contentHeight: p.layout.heightmap.totalHeight(), fromLine: first, toLine: last, lineTop: (line: number) => p.layout.heightmap.lineTop(line) - view.scrollTop,
    lineHeight: (line: number) => p.layout.lineHeight(line) };
  const activeLayers = p.layers.update({ view, dpr: p.dpr, key: `${p.revision}:${p.layout.heightmap.revision}:${view.scrollTop}:${view.scrollLeft}:${p.runtime.layerRevision}`,
    count: p.runtime.layerCount, versions: p.runtime.layerVersions(), draw: ctx => p.runtime.drawLayers(ctx, info) }).animating;
  p.scheduler.setActive('layers', activeLayers);
  const catchingUp = p.highlighter?.catchUp() ?? false;
  p.scheduler.setActive('plugins', activePlugins); p.scheduler.setActive('widgets', activeWidgets); p.scheduler.setActive('highlighter', catchingUp);
  if (p.renderer.textPending || (p.highlighter && !visibleComplete && !catchingUp)) p.scheduler.request();
  return { rendered, visibleComplete: visibleComplete && !p.renderer.textPending, widgetRevision: p.widgetRevision };
}
