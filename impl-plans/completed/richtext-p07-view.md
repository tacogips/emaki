# richtext-p07-view: rich bridge, caret visibility after the flush, height corrections, element widgets and the render-layer canvas

- **Wave:** 3
- **dependsOn:** `richtext-p01-core-contracts-plugin`, `richtext-p04-rich-layout`, `richtext-p05-input-edges`
- **Design:** §4.1 item 3 (caret after the flush), §7.5 (scroll anchoring), §7.7 (bridge, element geometry, consumers), §8.4, §9.4 (render layers), §12 R9 and R18
- **writePaths:**
  - `src/view/view-host.ts`
  - `src/view/widget-layer.ts`
  - `src/view/layer-canvas.ts`
  - `src/view/index.ts`
  - `test/view/rich-view.test.ts`
  - `impl-plans/progress/richtext-p07-view.md`
  - `tmp/rich-text-20261125/richtext-p07-view` (artifact root)
- **sharedPaths:** none

## Intent and context

`ViewHost` is the `SurfaceBridge` implementation and owns scrolling. It must:

- expose the rich `hitAt` and `verticalTarget` and side-aware `coordsAtPos` (C4, implemented on top of C5)
- defer rich caret visibility until after the layout flush
- apply height corrections for scroll anchoring

`WidgetLayer` must position element widgets from layout boxes, using real line and row heights. A new `LayerCanvas` hosts plugin render layers. Contract: overview C7. Editor wiring is p09.

## Non-goals

- No editor or frame wiring.
- No plugin-runtime changes (p01 provides `drawLayers`).
- No change to block and end-of-line widget semantics beyond the height fixes.

## File-level changes

### `src/view/view-host.ts`

- **Bridge object** (passed to `surface.attachBridge`):
  - `coordsAtPos(pos, side)` forwards `side` to `layout.coordsAtPos` before the existing scale rescale.
  - `hitAt(coords)` returns `layout.rich ? layout.hitAt(rescaled, view) : undefined`. Leave it off the object, or return a `posAtCoords`-equivalent with side 1, so that `EditorCore.hitAt`'s fallback behaves the same.
  - `verticalTarget(head, assoc, dir)`:
    - when `!layout.rich`, return `undefined`
    - otherwise `const target = layout.adjacentRow(head, assoc, dir)`
    - `null` → `null`
    - else `layout.hitInRow(target, layout.coordsAtPos(head, view, assoc)!.left − view.left − gutter + scrollLeft, view)`, in layout-x coordinates; document the conversion in a comment
- **Caret visibility.**
  - Add `private caretPending = false`.
  - In the `selectionSet` subscriber, if `layout.rich`, set `caretPending = true` and return. Otherwise call `keepCaretVisible()` as today.
  - `flushCaret()` runs `keepCaretVisible()` when `caretPending`, then clears it.
  - In rich mode, `keepCaretVisible` uses `layout.coordsAtPos(head, view, assoc)` for the row's top and bottom in document coordinates (add `scrollTop − view.top`), instead of `heightmap.lineTop` and `font.lineHeight`.
- **`localCaret()`** passes the head assoc as the side.
- **`applyHeightCorrections(corrections)`.** For each correction whose `line` is less than the first visible line (`heightmap.lineAtHeight(scrollTop).line`, computed before applying), add `delta` to `scrollTop`, clamp, and notify through `onViewportChange` once if anything changed.

### `src/view/widget-layer.ts`

- **`container` getter.**
- **`update()`** takes `inlines` and `guard` (C7).
  - Inline widgets are keyed by `id` and mounted with the same `process()` path (canvas reservation, hysteresis, version-gated draws).
  - Their position comes from `box` (viewport-local), converted to container coordinates: the container's left is the gutter, so `x = box.left − gutter` and the top is `box.top + scrollTop` in the `process` convention.
  - `wrapper.style.pointerEvents = interactive && content.kind === 'dom' ? 'auto' : 'none'`.
  - Toggle the `emaki-selected` class from `selected`.
  - Canvas `draw` and `version` calls run through `guard ?? (fn => fn())`.
- **Block and end-of-line positions.**
  - Block widgets below a line use `heightmap.lineTop(line) + layout.lineHeight(line)` instead of `font.lineHeight`.
  - End-of-line widgets use the last row: `coordsAtPos(line.to, view, -1)` top, with height `bottom − top`.

### `src/view/layer-canvas.ts` (new)

- **`LayerCanvas`** per C7.
  - Create a 2D canvas lazily on the first `update` with `count > 0`. Insert it into `host` before `before` (the widget container), with `position: absolute`, `pointer-events: none`, CSS size equal to the viewport, and a pixel size of `ceil(w × dpr)`. Reserve the pixels with `ledger.allocate('canvas', …)`, as `widget-layer.ts:38` does; when that fails, skip drawing.
  - Remove the canvas and release the reservation when `count` drops to 0, and in `dispose()`.
  - **Redraw** when `key` changed, `versions` differ from the last draw element-wise (`Object.is`), the dpr or size changed, or the previous draw returned `true` (animating).
  - **On redraw:** `ctx.setTransform(dpr, 0, 0, dpr, 0, 0)`, `clearRect`, then `animating = draw(ctx)`.

### `src/view/index.ts`

Add `export * from './layer-canvas';`.

## Pitfalls

- **No early geometry reads.** In rich mode the `selectionSet` subscriber runs before `layout.setText` and the flush. It must not read any geometry.
- **Plain mode.** Keep the immediate `keepCaretVisible` (existing tests in `test/editor.test.ts` depend on it).
- **`verticalTarget` in plain mode** must return `undefined`, never `null`, or plain keyboard motion breaks.
- **Inline widget ids.** They are strings: the caller prefixes them, for example `rich:<id>`. They must not collide with block widget ids (`owner\0key`).
- **Lazy `LayerCanvas`.** It must not create a canvas when there are no layers (design R2, zero cost).

## Test cases (`test/view/rich-view.test.ts`)

Use jsdom with a `ViewHost` over `EditorCore` and a `TextLayout`, a fake `LineStyler`, and a fake `FrameHost`, modeled on how `test/editor.test.ts` and `test/view/widget-layer.test.ts` build hosts.

- **Plain bridge.** Without a styler, `core.verticalTarget(...)` is `undefined` and `core.hitAt` matches `{pos, 1}`.
- **Rich `hitAt` and `verticalTarget`.** With a styler, `core.hitAt` returns side −1 at the right edge of a non-last row, and `verticalTarget` crosses `spaceAfter` to the next line's first row.
- **Caret deferral.** In rich mode, dispatching a selection does not change `scrollTop` until `flushCaret()`. After `flushCaret()` the caret row is visible. In plain mode it is immediate, as today.
- **Fixed-wrap scroll range (RT-P04, design §4 R4).** Use a rich styler, `layout.setWrapWidth(800)` and a long line, and shape it through `layout.visible`.
  - At view width 400, `scrollBy(10000, 0)` clamps `scrollPosition.left` to `widestShaped − textWidth`, a value > 0 that reaches the row end.
  - After `setViewport` resizes to width 900, the clamped maximum is smaller (0 when 800 fits).
  - Plain mode keeps the existing clamp (no styler, same result as today).
- **Height corrections.** `applyHeightCorrections([{ line: 0, delta: 30 }])` with the first visible line 5 → `scrollTop += 30`. With a correction at line 9 (below the first visible line) → unchanged.
- **Inline widgets.**
  - DOM content with `interactive: true` → the wrapper has `pointer-events: auto`.
  - Canvas content with `interactive: true` → `none`.
  - `selected: true` → class `emaki-selected`.
  - The box maps to the wrapper transform.
  - The DOM survives an update with a moved box (same element instance).
  - The canvas draw runs through `guard` (a spy).
- **Block widget below a rich line** with `lineHeight(line) = 60` → the top equals `lineTop + 60`.
- **`LayerCanvas`.**
  - `count 0` → no canvas element.
  - `count 1` → a canvas inserted before the container, and `draw` is called once.
  - The same key and versions → not redrawn.
  - A changed version → redrawn.
  - A draw returning `true` → redrawn next update.
  - `count 0` again → the canvas is removed and the ledger usage is released.

## Verification

- `npx vitest run test/view test/editor.test.ts test/input` → exit 0. Existing tests are unmodified.
- `npx tsc --noEmit` → exit 0, apart from siblings' in-flight files.

## Done criteria

- All cases pass.
- Plain-mode behavior is unchanged, which the existing suites prove.
- Hashes and exit codes are logged.
