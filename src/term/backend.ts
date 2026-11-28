/**
 * Where the bytes go: a pseudo-terminal behind some transport. The terminal core never talks to a
 * native runtime directly; the host (a desktop shell, a web socket server, a test) supplies an adapter.
 */
export interface AttachRequest {
  /** Reattach to this session when the backend still has it; otherwise a new session starts. */
  sessionId?: string;
  cols: number; rows: number;
}
export interface AttachInfo {
  sessionId: string;
  /** True when an existing session was found. Output produced since `snapshot` follows through `onData`. */
  resumed: boolean;
  /** The last checkpoint the backend holds for a resumed session, if any. */
  snapshot: Uint8Array | null;
}
export interface TerminalBackend {
  attach(request: AttachRequest): Promise<AttachInfo>;
  /** Input for the application (keys, paste, replies). */
  write(data: Uint8Array): void;
  resize(cols: number, rows: number): void;
  /** Flow control: `bytes` more output bytes have been processed. A backend stops reading when too many are outstanding. */
  ack(bytes: number): void;
  /**
   * Persistent backends keep sessions alive without a window. `snapshot` describes the terminal after the
   * first `offset` output bytes received since `attach`; the backend may forget those bytes and must replay
   * the rest after the snapshot on the next attach.
   */
  checkpoint?(snapshot: Uint8Array, offset: number): void;
  onData(listener: (data: Uint8Array) => void): () => void;
  onExit(listener: (code: number | null) => void): () => void;
  /** Disconnect. A persistent backend keeps the session running. */
  detach(): void;
  /** End the session. */
  kill(): void;
}

/** In-memory backend: `emit` plays the application, `written` records what the terminal sent. For tests and demos. */
export class MemoryBackend implements TerminalBackend {
  readonly written: Uint8Array[] = [];
  readonly sizes: Array<{ cols: number; rows: number }> = [];
  acked = 0;
  lastCheckpoint: { snapshot: Uint8Array; offset: number } | null = null;
  /** What the next `attach` reports for a resumed session. */
  resume: { sessionId: string; snapshot: Uint8Array | null } | null = null;
  attached = false; killed = false;
  private readonly data = new Set<(data: Uint8Array) => void>();
  private readonly exit = new Set<(code: number | null) => void>();
  /** Called for every write; an echo or a fake shell can answer with `emit`. */
  onWrite: ((data: Uint8Array) => void) | null = null;

  attach(request: AttachRequest): Promise<AttachInfo> {
    this.attached = true; this.sizes.push({ cols: request.cols, rows: request.rows });
    const resume = this.resume && (!request.sessionId || request.sessionId === this.resume.sessionId) ? this.resume : null;
    return Promise.resolve(resume ? { sessionId: resume.sessionId, resumed: true, snapshot: resume.snapshot }
      : { sessionId: request.sessionId ?? 'memory', resumed: false, snapshot: null });
  }
  write(data: Uint8Array): void { this.written.push(data); this.onWrite?.(data); }
  resize(cols: number, rows: number): void { this.sizes.push({ cols, rows }); }
  ack(bytes: number): void { this.acked += bytes; }
  checkpoint(snapshot: Uint8Array, offset: number): void { this.lastCheckpoint = { snapshot, offset }; }
  onData(listener: (data: Uint8Array) => void): () => void { this.data.add(listener); return () => { this.data.delete(listener); }; }
  onExit(listener: (code: number | null) => void): () => void { this.exit.add(listener); return () => { this.exit.delete(listener); }; }
  detach(): void { this.attached = false; }
  kill(): void { this.killed = true; this.attached = false; }
  /** Deliver output from the application. */
  emit(data: Uint8Array | string): void {
    const bytes = typeof data === 'string' ? new TextEncoder().encode(data) : data;
    for (const listener of [...this.data]) listener(bytes);
  }
  end(code: number | null): void { for (const listener of [...this.exit]) listener(code); }
  /** Everything written so far, as text. */
  get text(): string { const decoder = new TextDecoder(); return this.written.map(chunk => decoder.decode(chunk)).join(''); }
}
