import { invertedEffects, isolateHistory } from '@codemirror/commands';
import { ChangeDesc, ChangeSet, EditorState, MapMode, StateEffect, StateField, Text, Transaction, type TransactionSpec } from '@codemirror/state';
import { createHistoryAdapter } from './history-adapter';
import type { ElementRecord, InlineFormat, Json, RichFormatsJSON } from './types';

interface BlockRecord { pos: number; type: string; value: Json }
export interface RichFields { inline: readonly InlineFormat[]; elements: readonly ElementRecord[]; blocks: readonly BlockRecord[] }
interface AnchorBlock extends BlockRecord { boundary: number | null; start: boolean; recreated?: boolean }
interface Snapshot { inline: InlineFormat[]; elements: ElementRecord[]; blocks: AnchorBlock[] }
interface Restore { from: number; to: number; before: Snapshot; after: Snapshot; reinserted: { from: number; to: number }[] }
interface FormatEffect { type: string; from: number; to: number; value: Json | null }
interface PointEffect { type: string; pos: number; value: Json | null }

function copyJson(value: unknown, ancestors = new Set<object>()): Json {
  if (value === null || typeof value === 'string' || typeof value === 'boolean') return value;
  if (typeof value === 'number' && Number.isFinite(value)) return value;
  if (typeof value !== 'object' || ancestors.has(value)) throw new RangeError('Invalid format value');
  const proto = Object.getPrototypeOf(value);
  if (!Array.isArray(value) && proto !== Object.prototype && proto !== null) throw new RangeError('Invalid format value');
  ancestors.add(value);
  let result: Json;
  if (Array.isArray(value)) {
    if (Object.keys(value).length !== value.length) throw new RangeError('Invalid format value');
    result = value.map(v => copyJson(v, ancestors));
  } else {
    const obj: { [key: string]: Json } = {};
    for (const [key, item] of Object.entries(value)) Object.defineProperty(obj, key, { value: copyJson(item, ancestors), enumerable: true });
    result = obj;
  }
  ancestors.delete(value);
  return Object.freeze(result) as Json;
}
function equal(a: unknown, b: unknown): boolean {
  if (a === b) return true;
  if (!a || !b || typeof a !== 'object' || typeof b !== 'object' || Array.isArray(a) !== Array.isArray(b)) return false;
  const ak = Object.keys(a), bk = Object.keys(b);
  return ak.length === bk.length && ak.every(k => Object.prototype.hasOwnProperty.call(b, k) && equal((a as Record<string, unknown>)[k], (b as Record<string, unknown>)[k]));
}
const orderInline = (a: InlineFormat, b: InlineFormat) => a.from - b.from || a.type.localeCompare(b.type) || a.to - b.to;
const orderPoint = (a: { pos: number; type: string }, b: { pos: number; type: string }) => a.pos - b.pos || a.type.localeCompare(b.type);
function mergeInline(items: InlineFormat[]): InlineFormat[] {
  const byType = [...items].sort((a, b) => a.type.localeCompare(b.type) || a.from - b.from || a.to - b.to);
  const merged: InlineFormat[] = [];
  for (const item of byType) {
    const prev = merged[merged.length - 1];
    if (prev && prev.type === item.type && prev.to >= item.from && equal(prev.value, item.value)) prev.to = Math.max(prev.to, item.to);
    else merged.push({ ...item });
  }
  return merged.sort(orderInline);
}
function setInline(items: readonly InlineFormat[], effect: FormatEffect): InlineFormat[] {
  const result: InlineFormat[] = [];
  for (const item of items) {
    if (item.type !== effect.type || item.to <= effect.from || item.from >= effect.to) result.push(item);
    else {
      if (item.from < effect.from) result.push({ ...item, to: effect.from });
      if (item.to > effect.to) result.push({ ...item, from: effect.to });
    }
  }
  if (effect.value !== null) result.push({ type: effect.type, from: effect.from, to: effect.to, value: effect.value });
  return mergeInline(result);
}
function deleted(changes: ChangeDesc, from: number, to: number): boolean {
  if (from >= to) return false;
  let cursor = from;
  changes.iterChangedRanges((a, b) => { if (a <= cursor && b > cursor) cursor = Math.max(cursor, b); });
  return cursor >= to;
}
function blockDestination(pos: number, oldDoc: Text, changes: ChangeDesc, doc: Text): number | null {
  const line = oldDoc.lineAt(pos), p = changes.mapPos(line.from, 1);
  const boundaryDeleted = line.from > 0 && changes.mapPos(line.from - 1, 1, MapMode.TrackAfter) === null;
  if (boundaryDeleted && p > 0 && doc.sliceString(p - 1, p) !== '\n') return null;
  if (oldDoc.lines > 1) {
    const from = line.number < oldDoc.lines ? line.from : line.from - 1;
    const to = line.number < oldDoc.lines ? line.to + 1 : line.to;
    if (deleted(changes, from, to)) return null;
  }
  return doc.lineAt(p).from;
}
function checkPosition(pos: number, length: number): void {
  if (!Number.isInteger(pos) || pos < 0 || pos > length) throw new RangeError('Invalid format position');
}

export function createRichStore(registry: { isElementType(type: string): boolean; isInclusive(type: string): boolean }) {
  let nextId = 1;
  const docs = new WeakMap<RichFields, Text>();
  const remember = (fields: RichFields, doc: Text): RichFields => { docs.set(fields, doc); return fields; };
  const inlineEffect = StateEffect.define<FormatEffect>();
  const elementEffect = StateEffect.define<PointEffect>();
  const blockEffect = StateEffect.define<PointEffect>();
  const replaceEffect = StateEffect.define<RichFields>();
  let adapter: ReturnType<typeof createHistoryAdapter<Restore>>;
  const restoreEffect = StateEffect.define<Restore>({ map: (value, changes) => adapter.mapRestore(value, changes) });
  const isRich = (effect: StateEffect<unknown>) => effect.is(inlineEffect) || effect.is(elementEffect) || effect.is(blockEffect) || effect.is(replaceEffect) || effect.is(restoreEffect);

  function mapSnapshot(snapshot: Snapshot, changes: ChangeDesc): Snapshot {
    const inline: InlineFormat[] = [];
    for (const r of snapshot.inline) { const from = changes.mapPos(r.from, 1), to = changes.mapPos(r.to, -1); if (from < to) inline.push({ ...r, from, to }); }
    const elements: ElementRecord[] = [];
    for (const r of snapshot.elements) { const pos = changes.mapPos(r.pos, 1, MapMode.TrackAfter); if (pos !== null) elements.push({ ...r, pos }); }
    const blocks: AnchorBlock[] = snapshot.blocks.map(r => ({ ...r, pos: changes.mapPos(r.pos, 1), boundary: r.boundary === null ? null : changes.mapPos(r.boundary, 1, MapMode.TrackAfter) }));
    return { inline, elements, blocks };
  }
  function mapRestore(value: Restore, changes: ChangeDesc): Restore {
    const reinserted: Restore['reinserted'] = [];
    for (const r of value.reinserted) { const from = changes.mapPos(r.from, 1), to = changes.mapPos(r.to, -1); if (from < to) reinserted.push({ from, to }); }
    return { from: changes.mapPos(value.from, -1), to: changes.mapPos(value.to, 1), before: mapSnapshot(value.before, changes), after: mapSnapshot(value.after, changes), reinserted };
  }
  adapter = createHistoryAdapter((effect): effect is StateEffect<Restore> => effect.is(restoreEffect), mapRestore);
  function mapForPresentation(fields: RichFields, changes: ChangeSet, newDoc: Text): RichFields {
    const oldDoc = docs.get(fields);
    if (!oldDoc) throw new RangeError('Unknown rich field document');
    const inline: InlineFormat[] = [];
    for (const r of fields.inline) { const from = changes.mapPos(r.from, 1), to = changes.mapPos(r.to, registry.isInclusive(r.type) ? 1 : -1); if (from < to) inline.push({ ...r, from, to }); }
    const elements: ElementRecord[] = [];
    for (const r of fields.elements) { const pos = changes.mapPos(r.pos, 1, MapMode.TrackAfter); if (pos !== null) elements.push({ ...r, pos }); }
    const blocks: BlockRecord[] = [];
    const blockKeys = new Set<string>();
    for (const r of fields.blocks) {
      const pos = blockDestination(r.pos, oldDoc, changes, newDoc);
      if (pos !== null) {
        const key = `${pos}\0${r.type}`;
        if (!blockKeys.has(key)) { blockKeys.add(key); blocks.push({ ...r, pos }); }
      }
    }
    return remember({ inline: inline.sort(orderInline), elements: elements.sort(orderPoint), blocks: blocks.sort(orderPoint) }, newDoc);
  }
  const snapshot = (fields: RichFields, doc: Text, from: number, to: number): Snapshot => ({
    inline: fields.inline.filter(r => r.from <= to && r.to >= from).map(r => ({ ...r })),
    elements: fields.elements.filter(r => r.pos >= from && r.pos <= to).map(r => ({ ...r })),
    blocks: fields.blocks.filter(r => r.pos >= doc.lineAt(from).from && r.pos <= doc.lineAt(to).from).map(r => ({ ...r, boundary: r.pos ? r.pos - 1 : null, start: r.pos === 0 })),
  });
  const resolve = (b: AnchorBlock, doc: Text): number | null => {
    if (b.pos < 0 || b.pos > doc.length) return null;
    if (!b.start && b.boundary === null && b.pos > 0 && doc.sliceString(b.pos - 1, b.pos) !== '\n') return null;
    return doc.lineAt(b.pos).from;
  };
  function applyRestore(fields: RichFields, value: Restore, doc: Text): RichFields {
    const from = Math.max(0, Math.min(doc.length, value.from)), to = Math.max(from, Math.min(doc.length, value.to));
    const types = new Set([...fields.inline, ...value.before.inline, ...value.after.inline].map(r => r.type));
    let inline = [...fields.inline];
    for (const type of types) {
      const live = fields.inline.filter(r => r.type === type), before = value.before.inline.filter(r => r.type === type), after = value.after.inline.filter(r => r.type === type);
      const edges = new Set([from, to]);
      for (const r of [...live, ...before, ...after, ...value.reinserted]) { if (r.from > from && r.from < to) edges.add(r.from); if (r.to > from && r.to < to) edges.add(r.to); }
      const points = [...edges].sort((a, b) => a - b);
      const outside: InlineFormat[] = [];
      for (const r of inline) {
        if (r.type !== type || r.to <= from || r.from >= to) outside.push(r);
        else { if (r.from < from) outside.push({ ...r, to: from }); if (r.to > to) outside.push({ ...r, from: to }); }
      }
      const parts: InlineFormat[] = [];
      for (let i = 0; i + 1 < points.length; i++) {
        const a = points[i], b = points[i + 1];
        const l = live.find(r => r.from <= a && r.to >= b), x = before.find(r => r.from <= a && r.to >= b), y = after.find(r => r.from <= a && r.to >= b);
        const forced = value.reinserted.some(r => r.from <= a && r.to >= b);
        const chosen = forced || equal(l?.value, y?.value) ? x : l;
        if (chosen) { const prev = parts[parts.length - 1]; if (prev && prev.to === a && equal(prev.value, chosen.value)) prev.to = b; else parts.push({ type, from: a, to: b, value: chosen.value }); }
      }
      inline = [...outside, ...parts];
    }
    const elements = [...fields.elements.filter(e => e.pos < from || e.pos > to)];
    const positions = new Set([...fields.elements, ...value.before.elements, ...value.after.elements].map(e => e.pos).filter(p => p >= from && p <= to));
    for (const p of positions) {
      const l = fields.elements.find(e => e.pos === p), b = value.before.elements.find(e => e.pos === p), a = value.after.elements.find(e => e.pos === p);
      const chosen = value.reinserted.some(r => r.from <= p && p < r.to) || l?.id === a?.id ? b : l;
      if (chosen && p < doc.length && doc.sliceString(p, p + 1) === '\ufffc' && !elements.some(e => e.id === chosen.id)) elements.push(chosen);
    }
    const blocks = [...fields.blocks];
    const resolvedBefore = value.before.blocks.map(b => ({ b, pos: resolve(b, doc) })).filter(x => x.pos !== null);
    const resolvedAfter = value.after.blocks.map(b => ({ b, pos: resolve(b, doc) })).filter(x => x.pos !== null);
    const keys = new Map<string, { pos: number; type: string }>();
    for (const b of [...resolvedBefore, ...resolvedAfter]) keys.set(`${b.pos}\0${b.b.type}`, { pos: b.pos!, type: b.b.type });
    for (const { pos, type } of keys.values()) {
      const idx = blocks.findIndex(b => b.pos === pos && b.type === type), l = idx < 0 ? undefined : blocks[idx];
      const b = resolvedBefore.find(x => x.pos === pos && x.b.type === type)?.b, a = resolvedAfter.find(x => x.pos === pos && x.b.type === type)?.b;
      if (b?.recreated || equal(l?.value, a?.value)) { if (idx >= 0) blocks.splice(idx, 1); if (b) blocks.push({ pos, type, value: b.value }); }
    }
    return remember({ inline: inline.sort(orderInline), elements: elements.sort(orderPoint), blocks: blocks.sort(orderPoint) }, doc);
  }
  const field = StateField.define<RichFields>({
    create: state => remember({ inline: [], elements: [], blocks: [] }, state.doc),
    update(value, tr) {
      let next = tr.docChanged ? mapForPresentation(value, tr.changes, tr.newDoc) : remember(value, tr.newDoc);
      const restored: { from: number; to: number }[] = [];
      for (const e of tr.effects) {
        if (e.is(inlineEffect)) {
          const v = e.value; checkPosition(v.from, tr.newDoc.length); checkPosition(v.to, tr.newDoc.length);
          if (v.from >= v.to || registry.isElementType(v.type)) throw new RangeError('Invalid inline format');
          next = remember({ ...next, inline: setInline(next.inline, v) }, tr.newDoc);
        } else if (e.is(elementEffect)) {
          const v = e.value; if (!Number.isInteger(v.pos) || v.pos < 0 || v.pos >= tr.newDoc.length || tr.newDoc.sliceString(v.pos, v.pos + 1) !== '\ufffc') throw new RangeError('Element must be placed on U+FFFC');
          const elements = next.elements.filter(r => r.pos !== v.pos); if (v.value !== null) elements.push({ ...v, value: v.value, id: nextId++ });
          next = remember({ ...next, elements: elements.sort(orderPoint) }, tr.newDoc);
        } else if (e.is(blockEffect)) {
          const v = e.value; checkPosition(v.pos, tr.newDoc.length); const pos = tr.newDoc.lineAt(v.pos).from;
          const blocks = next.blocks.filter(r => r.pos !== pos || r.type !== v.type); if (v.value !== null) blocks.push({ type: v.type, pos, value: v.value });
          next = remember({ ...next, blocks: blocks.sort(orderPoint) }, tr.newDoc);
        } else if (e.is(replaceEffect)) next = remember(e.value, tr.newDoc);
        else if (e.is(restoreEffect)) {
          next = applyRestore(next, e.value, tr.newDoc);
          restored.push({ from: e.value.from, to: e.value.to });
        }
      }
      if (restored.length > 1) {
        const from = Math.min(...restored.map(r => r.from)), to = Math.max(...restored.map(r => r.to));
        const inside = next.inline.filter(r => r.from >= from && r.to <= to);
        const outside = next.inline.filter(r => r.from < from || r.to > to);
        next = remember({ ...next, inline: [...outside, ...mergeInline(inside)].sort(orderInline) }, tr.newDoc);
      }
      return next;
    },
  });
  const inversion = invertedEffects.of(tr => {
    const beforeFields = tr.startState.field(field), oldDoc = tr.startState.doc, newDoc = tr.newDoc;
    let from = oldDoc.length, to = 0, eligible = tr.effects.some(isRich), touched = false;
    const reinserted: Restore['reinserted'] = [];
    tr.changes.iterChangedRanges((a, b) => {
      from = Math.min(from, a); to = Math.max(to, b); if (a < b) reinserted.push({ from: a, to: b });
      const first = oldDoc.lineAt(a).from, last = oldDoc.lineAt(b).from;
      touched ||= beforeFields.inline.some(r => r.from <= b && r.to >= a) || beforeFields.elements.some(r => r.pos <= b && r.pos + 1 >= a) || beforeFields.blocks.some(r => r.pos >= first && r.pos <= last);
    });
    if (!eligible && !touched) return [];
    const inverse = tr.changes.invert(oldDoc);
    for (const e of tr.effects) {
      let a: number | undefined, b: number | undefined;
      if (e.is(inlineEffect)) { a = e.value.from; b = e.value.to; }
      else if (e.is(elementEffect) || e.is(blockEffect)) { a = e.value.pos; b = a + (e.is(elementEffect) ? 1 : 0); }
      else if (e.is(restoreEffect)) { a = e.value.from; b = e.value.to; }
      else if (e.is(replaceEffect)) { a = 0; b = newDoc.length; }
      if (a !== undefined && b !== undefined) { from = Math.min(from, inverse.mapPos(a, -1)); to = Math.max(to, inverse.mapPos(Math.min(b, newDoc.length), 1)); }
    }
    if (from > to) from = to = 0;
    const before = snapshot(beforeFields, oldDoc, from, to);
    for (const b of before.blocks) b.recreated = blockDestination(b.pos, oldDoc, tr.changes, newDoc) === null;
    const afterMapped = mapSnapshot(snapshot(tr.state.field(field), newDoc, 0, newDoc.length), inverse);
    const after: Snapshot = { inline: afterMapped.inline.filter(r => r.from <= to && r.to >= from), elements: afterMapped.elements.filter(r => r.pos >= from && r.pos <= to), blocks: afterMapped.blocks.filter(r => r.pos >= oldDoc.lineAt(from).from && r.pos <= oldDoc.lineAt(to).to) };
    return [restoreEffect.of({ from, to, before, after, reinserted })];
  });
  const extension = [field, inversion, EditorState.transactionExtender.of(tr => !tr.docChanged && tr.effects.some(isRich) ? { annotations: isolateHistory.of('full') } : null)];
  const effects = {
    inline: (type: string, from: number, to: number, value: Json | null) => inlineEffect.of({ type, from, to, value: value === null ? null : copyJson(value) }),
    element: (type: string, pos: number, value: Json | null) => elementEffect.of({ type, pos, value: value === null ? null : copyJson(value) }),
    block: (type: string, pos: number, value: Json | null) => blockEffect.of({ type, pos, value: value === null ? null : copyJson(value) }),
  };
  const inlineAt = (state: EditorState, pos: number) => state.field(field).inline.filter(r => r.from <= pos && (pos < r.to || pos === r.to && registry.isInclusive(r.type)));
  const inlineIn = (state: EditorState, from: number, to: number) => state.field(field).inline.filter(r => r.from < to && r.to > from);
  const blockAt = (state: EditorState, line: number): Record<string, Json> => Object.fromEntries(state.field(field).blocks.filter(r => r.pos === state.doc.line(line + 1).from).map(r => [r.type, r.value]));
  const elementAt = (state: EditorState, pos: number) => state.field(field).elements.find(r => r.pos === pos) ?? null;
  const elementsIn = (state: EditorState, from: number, to: number) => state.field(field).elements.filter(r => r.pos >= from && r.pos < to);
  const toJSON = (state: EditorState): RichFormatsJSON => ({ version: 1, inline: state.field(field).inline.map(r => ({ ...r })), elements: state.field(field).elements.map(({ pos, type, value }) => ({ pos, type, value })), block: state.field(field).blocks.map(r => ({ line: state.doc.lineAt(r.pos).number - 1, type: r.type, value: r.value })) });
  function loadSpec(state: EditorState, json: RichFormatsJSON): TransactionSpec {
    if (!json || json.version !== 1 || !Array.isArray(json.inline) || !Array.isArray(json.elements) || !Array.isArray(json.block)) throw new RangeError('Invalid rich formats');
    let inline: InlineFormat[] = []; const elements: ElementRecord[] = [], blocks: BlockRecord[] = [];
    for (const r of json.inline) {
      if (!r || typeof r !== 'object') throw new RangeError('Invalid inline format');
      checkPosition(r.from, state.doc.length); checkPosition(r.to, state.doc.length);
      if (r.from >= r.to || typeof r.type !== 'string' || registry.isElementType(r.type)) throw new RangeError('Invalid inline format');
      inline.push({ ...r, value: copyJson(r.value) });
    }
    for (const r of json.elements) {
      if (!r || typeof r !== 'object') throw new RangeError('Invalid element');
      if (!Number.isInteger(r.pos) || r.pos < 0 || r.pos >= state.doc.length || state.doc.sliceString(r.pos, r.pos + 1) !== '\ufffc' || elements.some(e => e.pos === r.pos) || typeof r.type !== 'string') throw new RangeError('Invalid element');
      elements.push({ ...r, value: copyJson(r.value), id: nextId++ });
    }
    for (const r of json.block) {
      if (!r || typeof r !== 'object') throw new RangeError('Invalid block');
      if (!Number.isInteger(r.line) || r.line < 0 || r.line >= state.doc.lines || typeof r.type !== 'string') throw new RangeError('Invalid block');
      const pos = state.doc.line(r.line + 1).from; if (blocks.some(b => b.pos === pos && b.type === r.type)) throw new RangeError('Invalid block');
      blocks.push({ pos, type: r.type, value: copyJson(r.value) });
    }
    return { effects: replaceEffect.of({ inline: inline.sort(orderInline), elements: elements.sort(orderPoint), blocks: blocks.sort(orderPoint) }), annotations: Transaction.addToHistory.of(false) };
  }
  function invalidationRanges(tr: Transaction): { from: number; to: number }[] {
    const ranges: { from: number; to: number }[] = [];
    for (const e of tr.effects) {
      if (e.is(inlineEffect) || e.is(restoreEffect)) ranges.push({ from: e.value.from, to: e.value.to });
      else if (e.is(elementEffect) || e.is(blockEffect)) ranges.push({ from: e.value.pos, to: Math.min(tr.newDoc.length, e.value.pos + 1) });
      else if (e.is(replaceEffect)) ranges.push({ from: 0, to: tr.newDoc.length });
    }
    const old = tr.startState.field(field), current = tr.state.field(field);
    const destinations = old.blocks.map(b => blockDestination(b.pos, tr.startState.doc, tr.changes, tr.newDoc));
    const currentByKey = new Map(current.blocks.map(b => [`${b.pos}\0${b.type}`, b]));
    const oldMappedByKey = new Map<string, BlockRecord>();
    for (let i = 0; i < old.blocks.length; i++) {
      const dest = destinations[i], b = old.blocks[i];
      if (dest !== null) {
        const key = `${dest}\0${b.type}`;
        if (!oldMappedByKey.has(key)) oldMappedByKey.set(key, b);
      }
    }
    for (let i = 0; i < old.blocks.length; i++) {
      const b = old.blocks[i], dest = destinations[i];
      const pos = dest ?? tr.newDoc.lineAt(tr.changes.mapPos(b.pos, 1)).from;
      const mapped = currentByKey.get(`${pos}\0${b.type}`);
      if (dest === null || !mapped || !equal(mapped.value, b.value)) ranges.push({ from: pos, to: tr.newDoc.lineAt(pos).to });
    }
    for (const b of current.blocks) {
      const mapped = oldMappedByKey.get(`${b.pos}\0${b.type}`);
      if (!mapped || !equal(mapped.value, b.value)) ranges.push({ from: b.pos, to: tr.newDoc.lineAt(b.pos).to });
    }
    return ranges;
  }
  return { field, extension, effects, inlineAt, inlineIn, blockAt, elementAt, elementsIn, toJSON, loadSpec, mapForPresentation, invalidationRanges, noteTransaction: adapter.noteTransaction };
}
export type RichStore = ReturnType<typeof createRichStore>;
