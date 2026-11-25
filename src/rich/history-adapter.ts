// Pinned to the history event layout of @codemirror/commands 6.11.1.
import { historyField } from '@codemirror/commands';
import { ChangeDesc, ChangeSet, type StateEffect, type Transaction } from '@codemirror/state';

/** Translate mappings of stored inverse effects into their post-undo coordinates. */
export function createHistoryAdapter<T extends object>(
  isRestore: (effect: StateEffect<unknown>) => effect is StateEffect<T>,
  mapValue: (value: T, mapping: ChangeDesc) => T,
) {
  const owners = new WeakMap<T, ChangeDesc>();
  const seen = new WeakSet<object>();
  const unsupported = () => new Error('Unsupported CodeMirror history layout');

  function noteTransaction(tr: Transaction): void {
    const history: unknown = tr.state.field(historyField, false);
    if (history === undefined) return;
    if (!history || typeof history !== 'object') throw unsupported();
    const branches = history as { done?: unknown; undone?: unknown };
    if (!Array.isArray(branches.done) || !Array.isArray(branches.undone)) throw unsupported();
    for (const branch of [branches.done, branches.undone]) {
      for (let i = branch.length - 1; i >= 0; i--) {
        const event: unknown = branch[i];
        if (!event || typeof event !== 'object') throw unsupported();
        if (seen.has(event)) break;
        const data = event as { changes?: unknown; effects?: unknown; startSelection?: unknown };
        if (!Array.isArray(data.effects)) throw unsupported();
        // CodeMirror stores selection-only events without a ChangeSet.
        if (data.changes === undefined && data.startSelection === undefined && data.effects.length === 0) {
          seen.add(event);
          continue;
        }
        if (!(data.changes instanceof ChangeSet)) throw unsupported();
        for (const effect of data.effects as StateEffect<unknown>[]) {
          if (isRestore(effect)) owners.set(effect.value, data.changes.desc);
        }
        seen.add(event);
      }
    }
  }

  function mapRestore(value: T, mapping: ChangeDesc): T {
    const owner = owners.get(value);
    if (!owner) return mapValue(value, mapping);
    if (owner.length !== mapping.length) throw unsupported();
    const result = mapValue(value, mapping.mapDesc(owner, true));
    owners.set(result, owner.mapDesc(mapping));
    return result;
  }

  return { noteTransaction, mapRestore };
}
