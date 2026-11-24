import { GlyphAtlas, type CanvasFactory } from './atlas';
import { ResourceLedger, RESOURCE_LIMITS } from './resources';

/**
 * One WebGL2 context shared by many editors. Browsers cap live WebGL contexts per page (about 16), so
 * surfaces that host many editors at once render each of them through a single offscreen context and
 * hand the finished frame to the editor's own canvas. The editors also share one glyph atlas, so text
 * that several of them show is rasterized and uploaded once.
 *
 * With `OffscreenCanvas` the frame is transferred without a copy (`mode: 'bitmap'`, shown through a
 * `bitmaprenderer` context). Otherwise it is copied into a 2D canvas (`mode: 'copy'`).
 */
export interface SharedGl {
  readonly canvas: HTMLCanvasElement | OffscreenCanvas;
  readonly gl: WebGL2RenderingContext | null;
  readonly mode: 'bitmap' | 'copy';
  /**
   * Prepare the drawing buffer for a target of this many device pixels and return the target's bottom
   * edge in GL window coordinates. Bitmap mode sizes the buffer exactly; copy mode only ever grows it
   * and places the target in the top-left corner.
   */
  begin(width: number, height: number): number;
  /** A function that moves the frame just drawn into `target`, or null when `target` cannot show it. */
  presenter(target: HTMLCanvasElement): (() => void) | null;
  /** The glyph atlas shared by every renderer on this context; recreated after a context loss. */
  atlas(createCanvas?: CanvasFactory): GlyphAtlas;
  dispose(): void;
}

/** Copy mode keeps the largest width and height it has seen, but never more pixels than this beyond the current target. */
const COPY_BUFFER_PIXELS = RESOURCE_LIMITS.canvasPixels;
const ATTRIBUTES = { alpha: true, antialias: false, depth: false, stencil: false } as const;

/** Wrap an existing canvas and context. `createSharedGl` is the usual entry; this one serves tests and custom hosts. */
export function wrapSharedGl(canvas: HTMLCanvasElement | OffscreenCanvas, gl: WebGL2RenderingContext | null, mode: SharedGl['mode']): SharedGl {
  let atlas: GlyphAtlas | null = null; let disposed = false;
  const lost = () => { atlas?.contextLost(); atlas = null; };
  canvas.addEventListener('webglcontextlost', lost);
  return {
    canvas, gl, mode,
    begin(width, height) {
      if (mode === 'bitmap') {
        if (canvas.width !== width) canvas.width = width;
        if (canvas.height !== height) canvas.height = height;
        return 0;
      }
      // A wide target followed by a tall one must not add up to a buffer far larger than either.
      const grownWidth = Math.max(canvas.width, width), grownHeight = Math.max(canvas.height, height);
      const fits = grownWidth * grownHeight <= Math.max(COPY_BUFFER_PIXELS, width * height);
      const nextWidth = fits ? grownWidth : width, nextHeight = fits ? grownHeight : height;
      if (canvas.width !== nextWidth) canvas.width = nextWidth;
      if (canvas.height !== nextHeight) canvas.height = nextHeight;
      return canvas.height - height;
    },
    presenter(target) {
      if (mode === 'bitmap') {
        const context = target.getContext('bitmaprenderer');
        if (context) return () => context.transferFromImageBitmap((canvas as OffscreenCanvas).transferToImageBitmap());
        // No bitmap renderer on this target: fall through and copy from the offscreen canvas instead.
      }
      const context = target.getContext('2d'); if (!context) return null;
      return () => {
        const { width, height } = target;
        context.globalCompositeOperation = 'copy';
        context.drawImage(canvas, 0, 0, width, height, 0, 0, width, height);
      };
    },
    atlas(createCanvas) {
      if (!gl || disposed) throw new Error('Shared WebGL context unavailable');
      // Its own ledger: the atlas outlives any one editor, so no editor's budget should carry it.
      return atlas ??= new GlyphAtlas(gl, new ResourceLedger(), createCanvas);
    },
    dispose() {
      if (disposed) return; disposed = true;
      canvas.removeEventListener('webglcontextlost', lost);
      atlas?.dispose(); atlas = null; canvas.width = 0; canvas.height = 0;
    },
  };
}

/** `mode: 'copy'` forces the 2D-canvas path even where bitmap transfer is available. */
export function createSharedGl(doc: Document = document, options: { mode?: SharedGl['mode'] } = {}): SharedGl {
  const Offscreen = doc.defaultView?.OffscreenCanvas;
  if (options.mode !== 'copy' && Offscreen && 'transferToImageBitmap' in Offscreen.prototype) {
    try {
      const canvas = new Offscreen(1, 1), gl = canvas.getContext('webgl2', ATTRIBUTES);
      if (gl) return wrapSharedGl(canvas, gl, 'bitmap');
    } catch { /* fall through to the copy path */ }
  }
  const canvas = doc.createElement('canvas'); canvas.width = 1; canvas.height = 1;
  let gl: WebGL2RenderingContext | null = null;
  try { gl = canvas.getContext('webgl2', ATTRIBUTES) as WebGL2RenderingContext | null; } catch { gl = null; }
  return wrapSharedGl(canvas, gl, 'copy');
}
