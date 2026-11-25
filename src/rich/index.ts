import type { EditorState, Text } from '@codemirror/state';
import type { RichAttachment, RichBridge } from '../types';
import { createRichStore } from './store';
import { createStyler } from './styler';
import { createInvalidationQueue } from './invalidation';
import type { BlockFormatSpec, ElementSpec, InlineFormatSpec, Json, RichFormatsJSON, RichTextOptions } from './types';
export type * from './types';

export function richText(options: RichTextOptions = {}) {
  const inline = new Map<string, InlineFormatSpec>();
  const block = new Map<string, BlockFormatSpec>();
  const element = new Map<string, ElementSpec>();
  const store = createRichStore({ isElementType: type => element.has(type), isInclusive: type => inline.get(type)?.inclusive ?? true });
  const queue = createInvalidationQueue();
  let bridge: RichBridge | null = null;
  let unsubscribe: (() => void) | null = null;
  const attached = () => { if (!bridge) throw new Error('Rich text is not attached'); return bridge; };
  const invalidateAll = () => { if (bridge) { queue.add(0, bridge.state.doc.length); bridge.requestFrame(); } };
  function define<T>(map: Map<string, T>, type: string, spec: T): () => void {
    if (map.has(type)) throw new RangeError(`Duplicate rich type: ${type}`);
    map.set(type, spec); invalidateAll();
    let active = true;
    return () => { if (active) { active = false; map.delete(type); invalidateAll(); } };
  }
  const api = {
    extension: store.extension,
    wrap: options.wrap ?? true,
    get attachment(): RichAttachment { return api; },
    attach(next: RichBridge) {
      if (bridge) throw new Error('Rich text is already attached');
      bridge = next;
      const styler = createStyler({ store, bridge: next, inline, block, element });
      unsubscribe = next.onTransaction(tr => { store.noteTransaction(tr); if (queue.noteTransaction(tr, store)) next.requestFrame(); });
      next.setStyler(styler); next.setElementEdges(styler.elementEdges);
    },
    detach() { if (!bridge) return; unsubscribe?.(); bridge.setStyler(null); bridge.setElementEdges(null); unsubscribe = null; bridge = null; },
    flushInvalidations(doc: Text) { const b = attached(); queue.flush(doc, b.state, b.compositionRange(), b); },
    defineInline(type: string, spec: InlineFormatSpec) { return define(inline, type, spec); },
    defineBlock(type: string, spec: BlockFormatSpec) { return define(block, type, spec); },
    defineElement(type: string, spec: ElementSpec) { return define(element, type, spec); },
    effects: store.effects,
    set(type: string, from: number, to: number, value: Json | null) { attached().dispatch({ effects: store.effects.inline(type, from, to, value) }); },
    setElement(type: string, pos: number, value: Json | null) { attached().dispatch({ effects: store.effects.element(type, pos, value) }); },
    setBlock(type: string, pos: number, value: Json | null) { attached().dispatch({ effects: store.effects.block(type, pos, value) }); },
    load(json: RichFormatsJSON) { const b = attached(); const spec = store.loadSpec(b.state, json); b.dispatch(spec); b.resetHistory(); },
    toJSON(state: EditorState) { return store.toJSON(state); },
    inlineAt: store.inlineAt, inlineIn: store.inlineIn, blockAt: store.blockAt, elementAt: store.elementAt,
    invalidate(from = 0, to?: number) { const b = attached(); queue.add(from, to ?? b.state.doc.length); b.requestFrame(); },
  };
  return api;
}
export type RichText = ReturnType<typeof richText>;
