import type { BoardNoteKind } from './board';

/** Which part of a note a pointer event landed on; stored in `data-emaki-board-part`. */
export type NotePart = 'header' | 'body' | 'resize' | 'close';

/** A `--emaki-board-*` custom property with its built-in fallback. */
const token = (name: string, fallback: string) => `var(--emaki-board-${name}, ${fallback})`;
export const BOARD_THEME = {
  background: token('bg', '#0c0f15'), grid: token('grid', 'rgba(160, 174, 191, 0.28)'),
  noteBackground: token('note-bg', '#111723'), noteHeader: token('note-header', '#18202c'), noteBorder: token('note-border', '#2b3646'),
  noteRadius: token('note-radius', '8px'), noteShadow: token('note-shadow', '0 6px 24px rgba(0, 0, 0, 0.35)'),
  accent: token('accent', '#71b4ff'), viewer: token('viewer', '#f0b46a'), text: token('text', '#e6ebf2'), muted: token('muted', '#a0aebf'),
  font: token('font', '12px/1.4 system-ui, sans-serif'),
} as const;

export interface NoteElements { element: HTMLElement; body: HTMLElement; setTitle(title: string): void }

/**
 * The note's frame: a header (title, kind badge, close button), the body that hosts the editor, and a resize
 * grip. Styles are set through the CSSOM so the board works under a strict content security policy.
 */
export function createNoteElements(doc: Document, id: string, kind: BoardNoteKind): NoteElements {
  const part = <K extends keyof HTMLElementTagNameMap>(tag: K, className: string, name: NotePart | null, style: Partial<CSSStyleDeclaration>) => {
    const el = doc.createElement(tag); el.className = className;
    if (name) el.dataset.emakiBoardPart = name;
    Object.assign(el.style, style); return el;
  };
  const element = part('section', `emaki-board-note emaki-board-note-${kind}`, null, {
    position: 'absolute', display: 'flex', flexDirection: 'column', boxSizing: 'border-box', overflow: 'hidden', cursor: 'default',
    border: `1px solid ${BOARD_THEME.noteBorder}`, borderRadius: BOARD_THEME.noteRadius, background: BOARD_THEME.noteBackground,
    boxShadow: BOARD_THEME.noteShadow, color: BOARD_THEME.text, font: BOARD_THEME.font });
  element.dataset.noteId = id; element.setAttribute('role', 'group');
  const header = part('header', 'emaki-board-note-header', 'header', {
    display: 'flex', alignItems: 'center', gap: '8px', flex: '0 0 auto', height: '28px', padding: '0 4px 0 10px', boxSizing: 'border-box',
    cursor: 'grab', background: BOARD_THEME.noteHeader, borderBottom: `1px solid ${BOARD_THEME.noteBorder}` });
  const title = part('span', 'emaki-board-note-title', null, { flex: '1 1 auto', minWidth: '0', overflow: 'hidden', textOverflow: 'ellipsis', whiteSpace: 'nowrap' });
  const badge = part('span', 'emaki-board-note-kind', null, {
    flex: '0 0 auto', padding: '1px 6px', borderRadius: '999px', fontSize: '10px', letterSpacing: '0.04em', textTransform: 'uppercase',
    color: kind === 'viewer' ? BOARD_THEME.viewer : BOARD_THEME.accent, border: '1px solid currentColor', opacity: '0.85' });
  badge.textContent = kind;
  const close = part('button', 'emaki-board-note-close', 'close', {
    flex: '0 0 auto', width: '22px', height: '22px', padding: '0', border: '0', borderRadius: '4px', background: 'transparent',
    color: BOARD_THEME.muted, font: '16px/1 system-ui, sans-serif', cursor: 'pointer' });
  close.type = 'button'; close.textContent = '×';
  const body = part('div', 'emaki-board-note-body', 'body', { position: 'relative', flex: '1 1 auto', minHeight: '0', cursor: 'text' });
  const stripe = (from: number, to: number) => `${BOARD_THEME.muted} ${from}%, ${BOARD_THEME.muted} ${to}%`;
  const grip = part('div', 'emaki-board-note-resize', 'resize', {
    position: 'absolute', right: '0', bottom: '0', width: '16px', height: '16px', cursor: 'nwse-resize', touchAction: 'none',
    background: `linear-gradient(135deg, transparent 50%, ${stripe(50, 60)}, transparent 60%, transparent 72%, ${stripe(72, 82)}, transparent 82%)` });
  header.append(title, badge, close); element.append(header, body, grip);
  return { element, body,
    setTitle(text) {
      title.textContent = text; element.setAttribute('aria-label', text || `${kind} note`); close.setAttribute('aria-label', `Close ${text || 'note'}`);
    } };
}
