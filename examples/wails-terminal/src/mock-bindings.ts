import { MemoryBackend, type TerminalBackend } from 'emaki/term';

declare global { interface Window { __wailsTerminalMock: {
  backends: MemoryBackend[]; titles: string[];
  /** The session a reattach resumes: its id and the last checkpoint. */
  kept: { sessionId: string; snapshot: Uint8Array | null } | null;
} } }

/** A stand-in for the Go backend: one "shell" that echoes input, and a session that survives detach. */
export function install(): void {
  const mock: Window['__wailsTerminalMock'] = window.__wailsTerminalMock = { backends: [], titles: [], kept: null };
  window.go = { main: { App: { TerminalEndpoint: async () => 'mock:', Persistent: async () => true, SessionCount: async () => (mock.kept ? 1 : 0), SelfTest: async () => false, Report: async () => {} } } };
  window.runtime = { WindowSetTitle: title => { mock.titles.push(title); } };
}

export function mockBackend(): TerminalBackend {
  const mock = window.__wailsTerminalMock, backend = new MemoryBackend();
  if (mock.kept) backend.resume = mock.kept;
  const attach = backend.attach.bind(backend);
  backend.attach = async request => {
    const info = await attach(request);
    if (!info.resumed) { mock.kept = { sessionId: 'mock-1', snapshot: null }; queueMicrotask(() => backend.emit('\x1b]0;mock shell\x07$ ')); return { ...info, sessionId: 'mock-1' }; }
    return info;
  };
  const checkpoint = backend.checkpoint.bind(backend);
  backend.checkpoint = (snapshot, offset) => { checkpoint(snapshot, offset); if (mock.kept) mock.kept.snapshot = snapshot; };
  backend.onWrite = data => {
    // Echo, with Enter starting a new prompt line.
    const text = new TextDecoder().decode(data);
    backend.emit(text.replace(/\r/g, '\r\n$ ').replace(/\x7f/g, '\b \b'));
  };
  mock.backends.push(backend);
  return backend;
}
