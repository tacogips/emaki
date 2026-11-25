import { ChangeSet, type Text } from '@codemirror/state';
import type { ElementEdges, LineStyler, RichBlockLayout, RichBridge, RichInlineStyle, RichStyleSpan } from '../types';
import type { RichFields, RichStore } from './store';
import type { BlockFormatSpec, ElementSpec, InlineFormatSpec } from './types';
import { mergeInline, validateBlockLayout, validateElementSize, validateInlineStyle } from './styles';

function mergeBlock(previous: RichBlockLayout | null, next: RichBlockLayout): RichBlockLayout {
  return { ...previous, ...next, ...((previous?.text || next.text) ? { text: mergeInline(previous?.text ?? {}, next.text ?? {}) } : {}) };
}

export function createStyler(deps: {
  store: RichStore; bridge: RichBridge;
  inline: Map<string, InlineFormatSpec>; block: Map<string, BlockFormatSpec>; element: Map<string, ElementSpec>;
}): LineStyler & { elementEdges: ElementEdges } {
  const { store, bridge, inline, block, element } = deps;
  const reportedCanvas = new Set<string>();
  const reportedMeasurements = new WeakMap<ElementSpec, Set<number>>();
  let cachedDoc: Text | null = null, cachedSource: RichFields | null = null, cachedFields: RichFields | null = null;
  const fieldsFor = (doc: Text): RichFields => {
    const state = bridge.state, fields = state.field(store.field);
    if (doc === state.doc) return fields;
    if (cachedDoc === doc && cachedSource === fields && cachedFields) return cachedFields;
    const range = bridge.compositionRange();
    if (!range) return fields;
    const insertLen = doc.length - state.doc.length + range.to - range.from;
    const changes = ChangeSet.of({ from: range.from, to: range.to, insert: doc.sliceString(range.from, range.from + insertLen) }, state.doc.length);
    cachedDoc = doc; cachedSource = fields;
    return cachedFields = store.mapForPresentation(fields, changes, doc);
  };
  const resolveBlock = (n: number, doc: Text, fields: RichFields): RichBlockLayout | null => {
    const start = doc.line(n + 1).from;
    let result: RichBlockLayout | null = null;
    try {
      for (const [type, spec] of block) {
        const record = fields.blocks.find(r => r.pos === start && r.type === type);
        if (record && spec.layout) {
          const next = validateBlockLayout(bridge.readOnly(() => spec.layout!(record.value)));
          result = mergeBlock(result, next);
        }
      }
    } catch (error) { bridge.reportError(error); return null; }
    return result;
  };
  const line = (n: number, doc: Text) => {
    const fields = fieldsFor(doc), textLine = doc.line(n + 1);
    const ranges: { from: number; to: number; style: RichInlineStyle }[] = [];
    for (const [type, spec] of inline) for (const r of fields.inline) {
      if (r.type !== type || r.from >= textLine.to || r.to <= textLine.from) continue;
      try { ranges.push({ from: Math.max(r.from, textLine.from), to: Math.min(r.to, textLine.to), style: validateInlineStyle(bridge.readOnly(() => spec.style(r.value))) }); }
      catch (error) { bridge.reportError(error); }
    }
    const points = [...new Set(ranges.flatMap(r => [r.from, r.to]))].sort((a, b) => a - b), spans: RichStyleSpan[] = [];
    for (let i = 0; i + 1 < points.length; i++) {
      const from = points[i], to = points[i + 1];
      let style: RichInlineStyle | null = null;
      for (const r of ranges) if (r.from <= from && r.to >= to) style = mergeInline(style ?? {}, r.style);
      if (style) spans.push({ from, to, style });
    }
    const elements = fields.elements.flatMap(r => {
      const spec = element.get(r.type);
      if (!spec || r.pos < textLine.from || r.pos >= textLine.to) return [];
      return [{ id: r.id, type: r.type, pos: r.pos, display: spec.display, measure(maxWidth: number) {
        try { return validateElementSize(bridge.readOnly(() => spec.measure(r.value, { maxWidth }))); }
        catch (error) {
          let reported = reportedMeasurements.get(spec);
          if (!reported) { reported = new Set(); reportedMeasurements.set(spec, reported); }
          if (!reported.has(r.id)) { reported.add(r.id); bridge.reportError(error); }
          return { width: 1, height: 1, ascent: 1 };
        }
      } }];
    });
    return { block: resolveBlock(n, doc, fields), spans, elements };
  };
  return {
    line,
    block(n, doc) { return resolveBlock(n, doc, fieldsFor(doc)); },
    markers(from, to, doc) {
      const fields = fieldsFor(doc), result: ReturnType<LineStyler['markers']>[number][] = [];
      for (let n = from; n <= to; n++) {
        const pos = doc.line(n + 1).from;
        for (const [type, spec] of block) {
          const record = fields.blocks.find(r => r.pos === pos && r.type === type);
          if (!record || !spec.marker) continue;
          try {
            const marker = bridge.readOnly(() => spec.marker!(record.value, { line: n, state: bridge.state }));
            if (marker) { result.push({ line: n, text: marker.text, ...(marker.style ? { style: validateInlineStyle(marker.style) } : {}) }); break; }
          } catch (error) { bridge.reportError(error); }
        }
      }
      return result;
    },
    elementContent(id) {
      const record = bridge.state.field(store.field).elements.find(r => r.id === id);
      const spec = record && element.get(record.type);
      if (!record || !spec) return null;
      try {
        const content = bridge.readOnly(() => spec.content(record.value));
        let interactive = !!spec.interactive;
        if (content.kind === 'canvas' && interactive) {
          interactive = false;
          if (!reportedCanvas.has(record.type)) { reportedCanvas.add(record.type); bridge.reportError(new Error('interactive applies to dom element content only')); }
        }
        const label = spec.label ? bridge.readOnly(() => spec.label!(record.value)) : undefined;
        return { type: record.type, pos: record.pos, value: record.value, content, interactive, ...(label === undefined ? {} : { label }) };
      } catch (error) { bridge.reportError(error); return null; }
    },
    elementEdges(from, to) {
      return bridge.state.field(store.field).elements.filter(r => element.has(r.type)).flatMap(r => [r.pos, r.pos + 1]).filter(p => p >= from && p <= to).sort((a, b) => a - b);
    },
  };
}
