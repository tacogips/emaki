import { createServer } from 'vite';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';

// End to end without a window: the TypeScript terminal against the Go backend and a real shell,
// including detach, output while detached, and reattach from the checkpoint.
const binary = process.argv[2];
if (!binary) { console.error('usage: node scripts/e2e.mjs <backend binary>'); process.exit(2); }
const checks = [];
const check = (name, ok, detail) => checks.push({ name, ok: !!ok, ...(detail === undefined ? {} : { detail }) });
const server = await createServer({ configFile: fileURLToPath(new URL('../vite.config.ts', import.meta.url)), server: { middlewareMode: true }, appType: 'custom' });
const backendProcess = spawn(binary, ['-headless'], { stdio: ['pipe', 'pipe', 'inherit'], env: { ...process.env, SHELL: '/bin/sh', PS1: '$ ', ENV: '' } });
try {
  const url = await new Promise((resolve, reject) => {
    backendProcess.stdout.once('data', chunk => resolve(String(chunk).trim()));
    backendProcess.once('exit', code => reject(new Error(`backend exited (${code})`)));
  });
  const term = await server.ssrLoadModule(fileURLToPath(new URL('../../../src/term/index.ts', import.meta.url)));
  const { Terminal, TerminalSession, WebSocketBackend, rowText } = term;
  const screenText = terminal => terminal.screen.lines.map(row => rowText(row, terminal.screen.cols).trimEnd()).join('\n');
  const until = async (what, ok) => { for (let i = 0; i < 500; i++) { if (ok()) return; await new Promise(r => setTimeout(r, 10)); } throw new Error(`timed out: ${what}`); };
  const connect = async sessionId => {
    const terminal = new Terminal({ cols: 60, rows: 8, scrollback: 100, onReply: data => session.input(data) });
    const session = new TerminalSession({ terminal, backend: new WebSocketBackend({ url }), onChange() {}, checkpointBytes: 1 });
    const info = await session.attach(60, 8, sessionId);
    return { terminal, session, info };
  };

  const first = await connect();
  check('new session', !first.info.resumed && first.info.sessionId.length === 32, first.info);
  first.session.input("printf '\\033[1;32mgreen\\033[0m %s\\n' 漢字; echo done-$((6*7))\r");
  await until('command output', () => screenText(first.terminal).includes('done-42'));
  const text = screenText(first.terminal);
  check('shell output parsed', text.includes('green 漢字') && text.includes('done-42'), text);
  const row = first.terminal.screen.lines.find(line => rowText(line, 60).startsWith('green'));
  check('colours kept', row && row.fg[0] === 0x1000002 && (row.flags[0] & 1) === 1);
  first.session.input('stty size\r');
  await until('pty size', () => screenText(first.terminal).includes('8 60'));
  check('pty has the terminal size', true);
  first.session.resize(70, 9); first.session.input('stty size\r');
  await until('resized pty', () => screenText(first.terminal).includes('9 70'));
  check('resize reaches the pty', true);

  // Detach; the shell keeps running and produces output nobody is attached to see.
  first.session.input('sleep 0.3; echo while-away\r');
  await until('command echoed', () => screenText(first.terminal).includes('sleep 0.3'));
  const before = screenText(first.terminal);
  first.session.detach();
  await new Promise(r => setTimeout(r, 700));
  const second = await connect(first.info.sessionId);
  check('session resumed with a snapshot', second.info.resumed && second.info.snapshot !== null && second.info.sessionId === first.info.sessionId);
  await until('replayed output', () => screenText(second.terminal).split('\n').includes('while-away'));
  const after = screenText(second.terminal);
  // The reattach is one row shorter than the snapshot (9 → 8 rows), so the top row moved to the scrollback.
  check('screen restored and missed output replayed', before.split('\n').filter(Boolean).slice(-4).every(line => after.includes(line)) && second.terminal.screen.cols === 60, { before, after });
  second.session.input('echo back-$((1+1))\r');
  await until('input after resume', () => screenText(second.terminal).includes('back-2'));
  check('resumed session is live', true);

  let exit = 'none';
  const third = await (async () => { second.session.detach(); return connect(first.info.sessionId); })();
  const exited = new Promise(resolve => { const s = new TerminalSession({ terminal: third.terminal, backend: new WebSocketBackend({ url }), onChange() {}, onExit: code => resolve(code) }); s.attach(60, 8, first.info.sessionId).then(() => s.input('exit 5\r')); });
  exit = await Promise.race([exited, new Promise(r => setTimeout(() => r('timeout'), 5000))]);
  check('exit code reported', exit === 5, exit);
} catch (error) {
  check('e2e run', false, String(error?.stack ?? error));
} finally {
  backendProcess.stdin.end(); await server.close();
}
const failed = checks.filter(item => !item.ok);
console.log(JSON.stringify({ passed: checks.length - failed.length, failed: failed.length, checks }, null, 1));
process.exit(failed.length === 0 ? 0 : 1);
