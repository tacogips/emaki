// @vitest-environment node
import { describe, expect, it, vi } from 'vitest';
import { MemoryBackend } from '../../src/term/backend';
import { WIDE_RANGES, ZERO_WIDTH_RANGES } from '../../src/term/generated/width-table';
import { encodeKey, encodePaste } from '../../src/term/keys';
import { applyEdit, colOfOffset, diff, offsetOfCol, rowText } from '../../src/term/render';
import { TerminalSession, utf8Missing } from '../../src/term/session';
import { encodeSnapshot, loadSnapshot } from '../../src/term/snapshot';
import { Terminal } from '../../src/term/terminal';
import { charWidth, inRanges } from '../../src/term/width';
import { WebSocketBackend } from '../../src/term/ws-backend';
import { dumpTerminal, rng, token } from './support';

// Several tests here fuzz thousands of cases; a loaded machine must not turn that into a timeout.
vi.setConfig({ testTimeout: 30000 });

const text = (t: Terminal, y: number): string => rowText(t.screen.lines[y]!, t.screen.cols).trimEnd();
const key = (k: string, mods: Partial<{ ctrlKey: boolean; altKey: boolean; shiftKey: boolean; metaKey: boolean }> = {}) =>
  ({ key: k, ctrlKey: false, altKey: false, shiftKey: false, metaKey: false, ...mods });

describe('Terminal', () => {
  it('prints, wraps and scrolls into the scrollback', () => {
    const t = new Terminal({ cols: 5, rows: 2, scrollback: 10 });
    t.write('abcdefg\r\nxyz\r\n!');
    expect(t.screen.scrollbackLength).toBe(2);
    expect(rowText(t.screen.scrollbackRow(0), 5)).toBe('abcde');
    expect(t.screen.scrollbackRow(0).wrapped).toBe(true);
    expect([text(t, 0), text(t, 1)]).toEqual(['xyz', '!']);
  });
  it('keeps double-width characters whole', () => {
    const t = new Terminal({ cols: 4, rows: 2 });
    t.write('a漢字');
    // The second wide character does not fit in the last column and moves to the next row.
    expect([text(t, 0), text(t, 1)]).toEqual(['a漢', '字']);
    t.write('\x1b[1;3HX');
    // Overwriting the second half blanks the first half too.
    expect(text(t, 0)).toBe('a X');
    expect(t.screen.lines[0]!.cp[1]).toBe(0);
  });
  it('decodes UTF-8 across chunk boundaries', () => {
    const t = new Terminal({ cols: 10, rows: 1 }), bytes = new TextEncoder().encode('é漢😀');
    for (const byte of bytes) t.write(Uint8Array.of(byte));
    expect(text(t, 0)).toBe('é漢😀');
  });
  it('switches to the alternate buffer and back', () => {
    const t = new Terminal({ cols: 8, rows: 2 });
    t.write('main\x1b[?1049h\x1b[Halt');
    expect(text(t, 0)).toBe('alt');
    t.write('\x1b[?1049l');
    expect(text(t, 0)).toBe('main'); expect(t.screen.x).toBe(4);
  });
  it('reports title, bell and host modes without touching the grid', () => {
    const titles: string[] = []; let bells = 0;
    const t = new Terminal({ cols: 8, rows: 2, onTitle: title => titles.push(title), onBell: () => bells++ });
    const before = dumpTerminal(t);
    t.write('\x1b]0;hello\x07\x07\x1b[?25l\x1b[?2004h\x1b[?1h\x1b[5 q');
    expect(titles).toEqual(['hello']); expect(bells).toBe(1);
    expect(t.modes).toMatchObject({ cursorVisible: false, bracketedPaste: true, applicationCursor: true, cursorStyle: 5 });
    expect(dumpTerminal(t)).toBe(before);
  });
});

describe('charWidth', () => {
  it('agrees with the generated tables for every code point', () => {
    // The expected width of every code point, painted range by range.
    const want = new Uint8Array(0x110000).fill(1);
    for (let i = 0; i < WIDE_RANGES.length; i += 2) want.fill(2, WIDE_RANGES[i]!, WIDE_RANGES[i + 1]! + 1);
    for (let i = 0; i < ZERO_WIDTH_RANGES.length; i += 2) want.fill(0, ZERO_WIDTH_RANGES[i]!, ZERO_WIDTH_RANGES[i + 1]! + 1);
    want.fill(1, 0, 0x300);
    for (let c = 0; c <= 0x10ffff; c++) if (charWidth(c) !== want[c]) throw new Error(`width of U+${c.toString(16)}`);
    expect(inRanges(WIDE_RANGES, 0x6f22)).toBe(true);
  }, 30000);
});

describe('snapshot', () => {
  it('restores the state exactly, for random terminals', () => {
    const r = rng(11);
    for (let i = 0; i < 300; i++) {
      const a = new Terminal({ cols: r.int(20) + 1, rows: r.int(8) + 1, scrollback: r.int(8) });
      let input = '';
      for (let j = r.int(60) + 1; j > 0; j--) input += token(r);
      a.write(input.replace(/\p{M}/gu, ''));
      // A snapshot is taken between sequences (the session checks `idle`); CAN ends one in progress.
      if (!a.idle) a.write('\x18');
      const b = new Terminal({ cols: 3, rows: 3, scrollback: 0 });
      expect(loadSnapshot(b, encodeSnapshot(a))).toBe(true);
      expect(dumpTerminal(b)).toBe(dumpTerminal(a));
      expect(b.modes).toEqual({ ...a.modes, synchronized: false }); expect(b.title).toBe(a.title);
      // Both continue identically.
      a.write('\r\nnext'); b.write('\r\nnext');
      expect(dumpTerminal(b)).toBe(dumpTerminal(a));
    }
  });
  it('rejects damaged snapshots and leaves the terminal alone', () => {
    const a = new Terminal({ cols: 6, rows: 3, scrollback: 4 }); a.write('one\r\ntwo\r\nthree\r\nfour');
    const good = encodeSnapshot(a), b = new Terminal({ cols: 4, rows: 2 }); b.write('keep');
    const before = dumpTerminal(b), r = rng(5);
    expect(loadSnapshot(b, good.subarray(0, good.length - 3))).toBe(false);
    expect(loadSnapshot(b, new Uint8Array(0))).toBe(false);
    for (let i = 0; i < 2000; i++) {
      const bad = good.slice(); bad[r.int(bad.length)] = r.int(256);
      const c = new Terminal({ cols: 4, rows: 2 });
      if (loadSnapshot(c, bad)) {
        // Whatever loads satisfies the invariant the model proves for `check`.
        const s = c.screen;
        expect(s.lines.length).toBe(s.rows); expect(s.lines.every(row => row.cols === s.cols)).toBe(true);
        expect(s.x < s.cols && s.y < s.rows && s.top <= s.bottom && s.bottom < s.rows).toBe(true);
        c.write('\x1b[2J\x1b[Hstill works\r\n'.repeat(3));
      }
    }
    expect(dumpTerminal(b)).toBe(before);
  });
});

describe('render feed', () => {
  it('turns the old frame into the new one with the computed edit', () => {
    const r = rng(2), same = (a: number, b: number): boolean => a === b;
    for (let i = 0; i < 5000; i++) {
      const old = Array.from({ length: r.int(8) }, () => r.int(4)), next = Array.from({ length: r.int(8) }, () => r.int(4));
      const trimmed = r.int(old.length + 1), edit = diff(old, next, trimmed, same);
      expect(applyEdit(old, edit)).toEqual(next);
      // Head and tail are maximal: the lines just inside them differ.
      const o = old.slice(trimmed);
      if (edit.head < o.length && edit.head < next.length) expect(o[edit.head]).not.toBe(next[edit.head]);
    }
  });
  it('maps columns to text offsets and back', () => {
    const t = new Terminal({ cols: 8, rows: 1 }); t.write('a漢😀b');
    const row = t.screen.lines[0]!;
    expect([0, 1, 3, 5, 6].map(col => offsetOfCol(row, col))).toEqual([0, 1, 2, 4, 5]);
    expect([0, 1, 2, 3, 4].map(offset => colOfOffset(row, offset))).toEqual([0, 1, 3, 3, 5]);
  });
});

describe('keys', () => {
  it('encodes special keys, modifiers and control characters', () => {
    const modes = { applicationCursor: false };
    expect(encodeKey(key('ArrowLeft'), modes)).toBe('\x1b[D');
    expect(encodeKey(key('ArrowLeft'), { applicationCursor: true })).toBe('\x1bOD');
    expect(encodeKey(key('ArrowRight', { ctrlKey: true }), modes)).toBe('\x1b[1;5C');
    expect(encodeKey(key('Delete'), modes)).toBe('\x1b[3~');
    expect(encodeKey(key('F5', { shiftKey: true }), modes)).toBe('\x1b[15;2~');
    expect(encodeKey(key('F1'), modes)).toBe('\x1bOP');
    expect(encodeKey(key('Tab', { shiftKey: true }), modes)).toBe('\x1b[Z');
    expect(encodeKey(key('Backspace'), modes)).toBe('\x7f');
    expect(encodeKey(key('c', { ctrlKey: true }), modes)).toBe('\x03');
    expect(encodeKey(key('[', { ctrlKey: true }), modes)).toBe('\x1b');
    expect(encodeKey(key('b', { altKey: true }), modes)).toBe('\x1bb');
    expect(encodeKey(key('a'), modes)).toBeNull();
    expect(encodeKey(key('c', { metaKey: true }), modes)).toBeNull();
    expect(encodeKey(key('Shift', { shiftKey: true }), modes)).toBeNull();
  });
  it('brackets pastes and strips an embedded end marker', () => {
    expect(encodePaste('a\r\nb\nc', false)).toBe('a\rb\rc');
    expect(encodePaste('x\x1b[201~y', true)).toBe('\x1b[200~xy\x1b[201~');
  });
});

describe('TerminalSession', () => {
  it('parses a large read in time-boxed pieces and acknowledges what it parsed', async () => {
    const terminal = new Terminal({ cols: 20, rows: 4 }), backend = new MemoryBackend();
    let clock = 0; const deferred: Array<() => void> = []; let changes = 0;
    const session = new TerminalSession({ terminal, backend, onChange: () => changes++, sliceMs: 5, pieceBytes: 2, now: () => clock, defer: run => deferred.push(run) });
    await session.attach(20, 4);
    // Each piece "takes" 3ms: two fit in a slice, the rest wait for the next turn of the event loop.
    const original = terminal.write.bind(terminal);
    terminal.write = data => { clock += 3; original(data); };
    backend.emit('abcdefghij');
    expect(backend.acked).toBe(4); expect(deferred).toHaveLength(1);
    // Output that arrives while pieces are pending queues behind them.
    backend.emit('kl');
    expect(backend.acked).toBe(4);
    while (deferred.length > 0) deferred.shift()!();
    expect(backend.acked).toBe(12); expect(session.offset).toBe(12);
    expect(rowText(terminal.screen.lines[0]!, 20).trimEnd()).toBe('abcdefghijkl');
    expect(changes).toBe(3);
  });
  it('checkpoints only between sequences and characters', async () => {
    const terminal = new Terminal({ cols: 20, rows: 4 }), backend = new MemoryBackend();
    const session = new TerminalSession({ terminal, backend, onChange: () => {} });
    await session.attach(20, 4);
    backend.emit('ok\x1b[3');
    expect(session.checkpoint()).toBe(false);
    backend.emit('1m');
    expect(session.checkpoint()).toBe(true);
    backend.emit(Uint8Array.of(0xe6, 0xbc));
    expect(session.checkpoint()).toBe(false);
    backend.emit(Uint8Array.of(0xa2));
    expect(session.checkpoint()).toBe(true);
    expect(backend.lastCheckpoint!.offset).toBe(10);
  });
  it('applies output that arrives during the attach after the snapshot', async () => {
    const source = new Terminal({ cols: 20, rows: 4 }); source.write('saved ');
    const terminal = new Terminal({ cols: 20, rows: 4 }), backend = new MemoryBackend();
    backend.resume = { sessionId: 's', snapshot: encodeSnapshot(source) };
    const session = new TerminalSession({ terminal, backend, onChange: () => {} });
    const attached = session.attach(20, 4, 's');
    // The backend replays in the same turn as its hello, before the attach promise has settled.
    backend.emit('replayed');
    await attached;
    expect(rowText(terminal.screen.lines[0]!, 20).trimEnd()).toBe('saved replayed');
    expect(session.offset).toBe(8); expect(backend.acked).toBe(8);
  });
  it('tracks incomplete UTF-8 at chunk ends', () => {
    expect(utf8Missing(Uint8Array.of(0x61), 0)).toBe(0);
    expect(utf8Missing(Uint8Array.of(0xf0), 0)).toBe(3);
    expect(utf8Missing(Uint8Array.of(0x9f), 3)).toBe(2);
    expect(utf8Missing(Uint8Array.of(0x98, 0x80), 2)).toBe(0);
    expect(utf8Missing(Uint8Array.of(0x61, 0xe6, 0xbc), 0)).toBe(1);
  });
});

describe('WebSocketBackend', () => {
  class FakeSocket {
    binaryType = ''; readyState = 1; sent: Uint8Array[] = [];
    onmessage: ((event: { data: unknown }) => void) | null = null; onerror: (() => void) | null = null; onclose: (() => void) | null = null;
    constructor(readonly url: string) {}
    send(data: Uint8Array): void { this.sent.push(data); }
    close(): void { this.readyState = 3; this.onclose?.(); }
    deliver(type: number, body: Uint8Array | string): void {
      const bytes = typeof body === 'string' ? new TextEncoder().encode(body) : body, frame = new Uint8Array(bytes.length + 1);
      frame[0] = type; frame.set(bytes, 1); this.onmessage?.({ data: frame.buffer });
    }
  }
  it('attaches with a snapshot, frames messages and reports exit', async () => {
    let socket!: FakeSocket;
    const backend = new WebSocketBackend({ url: 'ws://127.0.0.1:1/term?token=t', createSocket: url => (socket = new FakeSocket(url)) as unknown as WebSocket });
    const attached = backend.attach({ cols: 80, rows: 24, sessionId: 'abc' });
    expect(socket.url).toBe('ws://127.0.0.1:1/term?token=t&cols=80&rows=24&session=abc');
    socket.deliver(1, JSON.stringify({ sessionId: 'abc', resumed: true, snapshot: true }));
    socket.deliver(2, Uint8Array.of(9, 8, 7));
    expect(await attached).toEqual({ sessionId: 'abc', resumed: true, snapshot: Uint8Array.of(9, 8, 7) });
    const data: number[][] = []; const exits: Array<number | null> = [];
    backend.onData(chunk => data.push([...chunk])); backend.onExit(code => exits.push(code));
    socket.deliver(0, 'hi'); socket.deliver(3, Uint8Array.of(0, 0, 0, 2));
    expect(data).toEqual([[104, 105]]); expect(exits).toEqual([2]);
    backend.write(Uint8Array.of(1)); backend.resize(100, 30); backend.ack(70000); backend.checkpoint(Uint8Array.of(5), 0x100000002);
    expect(socket.sent.map(frame => [...frame])).toEqual([[0, 1], [1, 0, 100, 0, 30], [2, 0, 1, 0x11, 0x70], [3, 0, 0, 0, 1, 0, 0, 0, 2, 5]]);
    backend.kill();
    expect([...socket.sent.at(-1)!]).toEqual([4]); expect(socket.readyState).toBe(3);
  });
  it('fails the attach when the connection closes first', async () => {
    let socket!: FakeSocket;
    const backend = new WebSocketBackend({ url: 'ws://127.0.0.1:1/term', createSocket: url => (socket = new FakeSocket(url)) as unknown as WebSocket });
    const attached = backend.attach({ cols: 80, rows: 24 });
    socket.close();
    await expect(attached).rejects.toThrow('closed');
  });
});
