import type { AttachInfo, AttachRequest, TerminalBackend } from './backend';

/**
 * Backend over a WebSocket carrying binary frames. The first byte of a frame is its type.
 *
 * Client to server: `0` input bytes · `1` resize (u16 cols, u16 rows, big endian) · `2` ack (u32 bytes)
 * · `3` checkpoint (u32 high, u32 low of the offset, then the snapshot) · `4` kill.
 * Server to client: `0` output bytes · `1` hello (UTF-8 JSON `{ sessionId, resumed, snapshot }`, first frame)
 * · `2` snapshot (only when hello said so, before any output) · `3` exit (i32 code, or no payload).
 *
 * The session and the initial size travel in the URL query: `session`, `cols`, `rows`.
 */
export interface WebSocketBackendOptions {
  /** `ws://127.0.0.1:port/path?token=…`; `session`, `cols` and `rows` are appended. */
  url: string;
  /** For tests. */
  createSocket?: (url: string) => WebSocket;
}
const INPUT = 0, RESIZE = 1, ACK = 2, CHECKPOINT = 3, KILL = 4;
const OUTPUT = 0, HELLO = 1, SNAPSHOT = 2, EXIT = 3;

export class WebSocketBackend implements TerminalBackend {
  private socket: WebSocket | null = null;
  private readonly data = new Set<(data: Uint8Array) => void>();
  private readonly exit = new Set<(code: number | null) => void>();
  constructor(private readonly options: WebSocketBackendOptions) {}

  attach(request: AttachRequest): Promise<AttachInfo> {
    this.socket?.close();
    const url = new URL(this.options.url);
    url.searchParams.set('cols', String(request.cols)); url.searchParams.set('rows', String(request.rows));
    if (request.sessionId) url.searchParams.set('session', request.sessionId);
    const socket = this.options.createSocket ? this.options.createSocket(url.toString()) : new WebSocket(url.toString());
    socket.binaryType = 'arraybuffer'; this.socket = socket;
    return new Promise<AttachInfo>((resolve, reject) => {
      let hello: { sessionId: string; resumed: boolean; snapshot: boolean } | null = null, settled = false;
      const fail = (message: string): void => { if (!settled) { settled = true; reject(new Error(message)); } };
      socket.onmessage = event => {
        if (!(event.data instanceof ArrayBuffer) || event.data.byteLength === 0) return;
        const frame = new Uint8Array(event.data), type = frame[0], body = frame.subarray(1);
        if (!settled) {
          if (!hello) {
            if (type !== HELLO) { fail('Terminal backend did not say hello'); socket.close(); return; }
            try { hello = JSON.parse(new TextDecoder().decode(body)) as { sessionId: string; resumed: boolean; snapshot: boolean }; }
            catch { fail('Terminal backend sent a malformed hello'); socket.close(); return; }
            if (!hello.snapshot) { settled = true; resolve({ sessionId: hello.sessionId, resumed: hello.resumed, snapshot: null }); }
            return;
          }
          if (type !== SNAPSHOT) { fail('Terminal backend did not send its snapshot'); socket.close(); return; }
          settled = true; resolve({ sessionId: hello.sessionId, resumed: hello.resumed, snapshot: body.slice() });
          return;
        }
        if (type === OUTPUT) { for (const listener of [...this.data]) listener(body); }
        else if (type === EXIT) {
          const code = body.length >= 4 ? new DataView(body.buffer, body.byteOffset, 4).getInt32(0) : null;
          for (const listener of [...this.exit]) listener(code);
        }
      };
      socket.onerror = () => fail('Terminal backend connection failed');
      socket.onclose = () => fail('Terminal backend closed the connection');
    });
  }
  private send(type: number, body: Uint8Array): void {
    const socket = this.socket;
    if (!socket || socket.readyState !== 1) return;
    const frame = new Uint8Array(body.length + 1); frame[0] = type; frame.set(body, 1); socket.send(frame);
  }
  write(data: Uint8Array): void { this.send(INPUT, data); }
  resize(cols: number, rows: number): void {
    const body = new Uint8Array(4), view = new DataView(body.buffer);
    view.setUint16(0, Math.min(cols, 65535)); view.setUint16(2, Math.min(rows, 65535)); this.send(RESIZE, body);
  }
  ack(bytes: number): void {
    const body = new Uint8Array(4); new DataView(body.buffer).setUint32(0, Math.min(bytes, 0xffffffff)); this.send(ACK, body);
  }
  checkpoint(snapshot: Uint8Array, offset: number): void {
    const body = new Uint8Array(8 + snapshot.length), view = new DataView(body.buffer);
    view.setUint32(0, Math.floor(offset / 0x100000000)); view.setUint32(4, offset % 0x100000000); body.set(snapshot, 8);
    this.send(CHECKPOINT, body);
  }
  onData(listener: (data: Uint8Array) => void): () => void { this.data.add(listener); return () => { this.data.delete(listener); }; }
  onExit(listener: (code: number | null) => void): () => void { this.exit.add(listener); return () => { this.exit.delete(listener); }; }
  detach(): void { const socket = this.socket; this.socket = null; socket?.close(); }
  kill(): void { this.send(KILL, new Uint8Array(0)); this.detach(); }
}
