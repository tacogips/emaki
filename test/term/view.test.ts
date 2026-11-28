import { afterEach, describe, expect, it, vi } from 'vitest';
import { MemoryBackend } from '../../src/term/backend';
import { keptCols, rowText } from '../../src/term/render';
import { createTerminal, lineChanges, type TerminalHandle } from '../../src/term/view';
import { EditorState } from '@codemirror/state';
import { recordingGL, rasterizer } from '../support/recording-gl';
import { rng, token } from './support';

vi.setConfig({ testTimeout: 30000 });

function setup(width = 400, height = 90, scrollback = 5) {
  let next = 0; const callbacks = new Map<number, FrameRequestCallback>();
  const frameHost = { devicePixelRatio: 1, innerHeight: 800, requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; },
    cancelAnimationFrame(id: number) { callbacks.delete(id); },
    step() { const pending = [...callbacks]; callbacks.clear(); for (const [, cb] of pending) cb(10); } };
  const host = document.createElement('div'); document.body.append(host);
  const size = { width, height };
  host.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: size.width, bottom: size.height, width: size.width, height: size.height, toJSON() {} });
  const backend = new MemoryBackend();
  const term = createTerminal(host, { backend, scrollback, editor: { gl: recordingGL().gl, frameHost, createCanvas: rasterizer().createCanvas } });
  return { host, backend, term, frameHost, size };
}
/** The text the document must hold: scrollback then the active rows (the alternate buffer has no scrollback). */
function expected(term: TerminalHandle): string {
  const s = term.terminal.screen, lines: string[] = [];
  if (!s.alt) for (let i = 0; i < s.scrollbackLength; i++) { const row = s.scrollbackRow(i); lines.push(rowText(row, keptCols(row, 0))); }
  s.lines.forEach((row, y) => lines.push(rowText(row, keptCols(row, y === s.y ? s.x + 1 : 0))));
  return lines.join('\n');
}
afterEach(() => { document.body.replaceChildren(); });

describe('createTerminal', () => {
  it('sizes the grid from the host and attaches to the backend', async () => {
    const { term, backend } = setup(400, 90);
    await term.ready;
    expect([term.cols, term.rows]).toEqual([50, 5]);
    expect(backend.sizes[0]).toEqual({ cols: 50, rows: 5 });
    expect(term.editor.state.doc.lines).toBe(5);
    term.destroy(); expect(backend.killed).toBe(true);
  });

  it('writes output into the document and puts the cursor after it', async () => {
    const { term, backend } = setup();
    await term.ready;
    backend.emit('hello\r\n\x1b[31mred\x1b[0m 漢字');
    term.flush();
    expect(term.editor.state.doc.toString()).toBe(expected(term));
    expect(term.editor.state.doc.line(2).text).toBe('red 漢字 ');
    const cursor = term.editor.state.selection.main.head, line = term.editor.state.doc.line(2);
    expect(cursor - line.from).toBe(6);
    term.destroy();
  });

  it('keeps the document equal to the screen for random output, resizes and scrollback turnover', async () => {
    const { term, backend, host, size } = setup(96, 72, 4);
    await term.ready;
    const r = rng(7);
    for (let step = 0; step < 400; step++) {
      if (r.chance(0.05)) { size.width = 16 + r.int(120); size.height = 18 + r.int(110); term.fit(); }
      let text = '';
      for (let j = r.int(12) + 1; j > 0; j--) text += token(r);
      backend.emit(text);
      if (r.chance(0.7)) { term.flush(); expect(term.editor.state.doc.toString()).toBe(expected(term)); }
    }
    term.flush(); expect(term.editor.state.doc.toString()).toBe(expected(term));
    expect(host.querySelector('canvas')).toBeTruthy();
    term.destroy();
  });

  it('changes only the rows that changed', async () => {
    const { term, backend } = setup(400, 90, 100);
    await term.ready;
    for (let i = 0; i < 30; i++) backend.emit(`line ${i}\r\n`);
    term.flush();
    const changed: Array<[number, number]> = [];
    const stop = term.editor.onUpdate(update => { if (update.docChanged) update.changes.iterChangedRanges((fromA, toA) => changed.push([fromA, toA])); });
    const before = term.editor.state.doc.length;
    backend.emit('x'); term.flush();
    // One character on the cursor row: the change lies in the last line only.
    expect(changed).toHaveLength(1);
    expect(changed[0]![0]).toBeGreaterThanOrEqual(term.editor.state.doc.line(term.editor.state.doc.lines).from);
    expect(term.editor.state.doc.length).toBe(before + 1);
    changed.length = 0;
    term.flush(); expect(changed).toHaveLength(0);
    stop(); term.destroy();
  });

  it('coalesces a burst of output into one document update per frame', async () => {
    const { term, backend, frameHost } = setup();
    await term.ready;
    frameHost.step();
    let updates = 0;
    const stop = term.editor.onUpdate(update => { if (update.docChanged) updates++; });
    for (let i = 0; i < 50; i++) backend.emit(`burst ${i}\r\n`);
    // The first chunk is applied at once (a keystroke's echo is not delayed); the rest wait for the frame.
    expect(updates).toBe(1);
    frameHost.step();
    expect(updates).toBe(2);
    expect(term.editor.state.doc.toString()).toBe(expected(term));
    stop(); term.destroy();
  });

  it('withholds frames during a synchronized update', async () => {
    const { term, backend, frameHost } = setup();
    await term.ready; frameHost.step();
    backend.emit('\x1b[?2026hpartial');
    frameHost.step();
    expect(term.editor.state.doc.toString()).not.toContain('partial');
    backend.emit(' done\x1b[?2026l');
    frameHost.step(); frameHost.step();
    expect(term.editor.state.doc.toString()).toContain('partial done');
    term.destroy();
  });

  it('sends keys, text and bracketed paste to the backend', async () => {
    const { term, backend, host } = setup();
    await term.ready;
    const textarea = host.querySelector('textarea')!;
    textarea.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key: 'ArrowUp' }));
    textarea.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key: 'c', ctrlKey: true }));
    textarea.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertText', data: 'ls' }));
    textarea.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key: 'Enter' }));
    expect(backend.text).toBe('\x1b[A\x03ls\r');
    backend.emit('\x1b[?1h\x1b[?2004h'); term.flush();
    textarea.dispatchEvent(new KeyboardEvent('keydown', { bubbles: true, cancelable: true, key: 'ArrowUp' }));
    term.paste('a\nb');
    expect(backend.text.endsWith('\x1bOA\x1b[200~a\rb\x1b[201~')).toBe(true);
    // The read-only document is never edited by typing.
    expect(term.editor.state.doc.toString()).toBe(expected(term));
    term.destroy();
  });

  it('answers status reports through the backend', async () => {
    const { term, backend } = setup();
    await term.ready;
    backend.emit('ab\x1b[6n'); term.flush();
    expect(backend.text).toBe('\x1b[1;3R');
    term.destroy();
  });

  it('resumes from a checkpoint and replays the output since', async () => {
    const first = setup(400, 90, 50);
    await first.term.ready;
    first.backend.emit('one\r\ntwo \x1b[1mbold');
    first.term.detach();
    const checkpoint = first.backend.lastCheckpoint!;
    expect(checkpoint.offset).toBe(first.term.session.offset);
    const text = first.term.editor.state.doc.toString();
    first.term.destroy();

    const second = setup(400, 90, 50);
    second.backend.resume = { sessionId: 's1', snapshot: checkpoint.snapshot };
    second.term.destroy();
    const host = document.createElement('div'); document.body.append(host);
    host.getBoundingClientRect = () => ({ x: 0, y: 0, left: 0, top: 0, right: 400, bottom: 90, width: 400, height: 90, toJSON() {} });
    const resumed = createTerminal(host, { backend: second.backend, sessionId: 's1', scrollback: 50,
      editor: { gl: recordingGL().gl, frameHost: second.frameHost, createCanvas: rasterizer().createCanvas } });
    await resumed.ready;
    expect(resumed.editor.state.doc.toString()).toBe(text);
    second.backend.emit(' more'); resumed.flush();
    expect(resumed.editor.state.doc.toString()).toContain('two bold more');
    expect(resumed.terminal.screen.lines[1]!.flags[5]).toBe(1);
    resumed.destroy();
  });
});

describe('lineChanges', () => {
  it('produces the new text for every way of trimming and replacing lines', () => {
    const r = rng(3);
    for (let i = 0; i < 3000; i++) {
      const old = Array.from({ length: r.int(6) + 1 }, () => r.pick(['', 'a', 'bb', 'ccc']));
      const trimmed = r.int(old.length + 1), from = trimmed + r.int(old.length - trimmed + 1), to = from + r.int(old.length - from + 1);
      const insert = Array.from({ length: r.int(4) }, () => r.pick(['', 'x', 'yy']));
      const next = [...old.slice(trimmed, from), ...insert, ...old.slice(to)];
      if (next.length === 0) continue;
      const state = EditorState.create({ doc: old.join('\n') });
      const changes = lineChanges(state, old.length, trimmed, from, to, insert.length, insert.join('\n'));
      expect(state.update({ changes }).state.doc.toString()).toBe(next.join('\n'));
    }
  });
});
