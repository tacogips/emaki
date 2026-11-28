import { Row, type SavedCursor } from './screen';
import type { Terminal, TerminalModes } from './terminal';

/**
 * Snapshot of a terminal, for reattaching to a session that outlived its window.
 *
 * `encodeModel`, `decodeModel` and `check` are ports of `Emaki.Snapshot.encode`, `decode` and
 * `check` (proofs/Emaki/Snapshot.lean), where `decode (encode t) = some t` is proved and `check`
 * is proved equivalent to the screen invariant. The numbers travel as LEB128 varints, followed by
 * the host-only state (modes and title) that the model does not cover.
 */
export const SNAPSHOT_VERSION = 1;
/** Upper bounds that keep a hostile snapshot from allocating without limit. */
const MAX_DIMENSION = 4096, MAX_SCROLLBACK = 1_000_000;

const bool = (value: boolean): number => (value ? 1 : 0);

function pushRow(out: number[], row: Row): void {
  out.push(bool(row.wrapped));
  const at = out.length; out.push(0);
  let runs = 0;
  for (let i = 0, cols = row.cols; i < cols;) {
    const cp = row.cp[i]!, fg = row.fg[i]!, bg = row.bg[i]!, flags = row.flags[i]!;
    let j = i + 1;
    while (j < cols && row.cp[j] === cp && row.fg[j] === fg && row.bg[j] === bg && row.flags[j] === flags) j++;
    out.push(j - i, cp, fg, bg, flags); runs++; i = j;
  }
  out[at] = runs;
}
function pushRows(out: number[], rows: readonly Row[]): void { out.push(rows.length); for (const row of rows) pushRow(out, row); }
function pushSaved(out: number[], s: SavedCursor): void { out.push(s.x, s.y, s.fg, s.bg, s.flags, bool(s.origin), bool(s.wrapPending)); }

/** `Emaki.Snapshot.encode`. */
export function encodeModel(t: Terminal): number[] {
  const s = t.screen;
  const out = [SNAPSHOT_VERSION, s.cols, s.rows, s.x, s.y, bool(s.wrapPending), s.pen.fg, s.pen.bg, s.pen.flags,
    s.top, s.bottom, bool(s.origin), bool(s.autowrap), bool(s.insert), s.limit, bool(s.alt),
    bool(t.g0), bool(t.g1), bool(t.shiftOut), t.last];
  pushSaved(out, s.saved); pushSaved(out, s.otherSaved);
  out.push(s.tabs.length); for (const tab of s.tabs) out.push(tab);
  pushRows(out, s.lines); pushRows(out, s.other); pushRows(out, s.scrollbackRows());
  return out;
}

export interface ModelState {
  cols: number; rows: number; x: number; y: number; wrapPending: boolean; fg: number; bg: number; flags: number;
  top: number; bottom: number; origin: boolean; autowrap: boolean; insert: boolean; limit: number; alt: boolean;
  g0: boolean; g1: boolean; shiftOut: boolean; last: number;
  saved: SavedCursor; otherSaved: SavedCursor; tabs: Uint8Array; lines: Row[]; other: Row[]; scrollback: Row[];
}

class Reader {
  at = 0;
  constructor(readonly input: readonly number[]) {}
  /** The next number, or -1 at the end. */
  next(): number { return this.at < this.input.length ? this.input[this.at++]! : -1; }
  get left(): number { return this.input.length - this.at; }
}
function readSaved(r: Reader): SavedCursor | null {
  if (r.left < 7) return null;
  return { x: r.next(), y: r.next(), fg: r.next(), bg: r.next(), flags: r.next(), origin: r.next() !== 0, wrapPending: r.next() !== 0 };
}
function readRow(r: Reader): Row | null {
  if (r.left < 2) return null;
  const wrapped = r.next() !== 0, runs = r.next();
  if (runs * 5 > r.left) return null;
  let cols = 0;
  for (let i = 0, at = r.at; i < runs; i++, at += 5) { cols += r.input[at]!; if (cols > MAX_DIMENSION) return null; }
  const row = new Row(cols); row.wrapped = wrapped;
  for (let i = 0, x = 0; i < runs; i++) {
    const n = r.next(), cp = r.next(), fg = r.next(), bg = r.next(), flags = r.next();
    row.cp.fill(cp, x, x + n); row.fg.fill(fg, x, x + n); row.bg.fill(bg, x, x + n); row.flags.fill(flags, x, x + n); x += n;
  }
  return row;
}
function readRows(r: Reader, max: number): Row[] | null {
  const count = r.next();
  if (count < 0 || count > max || count * 2 > r.left) return null;
  const rows: Row[] = [];
  for (let i = 0; i < count; i++) { const row = readRow(r); if (!row) return null; rows.push(row); }
  return rows;
}

/** `Emaki.Snapshot.decode`: the state and the number of input items consumed, or null. */
export function decodeModel(input: readonly number[]): { state: ModelState; consumed: number } | null {
  const r = new Reader(input);
  if (r.left < 20 || r.next() !== SNAPSHOT_VERSION) return null;
  const head = { cols: r.next(), rows: r.next(), x: r.next(), y: r.next(), wrapPending: r.next() !== 0, fg: r.next(), bg: r.next(), flags: r.next(),
    top: r.next(), bottom: r.next(), origin: r.next() !== 0, autowrap: r.next() !== 0, insert: r.next() !== 0, limit: r.next(), alt: r.next() !== 0,
    g0: r.next() !== 0, g1: r.next() !== 0, shiftOut: r.next() !== 0, last: r.next() };
  const saved = readSaved(r); if (!saved) return null;
  const otherSaved = readSaved(r); if (!otherSaved) return null;
  const tabCount = r.next();
  if (tabCount < 0 || tabCount > MAX_DIMENSION || tabCount > r.left) return null;
  const tabs = new Uint8Array(tabCount);
  for (let i = 0; i < tabCount; i++) tabs[i] = r.next() !== 0 ? 1 : 0;
  const lines = readRows(r, MAX_DIMENSION); if (!lines) return null;
  const other = readRows(r, MAX_DIMENSION); if (!other) return null;
  const scrollback = readRows(r, MAX_SCROLLBACK); if (!scrollback) return null;
  return { state: { ...head, saved, otherSaved, tabs, lines, other, scrollback }, consumed: r.at };
}

/** `Emaki.Snapshot.check`: the screen invariant, decided. */
export function check(s: ModelState): boolean {
  return s.cols > 0 && s.rows > 0 &&
    s.lines.length === s.rows && s.lines.every(row => row.cols === s.cols) &&
    s.other.length === s.rows && s.other.every(row => row.cols === s.cols) &&
    s.x < s.cols && s.y < s.rows && s.top <= s.bottom && s.bottom < s.rows &&
    s.scrollback.length <= s.limit && s.tabs.length === s.cols;
}

function writeVarint(out: number[], value: number): void {
  while (value >= 128) { out.push((value % 128) + 128); value = Math.floor(value / 128); }
  out.push(value);
}
/** Decode varints; null when the input is truncated or a number exceeds 2^53. */
function readVarints(bytes: Uint8Array): number[] | null {
  const out: number[] = [];
  let value = 0, scale = 1;
  for (let i = 0; i < bytes.length; i++) {
    const byte = bytes[i]!;
    value += (byte & 127) * scale;
    if (value > Number.MAX_SAFE_INTEGER) return null;
    if (byte < 128) { out.push(value); value = 0; scale = 1; } else scale *= 128;
  }
  return scale === 1 ? out : null;
}

const MODE_COUNT = 8;
function pushHost(out: number[], modes: TerminalModes, title: string): void {
  out.push(bool(modes.cursorVisible), bool(modes.applicationCursor), bool(modes.applicationKeypad), bool(modes.bracketedPaste),
    modes.mouse, bool(modes.mouseSgr), bool(modes.focusEvents), modes.cursorStyle, title.length);
  for (let i = 0; i < title.length; i++) out.push(title.charCodeAt(i));
}

/** The whole terminal as bytes. */
export function encodeSnapshot(t: Terminal): Uint8Array {
  const numbers = encodeModel(t);
  pushHost(numbers, t.modes, t.title);
  const bytes: number[] = [];
  for (const value of numbers) writeVarint(bytes, value);
  return Uint8Array.from(bytes);
}

/**
 * Load a snapshot into `t`. Returns false, leaving `t` untouched, unless the bytes decode completely
 * and the decoded screen passes `check`; a loaded terminal therefore satisfies the proved invariant.
 */
export function loadSnapshot(t: Terminal, bytes: Uint8Array): boolean {
  const numbers = readVarints(bytes);
  if (!numbers) return false;
  const decoded = decodeModel(numbers);
  if (!decoded || !check(decoded.state)) return false;
  const host = numbers.slice(decoded.consumed);
  if (host.length < MODE_COUNT + 1 || host.length !== MODE_COUNT + 1 + host[MODE_COUNT]!) return false;
  const mouse = host[4]!;
  if (mouse !== 0 && mouse !== 1000 && mouse !== 1002 && mouse !== 1003) return false;
  const m = decoded.state, s = t.screen;
  s.cols = m.cols; s.rows = m.rows; s.lines = m.lines; s.other = m.other; s.x = m.x; s.y = m.y; s.wrapPending = m.wrapPending;
  s.pen.fg = m.fg; s.pen.bg = m.bg; s.pen.flags = m.flags; s.top = m.top; s.bottom = m.bottom;
  s.origin = m.origin; s.autowrap = m.autowrap; s.insert = m.insert; s.limit = m.limit; s.alt = m.alt;
  s.saved = m.saved; s.otherSaved = m.otherSaved; s.tabs = m.tabs; s.setScrollback(m.scrollback);
  t.g0 = m.g0; t.g1 = m.g1; t.shiftOut = m.shiftOut; t.last = m.last;
  Object.assign(t.modes, { cursorVisible: host[0] !== 0, applicationCursor: host[1] !== 0, applicationKeypad: host[2] !== 0,
    bracketedPaste: host[3] !== 0, mouse, mouseSgr: host[5] !== 0, focusEvents: host[6] !== 0, synchronized: false, cursorStyle: host[7]! });
  t.title = String.fromCharCode(...host.slice(MODE_COUNT + 1));
  t.resetParser();
  return true;
}
