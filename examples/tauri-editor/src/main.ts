import { createEditor, type EditorHandle } from 'emaki';
import { languages, resolveLanguage, loadLanguage, defaultTokenColors } from 'emaki/languages';
import { invoke } from '@tauri-apps/api/core';
import { getCurrentWindow } from '@tauri-apps/api/window';

if (import.meta.env.MODE === 'mock') await (await import('./mock-ipc')).install();
const host = document.querySelector<HTMLElement>('#editor')!;
const status = document.querySelector<HTMLElement>('#status-msg')!;
const select = document.querySelector<HTMLSelectElement>('#lang')!;
const pos = document.querySelector<HTMLElement>('#pos')!;
for (const info of languages) { const option = document.createElement('option'); option.value = info.id; option.textContent = info.name; select.append(option); }
let docId = 0, rev = 0, path: string | null = null, dirty = false, langId = 'plaintext', handle: EditorHandle, busy = false, token = 0;
let clean: EditorHandle['state']['doc'], pendingTitle: string | undefined, inflight = false, traceDirty = false;
try { traceDirty = localStorage.getItem('emaki-tauri-editor.traceDirty') === '1'; } catch {}
const basename = (p: string) => p.split(/[\\/]/).pop() || p;
const detect = (p: string) => resolveLanguage({ filename: basename(p) })?.id ?? 'plaintext';
async function flushTitle() {
  inflight = true;
  while (pendingTitle !== undefined) {
    const t = pendingTitle; pendingTitle = undefined;
    try { await getCurrentWindow().setTitle(t); } catch (err) { status.textContent = String(err); }
  }
  inflight = false;
}
function title() { const t = `${path ? basename(path) : 'Untitled'}${dirty ? ' •' : ''} — emaki`; document.title = t; pendingTitle = t; if (!inflight) void flushTitle(); }
function position() { const head = handle.state.selection.main.head, line = handle.state.doc.lineAt(head); pos.textContent = `Ln ${line.number}, Col ${head - line.from + 1}`; }
async function mount(text: string, id: string, sel?: { anchor: number; head: number }, keepDirty = false, live = false) {
  const current = ++token;
  let language;
  try { language = await loadLanguage(id); } catch (err) { if (current !== token) return; status.textContent = String(err); id = 'plaintext'; language = await loadLanguage(id); }
  if (current !== token) return;
  if (live) { text = handle.state.doc.toString(); sel = handle.state.selection.main; keepDirty = dirty; }
  handle?.destroy();
  handle = createEditor(host, { doc: text, language, theme: { tokens: defaultTokenColors } });
  if (sel) handle.dispatch({ selection: { anchor: Math.min(sel.anchor, handle.state.doc.length), head: Math.min(sel.head, handle.state.doc.length) } });
  if (!live) clean = handle.state.doc;
  langId = id; dirty = keepDirty; select.value = id;
  handle.onUpdate(update => {
    if (update.docChanged) {
      rev++; const eqClean = handle.state.doc.eq(clean), next = !eqClean;
      if (traceDirty) { const changes: [number, number, string][] = []; update.changes.iterChanges((from, to, _fromB, _toB, inserted) => changes.push([from, to, inserted.toString()])); console.debug('[dirty-trace]', { userEvent: update.userEvent, changes, eqClean }); }
      if (next !== dirty) { dirty = next; title(); }
    }
    if (update.docChanged || update.selectionSet) position();
  });
  position(); title(); handle.focus();
  if (import.meta.env.MODE === 'mock') {
    window.__tauriEditorMock.dirtyAtFocus = dirty;
    window.__tauriEditorMock.text = () => handle.state.doc.toString();
    window.__tauriEditorMock.dispatchIdentity = () => handle.dispatch({ changes: { from: 0, to: handle.state.doc.length, insert: handle.state.doc } });
  }
}
const guard = () => dirty ? invoke<boolean>('confirm_discard') : Promise.resolve(true);
async function openPath(p: string) { const text = await invoke<string>('read_text_file', { path: p }); docId++; path = p; dirty = false; await mount(text, detect(p)); }
async function newFile() { if (!(await guard())) return; docId++; path = null; dirty = false; await mount('', 'plaintext'); }
async function openFile() { if (!(await guard())) return; const p = await invoke<string | null>('pick_open_path'); if (p) await openPath(p); }
async function save(as = false) {
  const saveAs = as || !path;
  const destination = saveAs ? await invoke<string | null>('pick_save_path', { suggested: path ? basename(path) : 'untitled.txt' }) : path;
  if (!destination) return;
  const snap = { docId, doc: handle.state.doc };
  await invoke('write_text_file', { path: destination, contents: snap.doc.toString() });
  if (docId !== snap.docId) return;
  if (saveAs) path = destination;
  clean = snap.doc; dirty = !handle.state.doc.eq(clean);
  status.textContent = dirty ? 'Saved (newer edits unsaved)' : 'Saved';
  title();
  const id = detect(destination);
  if (saveAs && id !== langId) await mount(handle.state.doc.toString(), id, handle.state.selection.main, dirty, true);
}
select.addEventListener('change', () => { void mount(handle.state.doc.toString(), select.value, handle.state.selection.main, dirty, true); });
window.addEventListener('keydown', e => {
  const mod = /Mac|iPhone|iPad/.test(navigator.userAgent) ? e.metaKey : e.ctrlKey, key = e.key.toLowerCase();
  if (!mod || !['n', 'o', 's'].includes(key)) return;
  e.preventDefault(); e.stopPropagation(); if (busy) return;
  busy = true;
  const action = key === 'n' ? newFile() : key === 'o' ? openFile() : save(e.shiftKey);
  void action.catch(err => { status.textContent = String(err); }).finally(() => { busy = false; });
}, true);
await getCurrentWindow().onCloseRequested(async e => { if (dirty && !(await guard())) e.preventDefault(); });
try { const p = await invoke<string | null>('initial_path'); if (p) await openPath(p); else { docId++; await mount('', 'plaintext'); } }
catch (err) { status.textContent = String(err); docId++; path = null; await mount('', 'plaintext'); }
