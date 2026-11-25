# richtext-p09-editor-wiring: createEditor rich option, bridge, frame ordering, plugin events/commands/layers wiring, exports and end-to-end tests

- **Wave:** 4
- **dependsOn:** `richtext-p01-core-contracts-plugin`, `richtext-p02-heightmap`, `richtext-p03-rich-store`, `richtext-p04-rich-layout`, `richtext-p05-input-edges`, `richtext-p06-render`, `richtext-p07-view`, `richtext-p08-rich-api-styler`
- **Design:** §4 R2–R4, §4.1 (whole data flow), §7.7 (element hit geometry), §9 (wiring), §10 (public surface), §13 V1–V5
- **writePaths:**
  - `src/editor.ts`
  - `src/editor-frame.ts`
  - `src/index.ts`
  - `package.json`
  - `scripts/bundle-size.mjs`
  - `test/rich/editor-integration.test.ts`
  - `test/input/rich-ime.test.ts`
  - `impl-plans/progress/richtext-p09-editor-wiring.md`
  - `tmp/rich-text-20261125/richtext-p09-editor-wiring` (artifact root)
- **sharedPaths:** none

## Intent and context

All the pieces exist after wave 3. This plan connects them inside `createEditor` and `renderEditorFrame` in the exact order §4.1 requires, wires the plugin-host options and DOM events, exposes the public surface, and proves the whole flow end to end. Without `options.rich`, behavior must be identical to today's: no extension, no styler, no overlay canvas, and every existing editor, vim, board and diff test unchanged.

## Non-goals

- No changes to files owned by earlier plans. Defects go in the progress log as blockers.
- No example and no README.

## File-level changes

### `src/editor.ts`

- **Options and handle.**
  - `EditorOptions.rich?: RichAttachment`.
  - `EditorHandle.runCommand(id: string, args?: unknown): boolean` and `lineHeight(line: number): number`.
- **Construction.** When `rich` is set, add `rich.extension` to the `EditorCore` extensions.
- **Errors.** Define `const reportError = (e: unknown) => { (win as { reportError?: (e: unknown) => void }).reportError?.(e) ?? console.error(e) }`. Pass it as the runtime `onError: (_, e) => reportError(e)`; today the editor passes no `onError`.
- **Bridge.** After the layout, view, input and runtime exist, build the `RichBridge`:

  | Member | Implementation |
  | --- | --- |
  | `state` | getter on `core.state` |
  | `dispatch` | `core.dispatch` |
  | `onTransaction` | `core.onTransaction` |
  | `resetHistory` | `core.resetHistory()` |
  | `compositionRange` | `core.compositionRange` |
  | `requestFrame` | `scheduler?.invalidateText('annotations')` |
  | `setStyler` | `layout.setStyler` |
  | `setElementEdges(fn)` | `core.setElementEdges(fn)` and `layout.setElementEdges(fn)` |
  | `invalidateLines` | `layout.invalidateLines` |
  | `readOnly` | `runtime.readOnly` |
  | `reportError` | `reportError` |

  Then call `rich.attach(bridge)`.
- **Wrap width.** In `onViewport` (the scheduler option), when rich: `wrap === true` → `layout.setWrapWidth(max(1, viewWidth − gutter))`; a number → `layout.setWrapWidth(n)` once; `false` → `null`.
- **`onPresentation`.** In this order: `layout.setText(p.doc, p.changes)`, then `rich?.flushInvalidations(p.doc)`, then `view.flushCaret()`, then the existing revision and invalidate lines.
- **Runtime options:**
  - `dispatch: spec => core.dispatch(spec)`
  - `focus: () => input.focus()`
  - `isDispatching: () => core.isDispatching`
  - `addKeymap: (b, p) => core.addKeymap(b, p)`
  - `lineHeight: line => layout.lineHeight(line)`
- **Pointer events.** `PointerController` options gain `intercept: (type, event, hit) => runtime.hasListeners(type) && runtime.emit(type, buildHit(event, hit))`.
  - `buildHit` finds the element box under the pointer: `layout.elementBoxes(line, line, view.viewport)` for the hit line, where `x` and `y` are client coordinates converted through the view scale exactly as `ViewHost`'s bridge does.
  - It adds `{ id, type, pos, value, box, x: px − box.left, y: py − box.top }` using `rich`'s styler `elementContent(id)`, obtained from the `LineStyler` captured in `bridge.setStyler`.
- **Focus events.** Listen for `focus` and `blur` on `input.accessibility.textarea` and call `runtime.emit('focus', {})` and `runtime.emit('blur', {})`. Remove the listeners on destroy.
- **Overlay canvas.** `const layers = new LayerCanvas(host, ledger, layer.container)`.
- **Handle methods.** `runCommand: (id, args) => runtime.runCommand(id, args)` and `lineHeight: line => layout.lineHeight(line)`.
- **`destroy`.** Call `rich?.detach()` and `layers.dispose()` before `runtime.destroy()`.

### `src/editor-frame.ts`

- **`FrameParts`** gains `rich?: RichAttachment`, `styler?: LineStyler | null` and `layers: LayerCanvas`.
- **Frame order:**
  1. `p.rich?.flushInvalidations(p.input.presentation.doc)`. This must come before `p.input.flushBridge()`.
  2. `p.view.applyHeightCorrections(p.layout.takeHeightCorrections())`.
  3. The existing viewport and plugin steps.
  4. When rich, compute `markers = styler.markers(first, last, doc)` and pass `markers` and `cursorSide: selection.main.assoc < 0 ? -1 : 1` to `renderer.render`.
  5. Build `inlines` from `layout.elementBoxes(first, last, view)` and `styler.elementContent(id)`:
     - `id` is `` `rich:${id}` ``
     - `selected` is true when `selection.from <= pos && pos + 1 <= selection.to` with a non-empty selection
  6. Pass `inlines` and `guard: p.runtime.readOnly` to `layer.update`.
  7. Call `layers.update({ view, dpr, key: `${revision}:${heightmap.revision}:${view.scrollTop}:${view.scrollLeft}:${runtime.layerRevision}`, count: runtime.layerCount, versions: runtime.layerVersions(), draw: ctx => runtime.drawLayers(ctx, info) })`. Build `info` from the view, heightmap and layout per C1 `RenderLayerInfo`. Its `animating` result feeds `scheduler.setActive('layers', …)`.

### `src/index.ts`

- Add the type exports: `RichAttachment`, `CommandContext`, `CommandHandler`, `KeyBindingSpec`, `RenderLayerSpec`, `RenderLayerInfo`, `EditorEventMap`, `PointerHit`, `ElementHit`, `JsonValue`.
- Keep the existing exports.
- Do **not** export `richText` from `.`; it lives at `emaki/rich`.

### `package.json`

In `exports`, add `"./rich": "./src/rich/index.ts"`. Nothing else changes.

### `scripts/bundle-size.mjs`

In the `all` selection block (next to `./vim` and `./board`), add `entries['./rich'] = 'src/rich/index.ts'`.

## Pitfalls

- **Subscriber order.** The `ViewHost` subscriber still runs first. The `flushCaret` call in `onPresentation` is what makes rich caret visibility correct. Do not move `ViewHost` construction.
- **`onPresentation` frequency.** It fires on every update, including selection-only updates. `flushInvalidations` with an empty queue must be cheap, and plain mode must skip it entirely (`rich` is undefined).
- **IME textarea position.** `flushBridge` must run after the flush, or the textarea reads stale caret geometry.
- **Element hit coordinates.** They must use the same viewport-local origin as `elementBoxes` and `RenderLayerInfo`, after the scale conversion (§9.3). Interactive DOM content never reaches `intercept`, because its events do not hit the canvas.
- **Error reporting.** Use `reportError` and do not throw from the bridge.

## Test cases

### `test/rich/editor-integration.test.ts`

Use the `setup()` harness of `test/examples/showcase-plugins.test.ts` (`recordingGL`, `rasterizer`, mocked `getContext`, stepped `frameHost`), and create the editor with `rich: richText()` plus inline, block and element types defined in the test.

- **Warmed-cache repaint.**
  - Color-only `rt.set('color', …)` with no doc change → the next frame's `render` input or text instances carry the new color. Undo restores the old color.
  - (RT-P02 e) `rt.setBlock('align', lineStart, 'center')` with no doc or selection change → the row x of that line is greater on the next frame (via `layout.shape(n).rows[0].x` and the glyph quad positions).
- **Mixed shift-and-format.** `a\nb\nc`, one dispatch inserting `\n` at 0 together with a color effect on `[3,4)` → `b` is red on line 2, and `c` is not reshaped (spy on the `styler.line` calls for line 3). Undo and redo are exact. A heading on `b` updates `editor.lineHeight(2)`.
- **Retained-line hit.** After that dispatch, `core.hitAt` on `c`'s row returns 5 or 6. (RT-P02 f) `core.coordsAtPos(5)` has a top within `[lineTop(3), lineTop(3) + lineHeight(3))`, translated to viewport coordinates.
- **Caret after flush.** A dispatch inserting a tall heading line before the caret and moving the selection far below → after the dispatch, `editor.scrollTop` brings the caret row into view. A spy proves that `keepCaretVisible` ran after `flushInvalidations`.
- **Pending remeasure survives an unrelated edit.** Change an image's `measure` result, call `rt.invalidate(pos, pos + 1)`, dispatch an edit on line 1, then step a frame → the inline widget box has the new width.
- **Commands, keymap and guard end to end.**
  - A plugin registers `x` and `keymap([{ key: 'Mod-b', command: 'x' }])`. A keydown `Mod-b` on the bridge textarea runs `x`, which dispatches.
  - `editor.runCommand('x')` → `true`.
  - `runCommand` from a plugin `frame` hook → `false`.
  - (RT-P02 a) A host `editor.onUpdate` callback calls `editor.runCommand('x')`. Expected:
    - it returns `false` and the handler spy is not called
    - the doc is unchanged
    - `win.reportError` (spied, or `console.error` as the fallback) receives `Command rejected during a read-only phase: x`
    - both the calling host and the owning plugin stay attached
    - a later `editor.runCommand('x')` outside the callback returns `true`
- **Pointer element hit.** A canvas element with a 12px left toggle region, in a wrapped row and after a scroll:
  - A click at `x < 12` → the listener receives `element.x < 12` and consumes the event, and the selection is unchanged. (RT-P02 b) The consuming listener calls `host.runCommand('toggle', element.pos)`. That command dispatches `rt.effects.element(type, pos, !value)`, and `rt.elementAt(editor.state, pos).value` flips, which shows that commands started from listeners are allowed to dispatch.
  - A click at `x > 12` → not consumed, and the caret is placed at `{ pos, side }`.
- **(RT-P02 c) Interactive DOM element.** An inline element whose DOM content contains a `<button>` with a click spy, registered with `interactive: true`:
  - its wrapper has `pointer-events: auto`
  - a `click` dispatched on the button reaches the button's handler
  - the plugin `pointerdown` listener spy is never called
- **(RT-P02 d) Canvas element with `interactive: true`.** The same 12px-toggle canvas element, registered with `interactive: true`:
  - its wrapper has `pointer-events: none`
  - the consumed result (x < 12) and the fallback result (x > 12) are identical to the non-interactive case
  - across two stepped frames, the error path is called exactly once with `interactive applies to dom element content only`
- **`contextmenu` listener** receives a `PointerHit`.
- **Render layer.** `layerCount` 0 → no `.emaki-widget-layer` sibling canvas is created. A registered layer → `draw` is called with `info.lineHeight(0)` equal to `editor.lineHeight(0)`.
- **Plain editor.** No `rich` option → `host` contains no overlay canvas, and `editor.lineHeight(0) === font.lineHeight`.

### `test/input/rich-ime.test.ts` (design §11)

On the line `ab` + element + styled `cd`, with the caret after `b`:

- During a multi-character `compositionupdate`, the element box (from `layout.elementBoxes`) and the styled suffix move right by the preedit width, and the suffix keeps its style.
- `compositionend` with empty data (cancel) restores the geometry.
- Commit produces the same geometry from committed state.
- `rt.toJSON(state)` never contains transient records, and `undoDepth` increments only by the commit.

## Verification

- `npx vitest run test/rich test/input test/editor.test.ts test/examples test/board test/vim test/diff` → exit 0.
- `npm run check` → exit 0.
- `npx vitest run` → exit 0. Record the total count, which must be at or above the preflight count.
- `node scripts/bundle-size.mjs --out tmp/rich-text-20261125/richtext-p09-editor-wiring/bundle.json` → exit 0, and the output lists `./rich`.

## Done criteria

- All cases pass and the full suite is green.
- `git diff 1af490a -- package.json` adds only the `./rich` export line.
- Hashes and exit codes are logged.
