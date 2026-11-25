# Design: note board (`emaki/board`)

**Status.** Implemented.

**Scope.** A new `emaki/board` entry (`src/board/`), three additions to the editor that the board needs (`sharedGl`, `scale`/`setScale`, `inputAnchor`), one input fix (touch tap focus), the `examples/board` demo, tests and README.

## 1. Goal

An infinite canvas in the style of Flowith or slashspace: several editor and viewer notes on one surface, panned and zoomed with mouse, wheel, trackpad and touch, with notes moved and resized by dragging. The board is part of emaki so hosts do not reimplement the parts that depend on editor internals.

**Non-goals.** Connectors between notes, multi-selection, minimap, note virtualization, and non-editor note content.

## 2. What blocked this before

| Problem | Cause | Decision |
| --- | --- | --- |
| More than about 16 notes lose their canvases. | Each editor created its own WebGL2 context, and browsers cap live contexts per page. | D1: shared context. |
| Clicks land on the wrong character when the surface is zoomed. | Hit testing subtracted the host's client rectangle but ignored CSS scale; the viewport size was read from the scaled rectangle. | D2: editor scale. |
| Text is blurry when zoomed in. | The canvas was rasterized at the device pixel ratio only. | D2. |
| The IME candidate window appears in the wrong place. | The hidden textarea uses `position: fixed`, which is relative to a transformed ancestor rather than the viewport. | D3: host anchoring. |
| A click after the surface moved hit-tests against a stale rectangle. | `ViewHost` refreshed its cached rectangle in a bubble-phase `pointerdown` listener on the host, after the canvas's own listener had already run. | The listener now runs in the capture phase. |
| A touch tap focuses the editor and immediately loses focus. | The compatibility `mousedown` after the tap moved focus to the page. This also affected plain editors. | The canvas cancels `mousedown`. |

## 3. Decisions

**D1. One WebGL context for all notes (`createSharedGl`, `EditorOptions.sharedGl`).** `CanvasRenderer` takes `shared?: SharedGl`. Each renderer keeps its own program and buffers inside the shared context and sets all the state it needs at the start of `render`, so renderers do not interfere. `SharedGl` owns presentation (`presenter`) and one glyph atlas (`atlas`) with its own resource ledger. Atlas cells are keyed by raster scale, so a renderer on a shared atlas does not reset it when its scale changes; stale cells are reclaimed when the atlas fills. Renderers already rebuild when the atlas generation changes, which covers a reset caused by another editor. After drawing, the frame goes to the editor's visible canvas:

- `bitmap` mode (default where `OffscreenCanvas.transferToImageBitmap` exists): the shared canvas is sized to the target, and the frame is transferred to a `bitmaprenderer` context without a copy.
- `copy` mode (fallback): the shared buffer only grows; the target is drawn in its top-left corner under a scissor and copied with `drawImage` into a 2D canvas.

Measured on an Apple M4 (Metal, headless Chromium), typing in a board note costs the same frame work as an editor with its own context (p50 0.5 to 1ms for both). Alternatives rejected: drawing every note into one full-board canvas (requires rewriting the renderer around multiple viewports and loses DOM z-order between notes and widgets), and unmounting off-screen editors to stay under the cap (loses undo history and still fails with 16 visible notes).

**D2. Editors know their CSS scale (`EditorOptions.scale`, `EditorHandle.setScale(scale, { rasterize })`).** The board zooms with `transform: scale()` on a world element. The editor converts client coordinates through the scale in `ViewHost`'s bridge, divides wheel distances by it, and reads its viewport in unscaled layout pixels. Glyph rasterization uses `devicePixelRatio × scale`. Changing the raster scale invalidates the glyph atlas, so `rasterize: false` updates geometry only; the board passes it during a gesture and re-rasterizes visible notes 140ms after the zoom settles, and off-screen notes when they come into view.

**D3. `inputAnchor: 'host'`.** The textarea is positioned absolutely inside the host at the caret's host-local position. The default stays `'viewport'` so existing mobile keyboard clamping is unchanged.

**D4. Gesture ownership.** The board listens on its root element.

- Wheel is handled in the capture phase: Ctrl/Cmd+wheel zooms, wheel over the focused note's body is left to the editor, everything else pans.
- Mouse: background drag pans, header drag moves, corner drag resizes, drags in a note body belong to the editor, middle-button drag pans from anywhere.
- Touch: two fingers pinch-zoom from anywhere. One finger on a note body pans if it moves more than 8px within 450ms (before the editor's 500ms long-press); the board then sends the editor a `pointercancel` to end its pending gesture. After a long-press the editor owns the gesture, which the board detects from `defaultPrevented` on the move.
- A touch or pen pan coasts after release with exponential decay.

**D5. Styling.** Inline styles through the CSSOM only (strict-CSP safe, as in the rest of `src/`), with `--emaki-board-*` custom properties for theming.

**D6. Pixel snapping.** Note rectangles are rounded to whole world pixels, and the world translation is rounded to device pixels, so canvases are not resampled at zoom 1.

## 4. Performance review

Profiling 45 notes (5 seeded plus 40 added at once) on an Apple M4 found three costs, all in the render path rather than the board:

| Finding | Fix | Add 40 notes (main-thread busy) | Zoom settle |
| --- | --- | --- | --- |
| First version: an atlas per note, re-rasterized by every note on each zoom; `gl.getError()` after each canvas resize and atlas reset blocked on all pending GPU work. | — | 2485ms | 1364ms, one 1.3s frame |
| | Shared atlas; no atlas reset on scale change; no `getError` on resize in shared mode. | 257ms | 122ms, one 100 to 200ms frame |
| Each new atlas cell was uploaded from a GPU-backed 2D canvas, forcing a readback per cell. | The atlas staging canvas is CPU-backed (`willReadFrequently`). Screenshots before and after are pixel-identical. This also applies to plain editors. | 263ms | 45ms, no frame over 24ms |
| All visible notes re-rasterized in one frame. | Six notes per frame, active note first. | | |

Each atlas was at least 4MB of texture, so 45 notes held 180MB or more; the shared atlas is capped at 16MB in total.

Panning, zooming and moving a note cost under 0.3ms of script per event with 45 notes. Copy mode measured faster than bitmap mode in batches on Chromium, but it depends on the 2D canvases being GPU-backed, which browsers do not guarantee for small canvases, so bitmap stays the default.

Known remaining costs: each note still compiles its own shader program (about 1ms per note) and allocates its own buffers, and every note's editor stays mounted.

## 5. External review (GPT-6.2 Astra)

A read-only review of the working tree reported 15 findings. All were checked against the code.

| Finding | Outcome |
| --- | --- |
| Idle notes stay blank after the shared context is restored (also true of a single idle editor). | Fixed: the editor requests a frame when the GPU status kind changes. |
| The shared atlas key omitted line height and baseline, so notes with different font metrics could receive each other's cells. | Fixed: both are in the key. |
| The copy-mode buffer kept the largest width and height independently and could grow far beyond any target. | Fixed: bounded to 4 million pixels beyond the current target. |
| Removing a note from inside an `active` listener removed the wrong note and orphaned an editor. | Fixed: the note is detached before listeners run. |
| A handle kept after removal could delete a new note that reused its id. | Fixed: handles check that they are still attached. |
| Automatic ids collided with restored `note-N` ids. | Fixed. |
| A failing initial note left the board's DOM, listeners and editors behind. | Fixed: construction rolls back. |
| Cached editor coordinates were stale after a pan or note move. | Fixed: `EditorHandle.notifyMoved`. |
| A second finger did not turn a header drag or resize into a pinch. | Fixed. |
| Removing a note during a touch on it left a stale gesture; releases outside the board were missed. | Fixed: touches in the removed note are dropped, and release is observed on the window. |
| Bitmap mode gave up when a target had no `bitmaprenderer` context. | Fixed: that target copies through a 2D context. |
| Each pinch move applied the viewport twice. | Fixed: one combined update. |
| Gesture tests dispatched to the note body, not the editor's canvas. | Fixed: they now go through the canvas and assert the editor's selection. |
| Board-wide `editor` defaults share one object between notes, which is wrong for stateful providers. | Documented; per-note options already exist. |
| The shared atlas's 1MiB upload allowance resets per note rather than per animation frame. | Not changed: uploads are now from memory and the settle is limited to six notes per frame. |

## 6. Verification

- Unit tests: `test/board/board.test.ts`, `test/render/shared-gl.test.ts`, and the `scaled hosts` cases in `test/editor.test.ts`.
- Browsers: headless Chromium, WebKit and Firefox (Playwright) against `examples/board`, all passing:
  - hit testing and typing at zoom 0.5, 1, 1.6 and 2.5;
  - the hidden input element (which anchors the IME candidate window) sits on the caret at each of those zooms, within one character width, with its height scaled;
  - wheel pan, Ctrl+wheel zoom, background drag, header drag, corner resize;
  - a touch tap focuses the note and typing follows;
  - 35 notes painted through one context. With `?shared=0` the same 35 notes lose contexts in Chromium, as expected.
- Chromium only (CDP touch injection): swipe over a note body with inertia, and two-finger pinch.
- Two defects found by the cross-browser run, both also present in plain editors, are fixed:
  - Firefox: after the first click the input element stayed at its initial position, because the `select` event that follows the first focus consumed the dirty flag before the frame repositioned it.
  - All browsers: a click exactly on the caret landed on the hidden input element instead of the canvas and reset the selection. The element no longer takes pointer events.
- Not verified: a physical touch device, Safari's trackpad pinch (`gesturechange`), multi-touch outside Chromium, and the IME candidate window itself (only the element that positions it).
