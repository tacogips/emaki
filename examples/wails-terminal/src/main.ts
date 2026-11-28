import { createTerminal, WebSocketBackend, type TerminalHandle } from 'emaki/term';
import { host } from './backend';


const mock = import.meta.env.MODE === 'mock' ? await import('./mock-bindings') : null;
mock?.install();

const SESSION_KEY = 'emaki-wails-terminal.session';
const element = document.getElementById('terminal')!, status = document.getElementById('status-msg')!, sizeLabel = document.getElementById('size')!;
const say = (message: string): void => { status.textContent = message; };
const stored = (): string | null => { try { return localStorage.getItem(SESSION_KEY); } catch { return null; } };
const store = (id: string | null): void => { try { if (id) localStorage.setItem(SESSION_KEY, id); else localStorage.removeItem(SESSION_KEY); } catch { /* private mode */ } };

const url = await host.endpoint(), persistent = await host.persistent();
let terminal: TerminalHandle | null = null;

function open(): void {
  const backend = mock ? mock.mockBackend() : new WebSocketBackend({ url });
  const sessionId = persistent ? stored() : null;
  const handle = terminal = createTerminal(element, {
    backend, ...(sessionId ? { sessionId } : {}),
    onTitle: title => { document.title = title; host.setTitle(title); },
    onResize: (cols, rows) => { sizeLabel.textContent = `${cols}×${rows}`; },
    onExit: code => {
      // The shell ended: forget the session and start a new one.
      say(`shell exited${code === null ? '' : ` (${code})`}`); store(null);
      if (terminal === handle) { handle.destroy(); terminal = null; open(); }
    },
  });
  sizeLabel.textContent = `${handle.cols}×${handle.rows}`;
  handle.ready.then(() => {
    if (terminal !== handle) return;
    store(handle.session.sessionId); handle.focus();
    say(persistent ? 'session kept when the window closes' : '');
  }, error => { if (terminal === handle) say(String(error instanceof Error ? error.message : error)); });
}

/** Leave the shell running and drop the view; `open` picks the session up again. */
function suspend(): void {
  const handle = terminal;
  if (!handle) return;
  terminal = null; handle.detach(); handle.destroy();
}

if (persistent) {
  // A hidden window does no parsing or drawing; the backend keeps the output for the return.
  document.addEventListener('visibilitychange', () => { if (document.hidden) suspend(); else if (!terminal) open(); });
  window.addEventListener('pagehide', suspend);
}
open();
if (await host.selfTest()) void selfTest();
if (mock) Object.assign(window, { __wailsTerminal: { get current() { return terminal; }, suspend, open } });

/** Scripted run of the native window (EMAKI_TERM_SELFTEST=1): type a command, check it is drawn, survive a hide. */
async function selfTest(): Promise<void> {
  const frames = (count: number): Promise<void> => new Promise(resolve => { const step = (): void => { if (--count <= 0) resolve(); else requestAnimationFrame(step); }; requestAnimationFrame(step); });
  const until = async (ok: () => boolean, ms = 8000): Promise<boolean> => { const end = Date.now() + ms; while (Date.now() < end) { if (ok()) return true; await new Promise(resolve => setTimeout(resolve, 50)); } return ok(); };
  const text = (): string => terminal?.editor.state.doc.toString() ?? '';
  try {
    const first = terminal!; await first.ready;
    const id = first.session.sessionId;
    first.input("printf 'selftest-%d\\n' 42\r");
    const echoed = await until(() => text().split('\n').some(line => line.trim() === 'selftest-42'));
    await frames(3);
    const stats = first.editor.stats;
    const canvas = element.querySelector('canvas');
    const webgl = !!canvas && !!(document.createElement('canvas').getContext('webgl2'));
    let visibility = 0;
    document.addEventListener('visibilitychange', () => { visibility++; void host.report('visibility', { hidden: document.hidden }); });
    await host.report('drawn', { echoed, cols: first.cols, rows: first.rows, frames: stats.frames, textBuilds: stats.textBuilds, lastFrameDraws: stats.lastFrameDraws, webgl, userAgent: navigator.userAgent });
    if (!echoed) { await host.report('failed', { reason: 'no echo', text: text().slice(0, 200) }); return; }
    // The backend now hides the window and shows it again.
    const came = await until(() => visibility >= 2 && terminal !== null && terminal !== first, 5000);
    if (!came) { await host.report('still-attached', { visibility, sameView: terminal === first, kept: text().includes('selftest-42') }); return; }
    const second = terminal!; await second.ready;
    await frames(3);
    await host.report('resumed', { sameSession: second.session.sessionId === id, kept: text().includes('selftest-42'), frames: second.editor.stats.frames, lastFrameDraws: second.editor.stats.lastFrameDraws });
  } catch (error) { await host.report('failed', { reason: String(error) }); }
}
