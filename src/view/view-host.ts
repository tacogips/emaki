import type { ClientMapper, ClientPoint } from '../types';
import type { EditorCore } from '../core/editor-core';
import type { FrameHost, ViewportInfo } from '../render/frame';
import type { LayoutViewport, TextLayout } from '../layout/layout';
import type { PhaseTimer } from '../render/frame';

/** Scroll state and coordinate bridge for the canvas; it owns no document text. */
export class ViewHost {
  private caretPending = false;
  private scrollLeft = 0;
  private scrollTop = 0;
  private width = 1;
  private height = 1;
  private inset = 0;
  private scale = 1;
  private mapper: ClientMapper | null = null;
  private focusInput: () => void = () => {};
  private readonly cleanups: (() => void)[] = [];
  private readonly detachBridge: () => void;
  private phases: PhaseTimer | null = null;
  private rect: { left: number; top: number } | null = null;
  private rectStale = true;
  private lastEvaluated: { state: EditorCore['state']; scrollTop: number; height: number; inset: number; heightmapRevision: number } | null = null;
  readonly stats = { caretEvaluations: 0, rectReads: 0 };

  constructor(private readonly element: HTMLElement, private readonly surface: EditorCore,
    private readonly layout: TextLayout, private readonly frameHost: FrameHost,
    private readonly onViewportChange: () => void, private readonly lineNumbers = true) {
    this.detachBridge = surface.attachBridge({
      focus: () => this.focusInput(),
      posAtCoords: (coords) => {
        const view = this.viewport;
        const point = this.mapper ? this.mapper.toLocal(coords) : { x: this.rescale(coords.x, view.left, 1 / this.scale), y: this.rescale(coords.y, view.top, 1 / this.scale) };
        return point ? layout.posAtCoords(point, view) : null;
      },
      hitAt: (coords) => {
        const view = this.viewport;
        const point = this.mapper ? this.mapper.toLocal(coords) : { x: this.rescale(coords.x, view.left, 1 / this.scale), y: this.rescale(coords.y, view.top, 1 / this.scale) };
        if (!point) return null;
        if (layout.rich) return layout.hitAt(point, view);
        const pos = layout.posAtCoords(point, view); return pos == null ? null : { pos, side: 1 };
      },
      handlePoint: (pos, end) => {
        if (!this.mapper) { const r = this.surface.coordsAtPos(pos); return r ? { x: r.left, y: end ? r.bottom : r.top } : null; }
        const r = layout.coordsAtPos(pos, this.viewport);
        return r ? this.mapper.toClient({ x: r.left, y: end ? r.bottom : r.top }) : null;
      },
      verticalTarget: (head, assoc, dir) => {
        if (!layout.rich) return undefined;
        const target = layout.adjacentRow(head, assoc, dir);
        if (!target) return null;
        const view = this.viewport, rect = layout.coordsAtPos(head, view, assoc);
        // hitInRow converts the client x to layout coordinates using the viewport.
        return rect ? layout.hitInRow(target, rect.left, view) : null;
      },
      coordsAtPos: (pos, side) => {
        const view = this.viewport, rect = layout.coordsAtPos(pos, view, side);
        if (!rect) return null;
        if (this.mapper) {
          const points = [{ x: rect.left, y: rect.top }, { x: rect.right, y: rect.top }, { x: rect.left, y: rect.bottom }, { x: rect.right, y: rect.bottom }].map(p => this.mapper!.toClient(p));
          if (points.some(p => !p)) return null;
          const xs = points.map(p => p!.x), ys = points.map(p => p!.y);
          return { left: Math.min(...xs), right: Math.max(...xs), top: Math.min(...ys), bottom: Math.max(...ys) };
        }
        if (this.scale === 1) return rect;
        return { left: this.rescale(rect.left, view.left, this.scale), right: this.rescale(rect.right, view.left, this.scale),
          top: this.rescale(rect.top, view.top, this.scale), bottom: this.rescale(rect.bottom, view.top, this.scale) };
      },
    });
    this.listen(element, 'wheel', (event) => {
      const wheel = event as WheelEvent;
      if (wheel.deltaX === 0 && wheel.deltaY === 0) return;
      wheel.preventDefault(); this.scrollBy(wheel.deltaX / (this.mapper ? 1 : this.scale), wheel.deltaY / (this.mapper ? 1 : this.scale));
    }, { passive: false });
    // Capture phase: the rectangle must be fresh before the canvas's own pointerdown handler hit-tests.
    this.listen(element, 'pointerdown', () => this.invalidateRect(), { capture: true });
    this.listen(window, 'scroll', () => this.invalidateRect(), { capture: true, passive: true });
    this.listen(window, 'resize', () => this.invalidateRect());
    this.cleanups.push(surface.subscribe((update) => {
      if (update.selectionSet) { if (this.layout.rich) this.caretPending = true; else this.keepCaretVisible(); }
    }));
  }

  get viewport(): LayoutViewport {
    const rect = this.readRect();
    return { width: Math.max(1, this.width), height: Math.max(1, this.height - this.inset),
      scrollLeft: this.scrollLeft, scrollTop: this.scrollTop, left: rect.left, top: rect.top, gutter: this.lineNumbers ? 48 : 0 };
  }

  get scrollPosition(): { left: number; top: number } { return { left: this.scrollLeft, top: this.scrollTop }; }
  setClientMapper(mapper: ClientMapper | null): void { this.mapper = mapper; this.invalidateRect(); }
  toLocal(point: ClientPoint): ClientPoint | null {
    if (this.mapper) return this.mapper.toLocal(point);
    const rect = this.readRect(); return { x: (point.x - rect.left) / this.scale, y: (point.y - rect.top) / this.scale };
  }
  setPhases(phases: PhaseTimer | null): void { this.phases = phases; }
  setFocus(focus: () => void): void { this.focusInput = focus; }
  /** Scale a client coordinate about the host's corner: by `1 / scale` into layout space, by `scale` back out. */
  private rescale(value: number, origin = 0, factor: number): number { return factor === 1 ? value : origin + (value - origin) * factor; }
  /** CSS scale applied to the host by its ancestors (for example a zoomed board). Client coordinates are converted through it. */
  setScale(scale: number): void {
    if (!Number.isFinite(scale) || scale <= 0) throw new RangeError('Invalid scale');
    this.scale = scale; this.invalidateRect();
  }
  /** Caret box in unscaled host-local pixels, clamped into the viewport; for input elements positioned inside the host. */
  localCaret(): { left: number; top: number; height: number } | null {
    const view = this.viewport, rect = this.layout.coordsAtPos(this.surface.state.selection.main.head, view, this.surface.state.selection.main.assoc < 0 ? -1 : 1);
    if (!rect) return null;
    const height = rect.bottom - rect.top;
    return { left: Math.max(0, Math.min(view.width - 1, rect.left - (view.left ?? 0))),
      top: Math.max(0, Math.min(Math.max(0, view.height - height), rect.top - (view.top ?? 0))), height };
  }

  setViewport(info: ViewportInfo): void {
    this.width = Math.max(1, info.width); this.height = Math.max(1, info.height); this.inset = Math.max(0, info.keyboardInset);
    this.invalidateRect();
    this.clampScroll(); this.keepCaretVisible(); this.onViewportChange();
  }

  scrollBy(dx: number, dy: number): void {
    this.scrollLeft = Math.max(0, this.scrollLeft + dx); this.scrollTop = Math.max(0, this.scrollTop + dy);
    this.clampScroll(); this.onViewportChange();
  }

  scrollCaret(): void { this.keepCaretVisible(); }
  flushCaret(): void { if (this.caretPending) { this.caretPending = false; this.keepCaretVisible(); } }
  applyHeightCorrections(corrections: readonly { line: number; delta: number }[]): void {
    const first = this.layout.heightmap.lineAtHeight(this.scrollTop).line, before = this.scrollTop;
    for (const correction of corrections) if (correction.line < first) this.scrollTop += correction.delta;
    this.scrollTop = Math.max(0, this.scrollTop); this.clampScroll();
    if (this.scrollTop !== before) this.onViewportChange();
  }

  invalidateRect(): void { this.rectStale = true; }
  refreshRect(): void { this.readRect(); }

  dispose(): void { for (const remove of this.cleanups.splice(0)) remove(); this.detachBridge(); this.focusInput = () => {}; }

  private keepCaretVisible(): void {
    this.phases?.begin('caret');
    try {
    const height = Math.max(1, this.height - this.inset);
    const state = this.surface.state;
    const previous = this.lastEvaluated;
    if (previous?.state === state && previous.scrollTop === this.scrollTop && previous.height === this.height && previous.inset === this.inset && previous.heightmapRevision === this.layout.heightmap.revision) return;
    this.stats.caretEvaluations++;
    const line = state.doc.lineAt(state.selection.main.head).number - 1;
    let top = this.layout.heightmap.lineTop(line), bottom = top + this.layout.font.lineHeight;
    if (this.layout.rich) {
      const view = this.viewport, rect = this.layout.coordsAtPos(state.selection.main.head, view, state.selection.main.assoc < 0 ? -1 : 1);
      if (rect) { top = rect.top + this.scrollTop - (view.top ?? 0); bottom = rect.bottom + this.scrollTop - (view.top ?? 0); }
    }
    if (top < this.scrollTop) this.scrollTop = top;
    else if (bottom > this.scrollTop + height) this.scrollTop = bottom - height;
    this.clampScroll();
    this.lastEvaluated = { state, scrollTop: this.scrollTop, height: this.height, inset: this.inset, heightmapRevision: this.layout.heightmap.revision };
    } finally { this.phases?.end('caret'); }
  }

  private clampScroll(): void {
    const maxTop = Math.max(0, this.layout.heightmap.totalHeight(this.surface.state.doc.lines) - Math.max(1, this.height - this.inset));
    this.scrollTop = Math.min(this.scrollTop, maxTop);
    this.scrollLeft = Math.min(this.scrollLeft, Math.max(0, this.layout.widestShaped - this.width + (this.lineNumbers ? 48 : 0)));
  }

  private readRect(): { left: number; top: number } {
    if (this.mapper) return { left: 0, top: 0 };
    if (this.rectStale || !this.rect) {
      const rect = this.element.getBoundingClientRect();
      this.stats.rectReads++; this.rect = { left: rect.left, top: rect.top }; this.rectStale = false;
    }
    return this.rect;
  }

  private listen(target: EventTarget, name: string, fn: EventListener, options?: AddEventListenerOptions): void {
    target.addEventListener(name, fn, options); this.cleanups.push(() => target.removeEventListener(name, fn, options));
  }
}
