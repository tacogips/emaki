import { WIDE, WIDE_TRAIL, type Pen } from './sgr';

/**
 * Screen buffer: grid, cursor, scroll region, scrollback and the alternate buffer.
 *
 * This is a port of the Lean model `Emaki.Screen` (proofs/Emaki/Screen.lean): every method has a
 * definition of the same name there, and the model proves that each one keeps the grid at
 * `rows × cols`, the cursor and scroll region inside it, and the scrollback within its limit.
 * The port mutates typed arrays in place where the model builds new lists; `test/term/oracle.test.ts`
 * checks the two against each other.
 */
export class Row {
  cp: Uint32Array; fg: Uint32Array; bg: Uint32Array; flags: Uint16Array;
  /** Combining characters attached to a cell (not part of the model). */
  extra: (string | undefined)[] | null = null;
  /** The row continues on the next one (autowrap). */
  wrapped = false;
  /** Bumped on every change; renderers compare it to skip unchanged rows. */
  version = 0;
  constructor(cols: number, bg = 0) {
    this.cp = new Uint32Array(cols); this.fg = new Uint32Array(cols); this.bg = new Uint32Array(cols); this.flags = new Uint16Array(cols);
    if (bg !== 0) this.bg.fill(bg);
  }
  get cols(): number { return this.cp.length; }

  private unwide(i: number): void { this.cp[i] = 0; this.flags[i] = this.flags[i]! & 255; if (this.extra) this.extra[i] = undefined; }
  /** `severAt`: make `x` a clean boundary by blanking a double-width character that straddles it. */
  severAt(x: number): void {
    if (x >= this.cp.length || (this.flags[x]! & WIDE_TRAIL) === 0) return;
    if (x >= 1) this.unwide(x - 1);
    this.unwide(x);
  }
  /** `fixTail`: a lead cell in the last column has lost its trail. */
  fixTail(): void {
    const last = this.cp.length - 1;
    if (last >= 0 && (this.flags[last]! & WIDE) !== 0) this.unwide(last);
  }
  private eraseRange(a: number, b: number, bg: number): void {
    const end = Math.min(b, this.cp.length);
    if (a >= end) return;
    this.cp.fill(0, a, end); this.fg.fill(0, a, end); this.bg.fill(bg, a, end); this.flags.fill(0, a, end);
    if (this.extra) this.extra.fill(undefined, a, end);
  }
  /** `eraseCells`: erase `[a, b)`. */
  eraseCells(a: number, b: number, bg: number): void {
    this.severAt(a); this.severAt(b); this.eraseRange(a, b, bg); this.version++;
  }
  private setAt(x: number, cp: number, fg: number, bg: number, flags: number): void {
    if (x >= this.cp.length) return;
    this.cp[x] = cp; this.fg[x] = fg; this.bg[x] = bg; this.flags[x] = flags;
    if (this.extra) this.extra[x] = undefined;
  }
  /** `insertCells`: shift the cells from `x` right by `n`. */
  insertCells(x: number, n: number, bg: number): void {
    const cols = this.cp.length;
    this.severAt(x);
    if (x < cols) {
      if (x + n < cols) {
        this.cp.copyWithin(x + n, x, cols - n); this.fg.copyWithin(x + n, x, cols - n);
        this.bg.copyWithin(x + n, x, cols - n); this.flags.copyWithin(x + n, x, cols - n);
        if (this.extra) this.extra.copyWithin(x + n, x, cols - n);
      }
      this.eraseRange(x, x + n, bg);
    }
    this.fixTail(); this.version++;
  }
  /** `deleteCells`: remove `n` cells at `x`, shifting the rest left. */
  deleteCells(x: number, n: number, bg: number): void {
    const cols = this.cp.length;
    this.severAt(x); this.severAt(x + n);
    if (x < cols) {
      if (x + n < cols) {
        this.cp.copyWithin(x, x + n, cols); this.fg.copyWithin(x, x + n, cols);
        this.bg.copyWithin(x, x + n, cols); this.flags.copyWithin(x, x + n, cols);
        if (this.extra) this.extra.copyWithin(x, x + n, cols);
      }
      this.eraseRange(Math.max(x, cols - n), cols, bg);
    }
    this.version++;
  }
  /** `putNarrow`. */
  putNarrow(x: number, cp: number, fg: number, bg: number, flags: number): void {
    this.severAt(x); this.severAt(x + 1); this.setAt(x, cp, fg, bg, flags); this.version++;
  }
  /** `putWide`. */
  putWide(x: number, cp: number, fg: number, bg: number, flags: number): void {
    this.severAt(x); this.severAt(x + 2);
    this.setAt(x, cp, fg, bg, flags + WIDE); this.setAt(x + 1, 0, fg, bg, flags + WIDE_TRAIL); this.version++;
  }
  /** `resizeRow`. */
  resize(cols: number): void {
    const keep = Math.min(cols, this.cp.length);
    const cp = new Uint32Array(cols), fg = new Uint32Array(cols), bg = new Uint32Array(cols), flags = new Uint16Array(cols);
    cp.set(this.cp.subarray(0, keep)); fg.set(this.fg.subarray(0, keep)); bg.set(this.bg.subarray(0, keep)); flags.set(this.flags.subarray(0, keep));
    this.cp = cp; this.fg = fg; this.bg = bg; this.flags = flags;
    if (this.extra) this.extra.length = cols;
    this.fixTail(); this.version++;
  }
  /** Attach a combining character to the cell at `x` (or to its lead cell). */
  combine(x: number, text: string): void {
    if (x < 0 || x >= this.cp.length) return;
    if ((this.flags[x]! & WIDE_TRAIL) !== 0 && x > 0) x--;
    if (this.cp[x] === 0) return;
    const extra = this.extra ??= new Array<string | undefined>(this.cp.length);
    const current = extra[x] ?? '';
    if (current.length < 16) extra[x] = current + text;
    this.version++;
  }
}

export interface SavedCursor { x: number; y: number; fg: number; bg: number; flags: number; origin: boolean; wrapPending: boolean }
const noSaved = (): SavedCursor => ({ x: 0, y: 0, fg: 0, bg: 0, flags: 0, origin: false, wrapPending: false });

/** Rows compacted out of the front of the scrollback array once this many have been dropped. */
const SCROLLBACK_COMPACT = 1024;

export class Screen {
  cols: number; rows: number;
  /** Rows of the active buffer. */
  lines: Row[];
  x = 0; y = 0;
  /** The cursor sits in the last column after printing there; the next character wraps first. */
  wrapPending = false;
  readonly pen: Pen = { fg: 0, bg: 0, flags: 0 };
  top = 0; bottom: number;
  origin = false; autowrap = true; insert = false;
  alt = false;
  /** Rows of the inactive buffer. */
  other: Row[];
  saved: SavedCursor = noSaved(); otherSaved: SavedCursor = noSaved();
  tabs: Uint8Array;
  limit: number;
  /** Scrollback storage, oldest first; the first `sbStart` entries are already dropped. */
  private sb: Row[] = [];
  private sbStart = 0;
  /** Rows ever removed from the front of the scrollback; gives every row a stable absolute index. */
  trimmed = 0;
  /** Bumped when the row list is replaced wholesale (resize, buffer switch, reset, scrollback clear). */
  epoch = 0;

  constructor(cols: number, rows: number, limit: number) {
    this.cols = cols = Math.max(cols, 1); this.rows = rows = Math.max(rows, 1); this.limit = Math.max(limit, 0);
    this.lines = Screen.blankRows(rows, cols); this.other = Screen.blankRows(rows, cols);
    this.bottom = rows - 1; this.tabs = Screen.defaultTabs(cols);
  }
  private static blankRows(rows: number, cols: number): Row[] { return Array.from({ length: rows }, () => new Row(cols)); }
  private static defaultTabs(cols: number): Uint8Array { const tabs = new Uint8Array(cols); for (let i = 0; i < cols; i += 8) tabs[i] = 1; return tabs; }

  get scrollbackLength(): number { return this.sb.length - this.sbStart; }
  scrollbackRow(i: number): Row { return this.sb[this.sbStart + i]!; }
  private blank(): Row { return new Row(this.cols, this.pen.bg); }
  private row(): Row { return this.lines[this.y]!; }
  private setCursor(x: number, y: number, wrapPending: boolean): void { this.x = x; this.y = y; this.wrapPending = wrapPending; }

  moveTo(x: number, y: number): void { this.setCursor(Math.min(x, this.cols - 1), Math.min(y, this.rows - 1), false); }

  private pushScrollback(rows: readonly Row[]): void {
    for (const row of rows) this.sb.push(row);
    const excess = this.sb.length - this.sbStart - this.limit;
    if (excess > 0) {
      this.sbStart += excess; this.trimmed += excess;
      if (this.sbStart >= SCROLLBACK_COMPACT || this.sbStart === this.sb.length) { this.sb.splice(0, this.sbStart); this.sbStart = 0; }
    }
  }
  /** `shiftUp` on the active rows; returns the rows that left the range. */
  private shiftUp(a: number, b: number, n: number): Row[] {
    n = Math.min(n, b + 1 - a);
    if (n <= 0) return [];
    const removed = this.lines.splice(a, n), blanks: Row[] = [];
    for (let i = 0; i < n; i++) blanks.push(this.blank());
    this.lines.splice(b + 1 - n, 0, ...blanks);
    return removed;
  }
  /** `shiftDown` on the active rows. */
  private shiftDown(a: number, b: number, n: number): void {
    n = Math.min(n, b + 1 - a);
    if (n <= 0) return;
    this.lines.splice(b + 1 - n, n);
    const blanks: Row[] = [];
    for (let i = 0; i < n; i++) blanks.push(this.blank());
    this.lines.splice(a, 0, ...blanks);
  }

  scrollUp(n: number): void {
    const removed = this.shiftUp(this.top, this.bottom, n);
    if (this.top === 0 && !this.alt) this.pushScrollback(removed);
  }
  scrollDown(n: number): void { this.shiftDown(this.top, this.bottom, n); }

  index(): void {
    if (this.y === this.bottom) this.scrollUp(1);
    else if (this.y + 1 < this.rows) this.y++;
    this.wrapPending = false;
  }
  reverseIndex(): void {
    if (this.y === this.top) this.scrollDown(1);
    else if (this.y > 0) this.y--;
    this.wrapPending = false;
  }
  carriageReturn(): void { this.setCursor(0, this.y, false); }
  backspace(): void { this.setCursor(Math.max(0, this.x - 1), this.y, false); }
  private wrap(): void {
    const row = this.row();
    if (!row.wrapped) { row.wrapped = true; row.version++; }
    this.x = 0; this.index();
  }

  cursorUp(n: number): void {
    const limit = this.top <= this.y ? this.top : 0;
    this.setCursor(this.x, Math.max(limit, this.y - n), false);
  }
  cursorDown(n: number): void {
    const limit = this.y <= this.bottom ? this.bottom : this.rows - 1;
    this.setCursor(this.x, Math.min(limit, this.y + n), false);
  }
  cursorForward(n: number): void { this.moveTo(this.x + n, this.y); }
  cursorBackward(n: number): void { this.setCursor(Math.max(0, this.x - n), this.y, false); }
  /** CUP with zero-based coordinates; in origin mode rows are relative to the region. */
  cursorPosition(row: number, col: number): void {
    if (this.origin) this.moveTo(col, Math.min(this.top + row, this.bottom)); else this.moveTo(col, row);
  }
  cursorColumn(col: number): void { this.moveTo(col, this.y); }
  cursorRow(row: number): void { this.cursorPosition(row, this.x); }
  home(): void { this.cursorPosition(0, 0); }

  /** Print one character of width 1 or 2 with the current pen. */
  print(cp: number, width: number): void {
    if (width === 2 && this.cols < 2) return;
    if (this.wrapPending) this.wrap();
    if (width === 2 && this.x + 1 === this.cols) {
      if (this.autowrap) { this.row().eraseCells(this.x, this.cols, this.pen.bg); this.wrap(); }
      else this.setCursor(this.cols - 2, this.y, false);
    }
    const pen = this.pen, row = this.row(), w = width === 2 ? 2 : 1;
    if (this.insert) row.insertCells(this.x, w, pen.bg);
    const flags = pen.flags & 255;
    if (w === 2) row.putWide(this.x, cp, pen.fg, pen.bg, flags); else row.putNarrow(this.x, cp, pen.fg, pen.bg, flags);
    const next = this.x + w;
    if (this.cols <= next) this.setCursor(this.cols - 1, this.y, this.autowrap); else this.setCursor(next, this.y, false);
  }
  /** Attach a zero-width character to the previously printed cell. Not part of the model. */
  combine(text: string): void { this.row().combine(this.wrapPending ? this.x : this.x - 1, text); }

  eraseInLine(mode: number): void {
    this.wrapPending = false;
    if (mode === 0) this.row().eraseCells(this.x, this.cols, this.pen.bg);
    else if (mode === 1) this.row().eraseCells(0, this.x + 1, this.pen.bg);
    else if (mode === 2) this.row().eraseCells(0, this.cols, this.pen.bg);
  }
  private eraseRows(a: number, b: number): void {
    for (let i = a; i < Math.min(b, this.rows); i++) this.lines[i] = this.blank();
  }
  eraseInDisplay(mode: number): void {
    if (mode === 0) { this.eraseInLine(0); this.eraseRows(this.y + 1, this.rows); }
    else if (mode === 1) { this.eraseInLine(1); this.eraseRows(0, this.y); }
    else if (mode === 2) { this.eraseRows(0, this.rows); this.wrapPending = false; }
    else if (mode === 3) this.clearScrollback();
  }
  clearScrollback(): void {
    if (this.scrollbackLength === 0) return;
    this.trimmed += this.scrollbackLength; this.sb = []; this.sbStart = 0; this.epoch++;
  }
  eraseChars(n: number): void { this.wrapPending = false; this.row().eraseCells(this.x, this.x + Math.max(n, 1), this.pen.bg); }
  insertChars(n: number): void { this.wrapPending = false; this.row().insertCells(this.x, Math.max(n, 1), this.pen.bg); }
  deleteChars(n: number): void { this.wrapPending = false; this.row().deleteCells(this.x, Math.max(n, 1), this.pen.bg); }
  insertLines(n: number): void {
    if (!(this.top <= this.y && this.y <= this.bottom)) return;
    this.shiftDown(this.y, this.bottom, Math.max(n, 1)); this.setCursor(0, this.y, false);
  }
  deleteLines(n: number): void {
    if (!(this.top <= this.y && this.y <= this.bottom)) return;
    this.shiftUp(this.y, this.bottom, Math.max(n, 1)); this.setCursor(0, this.y, false);
  }
  /** DECSTBM with zero-based, inclusive margins. An invalid pair is ignored. */
  setRegion(top: number, bottom: number): void {
    if (!(top < bottom && bottom < this.rows)) return;
    this.top = top; this.bottom = bottom; this.home();
  }
  setOrigin(on: boolean): void { this.origin = on; this.home(); }
  setAutowrap(on: boolean): void { this.autowrap = on; this.wrapPending = false; }
  setInsert(on: boolean): void { this.insert = on; }

  saveCursor(): void {
    this.saved = { x: this.x, y: this.y, fg: this.pen.fg, bg: this.pen.bg, flags: this.pen.flags, origin: this.origin, wrapPending: this.wrapPending };
  }
  restoreCursor(): void {
    const s = this.saved;
    this.pen.fg = s.fg; this.pen.bg = s.bg; this.pen.flags = s.flags; this.origin = s.origin;
    this.setCursor(Math.min(s.x, this.cols - 1), Math.min(s.y, this.rows - 1), s.wrapPending && s.x + 1 === this.cols);
  }
  /** Switch to the alternate buffer, which starts empty. */
  enterAlt(save: boolean): void {
    if (this.alt) return;
    if (save) this.saveCursor();
    const main = this.lines, saved = this.saved;
    this.alt = true; this.lines = Screen.blankRows(this.rows, this.cols); this.other = main;
    this.saved = this.otherSaved; this.otherSaved = saved; this.top = 0; this.bottom = this.rows - 1; this.epoch++;
  }
  exitAlt(restore: boolean): void {
    if (!this.alt) return;
    const alt = this.lines, saved = this.saved;
    this.alt = false; this.lines = this.other; this.other = alt;
    this.saved = this.otherSaved; this.otherSaved = saved; this.top = 0; this.bottom = this.rows - 1; this.epoch++;
    if (restore) this.restoreCursor();
  }

  tab(): void {
    let next = this.cols - 1;
    for (let i = this.x + 1; i < this.cols; i++) if (this.tabs[i] === 1) { next = i; break; }
    this.setCursor(next, this.y, false);
  }
  setTab(): void { this.tabs[this.x] = 1; }
  clearTab(all: boolean): void { if (all) this.tabs.fill(0); else this.tabs[this.x] = 0; }

  /**
   * Resize both buffers. Shrinking drops rows below the cursor first, then moves rows off the top
   * into the scrollback; growing adds blank rows at the bottom. Rows are cut or padded, not reflowed.
   */
  resize(cols: number, rows: number): void {
    cols = Math.max(cols, 1); rows = Math.max(rows, 1);
    const excess = Math.max(0, this.rows - rows);
    const dropTop = excess - Math.min(excess, this.rows - 1 - this.y);
    if (!this.alt) this.pushScrollback(this.lines.slice(0, dropTop));
    const fit = (source: Row[]): Row[] => {
      const out = source.slice(0, rows);
      for (const row of out) if (row.cols !== cols) row.resize(cols);
      while (out.length < rows) out.push(new Row(cols));
      return out;
    };
    this.lines = fit(this.lines.slice(dropTop)); this.other = fit(this.other);
    this.x = Math.min(this.x, cols - 1); this.y = Math.min(Math.max(0, this.y - dropTop), rows - 1); this.wrapPending = false;
    this.cols = cols; this.rows = rows; this.top = 0; this.bottom = rows - 1; this.tabs = Screen.defaultTabs(cols); this.epoch++;
  }
  reset(): void {
    this.trimmed += this.scrollbackLength; this.sb = []; this.sbStart = 0;
    this.lines = Screen.blankRows(this.rows, this.cols); this.other = Screen.blankRows(this.rows, this.cols);
    this.x = 0; this.y = 0; this.wrapPending = false; this.pen.fg = 0; this.pen.bg = 0; this.pen.flags = 0;
    this.top = 0; this.bottom = this.rows - 1; this.origin = false; this.autowrap = true; this.insert = false; this.alt = false;
    this.saved = noSaved(); this.otherSaved = noSaved(); this.tabs = Screen.defaultTabs(this.cols); this.epoch++;
  }
  /** Rows of the scrollback, oldest first. */
  scrollbackRows(): Row[] { return this.sb.slice(this.sbStart); }
  /** Replace the scrollback (snapshot load). */
  setScrollback(rows: Row[]): void { this.trimmed += this.scrollbackLength; this.sb = rows; this.sbStart = 0; this.epoch++; }
  /** DECSTR: reset modes, margins, pen and the saved cursor; the grid and cursor stay. */
  softReset(): void {
    this.pen.fg = 0; this.pen.bg = 0; this.pen.flags = 0; this.origin = false; this.autowrap = true; this.insert = false;
    this.wrapPending = false; this.top = 0; this.bottom = this.rows - 1; this.saved = noSaved();
  }
}
