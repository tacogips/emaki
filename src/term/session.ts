import type { AttachInfo, TerminalBackend } from './backend';
import { encodeSnapshot, loadSnapshot } from './snapshot';
import type { Terminal } from './terminal';

/**
 * Connects a terminal to a backend: output is parsed in time-boxed slices and acknowledged (flow
 * control), replies go back, and persistent backends receive checkpoints to resume from.
 */
export interface SessionOptions {
  terminal: Terminal;
  backend: TerminalBackend;
  /** The screen changed; schedule a frame. */
  onChange(): void;
  onExit?(code: number | null): void;
  /** Longest uninterrupted parse, in milliseconds, before yielding to the event loop. Default 8. */
  sliceMs?: number;
  /** Largest piece of output parsed without checking the clock. Default 16384. */
  pieceBytes?: number;
  /** Output bytes between checkpoints. Default 262144. */
  checkpointBytes?: number;
  now?: () => number;
  defer?: (run: () => void) => void;
}

export class TerminalSession {
  sessionId: string | null = null;
  /** Output bytes parsed since `attach`. */
  offset = 0;
  private readonly queue: Uint8Array[] = [];
  private pumping = false;
  private attaching = false;
  private sinceCheckpoint = 0;
  /** Continuation bytes still missing from a UTF-8 sequence at the end of the parsed output. */
  private utf8Missing = 0;
  private readonly encoder = new TextEncoder();
  private readonly stop: Array<() => void> = [];
  private readonly now: () => number;
  private readonly defer: (run: () => void) => void;
  private closed = false;

  constructor(private readonly options: SessionOptions) {
    this.now = options.now ?? (() => performance.now());
    this.defer = options.defer ?? (run => { setTimeout(run, 0); });
    this.stop.push(options.backend.onData(data => this.receive(data)), options.backend.onExit(code => options.onExit?.(code)));
  }

  /** Start or resume. A resumed session first loads the backend's checkpoint, then receives the output since. */
  async attach(cols: number, rows: number, sessionId?: string): Promise<AttachInfo> {
    // Output can arrive before the attach settles (several frames in one read); it waits for the snapshot.
    this.attaching = true; this.offset = 0; this.sinceCheckpoint = 0; this.utf8Missing = 0;
    let info: AttachInfo;
    try { info = await this.options.backend.attach({ cols, rows, ...(sessionId ? { sessionId } : {}) }); }
    catch (error) { this.attaching = false; throw error; }
    this.sessionId = info.sessionId;
    if (info.snapshot && loadSnapshot(this.options.terminal, info.snapshot)) {
      const screen = this.options.terminal.screen;
      if (screen.cols !== cols || screen.rows !== rows) this.options.terminal.resize(cols, rows);
      this.options.onChange();
    }
    this.attaching = false;
    if (this.queue.length > 0 && !this.pumping && !this.closed) this.pump();
    return info;
  }

  /** Send input to the application. */
  input(data: string | Uint8Array): void {
    if (this.closed) return;
    this.options.backend.write(typeof data === 'string' ? this.encoder.encode(data) : data);
  }
  resize(cols: number, rows: number): void {
    this.options.terminal.resize(cols, rows); this.options.backend.resize(cols, rows); this.options.onChange();
  }

  private receive(data: Uint8Array): void {
    if (this.closed || data.length === 0) return;
    this.queue.push(data);
    if (!this.pumping && !this.attaching) this.pump();
  }
  private pump(): void {
    this.pumping = true;
    const deadline = this.now() + (this.options.sliceMs ?? 8), terminal = this.options.terminal, backend = this.options.backend;
    const piece = this.options.pieceBytes ?? 16384;
    let processed = 0;
    while (this.queue.length > 0) {
      let chunk = this.queue.shift()!;
      // A large read is parsed in pieces so that one frame is never held up by all of it.
      if (chunk.length > piece) { this.queue.unshift(chunk.subarray(piece)); chunk = chunk.subarray(0, piece); }
      terminal.write(chunk);
      this.utf8Missing = utf8Missing(chunk, this.utf8Missing);
      processed += chunk.length;
      if (this.queue.length > 0 && this.now() >= deadline) break;
    }
    this.offset += processed; this.sinceCheckpoint += processed;
    // Acknowledge only what has been parsed, so a flood throttles at the source instead of queueing here.
    backend.ack(processed);
    this.options.onChange();
    if (this.queue.length > 0) { this.defer(() => { if (!this.closed) this.pump(); }); return; }
    this.pumping = false;
    if (this.sinceCheckpoint >= (this.options.checkpointBytes ?? 262144)) this.checkpoint();
  }

  /**
   * Hand the backend a snapshot to resume from. Only possible between sequences and between characters:
   * the snapshot holds the screen, not a half-parsed escape sequence or half a UTF-8 character.
   */
  checkpoint(): boolean {
    const backend = this.options.backend;
    if (!backend.checkpoint || this.closed || this.queue.length > 0 || !this.options.terminal.idle || this.utf8Missing > 0) return false;
    backend.checkpoint(encodeSnapshot(this.options.terminal), this.offset);
    this.sinceCheckpoint = 0;
    return true;
  }

  /** Leave the session running (when the backend can) and disconnect. */
  detach(): void {
    if (this.closed) return;
    this.checkpoint(); this.close(); this.options.backend.detach();
  }
  kill(): void {
    if (this.closed) return;
    this.close(); this.options.backend.kill();
  }
  private close(): void { this.closed = true; for (const stop of this.stop.splice(0)) stop(); this.queue.length = 0; }
}

/** Continuation bytes missing at the end of `chunk`, given how many were missing before it. */
export function utf8Missing(chunk: Uint8Array, before: number): number {
  const length = chunk.length;
  for (let back = 1; back <= Math.min(4, length); back++) {
    const byte = chunk[length - back]!;
    if (byte < 0x80) return 0;
    if (byte >= 0xc0) {
      const need = byte >= 0xf0 ? 4 : byte >= 0xe0 ? 3 : 2;
      return Math.max(0, need - back);
    }
  }
  // Only continuation bytes in view: they complete (part of) the sequence that was open.
  return length >= 4 ? 0 : Math.max(0, before - length);
}
