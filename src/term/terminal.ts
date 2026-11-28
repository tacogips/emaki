import { DEC_GRAPHICS } from './generated/charset-table';
import { VtParser, type CsiParams, type ParserHandler } from './parser';
import { Screen } from './screen';
import { applySgr } from './sgr';
import { charWidth } from './width';

/**
 * The terminal: parser events applied to the screen. The grid-affecting part is a port of the Lean
 * model `Emaki.Term` (proofs/Emaki/Term.lean). Modes that only tell the host how to behave (cursor
 * visibility, key encoding, paste bracketing, mouse reporting), the title and replies are not in
 * the model: they never touch the grid.
 */
export interface TerminalModes {
  cursorVisible: boolean;
  /** DECCKM: arrow keys send `ESC O x` instead of `ESC [ x`. */
  applicationCursor: boolean;
  applicationKeypad: boolean;
  bracketedPaste: boolean;
  /** 0 off, 1000 press/release, 1002 drag, 1003 any motion. */
  mouse: 0 | 1000 | 1002 | 1003;
  /** SGR mouse encoding (1006). */
  mouseSgr: boolean;
  focusEvents: boolean;
  /** Synchronized output (2026): the application is in the middle of a frame. */
  synchronized: boolean;
  /** DECSCUSR: 0/1 blinking block, 2 block, 3/4 underline, 5/6 bar. */
  cursorStyle: number;
}
const defaultModes = (): TerminalModes => ({ cursorVisible: true, applicationCursor: false, applicationKeypad: false, bracketedPaste: false,
  mouse: 0, mouseSgr: false, focusEvents: false, synchronized: false, cursorStyle: 0 });

export interface TerminalOptions {
  cols: number; rows: number;
  /** Scrollback rows kept for the main buffer. Default 5000. */
  scrollback?: number;
  /** Bytes the terminal sends back to the application (status reports). */
  onReply?: (data: string) => void;
  onTitle?: (title: string) => void;
  onBell?: () => void;
}

export class Terminal implements ParserHandler {
  readonly screen: Screen;
  readonly modes: TerminalModes = defaultModes();
  title = '';
  /** G0/G1 are DEC special graphics; `shiftOut` invokes G1. */
  g0 = false; g1 = false; shiftOut = false;
  /** The last printed character, for REP; 0 when there is none. */
  last = 0;
  private readonly parser = new VtParser(this);
  private readonly decoder = new TextDecoder('utf-8', { ignoreBOM: true });
  constructor(private readonly options: TerminalOptions) {
    this.screen = new Screen(options.cols, options.rows, options.scrollback ?? 5000);
  }

  /** Feed output from the application. Bytes are decoded as UTF-8 across chunk boundaries. */
  write(data: Uint8Array | string): void {
    this.parser.feed(typeof data === 'string' ? data : this.decoder.decode(data, { stream: true }));
  }
  resize(cols: number, rows: number): void { this.screen.resize(cols, rows); }
  /** True when the parser is between sequences. */
  get idle(): boolean { return this.parser.idle; }

  print(text: string, from: number, to: number): void {
    const screen = this.screen, graphics = this.shiftOut ? this.g1 : this.g0;
    for (let i = from; i < to; i++) {
      let c = text.charCodeAt(i);
      if (c >= 0xd800 && c < 0xdc00 && i + 1 < to) {
        const low = text.charCodeAt(i + 1);
        if (low >= 0xdc00 && low < 0xe000) { c = (c - 0xd800) * 0x400 + (low - 0xdc00) + 0x10000; i++; }
      }
      if (graphics && c >= 0x5f && c <= 0x7e) c = DEC_GRAPHICS[c - 0x5f]!;
      const width = charWidth(c);
      if (width === 0) { screen.combine(String.fromCodePoint(c)); continue; }
      screen.print(c, width); this.last = c;
    }
  }

  execute(code: number): void {
    const screen = this.screen;
    if (code === 0x08) screen.backspace();
    else if (code === 0x09) screen.tab();
    else if (code === 0x0a || code === 0x0b || code === 0x0c) screen.index();
    else if (code === 0x0d) screen.carriageReturn();
    else if (code === 0x0e) this.shiftOut = true;
    else if (code === 0x0f) this.shiftOut = false;
    else if (code === 0x07) this.options.onBell?.();
  }

  csi(final: number, collect: number, params: CsiParams): void {
    if (collect === 0) {
      if (final === 0x62) this.repeatLast(param(params, 0, 1));
      else if (!this.csiHost(final, params)) this.csiPlain(final, params);
    } else if (collect === 0x3f) this.csiPrivate(final, params);
    else if (collect === 0x21) { if (final === 0x70) { this.screen.softReset(); Object.assign(this.modes, defaultModes()); } }
    else if (collect === 0x3e) { if (final === 0x63) this.reply('\x1b[>0;10;1c'); }
    else if (collect === 0x20) { if (final === 0x71) this.modes.cursorStyle = params.count > 0 ? params.values[0]! : 0; }
    else if (collect === 0x3f24) { if (final === 0x70) this.reportMode(params.count > 0 ? params.values[0]! : 0); }
  }

  private repeatLast(n: number): void {
    if (this.last === 0) return;
    const width = charWidth(this.last);
    for (let i = 0; i < n; i++) this.screen.print(this.last, width);
  }

  /** `csiPlain`. */
  private csiPlain(final: number, params: CsiParams): void {
    const s = this.screen, n = param(params, 0, 1), mode = params.count > 0 ? params.values[0]! : 0;
    if (final === 0x40) s.insertChars(n);
    else if (final === 0x41) s.cursorUp(n);
    else if (final === 0x42 || final === 0x65) s.cursorDown(n);
    else if (final === 0x43 || final === 0x61) s.cursorForward(n);
    else if (final === 0x44) s.cursorBackward(n);
    else if (final === 0x45) { s.cursorDown(n); s.carriageReturn(); }
    else if (final === 0x46) { s.cursorUp(n); s.carriageReturn(); }
    else if (final === 0x47 || final === 0x60) s.cursorColumn(n - 1);
    else if (final === 0x48 || final === 0x66) s.cursorPosition(n - 1, param(params, 1, 1) - 1);
    else if (final === 0x4a) s.eraseInDisplay(mode);
    else if (final === 0x4b) s.eraseInLine(mode);
    else if (final === 0x4c) s.insertLines(n);
    else if (final === 0x4d) s.deleteLines(n);
    else if (final === 0x50) s.deleteChars(n);
    else if (final === 0x53) s.scrollUp(n);
    else if (final === 0x54) s.scrollDown(n);
    else if (final === 0x58) s.eraseChars(n);
    else if (final === 0x64) s.cursorRow(n - 1);
    else if (final === 0x67) { if (mode === 0) s.clearTab(false); else if (mode === 3) s.clearTab(true); }
    else if (final === 0x68) { for (let i = 0; i < params.count; i++) this.ansiMode(true, params.values[i]!); }
    else if (final === 0x6c) { for (let i = 0; i < params.count; i++) this.ansiMode(false, params.values[i]!); }
    else if (final === 0x6d) applySgr(s.pen, params);
    else if (final === 0x72) s.setRegion(n - 1, param(params, 1, s.rows) - 1);
    else if (final === 0x73) s.saveCursor();
    else if (final === 0x75) s.restoreCursor();
  }
  /** Sequences that only talk to the host; they leave the model's state alone. */
  private csiHost(final: number, params: CsiParams): boolean {
    const first = params.count > 0 ? params.values[0]! : 0;
    if (final === 0x63) { if (first === 0) this.reply('\x1b[?1;2c'); return true; }
    if (final === 0x6e) {
      if (first === 5) this.reply('\x1b[0n');
      else if (first === 6) {
        const s = this.screen;
        this.reply(`\x1b[${(s.origin ? s.y - s.top : s.y) + 1};${s.x + 1}R`);
      }
      return true;
    }
    return false;
  }
  private ansiMode(on: boolean, mode: number): void {
    if (mode === 4) this.screen.setInsert(on);
  }
  /** `csiPrivate`. */
  private csiPrivate(final: number, params: CsiParams): void {
    if (final !== 0x68 && final !== 0x6c) return;
    for (let i = 0; i < params.count; i++) this.decMode(final === 0x68, params.values[i]!);
  }
  /** `decMode`, plus the host-only modes. */
  private decMode(on: boolean, mode: number): void {
    const s = this.screen, m = this.modes;
    if (mode === 6) s.setOrigin(on);
    else if (mode === 7) s.setAutowrap(on);
    else if (mode === 47 || mode === 1047) { if (on) s.enterAlt(false); else s.exitAlt(false); }
    else if (mode === 1049) { if (on) s.enterAlt(true); else s.exitAlt(true); }
    else if (mode === 1) m.applicationCursor = on;
    else if (mode === 25) m.cursorVisible = on;
    else if (mode === 1000 || mode === 1002 || mode === 1003) m.mouse = on ? mode : 0;
    else if (mode === 1004) m.focusEvents = on;
    else if (mode === 1006) m.mouseSgr = on;
    else if (mode === 2004) m.bracketedPaste = on;
    else if (mode === 2026) m.synchronized = on;
  }
  /** DECRQM for the modes above: 1 set, 2 reset, 0 unknown. */
  private reportMode(mode: number): void {
    const s = this.screen, m = this.modes;
    const known: Record<number, boolean> = { 1: m.applicationCursor, 6: s.origin, 7: s.autowrap, 25: m.cursorVisible,
      1000: m.mouse === 1000, 1002: m.mouse === 1002, 1003: m.mouse === 1003, 1004: m.focusEvents, 1006: m.mouseSgr,
      1049: s.alt, 2004: m.bracketedPaste, 2026: m.synchronized };
    const value = known[mode];
    this.reply(`\x1b[?${mode};${value === undefined ? 0 : value ? 1 : 2}$y`);
  }

  esc(final: number, collect: number): void {
    const s = this.screen;
    if (collect === 0) {
      if (final === 0x37) s.saveCursor();
      else if (final === 0x38) s.restoreCursor();
      else if (final === 0x44) s.index();
      else if (final === 0x45) { s.index(); s.carriageReturn(); }
      else if (final === 0x48) s.setTab();
      else if (final === 0x4d) s.reverseIndex();
      else if (final === 0x63) this.reset();
      else if (final === 0x3d) this.modes.applicationKeypad = true;
      else if (final === 0x3e) this.modes.applicationKeypad = false;
    } else if (collect === 0x28) this.g0 = final === 0x30;
    else if (collect === 0x29) this.g1 = final === 0x30;
  }

  osc(data: string): void {
    const split = data.indexOf(';');
    if (split < 0) return;
    const code = data.slice(0, split);
    if (code === '0' || code === '2') { this.title = data.slice(split + 1); this.options.onTitle?.(this.title); }
  }

  /** Drop any sequence in progress (after loading a snapshot). */
  resetParser(): void { this.parser.reset(); }
  /** RIS. */
  reset(): void {
    this.screen.reset(); this.g0 = false; this.g1 = false; this.shiftOut = false; this.last = 0;
    Object.assign(this.modes, defaultModes());
  }
  private reply(data: string): void { this.options.onReply?.(data); }
}

/** Parameter `i`, or `fallback` when it is omitted or zero. Mirrors `Emaki.Term.param`. */
function param(params: CsiParams, i: number, fallback: number): number {
  const value = i < params.count ? params.values[i]! : 0;
  return value === 0 ? fallback : value;
}
