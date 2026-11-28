import { Transaction, type EditorState } from '@codemirror/state';
import { createEditor, type EditorHandle, type EditorOptions } from '../editor';
import { FALLBACK_PALETTE, type Palette } from '../render/palette';
import type { EmakiPlugin, Mark, MarkStyle, PluginHost, Rgba, SpanLanguage, TokenSpan } from '../types';
import type { TerminalBackend } from './backend';
import { encodeKey, encodePaste } from './keys';
import { colOfOffset, diff, keptCols, offsetOfCol, rowText, runs, type StyleRun } from './render';
import type { Row } from './screen';
import { TerminalSession } from './session';
import { BOLD, COLOR_INDEXED, COLOR_RGB, DIM, INVERSE, INVISIBLE, ITALIC, STRIKE, UNDERLINE } from './sgr';
import { Terminal } from './terminal';

/**
 * A terminal drawn by an emaki editor. The screen lives in `Terminal`; each frame the rows that
 * changed are written into a read-only document as one transaction, so the editor's line caches,
 * scrolling and selection do the rest. Foreground palette colours travel as language tokens;
 * backgrounds and attributes as marks, for the rows near the viewport only.
 */
export interface TerminalViewOptions {
  backend: TerminalBackend;
  /** Reattach to this session when the backend still has it. */
  sessionId?: string;
  /** Scrollback rows. Default 5000. */
  scrollback?: number;
  font?: { family: string; size: number; lineHeight: number; baseline: number };
  theme?: {
    palette?: Partial<Omit<Palette, 'token'>>;
    /** Overrides for the 256-colour palette, by index (the first 16 are the ANSI colours). */
    colors?: Readonly<Record<number, Rgba>>;
  };
  onTitle?: (title: string) => void;
  onBell?: () => void;
  onExit?: (code: number | null) => void;
  onResize?: (cols: number, rows: number) => void;
  /** Passed through to `createEditor` (test injection: `gl`, `frameHost`, `createCanvas`; `sharedGl`, `scale`, …). */
  editor?: Pick<EditorOptions, 'gl' | 'frameHost' | 'createCanvas' | 'sharedGl' | 'scale' | 'clientMapper' | 'inputAnchor'>;
}
export interface TerminalHandle {
  readonly terminal: Terminal;
  readonly editor: EditorHandle;
  readonly session: TerminalSession;
  readonly cols: number; readonly rows: number;
  /** Resolves once the backend session is attached. */
  readonly ready: Promise<void>;
  focus(): void;
  /** Send text as if typed. */
  input(text: string): void;
  paste(text: string): void;
  /** Recompute columns and rows from the host's size. */
  fit(): void;
  /** Bring the document up to date now instead of on the next frame. */
  flush(): void;
  /** Disconnect; a persistent backend keeps the session for a later `sessionId` attach. */
  detach(): void;
  /** End the session and remove the view. */
  destroy(): void;
}

interface LineKey { row: Row; version: number; kept: number; runs: StyleRun[] | null }
const sameLine = (a: LineKey, b: LineKey): boolean => a.row === b.row && a.version === b.version && a.kept === b.kept;

const CUBE = [0, 95, 135, 175, 215, 255];
const ANSI: ReadonlyArray<[number, number, number]> = [[0, 0, 0], [205, 49, 49], [13, 188, 121], [229, 229, 16], [36, 114, 200], [188, 63, 188], [17, 168, 205], [229, 229, 229],
  [102, 102, 102], [241, 76, 76], [35, 209, 139], [245, 245, 67], [59, 142, 234], [214, 112, 214], [41, 184, 219], [255, 255, 255]];
/** The xterm 256-colour palette. */
export function defaultColors(): Rgba[] {
  const colors: Rgba[] = ANSI.map(([r, g, b]) => [r / 255, g / 255, b / 255, 1]);
  for (let i = 0; i < 216; i++) colors.push([CUBE[Math.floor(i / 36)]! / 255, CUBE[Math.floor(i / 6) % 6]! / 255, CUBE[i % 6]! / 255, 1]);
  for (let i = 0; i < 24; i++) { const v = (8 + i * 10) / 255; colors.push([v, v, v, 1]); }
  return colors;
}
const tokenTag = (index: number): string => `term-fg-${index}`;

export function createTerminal(host: HTMLElement, options: TerminalViewOptions): TerminalHandle {
  const doc = host.ownerDocument, win = doc.defaultView;
  if (!win) throw new Error('Terminal requires a window');
  const font = options.font ?? { family: 'ui-monospace, SFMono-Regular, Menlo, monospace', size: 13, lineHeight: 18, baseline: 14 };
  const palette = { ...FALLBACK_PALETTE, ...options.theme?.palette };
  const colors = defaultColors();
  for (const [index, color] of Object.entries(options.theme?.colors ?? {})) { const i = Number(index); if (i >= 0 && i < 256) colors[i] = color; }
  const tokens: Record<string, Rgba> = {};
  colors.forEach((color, index) => { tokens[tokenTag(index)] = color; });
  const rgba = (color: number): Rgba => color >= COLOR_RGB
    ? [((color >> 16) & 255) / 255, ((color >> 8) & 255) / 255, (color & 255) / 255, 1] : colors[(color - COLOR_INDEXED) & 255]!;

  let cellWidth = measureCell(doc, `${font.size}px ${font.family}`);
  let size = gridSize();
  let disposed = false, detached = false;
  const terminal = new Terminal({ cols: size.cols, rows: size.rows, ...(options.scrollback !== undefined ? { scrollback: options.scrollback } : {}),
    onReply: data => session.input(data), ...(options.onTitle ? { onTitle: options.onTitle } : {}), ...(options.onBell ? { onBell: options.onBell } : {}) });
  const screen = terminal.screen;

  // The lines currently in the document, in order, and what they were built from.
  let shown: LineKey[] = [];
  let shownEpoch = -1, shownTrimmed = 0, shownScrollback = 0;
  let pluginHost: PluginHost | null = null;
  let markRange = { from: -1, to: -1 }, marksStale = true;
  let follow = true, userRange = false, applying = false;
  let syncQueued = false, syncedThisFrame = false, syncDeferredSince = 0;

  const runsOf = (key: LineKey): StyleRun[] => key.runs ??= runs(key.row, key.kept);
  const language: SpanLanguage = {
    kind: 'spans', name: 'terminal',
    spans(state: EditorState, from: number, to: number, limit: number) {
      const spans: TokenSpan[] = [];
      if (shown.length !== state.doc.lines) return { spans, truncated: false };
      const first = state.doc.lineAt(from).number, last = state.doc.lineAt(to).number;
      for (let n = first; n <= last; n++) {
        const key = shown[n - 1]!; let at = state.doc.line(n).from;
        for (const run of runsOf(key)) {
          // Palette foregrounds are tokens; everything else about a run is a mark.
          if (run.fg >= COLOR_INDEXED && run.fg < COLOR_RGB && (run.flags & (INVERSE | INVISIBLE)) === 0) {
            if (spans.length >= limit) return { spans, truncated: true };
            spans.push({ from: at, to: at + run.length, tag: tokenTag(run.fg - COLOR_INDEXED) });
          }
          at += run.length;
        }
      }
      return { spans, truncated: false };
    },
  };
  const plugin: EmakiPlugin = { name: 'emaki-term', attach(pluginApi) {
    pluginHost = pluginApi;
    return { viewportChanged(view) { if (marksStale || view.fromLine !== markRange.from || view.toLine !== markRange.to) updateMarks(); }, destroy() { pluginHost = null; } };
  } };

  const editor = createEditor(host, { doc: initialText(), readOnly: true, lineNumbers: false, language, plugins: [plugin], font,
    theme: { palette, tokens }, ...options.editor });
  const session = new TerminalSession({ terminal, backend: options.backend, onChange: requestSync,
    onExit: code => options.onExit?.(code) });

  function gridSize(): { cols: number; rows: number } {
    const rect = host.getBoundingClientRect();
    return { cols: Math.max(2, Math.floor(rect.width / cellWidth)), rows: Math.max(1, Math.floor(rect.height / font.lineHeight)) };
  }
  function initialText(): string { return Array.from({ length: size.rows }, () => '').join('\n'); }

  const lineCount = (): number => (screen.alt ? 0 : screen.scrollbackLength) + screen.rows;
  function keyAt(index: number, scrollback: number): LineKey {
    const active = index - scrollback, row = active < 0 ? screen.scrollbackRow(index) : screen.lines[active]!;
    return { row, version: row.version, kept: keptCols(row, active === screen.y ? screen.x + 1 : 0), runs: null };
  }

  /** Bring the document in line with the screen: one transaction holding only the rows that changed. */
  function sync(): void {
    if (disposed) return;
    const scrollback = screen.alt ? 0 : screen.scrollbackLength, total = lineCount();
    if (shown.length === 0) shown = Array.from({ length: editor.state.doc.lines }, () => ({ row: null as unknown as Row, version: -1, kept: 0, runs: null }));
    const trimmedDelta = screen.trimmed - shownTrimmed;
    // Scrollback rows never change, so lines that were scrollback last frame and still are need no comparison.
    const full = shownEpoch !== screen.epoch || trimmedDelta > shownScrollback;
    const trimmed = full ? 0 : trimmedDelta, stable = full ? 0 : shownScrollback - trimmedDelta;
    const next: LineKey[] = [];
    for (let i = stable; i < total; i++) next.push(keyAt(i, scrollback));
    const edit = diff(shown.slice(trimmed + stable), next, 0, sameLine);
    const head = stable + edit.head, oldLines = shown.length;
    const from = trimmed + head, to = oldLines - edit.tail;
    shownEpoch = screen.epoch; shownTrimmed = screen.trimmed; shownScrollback = scrollback;
    if (trimmed > 0 || from < to || edit.insert.length > 0) {
      const text = edit.insert.map(key => rowText(key.row, key.kept)).join('\n');
      const changes = lineChanges(editor.state, oldLines, trimmed, from, to, edit.insert.length, text);
      shown.splice(from, to - from, ...edit.insert); shown.splice(0, trimmed);
      applying = true;
      try { editor.dispatch({ changes, annotations: Transaction.addToHistory.of(false) }); } finally { applying = false; }
      marksStale = true;
    }
    placeCursor();
    updateMarks();
  }

  function placeCursor(): void {
    const modes = terminal.modes, style = modes.cursorStyle;
    editor.setCursorStyle({ visible: modes.cursorVisible && follow && !userRange, shape: style >= 5 ? 'bar' : style >= 3 ? 'underline' : 'block' });
    if (!follow) return;
    if (!userRange) {
      const line = editor.state.doc.line((screen.alt ? 0 : screen.scrollbackLength) + screen.y + 1);
      const pos = Math.min(line.to, line.from + offsetOfCol(screen.lines[screen.y]!, screen.x));
      const selection = editor.state.selection.main;
      if (selection.anchor !== pos || selection.head !== pos) {
        applying = true;
        try { editor.dispatch({ selection: { anchor: pos }, annotations: Transaction.addToHistory.of(false) }); } finally { applying = false; }
      }
    }
    applying = true;
    try { editor.scrollTo({ top: Number.MAX_SAFE_INTEGER }); } finally { applying = false; }
  }

  function updateMarks(): void {
    const api = pluginHost;
    if (!api || shown.length !== editor.state.doc.lines) return;
    const view = api.viewport, state = editor.state, marks: Mark[] = [];
    const first = Math.max(0, view.fromLine), last = Math.min(shown.length, Math.max(view.toLine, first + 1));
    for (let n = first; n < last; n++) {
      let at = state.doc.line(n + 1).from;
      for (const run of runsOf(shown[n]!)) {
        const style = markStyle(run);
        if (style) marks.push({ from: at, to: at + run.length, style });
        at += run.length;
      }
    }
    markRange = { from: view.fromLine, to: view.toLine }; marksStale = false;
    api.marks('emaki-term').set(marks);
  }
  function markStyle(run: StyleRun): MarkStyle | null {
    const flags = run.flags, direct = run.fg >= COLOR_RGB;
    if (run.bg === 0 && flags === 0 && !direct) return null;
    let fg: Rgba = run.fg === 0 ? palette.text : rgba(run.fg), bg: Rgba | null = run.bg === 0 ? null : rgba(run.bg);
    if ((flags & INVERSE) !== 0) { const swapped = bg ?? palette.background; bg = fg; fg = swapped; }
    if ((flags & INVISIBLE) !== 0) fg = bg ?? palette.background;
    const style: MarkStyle = {};
    if (direct || (flags & (INVERSE | INVISIBLE)) !== 0) style.color = fg;
    if (bg) style.background = bg;
    if ((flags & BOLD) !== 0) style.fontWeight = 'bold';
    if ((flags & ITALIC) !== 0) style.fontStyle = 'italic';
    if ((flags & UNDERLINE) !== 0) style.underline = { color: fg, thickness: 1 };
    if ((flags & STRIKE) !== 0) style.strike = { color: fg };
    if ((flags & DIM) !== 0) style.opacity = 0.6;
    return Object.keys(style).length > 0 ? style : null;
  }

  /**
   * Output arrives in bursts; the document is updated at most once per frame. The first change after an
   * idle frame is applied immediately so that a keystroke's echo is drawn in the frame it arrives in.
   * While the application holds a synchronized update (mode 2026) the frame is withheld, for at most a second.
   */
  function requestSync(): void {
    if (disposed) return;
    if (terminal.modes.synchronized) {
      const now = performance.now();
      if (syncDeferredSince === 0) syncDeferredSince = now;
      if (now - syncDeferredSince < 1000) { queueSync(); return; }
    }
    syncDeferredSince = 0;
    if (syncedThisFrame) { queueSync(); return; }
    syncedThisFrame = true; sync();
    frames.requestAnimationFrame(() => { syncedThisFrame = false; if (syncQueued) { syncQueued = false; requestSync(); } });
  }
  function queueSync(): void {
    if (syncQueued) return;
    syncQueued = true;
    if (!syncedThisFrame) frames.requestAnimationFrame(() => { if (syncQueued && !syncedThisFrame) { syncQueued = false; requestSync(); } });
  }
  const frames = (options.editor?.frameHost ?? win) as { requestAnimationFrame(cb: FrameRequestCallback): number };

  function send(data: string): void {
    if (disposed || detached) return;
    follow = true;
    if (userRange) { userRange = false; }
    session.input(data);
  }
  function fit(): void {
    if (disposed) return;
    const next = gridSize();
    if (next.cols === size.cols && next.rows === size.rows) return;
    size = next; session.resize(next.cols, next.rows); options.onResize?.(next.cols, next.rows); sync();
  }

  const onKeyDown = (event: KeyboardEvent): void => {
    if (event.isComposing) return;
    const data = encodeKey(event, terminal.modes);
    if (data === null) return;
    event.preventDefault(); event.stopPropagation(); send(data);
  };
  const onBeforeInput = (event: InputEvent): void => {
    if (event.isComposing || event.inputType === 'insertCompositionText') return;
    event.preventDefault(); event.stopPropagation();
    if (event.inputType === 'insertText' && event.data) send(event.data);
    else if (event.inputType === 'insertLineBreak' || event.inputType === 'insertParagraph') send('\r');
  };
  const onCompositionEnd = (event: CompositionEvent): void => { if (event.data) send(event.data); };
  const onPaste = (event: ClipboardEvent): void => {
    event.preventDefault(); event.stopPropagation();
    const text = event.clipboardData?.getData('text/plain');
    if (text) send(encodePaste(text, terminal.modes.bracketedPaste));
  };
  // Capture phase: these run before the editor's own handlers on the hidden input element.
  host.addEventListener('keydown', onKeyDown, true);
  host.addEventListener('beforeinput', onBeforeInput as EventListener, true);
  host.addEventListener('compositionend', onCompositionEnd as EventListener, true);
  host.addEventListener('paste', onPaste as EventListener, true);

  const stopUpdate = editor.onUpdate(update => {
    if (applying || !update.selectionSet) return;
    // The user moved the selection: a range is kept for copying, a click hands the cursor back.
    userRange = !update.state.selection.main.empty;
    // Not from inside the editor's own update: placing the cursor dispatches.
    if (!userRange && follow) void Promise.resolve().then(requestSync);
  });
  const stopScroll = editor.onScroll(top => {
    if (applying) return;
    const last = editor.state.doc.lines - 1, bottom = editor.lineTop(last) + editor.lineHeight(last);
    follow = top + host.getBoundingClientRect().height >= bottom - font.lineHeight / 2;
    editor.setCursorStyle({ visible: terminal.modes.cursorVisible && follow && !userRange });
  });
  const Observer = (win as unknown as { ResizeObserver?: typeof ResizeObserver }).ResizeObserver;
  const observer = Observer ? new Observer(() => fit()) : null;
  observer?.observe(host);
  // A web font that loads later changes the cell width.
  void (doc as Document & { fonts?: { ready: Promise<unknown> } }).fonts?.ready.then(() => { if (!disposed) { cellWidth = measureCell(doc, `${font.size}px ${font.family}`); fit(); } });

  sync();
  const ready = session.attach(size.cols, size.rows, options.sessionId).then(() => { sync(); });

  const remove = (): void => {
    disposed = true; observer?.disconnect(); stopUpdate(); stopScroll();
    host.removeEventListener('keydown', onKeyDown, true); host.removeEventListener('beforeinput', onBeforeInput as EventListener, true);
    host.removeEventListener('compositionend', onCompositionEnd as EventListener, true); host.removeEventListener('paste', onPaste as EventListener, true);
    editor.destroy();
  };
  return {
    terminal, editor, session, ready,
    get cols() { return size.cols; }, get rows() { return size.rows; },
    focus: () => editor.focus(), input: text => send(text), paste: text => send(encodePaste(text, terminal.modes.bracketedPaste)),
    fit, flush: () => { syncQueued = false; sync(); },
    detach() { if (disposed || detached) return; detached = true; session.detach(); },
    destroy() { if (disposed) return; if (!detached) session.kill(); remove(); },
  };
}

/** Text position (line and column) of a document offset; exported for hosts that map clicks to cells. */
export function cellAt(handle: TerminalHandle, pos: number): { row: number; col: number } | null {
  const screen = handle.terminal.screen, state = handle.editor.state;
  const line = state.doc.lineAt(pos), active = line.number - 1 - (screen.alt ? 0 : screen.scrollbackLength);
  if (active < 0 || active >= screen.rows) return null;
  return { row: active, col: colOfOffset(screen.lines[active]!, pos - line.from) };
}

/**
 * The document changes for one frame's edit: `trimmed` lines leave the front, and old lines
 * `[from, to)` are replaced by `count` lines whose joined text is `text`.
 */
export function lineChanges(state: EditorState, oldLines: number, trimmed: number, from: number, to: number, count: number, text: string):
  Array<{ from: number; to: number; insert: string }> {
  const docLength = state.doc.length, start = (line: number): number => line < oldLines ? state.doc.line(line + 1).from : docLength;
  // Every old line is removed or replaced: one change over the whole document.
  if (from <= trimmed && to >= oldLines) return [{ from: 0, to: docLength, insert: text }];
  const changes: Array<{ from: number; to: number; insert: string }> = [];
  let cut = trimmed > 0 ? { from: 0, to: start(trimmed), insert: '' } : null;
  let middle: { from: number; to: number; insert: string } | null = null;
  if (count > 0 && from < to) middle = { from: start(from), to: state.doc.line(to).to, insert: text };
  else if (count > 0) middle = from < oldLines ? { from: start(from), to: start(from), insert: text + '\n' } : { from: docLength, to: docLength, insert: '\n' + text };
  else if (from < to) middle = to < oldLines ? { from: start(from), to: start(to), insert: '' } : { from: state.doc.line(from).to, to: docLength, insert: '' };
  // Adjacent changes at the front become one.
  if (cut && middle && middle.from <= cut.to) { middle = { from: 0, to: Math.max(cut.to, middle.to), insert: middle.insert }; cut = null; }
  if (cut) changes.push(cut);
  if (middle) changes.push(middle);
  return changes;
}

function measureCell(doc: Document, font: string): number {
  try {
    const context = doc.createElement('canvas').getContext('2d');
    if (context) { context.font = font; const width = context.measureText('MMMMMMMMMM').width / 10; if (width > 0) return width; }
  } catch { /* no canvas (tests) */ }
  return 8;
}
