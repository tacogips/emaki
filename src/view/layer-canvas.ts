import type { LayoutViewport } from '../layout/layout';
import type { ResourceLedger, Reservation } from '../render/resources';

export class LayerCanvas {
  private canvas: HTMLCanvasElement | null = null;
  private reservation: Reservation | null = null;
  private key: string | null = null;
  private versions: readonly unknown[] = [];
  private width = 0; private height = 0; private dpr = 0; private animating = false;
  constructor(private host: HTMLElement, private ledger: ResourceLedger, private before: Element) {}
  dispose(): void { this.canvas?.remove(); this.canvas = null; this.reservation?.release(); this.reservation = null; this.key = null; this.animating = false; }
  update({ view, dpr, key, count, versions, draw }: { view: LayoutViewport; dpr: number; key: string; count: number; versions: readonly unknown[]; draw(ctx: CanvasRenderingContext2D): boolean }): { animating: boolean } {
    if (!count) { this.dispose(); return { animating: false }; }
    const width = view.width, height = view.height;
    const resized = !this.canvas || width !== this.width || height !== this.height || dpr !== this.dpr;
    if (resized) {
      this.dispose();
      const pw = Math.ceil(width * dpr), ph = Math.ceil(height * dpr);
      const reservation = this.ledger.allocate('canvas', pw * ph * 4, { width: pw, height: ph });
      if (!reservation) return { animating: false };
      const canvas = document.createElement('canvas'); canvas.width = pw; canvas.height = ph;
      Object.assign(canvas.style, { position: 'absolute', left: '0px', top: '0px', pointerEvents: 'none', width: `${width}px`, height: `${height}px` });
      this.host.insertBefore(canvas, this.before); this.canvas = canvas; this.reservation = reservation;
      this.width = width; this.height = height; this.dpr = dpr;
    }
    const changed = resized || key !== this.key || versions.length !== this.versions.length || versions.some((v, i) => !Object.is(v, this.versions[i]));
    if (changed || this.animating) {
      const ctx = this.canvas!.getContext('2d');
      if (!ctx) { this.dispose(); return { animating: false }; }
      ctx.setTransform(dpr, 0, 0, dpr, 0, 0); ctx.clearRect(0, 0, width, height);
      this.animating = draw(ctx); this.key = key; this.versions = [...versions];
    }
    return { animating: this.animating };
  }
}
