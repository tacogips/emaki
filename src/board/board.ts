import { createEditor, type EditorHandle, type EditorOptions } from '../editor';
import { createSharedGl, type SharedGl } from '../render/shared-gl';
import { BOARD_THEME, createNoteElements, type NotePart } from './note-element';

export interface BoardViewport { /** World coordinate at the board's left edge. */ x: number; /** World coordinate at the board's top edge. */ y: number; zoom: number }
export interface BoardRect { x: number; y: number; width: number; height: number }
export interface BoardPoint { x: number; y: number }
/** An `editor` note is editable; a `viewer` note is a read-only editor. */
export type BoardNoteKind = 'editor' | 'viewer';
export type BoardEditorOptions = Omit<EditorOptions, 'doc' | 'scale' | 'sharedGl' | 'inputAnchor'>;
export interface BoardNoteSpec {
  id?: string; kind?: BoardNoteKind; title?: string;
  /** World coordinates of the note's top-left corner. */
  x: number; y: number; width?: number; height?: number;
  doc?: string;
  /** Editor options for this note, merged over the board's `editor` defaults. */
  editor?: BoardEditorOptions;
}
export interface BoardNote {
  readonly id: string; readonly kind: BoardNoteKind; readonly element: HTMLElement; readonly editor: EditorHandle;
  readonly rect: BoardRect; readonly title: string;
  setTitle(title: string): void; moveTo(x: number, y: number): void; resize(width: number, height: number): void;
  /** Raise the note, mark it active and focus its editor. */
  focus(): void; bringToFront(): void; remove(): void;
}
export type BoardEvent =
  | { type: 'viewport'; viewport: BoardViewport }
  | { type: 'add' | 'remove' | 'move' | 'resize'; note: BoardNote }
  | { type: 'active'; note: BoardNote | null };
export interface BoardNoteSnapshot extends BoardRect { id: string; kind: BoardNoteKind; title: string; doc: string }
export interface BoardSnapshot { viewport: BoardViewport; notes: BoardNoteSnapshot[] }
export interface BoardOptions {
  notes?: readonly BoardNoteSpec[]; viewport?: Partial<BoardViewport>;
  minZoom?: number; maxZoom?: number;
  /** Dot grid spacing in world pixels; `false` hides the grid. Default 24. */
  grid?: number | false;
  /**
   * Editor options applied to every note. Objects given here are shared by all notes: pass stateful ones
   * (a span language with `dispose` or `setInvalidate`, plugins holding state) per note through `BoardNoteSpec.editor`.
   */
  editor?: BoardEditorOptions;
  /**
   * Share one WebGL context between all notes (default true); pass a `SharedGl` to supply your own, which the
   * board then does not dispose. Ignored when `editor.gl` is supplied.
   */
  sharedGl?: boolean | SharedGl;
  /** Keep panning briefly after a touch or pen swipe is released (default true). */
  inertia?: boolean;
  /** Smallest note size in world pixels. Default 120 by 80. */
  minNoteSize?: { width: number; height: number };
}
export interface BoardHandle {
  readonly element: HTMLElement; readonly notes: readonly BoardNote[]; readonly active: BoardNote | null; readonly viewport: BoardViewport;
  addNote(spec: BoardNoteSpec): BoardNote; getNote(id: string): BoardNote | undefined; removeNote(id: string): boolean;
  setViewport(viewport: Partial<BoardViewport>): void;
  /** Pan by screen pixels: positive values move the content left and up, like scrolling. */
  panBy(dx: number, dy: number): void;
  /** Set the zoom while keeping the world point under `client` (default: the board centre) fixed. */
  zoomTo(zoom: number, client?: BoardPoint): void;
  /** Fit all notes (or the given ones) into view. */
  fit(options?: { padding?: number; ids?: readonly string[]; maxZoom?: number }): void;
  toWorld(client: BoardPoint): BoardPoint; toClient(world: BoardPoint): BoardPoint;
  onChange(cb: (event: BoardEvent) => void): () => void;
  snapshot(): BoardSnapshot; destroy(): void;
}

interface NoteState extends Omit<BoardNote, 'editor' | 'rect' | 'title'> { editor: EditorHandle; rect: BoardRect; title: string; rasterZoom: number }
type Gesture =
  | { kind: 'pan'; id: number; x: number; y: number; vx: number; vy: number; time: number; coast: boolean }
  | { kind: 'pending'; id: number; x: number; y: number; time: number; target: EventTarget | null }
  | { kind: 'move'; id: number; x: number; y: number; note: NoteState; origin: BoardRect; moved: boolean }
  | { kind: 'resize'; id: number; x: number; y: number; note: NoteState; origin: BoardRect }
  | { kind: 'pinch'; a: number; b: number; distance: number; zoom: number; midX: number; midY: number };

const DRAG_SLOP = 8;
/** The editor's long-press selection starts at 500ms; a swipe must begin before that to pan the board. */
const SWIPE_WINDOW_MS = 450;
/** Quiet time after the last viewport or note change before notes are re-rasterized at the current zoom. */
const SETTLE_MS = 140;
/** Notes re-rasterized per animation frame once settled, so a board full of notes does not stall one frame. */
const SETTLE_BATCH = 6;
const clamp = (value: number, min: number, max: number) => Math.max(min, Math.min(max, value));

/**
 * An infinite, pannable and zoomable board of editor and viewer notes. Drag the background, swipe, or
 * scroll to pan; pinch or Ctrl/Cmd+wheel to zoom; drag a note's header to move it and its corner to resize.
 */
export function createBoard(host: HTMLElement, options: BoardOptions = {}): BoardHandle {
  const doc = host.ownerDocument; const win = doc.defaultView;
  if (!win) throw new Error('Board requires a window');
  const frames = (options.editor?.frameHost ?? win) as Pick<Window, 'requestAnimationFrame' | 'cancelAnimationFrame'>;
  const minZoom = options.minZoom ?? 0.2, maxZoom = options.maxZoom ?? 3;
  if (!(minZoom > 0) || !(maxZoom >= minZoom)) throw new RangeError('Invalid zoom range');
  const minSize = options.minNoteSize ?? { width: 120, height: 80 };
  const grid = options.grid === false ? 0 : options.grid ?? 24;
  const previousPosition = host.style.position;
  if (win.getComputedStyle(host).position === 'static') host.style.position = 'relative';

  const root = doc.createElement('div'); root.className = 'emaki-board';
  root.setAttribute('role', 'application'); root.setAttribute('aria-label', 'Note board');
  Object.assign(root.style, { position: 'absolute', inset: '0', overflow: 'hidden', touchAction: 'none', userSelect: 'none',
    overscrollBehavior: 'none', cursor: 'grab', backgroundColor: BOARD_THEME.background });
  root.style.setProperty('-webkit-user-select', 'none');
  if (grid) root.style.backgroundImage = `radial-gradient(circle, ${BOARD_THEME.grid} 1px, transparent 1.5px)`;
  const world = doc.createElement('div'); world.className = 'emaki-board-world';
  Object.assign(world.style, { position: 'absolute', left: '0', top: '0', width: '0', height: '0', transformOrigin: '0 0' });
  root.append(world); host.append(root);

  let shared: SharedGl | null = null;
  const sharedGl = (): SharedGl | null => {
    if (options.sharedGl === false || options.editor?.gl) return null;
    if (typeof options.sharedGl === 'object') return options.sharedGl;
    return shared ??= createSharedGl(doc);
  };

  const view: BoardViewport = { x: options.viewport?.x ?? 0, y: options.viewport?.y ?? 0, zoom: clamp(options.viewport?.zoom ?? 1, minZoom, maxZoom) };
  const notes: NoteState[] = []; const byElement = new Map<Element, NoteState>(); const listeners = new Set<(event: BoardEvent) => void>(); const cleanups: (() => void)[] = [];
  let active: NoteState | null = null; let gesture: Gesture | null = null; let destroyed = false;
  let zCounter = 1; let idCounter = 0; let settleTimer: ReturnType<typeof setTimeout> | null = null; let settleFrame: number | null = null; let coastFrame: number | null = null;
  let safariZoom = 1;
  /** Live touch pointers: position and the element each one went down on. */
  const touches = new Map<number, { x: number; y: number; target: EventTarget | null }>();

  const emit = (event: BoardEvent) => { for (const cb of [...listeners]) cb(event); };
  const listen = (target: EventTarget, name: string, fn: (event: never) => void, opts?: AddEventListenerOptions) => {
    target.addEventListener(name, fn as EventListener, opts); cleanups.push(() => target.removeEventListener(name, fn as EventListener, opts));
  };
  const rootRect = () => root.getBoundingClientRect();
  const toWorld = (client: BoardPoint): BoardPoint => { const r = rootRect(); return { x: view.x + (client.x - r.left) / view.zoom, y: view.y + (client.y - r.top) / view.zoom }; };
  const toClient = (point: BoardPoint): BoardPoint => { const r = rootRect(); return { x: r.left + (point.x - view.x) * view.zoom, y: r.top + (point.y - view.y) * view.zoom }; };

  const visible = (note: NoteState, width: number, height: number): boolean => {
    const left = (note.rect.x - view.x) * view.zoom, top = (note.rect.y - view.y) * view.zoom;
    return left < width && top < height && left + note.rect.width * view.zoom > 0 && top + note.rect.height * view.zoom > 0;
  };
  /**
   * Re-rasterize visible notes at the settled zoom, a few per frame with the active note first.
   * Off-screen notes stay CSS-scaled and catch up when they come into view.
   */
  const settle = () => {
    settleTimer = null; settleFrame = null;
    const width = root.clientWidth || win.innerWidth, height = root.clientHeight || win.innerHeight;
    const pending = notes.filter(note => note.rasterZoom !== view.zoom && visible(note, width, height));
    if (active && pending.includes(active)) { pending.splice(pending.indexOf(active), 1); pending.unshift(active); }
    for (const note of pending.slice(0, SETTLE_BATCH)) { note.editor.setScale(view.zoom); note.rasterZoom = view.zoom; }
    if (pending.length > SETTLE_BATCH) settleFrame = frames.requestAnimationFrame(settle);
  };
  const cancelSettle = () => {
    if (settleTimer !== null) clearTimeout(settleTimer); settleTimer = null;
    if (settleFrame !== null) frames.cancelAnimationFrame(settleFrame); settleFrame = null;
  };
  const scheduleSettle = () => { cancelSettle(); settleTimer = setTimeout(settle, SETTLE_MS); };
  const applyView = (zoomChanged: boolean, notify = true) => {
    // Snap the translation to device pixels so canvases stay sharp at rest.
    const dpr = win.devicePixelRatio || 1;
    const tx = Math.round(-view.x * view.zoom * dpr) / dpr, ty = Math.round(-view.y * view.zoom * dpr) / dpr;
    world.style.transform = `translate(${tx}px, ${ty}px) scale(${view.zoom})`;
    if (grid) { const size = grid * view.zoom; root.style.backgroundSize = `${size}px ${size}px`; root.style.backgroundPosition = `${tx}px ${ty}px`; }
    // Editors cache their on-screen origin; a transform changes it without any scroll or resize event.
    for (const note of notes) { if (zoomChanged) note.editor.setScale(view.zoom, { rasterize: false }); else note.editor.notifyMoved(); }
    scheduleSettle();
    if (notify) emit({ type: 'viewport', viewport: { ...view } });
  };
  const setViewport = (next: Partial<BoardViewport>) => {
    const zoom = clamp(next.zoom ?? view.zoom, minZoom, maxZoom), x = next.x ?? view.x, y = next.y ?? view.y;
    if (![zoom, x, y].every(Number.isFinite)) throw new RangeError('Invalid viewport');
    if (zoom === view.zoom && x === view.x && y === view.y) return;
    const zoomChanged = zoom !== view.zoom; view.zoom = zoom; view.x = x; view.y = y;
    applyView(zoomChanged);
  };
  const panBy = (dx: number, dy: number) => setViewport({ x: view.x + dx / view.zoom, y: view.y + dy / view.zoom });
  /** Zoom so that the world point currently under `from` (default: `client`) ends up under `client`. */
  const zoomTo = (zoom: number, client?: BoardPoint, from?: BoardPoint) => {
    const r = rootRect(); const point = client ?? { x: r.left + r.width / 2, y: r.top + r.height / 2 }, origin = from ?? point;
    const next = clamp(zoom, minZoom, maxZoom);
    const anchor = { x: view.x + (origin.x - r.left) / view.zoom, y: view.y + (origin.y - r.top) / view.zoom };
    setViewport({ zoom: next, x: anchor.x - (point.x - r.left) / next, y: anchor.y - (point.y - r.top) / next });
  };
  const stopCoast = () => { if (coastFrame !== null) frames.cancelAnimationFrame(coastFrame); coastFrame = null; };
  const coast = (vx: number, vy: number) => {
    let last: number | null = null;
    const step = (now: number) => {
      coastFrame = null; if (destroyed) return;
      const dt = last === null ? 16 : Math.min(64, now - last); last = now;
      const decay = Math.exp(-dt / 325); vx *= decay; vy *= decay;
      if (Math.hypot(vx, vy) < 0.02) return;
      panBy(-vx * dt, -vy * dt); coastFrame = frames.requestAnimationFrame(step);
    };
    coastFrame = frames.requestAnimationFrame(step);
  };

  const setActive = (note: NoteState | null) => {
    if (active === note) return;
    if (active) active.element.style.borderColor = BOARD_THEME.noteBorder;
    active = note;
    if (note) { note.element.style.borderColor = BOARD_THEME.accent; note.bringToFront(); }
    emit({ type: 'active', note });
  };
  const blurInside = () => { const focused = doc.activeElement; if (focused instanceof win.HTMLElement && root.contains(focused)) focused.blur(); };
  const place = (note: NoteState) => {
    const { x, y, width, height } = note.rect;
    Object.assign(note.element.style, { left: `${x}px`, top: `${y}px`, width: `${width}px`, height: `${height}px` });
  };
  const noteOf = (target: EventTarget | null): { note: NoteState; part: NotePart } | null => {
    if (!(target instanceof win.Element)) return null;
    const el = target.closest('.emaki-board-note'), note = el && byElement.get(el); if (!note) return null;
    const part = target.closest<HTMLElement>('[data-emaki-board-part]')?.dataset.emakiBoardPart as NotePart | undefined;
    return { note, part: part ?? 'header' };
  };

  const addNote = (spec: BoardNoteSpec): BoardNote => {
    if (destroyed) throw new Error('Board is destroyed');
    let id = spec.id;
    if (id === undefined) do id = `note-${++idCounter}`; while (notes.some(note => note.id === id));
    else if (notes.some(note => note.id === id)) throw new Error(`Duplicate note id: ${id}`);
    const kind = spec.kind ?? 'editor';
    const { element: el, body, setTitle } = createNoteElements(doc, id, kind); const noteId = id;
    world.append(el);

    const gl = sharedGl();
    const editorOptions: EditorOptions = { ...options.editor, ...spec.editor, doc: spec.doc ?? '', scale: view.zoom, inputAnchor: 'host',
      ...(kind === 'viewer' ? { readOnly: true } : {}), ...(gl ? { sharedGl: gl } : {}) };
    const note: NoteState = {
      id: noteId, kind, element: el, rasterZoom: view.zoom, title: '',
      rect: { x: Math.round(spec.x), y: Math.round(spec.y), width: Math.max(minSize.width, Math.round(spec.width ?? 420)), height: Math.max(minSize.height, Math.round(spec.height ?? 280)) },
      editor: undefined as unknown as EditorHandle,
      setTitle(title) { note.title = title; setTitle(title); },
      moveTo(x, y) {
        if (![x, y].every(Number.isFinite)) throw new RangeError('Invalid note position');
        x = Math.round(x); y = Math.round(y);
        if (x === note.rect.x && y === note.rect.y) return;
        note.rect = { ...note.rect, x, y }; place(note); note.editor.notifyMoved(); scheduleSettle(); emit({ type: 'move', note });
      },
      resize(width, height) {
        if (![width, height].every(Number.isFinite)) throw new RangeError('Invalid note size');
        width = Math.max(minSize.width, Math.round(width)); height = Math.max(minSize.height, Math.round(height));
        if (width === note.rect.width && height === note.rect.height) return;
        note.rect = { ...note.rect, width, height }; place(note); scheduleSettle(); emit({ type: 'resize', note });
      },
      bringToFront() { el.style.zIndex = String(++zCounter); },
      focus() { if (!attached(note)) return; setActive(note); note.editor.focus(); },
      remove() { removeNote(note); },
    };
    place(note); note.setTitle(spec.title ?? ''); note.bringToFront();
    try { note.editor = createEditor(body, editorOptions); } catch (error) { el.remove(); throw error; }
    notes.push(note); byElement.set(el, note); emit({ type: 'add', note });
    return note;
  };
  /** A handle kept after its note was removed must not act on the board, even if the id is reused. */
  const attached = (note: NoteState): boolean => byElement.get(note.element) === note;
  const removeNote = (note: NoteState | undefined): boolean => {
    if (!note || !attached(note)) return false;
    // Detach first and notify last, so a listener that removes notes re-entrantly sees a consistent board.
    notes.splice(notes.indexOf(note), 1); byElement.delete(note.element);
    // Touches that went down inside the note will not report their release through it; drop them and any gesture they drive.
    const gone = new Set<number>();
    for (const [id, touch] of touches) if (touch.target instanceof win.Node && note.element.contains(touch.target)) { touches.delete(id); gone.add(id); }
    const g = gesture;
    if (g && (('note' in g && g.note === note) || (g.kind === 'pinch' ? gone.has(g.a) || gone.has(g.b) : gone.has(g.id)))) endGesture(null);
    const wasActive = active === note; if (wasActive) active = null;
    note.editor.destroy(); note.element.remove();
    if (wasActive) emit({ type: 'active', note: null });
    emit({ type: 'remove', note });
    return true;
  };

  const capture = (id: number) => { try { root.setPointerCapture(id); } catch { /* pointer already gone, or unsupported */ } };
  const release = (id: number) => { try { if (root.hasPointerCapture(id)) root.releasePointerCapture(id); } catch { /* already released */ } };
  /** End an editor's own pointer gesture (pending long-press, selection) once the board takes the pointer over. */
  const cancelEditorGesture = (target: EventTarget | null, id: number) => {
    if (!(target instanceof win.Element) || target === root) return;
    const Pointer = win.PointerEvent ?? win.Event;
    target.dispatchEvent(new Pointer('pointercancel', { bubbles: false, pointerId: id } as PointerEventInit));
  };
  const startPan = (event: PointerEvent, coastAfter: boolean) => {
    gesture = { kind: 'pan', id: event.pointerId, x: event.clientX, y: event.clientY, vx: 0, vy: 0, time: event.timeStamp, coast: coastAfter };
    capture(event.pointerId); root.style.cursor = 'grabbing';
  };
  const startPinch = (): boolean => {
    const [a, b] = [...touches.entries()]; if (!a || !b) return false;
    for (const [id, touch] of [a, b]) { cancelEditorGesture(touch.target, id); capture(id); }
    gesture = { kind: 'pinch', a: a[0], b: b[0], distance: Math.max(1, Math.hypot(a[1].x - b[1].x, a[1].y - b[1].y)), zoom: view.zoom,
      midX: (a[1].x + b[1].x) / 2, midY: (a[1].y + b[1].y) / 2 };
    return true;
  };
  const endGesture = (event: PointerEvent | null) => {
    const g = gesture; gesture = null; root.style.cursor = 'grab';
    if (!g) return;
    if (g.kind === 'pinch') { release(g.a); release(g.b); return; }
    release(g.id);
    if (g.kind === 'pan' && g.coast && options.inertia !== false && event && event.type === 'pointerup' && event.timeStamp - g.time < 80 && Math.hypot(g.vx, g.vy) > 0.3) coast(g.vx, g.vy);
    if (g.kind === 'move' && !g.moved && event?.type === 'pointerup') g.note.focus();
  };

  // Capture phase: track touches and take over gestures that belong to the board wherever they start.
  listen(root, 'pointerdown', (event: PointerEvent) => {
    stopCoast();
    if (event.pointerType === 'touch') {
      touches.set(event.pointerId, { x: event.clientX, y: event.clientY, target: event.target });
      if (touches.size === 2) {
        // A second finger always turns the gesture into a pinch, even one that began as a note move or resize.
        endGesture(null);
        if (startPinch()) { event.stopPropagation(); event.preventDefault(); }
      } else if (touches.size > 2) { event.stopPropagation(); event.preventDefault(); }
    } else if (event.pointerType === 'mouse' && event.button === 1) {
      // Middle button pans from anywhere, including over a note.
      event.stopPropagation(); event.preventDefault(); startPan(event, false);
    }
  }, { capture: true });
  listen(root, 'pointerdown', (event: PointerEvent) => {
    if (gesture || (event.pointerType === 'mouse' && event.button !== 0)) return;
    const hit = noteOf(event.target), touch = event.pointerType !== 'mouse';
    if (!hit) {
      // Background: pan, and drop the active note.
      event.preventDefault(); blurInside(); setActive(null); startPan(event, touch);
      return;
    }
    const { note, part } = hit;
    if (part === 'close') return;
    setActive(note);
    if (part === 'body') {
      // The editor owns mouse drags (selection). A quick touch swipe pans the board instead.
      if (event.pointerType === 'touch') gesture = { kind: 'pending', id: event.pointerId, x: event.clientX, y: event.clientY, time: event.timeStamp, target: event.target };
      return;
    }
    event.preventDefault(); capture(event.pointerId);
    gesture = part === 'resize'
      ? { kind: 'resize', id: event.pointerId, x: event.clientX, y: event.clientY, note, origin: { ...note.rect } }
      : { kind: 'move', id: event.pointerId, x: event.clientX, y: event.clientY, note, origin: { ...note.rect }, moved: false };
  });
  listen(root, 'pointermove', (event: PointerEvent) => {
    const touch = touches.get(event.pointerId); if (touch) { touch.x = event.clientX; touch.y = event.clientY; }
    const g = gesture; if (!g) return;
    if (g.kind === 'pinch') {
      const a = touches.get(g.a), b = touches.get(g.b); if (!a || !b) return;
      event.preventDefault();
      const midX = (a.x + b.x) / 2, midY = (a.y + b.y) / 2;
      // One update: the world point that was under the previous midpoint stays under the new one.
      zoomTo(g.zoom * Math.hypot(a.x - b.x, a.y - b.y) / g.distance, { x: midX, y: midY }, { x: g.midX, y: g.midY });
      g.midX = midX; g.midY = midY;
      return;
    }
    if (g.id !== event.pointerId) return;
    const dx = event.clientX - g.x, dy = event.clientY - g.y;
    if (g.kind === 'pending') {
      if (event.defaultPrevented) { gesture = null; return; }
      if (Math.hypot(dx, dy) <= DRAG_SLOP) return;
      if (event.timeStamp - g.time > SWIPE_WINDOW_MS) { gesture = null; return; }
      cancelEditorGesture(g.target, g.id); startPan(event, true);
      return;
    }
    event.preventDefault();
    if (g.kind === 'pan') {
      const dt = Math.max(1, event.timeStamp - g.time);
      // Smooth the release velocity over the last few samples.
      g.vx = g.vx * 0.4 + (dx / dt) * 0.6; g.vy = g.vy * 0.4 + (dy / dt) * 0.6;
      g.x = event.clientX; g.y = event.clientY; g.time = event.timeStamp;
      panBy(-dx, -dy);
    } else if (g.kind === 'move') {
      if (!g.moved && Math.hypot(dx, dy) < 3) return;
      g.moved = true; g.note.moveTo(g.origin.x + dx / view.zoom, g.origin.y + dy / view.zoom);
    } else g.note.resize(g.origin.width + dx / view.zoom, g.origin.height + dy / view.zoom);
  });
  const finish = (event: PointerEvent) => {
    touches.delete(event.pointerId);
    const g = gesture; if (!g) return;
    if (g.kind === 'pinch') {
      if (event.pointerId !== g.a && event.pointerId !== g.b) return;
      endGesture(event);
      // Continue with the remaining finger as a pan so lifting one finger does not jump.
      const rest = [...touches.entries()][0];
      if (rest) { gesture = { kind: 'pan', id: rest[0], x: rest[1].x, y: rest[1].y, vx: 0, vy: 0, time: event.timeStamp, coast: true }; capture(rest[0]); }
      return;
    }
    if (g.id === event.pointerId) endGesture(event);
  };
  // Middle-button autoscroll would fight the pan.
  listen(root, 'mousedown', (event: MouseEvent) => { if (event.button === 1) event.preventDefault(); });
  // On the window, so a release outside the board (or after its target was removed) still ends the gesture.
  listen(win, 'pointerup', finish); listen(win, 'pointercancel', finish);
  listen(root, 'click', (event: MouseEvent) => {
    const hit = noteOf(event.target); if (hit?.part === 'close') { event.preventDefault(); removeNote(hit.note); }
  });
  listen(root, 'focusin', (event: FocusEvent) => { const hit = noteOf(event.target); if (hit) setActive(hit.note); });
  // Capture phase so the board decides before an editor scrolls: wheel pans, Ctrl/Cmd+wheel (and trackpad pinch) zooms.
  listen(root, 'wheel', (event: WheelEvent) => {
    const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? root.clientHeight || 800 : 1;
    let dx = event.deltaX * unit, dy = event.deltaY * unit;
    if (event.ctrlKey || event.metaKey) {
      event.preventDefault(); event.stopPropagation(); stopCoast();
      zoomTo(view.zoom * Math.exp(-clamp(dy, -60, 60) * 0.01), { x: event.clientX, y: event.clientY });
      return;
    }
    // The focused note scrolls its own content; everything else pans the board.
    const hit = noteOf(event.target), focused = doc.activeElement;
    if (hit && hit.part === 'body' && hit.note === active && focused && hit.note.element.contains(focused)) return;
    if (dx === 0 && dy === 0) return;
    event.preventDefault(); event.stopPropagation(); stopCoast();
    if (event.shiftKey && dx === 0) { dx = dy; dy = 0; }
    panBy(dx, dy);
  }, { capture: true, passive: false });
  // Safari reports trackpad pinches as gesture events rather than Ctrl+wheel.
  listen(root, 'gesturestart', (event: Event) => { event.preventDefault(); safariZoom = view.zoom; });
  listen(root, 'gesturechange', (event: Event & { scale?: number; clientX?: number; clientY?: number }) => {
    event.preventDefault();
    if (typeof event.scale === 'number' && touches.size === 0) zoomTo(safariZoom * event.scale, { x: event.clientX ?? 0, y: event.clientY ?? 0 });
  });
  listen(win, 'blur', () => { touches.clear(); endGesture(null); });

  const handle: BoardHandle = {
    element: root,
    get notes() { return [...notes]; }, get active() { return active; }, get viewport() { return { ...view }; },
    addNote, getNote: id => notes.find(note => note.id === id), removeNote: id => removeNote(notes.find(note => note.id === id)),
    setViewport: next => { stopCoast(); setViewport(next); }, panBy: (dx, dy) => { stopCoast(); panBy(dx, dy); }, zoomTo: (zoom, client) => { stopCoast(); zoomTo(zoom, client); },
    fit(fitOptions = {}) {
      const targets = fitOptions.ids ? notes.filter(note => fitOptions.ids!.includes(note.id)) : notes;
      if (!targets.length) return;
      const padding = fitOptions.padding ?? 48, r = rootRect();
      const left = Math.min(...targets.map(n => n.rect.x)), top = Math.min(...targets.map(n => n.rect.y));
      const right = Math.max(...targets.map(n => n.rect.x + n.rect.width)), bottom = Math.max(...targets.map(n => n.rect.y + n.rect.height));
      const width = Math.max(1, r.width - padding * 2), height = Math.max(1, r.height - padding * 2);
      const zoom = clamp(Math.min(width / (right - left), height / (bottom - top), fitOptions.maxZoom ?? 1), minZoom, maxZoom);
      stopCoast();
      setViewport({ zoom, x: (left + right) / 2 - r.width / 2 / zoom, y: (top + bottom) / 2 - r.height / 2 / zoom });
    },
    toWorld, toClient,
    onChange: cb => { listeners.add(cb); return () => { listeners.delete(cb); }; },
    snapshot: () => ({ viewport: { ...view }, notes: notes.map(note => ({ id: note.id, kind: note.kind, title: note.title, ...note.rect, doc: note.editor.state.doc.toString() })) }),
    destroy() {
      if (destroyed) return; destroyed = true;
      stopCoast(); cancelSettle();
      gesture = null; touches.clear(); active = null;
      for (const cleanup of cleanups.splice(0)) cleanup();
      for (const note of notes.splice(0)) { note.editor.destroy(); note.element.remove(); }
      byElement.clear();
      shared?.dispose(); shared = null; listeners.clear(); root.remove(); host.style.position = previousPosition;
    },
  };
  applyView(false, false);
  try { for (const spec of options.notes ?? []) addNote(spec); } catch (error) { handle.destroy(); throw error; }
  return handle;
}
