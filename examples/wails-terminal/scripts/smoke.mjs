import { createServer } from 'vite';
import { chromium } from 'playwright';
import { fileURLToPath } from 'node:url';

// Browser smoke with the Go bindings mocked: the terminal draws, echoes input, and resumes a session.
const checks = [];
const check = (name, ok, detail) => checks.push({ name, ok: !!ok, ...(detail === undefined ? {} : { detail }) });
const server = await createServer({ configFile: fileURLToPath(new URL('../vite.config.ts', import.meta.url)), mode: 'mock', server: { port: 0, strictPort: false } });
let browser;
const errors = [];
try {
  await server.listen();
  browser = await chromium.launch();
  const page = await browser.newPage({ viewport: { width: 800, height: 400 } });
  page.on('pageerror', error => errors.push(error.message));
  page.on('console', message => { if (message.type() === 'error') errors.push(message.text()); });
  await page.goto(server.resolvedUrls.local[0]);
  const text = () => page.evaluate(() => window.__wailsTerminal.current?.editor.state.doc.toString() ?? null);
  const wait = (fn, arg) => page.waitForFunction(fn, arg, { timeout: 10000 });
  await wait(() => window.__wailsTerminal?.current?.editor.state.doc.toString().startsWith('$ '));
  check('prompt drawn', true);
  check('title mirrored', await page.evaluate(() => document.title === 'mock shell' && window.__wailsTerminalMock.titles.at(-1) === 'mock shell'));
  const size = await page.evaluate(() => { const t = window.__wailsTerminal.current; return { cols: t.cols, rows: t.rows, label: document.querySelector('#size').textContent }; });
  check('grid sized from the window', size.cols > 40 && size.rows > 10 && size.label === `${size.cols}×${size.rows}`, size);

  await page.locator('#terminal canvas').first().click();
  await page.keyboard.type('echo hello');
  await wait(() => window.__wailsTerminal.current.editor.state.doc.line(1).text.startsWith('$ echo hello'));
  await page.keyboard.press('Enter');
  await wait(() => window.__wailsTerminal.current.editor.state.doc.line(2).text.startsWith('$ '));
  check('typing reaches the backend and its echo is drawn', (await text()).startsWith('$ echo hello\n$ '));
  const sent = await page.evaluate(() => window.__wailsTerminalMock.backends[0].text);
  check('keys encoded', sent === 'echo hello\r', sent);

  // Colour, wide characters and a burst of output.
  await page.evaluate(async () => {
    window.__wailsTerminalMock.backends[0].emit('\x1b[1;31mbold red\x1b[0m \x1b[48;5;25m on blue \x1b[0m 漢字かな \x1b[38;2;10;200;90mdirect\x1b[0m \x1b[4munder\x1b[0m \x1b[7minverse\x1b[0m\r\n\x1b(0lqqk\x1b(B box\r\n');
    await new Promise(resolve => requestAnimationFrame(() => requestAnimationFrame(resolve)));
  });
  await page.screenshot({ path: fileURLToPath(new URL('../../../tmp/wails-terminal-colours.png', import.meta.url)) }).catch(() => {});
  const stats = await page.evaluate(async () => {
    const backend = window.__wailsTerminalMock.backends[0], term = window.__wailsTerminal.current;
        const frame = () => new Promise(resolve => requestAnimationFrame(resolve));
    await frame(); await frame();
    const before = { ...term.editor.stats };
    let updates = 0; const stop = term.editor.onUpdate(u => { if (u.docChanged) updates++; });
    for (let i = 0; i < 2000; i++) backend.emit(`line ${i} ${'x'.repeat(40)}\r\n`);
    await frame(); await frame(); await frame();
    stop();
    return { updates, frames: term.editor.stats.frames - before.frames, lines: term.editor.state.doc.lines, acked: backend.acked, last: term.editor.state.doc.line(term.editor.state.doc.lines - 1).text };
  });
  check('2000 lines arrive as a couple of document updates', stats.updates <= 3 && stats.last.startsWith('line 1999'), stats);
  // A sustained flood: frame work stays bounded because each frame takes one document update.
  const flood = await page.evaluate(async () => {
    const backend = window.__wailsTerminalMock.backends[0], term = window.__wailsTerminal.current, work = [];
    const stop = term.editor.perf.onPresent(sample => work.push(sample.workMs));
    const chunk = Array.from({ length: 40 }, (_, i) => `\x1b[3${i % 8}mflood ${i} ${'y'.repeat(60)}\x1b[0m\r\n`).join('');
    let bytes = 0;
    for (let frame = 0; frame < 120; frame++) {
      for (let i = 0; i < 20; i++) { backend.emit(chunk); bytes += chunk.length; }
      await new Promise(resolve => requestAnimationFrame(resolve));
    }
    stop(); work.sort((a, b) => a - b);
    return { frames: work.length, bytes, medianMs: +work[work.length >> 1].toFixed(2), p95Ms: +work[Math.floor(work.length * 0.95)].toFixed(2), maxMs: +work.at(-1).toFixed(2) };
  });
  check('flood: frame work stays bounded', flood.frames > 60 && flood.p95Ms < 50, flood);
  const gpu = await page.evaluate(() => { const s = window.__wailsTerminal.current.editor.stats; return { textBuilds: s.textBuilds, lastFrameDraws: s.lastFrameDraws }; });
  check('text is built and drawn on the GPU', gpu.textBuilds > 0 && gpu.lastFrameDraws > 0, gpu);
  await page.screenshot({ path: fileURLToPath(new URL('../../../tmp/wails-terminal-smoke.png', import.meta.url)) }).catch(() => {});

  // Detach (the window is hidden) and come back: the session and its screen are still there.
  const beforeDetach = await text();
  await page.evaluate(() => window.__wailsTerminal.suspend());
  check('view removed on suspend', await page.evaluate(() => window.__wailsTerminal.current === null && !document.querySelector('#terminal canvas')));
  await page.evaluate(() => window.__wailsTerminal.open());
  await wait(() => window.__wailsTerminal.current && window.__wailsTerminalMock.backends.length === 2);
  await page.evaluate(() => window.__wailsTerminal.current.ready);
  check('session resumed from its checkpoint', (await text()) === beforeDetach, { now: (await text())?.slice(-60), before: beforeDetach.slice(-60) });
  await page.locator('#terminal canvas').first().click();
  await page.keyboard.type('x');
  await wait(() => window.__wailsTerminal.current.editor.state.doc.toString().trimEnd().endsWith('\nx'));
  check('resumed session accepts input', true);
  check('no page errors', errors.length === 0, errors);
} catch (error) {
  check('smoke run', false, String(error?.stack ?? error));
} finally {
  await browser?.close(); await server.close();
}
const failed = checks.filter(item => !item.ok);
console.log(JSON.stringify({ passed: checks.length - failed.length, failed: failed.length, checks }, null, 1));
process.exit(failed.length === 0 ? 0 : 1);
