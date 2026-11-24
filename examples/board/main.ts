import { createBoard, createSharedGl, type BoardNoteSpec, type BoardSnapshot } from '../../src/board/index';
import { defaultTokenColors, loadLanguage } from '../../src/language/registry';

const STORAGE_KEY = 'emaki-board-example.v1';
const TS_DOC = `// An editor note: click to focus, then type.
export interface Note {
  id: string;
  x: number;
  y: number;
}

export function distance(a: Note, b: Note): number {
  return Math.hypot(a.x - b.x, a.y - b.y);
}
`;
const MD_DOC = `# Board example

Every note on this board is an emaki editor.

- **editor** notes are editable
- **viewer** notes are read-only
- all notes share a single WebGL context

Pan with a drag, a swipe or the wheel; zoom with a
pinch or Ctrl/Cmd+wheel. Text stays sharp because
each note is re-rasterized at the settled zoom.
`;
const JSON_DOC = JSON.stringify({ board: { zoom: [0.2, 3], grid: 24 }, notes: ['editor', 'viewer'], sharedGl: true }, null, 2) + '\n';
const RUST_DOC = `// A viewer note (read-only).
fn fib(n: u64) -> u64 {
    match n {
        0 | 1 => n,
        _ => fib(n - 1) + fib(n - 2),
    }
}

fn main() {
    for i in 0..10 {
        println!("{i}: {}", fib(i));
    }
}
`;
const LOG_DOC = Array.from({ length: 200 }, (_, i) => `${String(i + 1).padStart(3, '0')}  ${i % 7 === 0 ? 'WARN ' : 'INFO '} tick ${i} processed in ${(i * 37) % 91}ms`).join('\n');

const seed: (BoardNoteSpec & { lang?: string })[] = [
  { id: 'readme', kind: 'viewer', title: 'README.md', x: 40, y: 70, width: 430, height: 300, doc: MD_DOC, lang: 'markdown' },
  { id: 'note-ts', kind: 'editor', title: 'note.ts', x: 520, y: 40, width: 460, height: 280, doc: TS_DOC, lang: 'typescript' },
  { id: 'config', kind: 'editor', title: 'board.json', x: 520, y: 360, width: 320, height: 240, doc: JSON_DOC, lang: 'json' },
  { id: 'fib', kind: 'viewer', title: 'fib.rs', x: 1030, y: 120, width: 420, height: 320, doc: RUST_DOC, lang: 'rust' },
  { id: 'log', kind: 'viewer', title: 'run.log (200 lines)', x: 80, y: 420, width: 400, height: 260, doc: LOG_DOC },
];

const host = document.querySelector<HTMLElement>('#board');
if (!host) throw new Error('Board element missing');

function restore(): BoardSnapshot | null {
  try {
    const parsed = JSON.parse(localStorage.getItem(STORAGE_KEY) ?? 'null') as BoardSnapshot | null;
    return parsed && Array.isArray(parsed.notes) && parsed.viewport ? parsed : null;
  } catch { return null; }
}
const params = new URLSearchParams(location.search);
const saved = params.has('fresh') ? null : restore();
const languageOf = new Map(seed.map(note => [note.id!, note.lang]));
const specs: BoardNoteSpec[] = saved ? saved.notes : seed.map(({ lang: _lang, ...note }) => note);
const languages = new Map(await Promise.all([...new Set(specs.map(spec => languageOf.get(spec.id ?? '')).filter((id): id is string => !!id))]
  .map(async id => [id, await loadLanguage(id, id === 'markdown' ? { embedded: ['ts'] } : undefined)] as const)));

const board = createBoard(host, {
  viewport: saved?.viewport ?? { x: 0, y: 0, zoom: 1 },
  editor: { theme: { tokens: defaultTokenColors } },
  // `?shared=0` gives every note its own WebGL context, for comparison (browsers allow about 16);
  // `?shared=copy` forces the 2D-canvas fallback of the shared context.
  sharedGl: params.get('shared') === 'copy' ? createSharedGl(document, { mode: 'copy' }) : params.get('shared') !== '0',
  notes: specs.map(spec => {
    const language = languages.get(languageOf.get(spec.id ?? '') ?? '');
    return { ...spec, editor: { ...(language ? { language } : {}), lineNumbers: spec.kind !== 'viewer' || spec.id === 'log' } };
  }),
});
if (!saved) board.fit({ padding: 64 });

let saveTimer: ReturnType<typeof setTimeout> | undefined;
const save = () => {
  clearTimeout(saveTimer);
  saveTimer = setTimeout(() => { try { localStorage.setItem(STORAGE_KEY, JSON.stringify(board.snapshot())); } catch { /* storage unavailable */ } }, 300);
};
const watched = new WeakSet<object>();
const watch = () => { for (const note of board.notes) if (!watched.has(note)) { watched.add(note); note.editor.onUpdate(update => { if (update.docChanged) save(); }); } };
watch();

const zoomLabel = document.querySelector<HTMLButtonElement>('#zoom')!;
const showZoom = () => { zoomLabel.textContent = `${Math.round(board.viewport.zoom * 100)}%`; };
board.onChange(event => { if (event.type === 'viewport') showZoom(); if (event.type === 'add') watch(); save(); });
showZoom();

let created = 0;
function add(kind: 'editor' | 'viewer', at?: { x: number; y: number }): void {
  const rect = board.element.getBoundingClientRect();
  const centre = at ?? board.toWorld({ x: rect.left + rect.width / 2, y: rect.top + rect.height / 2 });
  const offset = at ? 0 : (created % 6) * 24; created++;
  const note = board.addNote({ kind, title: kind === 'editor' ? `untitled-${created}.txt` : `viewer-${created}`, x: centre.x - 180 + offset, y: centre.y - 110 + offset, width: 360, height: 220,
    doc: kind === 'editor' ? '' : `Read-only viewer note #${created}\ncreated ${new Date().toLocaleTimeString()}\n` });
  note.focus();
}
document.querySelector('#add-editor')!.addEventListener('click', () => add('editor'));
document.querySelector('#add-viewer')!.addEventListener('click', () => add('viewer'));
document.querySelector('#zoom-in')!.addEventListener('click', () => board.zoomTo(board.viewport.zoom * 1.25));
document.querySelector('#zoom-out')!.addEventListener('click', () => board.zoomTo(board.viewport.zoom / 1.25));
zoomLabel.addEventListener('click', () => board.zoomTo(1));
document.querySelector('#fit')!.addEventListener('click', () => board.fit({ padding: 64 }));
board.element.addEventListener('dblclick', event => { if (event.target === board.element) add('editor', board.toWorld({ x: event.clientX, y: event.clientY })); });

declare global { interface Window { __emakiBoard?: typeof board } }
window.__emakiBoard = board;
