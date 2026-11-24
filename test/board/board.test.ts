import { afterEach, describe, expect, it, vi } from 'vitest';
import { createBoard, type BoardEvent, type BoardOptions } from '../../src/board/index';
import { recordingGL, rasterizer } from '../support/recording-gl';

function setup(options: BoardOptions = {}) {
  let next = 0; const callbacks = new Map<number, FrameRequestCallback>();
  const frameHost = { devicePixelRatio: 1, innerHeight: 600, requestAnimationFrame(cb: FrameRequestCallback) { const id = ++next; callbacks.set(id, cb); return id; },
    cancelAnimationFrame(id: number) { callbacks.delete(id); },
    step(time = 16) { const pending = [...callbacks.entries()]; callbacks.clear(); for (const [, cb] of pending) cb(time); } };
  const host = document.createElement('div'); document.body.append(host);
  const board = createBoard(host, { ...options, editor: { gl: recordingGL().gl, frameHost, createCanvas: rasterizer().createCanvas, ...options.editor } });
  // The board occupies an 800 by 600 box whose top-left corner is at client (100, 50).
  board.element.getBoundingClientRect = () => ({ x: 100, y: 50, left: 100, top: 50, right: 900, bottom: 650, width: 800, height: 600, toJSON() {} });
  const events: BoardEvent[] = []; board.onChange(event => events.push(event));
  return { host, board, frameHost, events };
}
function pointer(target: Element, type: string, init: PointerEventInit & { timeStamp?: number } = {}): PointerEvent {
  const event = new PointerEvent(type, { bubbles: true, cancelable: true, pointerId: 1, pointerType: 'mouse', button: 0, isPrimary: true, ...init });
  if (init.timeStamp !== undefined) Object.defineProperty(event, 'timeStamp', { value: init.timeStamp });
  target.dispatchEvent(event); return event;
}
const part = (el: Element, name: string) => el.querySelector<HTMLElement>(`[data-emaki-board-part="${name}"]`)!;
afterEach(() => { document.body.replaceChildren(); vi.useRealTimers(); vi.restoreAllMocks(); });

describe('createBoard', () => {
  it('creates editor and viewer notes at world coordinates', () => {
    const { board } = setup({ notes: [{ id: 'a', x: 10, y: 20, doc: 'one', title: 'A' }, { id: 'b', kind: 'viewer', x: 300, y: 40, width: 200, height: 100, doc: 'two' }] });
    const [a, b] = board.notes;
    expect(a!.element.style.left).toBe('10px'); expect(a!.rect).toEqual({ x: 10, y: 20, width: 420, height: 280 });
    expect(b!.element.style.width).toBe('200px'); expect(a!.element.getAttribute('aria-label')).toBe('A');
    expect(a!.element.querySelectorAll('canvas.emaki-canvas')).toHaveLength(1);
    // A viewer rejects typed input but still accepts programmatic changes.
    for (const note of [a!, b!]) note.element.querySelector('textarea')!.dispatchEvent(new InputEvent('beforeinput', { bubbles: true, cancelable: true, inputType: 'insertText', data: 'x' }));
    expect(a!.editor.state.doc.toString()).toBe('xone'); expect(b!.editor.state.doc.toString()).toBe('two');
    expect(() => board.addNote({ id: 'a', x: 0, y: 0 })).toThrow(/Duplicate/);
    board.destroy();
  });
  it('applies the viewport as a transform and converts coordinates', () => {
    const { board, events } = setup({ viewport: { x: 50, y: 20, zoom: 2 } });
    const world = board.element.querySelector<HTMLElement>('.emaki-board-world')!;
    expect(world.style.transform).toBe('translate(-100px, -40px) scale(2)');
    expect(board.toWorld({ x: 100, y: 50 })).toEqual({ x: 50, y: 20 });
    expect(board.toClient({ x: 150, y: 120 })).toEqual({ x: 300, y: 250 });
    board.panBy(20, -10);
    expect(board.viewport).toEqual({ x: 60, y: 15, zoom: 2 });
    expect(events.at(-1)).toEqual({ type: 'viewport', viewport: { x: 60, y: 15, zoom: 2 } });
    board.destroy();
  });
  it('zooms around a fixed client point and clamps to the zoom range', () => {
    const { board } = setup({ minZoom: 0.5, maxZoom: 2 });
    const anchor = { x: 500, y: 350 }, before = board.toWorld(anchor);
    board.zoomTo(1.5, anchor);
    expect(board.viewport.zoom).toBe(1.5);
    const after = board.toWorld(anchor); expect(after.x).toBeCloseTo(before.x); expect(after.y).toBeCloseTo(before.y);
    board.zoomTo(10); expect(board.viewport.zoom).toBe(2); board.zoomTo(0.01); expect(board.viewport.zoom).toBe(0.5);
    board.destroy();
  });
  it('tells editors the zoom immediately and re-rasterizes visible notes once it settles', () => {
    vi.useFakeTimers();
    const { board } = setup({ notes: [{ id: 'near', x: 0, y: 0 }, { id: 'far', x: 9000, y: 9000 }] });
    const near = board.getNote('near')!, far = board.getNote('far')!;
    const nearScale = vi.spyOn(near.editor, 'setScale'), farScale = vi.spyOn(far.editor, 'setScale');
    board.zoomTo(1.5, { x: 100, y: 50 });
    expect(nearScale).toHaveBeenLastCalledWith(1.5, { rasterize: false }); expect(near.editor.scale).toBe(1.5);
    vi.advanceTimersByTime(200);
    expect(nearScale).toHaveBeenLastCalledWith(1.5); expect(farScale).toHaveBeenLastCalledWith(1.5, { rasterize: false });
    // The off-screen note catches up when it is panned into view.
    board.setViewport({ x: 8900, y: 8900 }); vi.advanceTimersByTime(200);
    expect(farScale).toHaveBeenLastCalledWith(1.5);
    board.destroy();
  });
  it('re-rasterizes a few notes per frame, the active note first', () => {
    vi.useFakeTimers();
    const { board, frameHost } = setup({ notes: Array.from({ length: 8 }, (_, i) => ({ id: `n${i}`, x: i * 10, y: 0, width: 200, height: 100 })) });
    board.getNote('n7')!.focus();
    const spies = board.notes.map(note => vi.spyOn(note.editor, 'setScale'));
    const rasterized = () => spies.map((spy, i) => spy.mock.calls.some(call => call.length === 1) ? i : -1).filter(i => i >= 0);
    board.zoomTo(1.25, { x: 100, y: 50 }); vi.advanceTimersByTime(200);
    expect(rasterized()).toEqual([0, 1, 2, 3, 4, 7]);
    frameHost.step(); expect(rasterized()).toEqual([0, 1, 2, 3, 4, 5, 6, 7]);
    board.destroy();
  });
  it('pans when the background is dragged and deactivates the active note', () => {
    const { board, events } = setup({ notes: [{ id: 'a', x: 0, y: 0 }] });
    board.getNote('a')!.focus(); expect(board.active?.id).toBe('a');
    pointer(board.element, 'pointerdown', { clientX: 400, clientY: 300 });
    expect(board.active).toBeNull(); expect(events).toContainEqual({ type: 'active', note: null });
    pointer(board.element, 'pointermove', { clientX: 430, clientY: 280 });
    pointer(board.element, 'pointerup', { clientX: 430, clientY: 280 });
    expect(board.viewport).toEqual({ x: -30, y: 20, zoom: 1 });
    pointer(board.element, 'pointermove', { clientX: 500, clientY: 500 });
    expect(board.viewport.x).toBe(-30);
    board.destroy();
  });
  it('moves a note by its header and resizes it by its corner in world units', () => {
    const { board, events } = setup({ viewport: { zoom: 2 }, notes: [{ id: 'a', x: 100, y: 100, width: 300, height: 200 }] });
    const note = board.getNote('a')!;
    pointer(part(note.element, 'header'), 'pointerdown', { clientX: 10, clientY: 10 });
    pointer(board.element, 'pointermove', { clientX: 50, clientY: 30 });
    pointer(board.element, 'pointerup', { clientX: 50, clientY: 30 });
    expect(note.rect).toEqual({ x: 120, y: 110, width: 300, height: 200 }); expect(note.element.style.left).toBe('120px');
    expect(board.active).toBe(note); expect(events.some(event => event.type === 'move')).toBe(true);
    pointer(part(note.element, 'resize'), 'pointerdown', { clientX: 0, clientY: 0 });
    pointer(board.element, 'pointermove', { clientX: 100, clientY: -1000 });
    pointer(board.element, 'pointerup', { clientX: 100, clientY: -1000 });
    expect(note.rect).toEqual({ x: 120, y: 110, width: 350, height: 80 });
    expect(board.viewport.x).toBe(0);
    board.destroy();
  });
  it('leaves mouse drags inside a note body to the editor', () => {
    const { board } = setup({ notes: [{ id: 'a', x: 0, y: 0, doc: 'abcdefgh\nijklmnop' }] });
    const note = board.getNote('a')!, canvas = note.element.querySelector('canvas')!;
    // The fallback metrics are 8 pixels per character after a 48 pixel gutter, 18 pixels per line.
    pointer(canvas, 'pointerdown', { clientX: 48 + 8, clientY: 9 }); pointer(canvas, 'pointermove', { clientX: 48 + 40, clientY: 27 }); pointer(canvas, 'pointerup', { clientX: 48 + 40, clientY: 27 });
    expect(note.editor.state.selection.main).toMatchObject({ anchor: 1, head: 14 });
    expect(board.viewport).toEqual({ x: 0, y: 0, zoom: 1 }); expect(note.rect.x).toBe(0); expect(board.active?.id).toBe('a');
    board.destroy();
  });
  it('pans on a quick touch swipe over a note body but not after the long-press window', () => {
    vi.useFakeTimers();
    const { board } = setup({ inertia: false, notes: [{ id: 'a', x: 0, y: 0, doc: 'word another' }] });
    const note = board.getNote('a')!, canvas = note.element.querySelector('canvas')!, touch = { pointerType: 'touch', pointerId: 7 };
    pointer(canvas, 'pointerdown', { ...touch, clientX: 60, clientY: 9, timeStamp: 1000 });
    pointer(canvas, 'pointermove', { ...touch, clientX: 60, clientY: 39, timeStamp: 1050 });
    pointer(board.element, 'pointermove', { ...touch, clientX: 60, clientY: 69, timeStamp: 1070 });
    pointer(board.element, 'pointerup', { ...touch, clientX: 60, clientY: 69, timeStamp: 1080 });
    expect(board.viewport.y).toBe(-30);
    // The editor's own gesture was cancelled: its long-press timer does not select a word afterwards.
    vi.advanceTimersByTime(600); expect(note.editor.state.selection.main.empty).toBe(true);
    // Holding still lets the editor's long-press select; the following drag belongs to the editor.
    pointer(canvas, 'pointerdown', { ...touch, clientX: 60, clientY: 9, timeStamp: 2000 });
    vi.advanceTimersByTime(600); expect(note.editor.state.selection.main).toMatchObject({ from: 0, to: 4 });
    pointer(canvas, 'pointermove', { ...touch, clientX: 60 + 64, clientY: 9, timeStamp: 2700 });
    pointer(canvas, 'pointerup', { ...touch, clientX: 60 + 64, clientY: 9, timeStamp: 2800 });
    expect(board.viewport.y).toBe(-30); expect(note.editor.state.selection.main.to).toBeGreaterThan(4);
    board.destroy();
  });
  it('zooms with a two-finger pinch around the midpoint', () => {
    const { board } = setup({ notes: [{ id: 'a', x: 0, y: 0 }] });
    const a = { pointerType: 'touch', pointerId: 1 }, b = { pointerType: 'touch', pointerId: 2 };
    pointer(board.element, 'pointerdown', { ...a, clientX: 400, clientY: 300 });
    pointer(board.element, 'pointerdown', { ...b, clientX: 500, clientY: 300 });
    const mid = { x: 450, y: 300 }, before = board.toWorld(mid);
    pointer(board.element, 'pointermove', { ...a, clientX: 350, clientY: 300 });
    pointer(board.element, 'pointermove', { ...b, clientX: 550, clientY: 300 });
    expect(board.viewport.zoom).toBeCloseTo(2);
    const after = board.toWorld(mid); expect(after.x).toBeCloseTo(before.x); expect(after.y).toBeCloseTo(before.y);
    pointer(board.element, 'pointerup', b); pointer(board.element, 'pointerup', a);
    board.destroy();
  });
  it('coasts after a touch swipe is released', () => {
    const { board, frameHost } = setup();
    const touch = { pointerType: 'touch', pointerId: 3 };
    pointer(board.element, 'pointerdown', { ...touch, clientX: 300, clientY: 300, timeStamp: 0 });
    pointer(board.element, 'pointermove', { ...touch, clientX: 300, clientY: 260, timeStamp: 16 });
    pointer(board.element, 'pointermove', { ...touch, clientX: 300, clientY: 220, timeStamp: 32 });
    pointer(board.element, 'pointerup', { ...touch, clientX: 300, clientY: 220, timeStamp: 40 });
    const released = board.viewport.y; expect(released).toBe(80);
    frameHost.step(100); frameHost.step(116);
    expect(board.viewport.y).toBeGreaterThan(released);
    // A new touch stops the motion.
    pointer(board.element, 'pointerdown', { ...touch, clientX: 300, clientY: 300, timeStamp: 200 });
    const held = board.viewport.y; frameHost.step(132); expect(board.viewport.y).toBe(held);
    board.destroy();
  });
  it('pans on wheel, zooms on Ctrl+wheel, and lets the focused note scroll itself', () => {
    const { board } = setup({ notes: [{ id: 'a', x: 0, y: 0 }] });
    const note = board.getNote('a')!, canvas = note.element.querySelector('canvas')!;
    const wheel = (target: Element, init: WheelEventInit) => { const event = new WheelEvent('wheel', { bubbles: true, cancelable: true, ...init }); target.dispatchEvent(event); return event; };
    expect(wheel(board.element, { deltaX: 10, deltaY: 30 }).defaultPrevented).toBe(true);
    expect(board.viewport).toEqual({ x: 10, y: 30, zoom: 1 });
    wheel(canvas, { deltaY: 20 }); expect(board.viewport.y).toBe(50);
    wheel(board.element, { deltaY: -20, ctrlKey: true, clientX: 300, clientY: 300 }); expect(board.viewport.zoom).toBeCloseTo(Math.exp(0.2));
    const before = board.viewport; note.focus();
    wheel(canvas, { deltaY: 20 }); expect(board.viewport).toEqual(before);
    board.destroy();
  });
  it('fits notes, snapshots state, and removes notes through the close button', () => {
    const { board, events } = setup({ notes: [{ id: 'a', x: 0, y: 0, width: 400, height: 300, doc: 'hello', title: 'A' }, { id: 'b', kind: 'viewer', x: 1200, y: 600, width: 400, height: 300 }] });
    board.fit({ padding: 0 });
    expect(board.viewport.zoom).toBeCloseTo(0.5); expect(board.viewport.x).toBeCloseTo(0); expect(board.viewport.y).toBeCloseTo(-150);
    expect(board.snapshot().notes[0]).toEqual({ id: 'a', kind: 'editor', title: 'A', x: 0, y: 0, width: 400, height: 300, doc: 'hello' });
    part(board.getNote('b')!.element, 'close').click();
    expect(board.notes.map(note => note.id)).toEqual(['a']); expect(events.some(event => event.type === 'remove')).toBe(true);
    expect(board.removeNote('missing')).toBe(false);
    board.destroy();
  });
  it('turns a header drag into a pinch when a second finger lands', () => {
    const { board } = setup({ notes: [{ id: 'a', x: 0, y: 0 }] });
    const note = board.getNote('a')!, a = { pointerType: 'touch', pointerId: 1 }, b = { pointerType: 'touch', pointerId: 2 };
    pointer(part(note.element, 'header'), 'pointerdown', { ...a, clientX: 150, clientY: 60 });
    pointer(board.element, 'pointerdown', { ...b, clientX: 250, clientY: 60 });
    pointer(board.element, 'pointermove', { ...a, clientX: 100, clientY: 60 }); pointer(board.element, 'pointermove', { ...b, clientX: 300, clientY: 60 });
    expect(note.rect.x).toBe(0); expect(board.viewport.zoom).toBeCloseTo(2);
    pointer(board.element, 'pointerup', a); pointer(board.element, 'pointerup', b);
    board.destroy();
  });
  it('emits one viewport change per pinch move', () => {
    const { board, events } = setup();
    const a = { pointerType: 'touch', pointerId: 1 }, b = { pointerType: 'touch', pointerId: 2 };
    pointer(board.element, 'pointerdown', { ...a, clientX: 400, clientY: 300 }); pointer(board.element, 'pointerdown', { ...b, clientX: 500, clientY: 300 });
    const world = board.toWorld({ x: 450, y: 300 }); events.length = 0;
    pointer(board.element, 'pointermove', { ...b, clientX: 620, clientY: 340 });
    expect(events.filter(event => event.type === 'viewport')).toHaveLength(1);
    // The point that was under the old midpoint is now under the new one.
    const moved = board.toClient(world); expect(moved.x).toBeCloseTo(510); expect(moved.y).toBeCloseTo(320);
    board.destroy();
  });
  it('stays consistent when a listener removes notes re-entrantly, and ignores stale handles', () => {
    const { board } = setup({ notes: [{ id: 'a', x: 0, y: 0 }, { id: 'b', x: 500, y: 0 }] });
    const a = board.getNote('a')!, b = board.getNote('b')!;
    const destroyA = vi.spyOn(a.editor, 'destroy'), destroyB = vi.spyOn(b.editor, 'destroy');
    a.focus();
    board.onChange(event => { if (event.type === 'active' && event.note === null) a.remove(); });
    a.remove();
    expect(board.notes).toEqual([b]); expect(destroyA).toHaveBeenCalledOnce(); expect(destroyB).not.toHaveBeenCalled();
    // The old handle no longer acts on the board, even when its id is reused.
    const replacement = board.addNote({ id: 'a', x: 0, y: 0 });
    a.remove(); a.focus();
    expect(board.getNote('a')).toBe(replacement); expect(board.active).not.toBe(a);
    board.destroy(); expect(destroyB).toHaveBeenCalledOnce();
  });
  it('ends a touch gesture whose note is removed mid-press', () => {
    const { board } = setup({ notes: [{ id: 'a', x: 0, y: 0 }] });
    const canvas = board.getNote('a')!.element.querySelector('canvas')!;
    pointer(canvas, 'pointerdown', { pointerType: 'touch', pointerId: 5, clientX: 60, clientY: 40 });
    board.removeNote('a');
    // The release never arrives. A later background drag must still pan.
    pointer(board.element, 'pointerdown', { clientX: 400, clientY: 300 }); pointer(board.element, 'pointermove', { clientX: 420, clientY: 300 }); pointer(board.element, 'pointerup', { clientX: 420, clientY: 300 });
    expect(board.viewport.x).toBe(-20);
    board.destroy();
  });
  it('allocates ids that do not collide with restored notes', () => {
    const { board } = setup({ notes: [{ id: 'note-1', x: 0, y: 0 }, { id: 'note-2', x: 0, y: 0 }] });
    expect(board.addNote({ x: 0, y: 0 }).id).toBe('note-3');
    board.destroy();
  });
  it('cleans up when an initial note fails to mount', () => {
    const host = document.createElement('div'); document.body.append(host);
    expect(() => createBoard(host, { notes: [{ id: 'a', x: 0, y: 0 }, { id: 'a', x: 0, y: 0 }], editor: { gl: recordingGL().gl, createCanvas: rasterizer().createCanvas } })).toThrow(/Duplicate/);
    expect(host.children).toHaveLength(0);
  });
  it('tells editors when the board moves them', () => {
    const { board } = setup({ notes: [{ id: 'a', x: 0, y: 0 }] });
    const note = board.getNote('a')!, moved = vi.spyOn(note.editor, 'notifyMoved');
    board.panBy(10, 0); expect(moved).toHaveBeenCalledTimes(1);
    note.moveTo(40, 40); expect(moved).toHaveBeenCalledTimes(2);
    board.destroy();
  });
  it('destroys idempotently and restores the host', () => {
    const { host, board } = setup({ notes: [{ x: 0, y: 0 }] });
    const destroyed = vi.spyOn(board.notes[0]!.editor, 'destroy');
    board.destroy(); board.destroy();
    expect(destroyed).toHaveBeenCalledOnce(); expect(host.children).toHaveLength(0); expect(host.style.position).toBe('');
  });
});
