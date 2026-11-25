# richtext-p05-input-edges: element edges, caret sides, row motion and pointer interception in core and input

- **Wave:** 1
- **dependsOn:** none
- **Design:** §7.6 (element edges, native fallback), §7.7 (caret side via `assoc`, `hitAt`, vertical motion), §9.3 (pointer delivery and consumption), §12 R15 and R18
- **writePaths:**
  - `src/core/editor-core.ts`
  - `src/input/keyboard.ts`
  - `src/input/accessibility.ts`
  - `src/input/input.ts`
  - `src/input/pointer.ts`
  - `test/input/rich-edges.test.ts`
  - `test/input/rich-fallback.test.ts`
  - `impl-plans/progress/richtext-p05-input-edges.md`
  - `tmp/rich-text-20261125/richtext-p05-input-edges` (artifact root)
- **sharedPaths:** none

## Intent and context

The input layer must behave correctly in rich mode without knowing anything about rich text. It gets three generic seams:

1. **Element edges** (`EditorCore.setElementEdges`): extra cluster boundaries that override grapheme segmentation.
2. **Optional bridge methods** for caret side and row-based vertical motion (`hitAt`, `verticalTarget`, `coordsAtPos(pos, side)`).
3. **A pointer interception hook** for plugin event listeners.

When no edges are set and the bridge lacks the new methods (plain mode, all existing tests), behavior is byte-for-byte unchanged. Contract: overview C4.

## Non-goals

- No layout, view or editor changes. `ViewHost` implements the new bridge methods in p07, and the editor wires `intercept` in p09.
- No change to Home and End, word motion, or the clipboard.

## File-level changes

### `src/core/editor-core.ts`

- **Bridge and core API.** Extend `SurfaceBridge` and add the `EditorCore` members exactly as in C4.
- **`isDispatching`** returns the private `dispatching` flag.
- **Element edges.**
  - `setElementEdges` stores the function.
  - `elementEdges(from, to)` returns `fn ? fn(from, to) : []`, with the result clamped to `[0, doc.length]`.
  - `dispose` clears it.
- **Coordinates and hit testing.**
  - `coordsAtPos(pos, side)` forwards to the bridge.
  - `hitAt` uses `bridge.hitAt` when present. Otherwise it maps `posAtCoords` to `{ pos, side: 1 }`, and returns `null` when the position is `null`.
- **`verticalTarget`** returns `undefined` when there is no bridge or the bridge lacks the method.

### `src/input/accessibility.ts`

- **`boundary(text, pos, bias, edges?)`.** If `edges` (text-local, sorted) contains `pos`, return `pos`. If `pos` lies inside a grapheme that contains an edge `e` with `start < e < end`, treat `e` as a boundary when snapping: bias −1 gives the largest boundary ≤ `pos` among `{start, edges in (start, pos]}`, and bias 1 gives the smallest ≥ `pos` among `{edges in [pos, end), end}`.
- **`readSelection` and `surroundingWindow`** take edges from `this.surface.elementEdges(window.start, window.end)`, translated to local offsets, and pass them to `boundary`.
- **`position()`** passes `this.surface.state.selection.main.assoc < 0 ? -1 : 1` as the side to `surface.coordsAtPos`. The `caretBox` path is unchanged.

### `src/input/input.ts`

In the native fallback splice (`input.ts:294-303`), compute local edges from `surface.elementEdges(old.start, old.end)` and pass them to both `boundary` calls. Nothing else changes.

### `src/input/keyboard.ts`

- **Boundary helpers.** `lineBoundary` and `boundaryAt` take an optional `edges` (absolute positions). They translate the edges to line-local offsets and forward them to `boundary`.
- **`KeyboardController`.** `delete` and the arrow-left/right path pass `this.surface.elementEdges(line.from, line.to)` for the affected line.
- **Vertical motion.**
  1. Before the legacy code, call `const target = this.surface.verticalTarget(s.head, s.assoc < 0 ? -1 : 1, backward ? -1 : 1)`.
  2. If `target === undefined`, run the legacy code unchanged.
  3. If `target === null`, keep the position. Still dispatch the current selection so that `scrollCaret` runs, matching the legacy edge behavior.
  4. Otherwise dispatch `EditorSelection.cursor(target.pos, target.side)`, or `EditorSelection.range(s.anchor, target.pos)` with Shift.

### `src/input/pointer.ts`

- **Hit testing.** Use `this.surface.hitAt(...)` instead of `posAtCoords` in `down` and `select`.
  - A collapsed click dispatches `{ selection: EditorSelection.cursor(pos, side) }`.
  - Range drags keep the existing anchor and head logic.
  - Pass `this.surface.elementEdges` for the line to `boundaryAt`.
- **`intercept`.**
  - In `down`, after the button and composition checks and after computing the hit, call `options.intercept?.('pointerdown', event, hit)`. If it returns `true`: `event.preventDefault()`, cancel nothing else, and return before any gesture or selection change.
  - Add `dblclick` and `contextmenu` listeners on the element that call `intercept` with a hit computed the same way. On `true`, call `preventDefault()`. A non-consumed `contextmenu` does nothing, so the native menu shows as today.
  - Remove the new listeners in `dispose` (the `listen` helper already does this).

## Pitfalls

- **Legacy signature compatibility.** `boundary` is also used by `surroundingWindow` and `pointer.ts`. `grep -rn "boundaryAt\|lineBoundary" src/vim` is currently empty; re-run it before editing. The new parameter must be optional and trailing. Do not edit `src/vim/**`.
- **Edge cases to get right.**
  - Delete at an element `pos` with U+FFFC U+0301 must remove `[pos, pos+1)`. Without edges, `lineBoundary(doc, pos + 1, 1)` would snap to `pos + 2`.
  - Backspace at `pos + 1` removes `[pos, pos+1)`.
- **Plain mode.** `EditorSelection.cursor(pos, 1)` changes the selection's `assoc`. In plain mode `hitAt` falls back to side 1, which matches the current default (assoc 0 rendering is identical). Existing tests must stay green; check `test/editor.test.ts` and `test/vim/**`.
- **Interception order.** Do not call `intercept` when `composing` is true or when `button !== 0` (`pointerdown`). Keep the `mousedown` `preventDefault` listener unchanged.
- **Vertical-motion edge case.** `verticalTarget` returning `null` at a document edge must not fall through to the legacy path.

## Test cases

### `test/input/rich-edges.test.ts`

Use the pattern of `test/input/vertical-motion.test.ts`: an `EditorCore`, a fake bridge and a `KeyboardController`.

- **Element edges with a combining mark.** Doc `'￼́x'`, `setElementEdges(() => [0, 1])`, caret at 0:
  - Delete → doc `'́x'`.
  - Undo; caret at 1; Backspace → doc `'́x'`.
- **Same doc without edges.** Delete at 0 removes 2 code units, as in the legacy behavior.
- **Arrow movement.** With edges, ArrowRight from 0 goes to 1. Without edges, it goes to 2.
- **Vertical target.**
  - The bridge returns `{ pos: 5, side: -1 }` → after ArrowDown, `head === 5` and `assoc === -1`.
  - With Shift → `anchor` is kept.
  - The bridge returns `null` → the head is unchanged.
  - The bridge without `verticalTarget` → the legacy result (the existing vertical-motion test values).
- **`hitAt` fallback.** `EditorCore.hitAt` without `bridge.hitAt` returns `{ pos: posAtCoords, side: 1 }`.
- **Pointer, using `PointerController` on a div with a fake bridge `hitAt` returning `{ pos: 3, side: -1 }`:**
  - A primary-button pointerdown → selection head 3 with `assoc === -1`.
  - With `intercept` returning `true` → the selection is unchanged and `defaultPrevented` is set.
  - A `contextmenu` event with `intercept` returning `false` → `defaultPrevented` is false.

### `test/input/rich-fallback.test.ts` (design §11)

Use an `InputController` with an `EditorCore`, an edges function returning the live element edges, and the native-fallback path: dispatch a non-cancelable `input` event after setting `textarea.value`.

- **Mark-only splice.** Doc `'￼́'`, edges `[0, 1]`, textarea value `'￼̀'` → the dispatched change is exactly `[1,2)` → `'̀'`, and the doc becomes `'￼̀'`. Assert through `core.onTransaction` that the change does not touch `[0,1)`.
- **Placeholder splice.** The value `'x́'` → the change includes `[0,1)`.
- **No edges.** The same first input without edges → the legacy grapheme-expanded splice `[0,2)`.

## Verification

- `npx vitest run test/input test/editor.test.ts test/vim` → exit 0. The new files pass, and every existing test passes unmodified.
- `npx tsc --noEmit` → exit 0, apart from siblings' in-flight files.
- `npx vitest run test/boundary.test.ts` → exit 0.

## Done criteria

- All cases pass.
- The C4 signatures are exact.
- `git diff 1af490a -- src/vim` is empty.
- The progress log records hashes and exit codes.
