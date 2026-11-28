import type { Row } from './screen';
import { WIDE_TRAIL } from './sgr';

/**
 * What the renderer is given: the text of a row, its style runs, and the difference between two
 * frames. A port of `Emaki.Render` (proofs/Emaki/Render.lean), which proves that applying a frame's
 * edit to the previous frame gives the new frame, that style runs cover the text exactly, and that
 * columns map to text offsets monotonically. Combining characters lengthen a cell's text here; the
 * model has none.
 */
export interface StyleRun { length: number; fg: number; bg: number; flags: number }

/** `keptCols`: columns to draw, up to the last cell that shows something but at least `minCols`. */
export function keptCols(row: Row, minCols: number): number {
  let end = row.cols;
  while (end > 0 && row.cp[end - 1] === 0 && row.bg[end - 1] === 0 && row.flags[end - 1] === 0) end--;
  return Math.max(Math.min(minCols, row.cols), end);
}

const units = (row: Row, i: number, extras: boolean): number =>
  (row.cp[i]! < 0x10000 ? 1 : 2) + (extras && row.extra ? row.extra[i]?.length ?? 0 : 0);

/** `offsetOfCol`: UTF-16 offset of column `col` in the row's text. */
export function offsetOfCol(row: Row, col: number, extras = true): number {
  let offset = 0;
  for (let i = 0, end = Math.min(col, row.cols); i < end; i++) if ((row.flags[i]! & WIDE_TRAIL) === 0) offset += units(row, i, extras);
  return offset;
}

/** Column of the cell that contains text offset `offset`; the inverse of `offsetOfCol` on cell starts. */
export function colOfOffset(row: Row, offset: number): number {
  let at = 0;
  for (let i = 0; i < row.cols; i++) {
    if ((row.flags[i]! & WIDE_TRAIL) !== 0) continue;
    const next = at + units(row, i, true);
    if (offset < next) return i;
    at = next;
  }
  return row.cols;
}

/** `runs`: style runs of the first `n` columns, as lengths in text order; neighbours differ in style. */
export function runs(row: Row, n: number, extras = true): StyleRun[] {
  const out: StyleRun[] = [];
  let last: StyleRun | null = null;
  for (let i = 0, end = Math.min(n, row.cols); i < end; i++) {
    const flags = row.flags[i]!;
    if ((flags & WIDE_TRAIL) !== 0) continue;
    const fg = row.fg[i]!, bg = row.bg[i]!, style = flags & 255, length = units(row, i, extras);
    if (last && last.fg === fg && last.bg === bg && last.flags === style) last.length += length;
    else out.push(last = { length, fg, bg, flags: style });
  }
  return out;
}

/** The text of the first `n` columns. Empty cells read as spaces. */
export function rowText(row: Row, n: number): string {
  let text = '';
  const extra = row.extra;
  for (let i = 0, end = Math.min(n, row.cols); i < end; i++) {
    if ((row.flags[i]! & WIDE_TRAIL) !== 0) continue;
    const cp = row.cp[i]!;
    text += cp === 0 ? ' ' : cp < 0x10000 ? String.fromCharCode(cp) : String.fromCodePoint(cp);
    if (extra && extra[i] !== undefined) text += extra[i];
  }
  return text;
}

/**
 * One frame's edit to a list of lines: drop `trimmed` lines from the front, keep `head` lines,
 * replace the middle with `insert`, keep the last `tail` lines.
 */
export interface Edit<T> { trimmed: number; head: number; tail: number; insert: T[] }

/** `diff`: the edit that turns `old` into `next`, given how many lines left the front. */
export function diff<T>(old: readonly T[], next: readonly T[], trimmed: number, same: (a: T, b: T) => boolean): Edit<T> {
  const start = Math.min(trimmed, old.length), oldLength = old.length - start;
  let head = 0;
  while (head < oldLength && head < next.length && same(old[start + head]!, next[head]!)) head++;
  let tail = 0;
  while (tail < oldLength - head && tail < next.length - head && same(old[old.length - 1 - tail]!, next[next.length - 1 - tail]!)) tail++;
  return { trimmed, head, tail, insert: next.slice(head, next.length - tail) };
}

/** `apply`. */
export function applyEdit<T>(old: readonly T[], edit: Edit<T>): T[] {
  const o = old.slice(edit.trimmed);
  return [...o.slice(0, edit.head), ...edit.insert, ...o.slice(o.length - edit.tail)];
}
