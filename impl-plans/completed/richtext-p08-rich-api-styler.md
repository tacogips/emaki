# richtext-p08-rich-api-styler: richText() API, the type registry, style resolution, LineStyler, IME mapping and pending invalidation

- **Wave:** 3
- **dependsOn:** `richtext-p01-core-contracts-plugin`, `richtext-p03-rich-store`
- **Design:** §4 R2–R4, §4.1 items 1–2 and the IME paragraph, §5.2 conveniences, §5.5 `load`, §6.1–§6.2, §8.3 (markers), §8.4 (the interactive-canvas report), §10 (`emaki/rich` surface), §12 R2, R14 and R18
- **writePaths:**
  - `src/rich/styles.ts`
  - `src/rich/styler.ts`
  - `src/rich/invalidation.ts`
  - `src/rich/index.ts`
  - `test/rich/styler.test.ts`
  - `test/rich/invalidation.test.ts`
  - `test/rich/rich-text-api.test.ts`
  - `impl-plans/progress/richtext-p08-rich-api-styler.md`
  - `tmp/rich-text-20261125/richtext-p08-rich-api-styler` (artifact root)
- **sharedPaths:** none

## Intent and context

`richText()` is the host-facing entry point of the `emaki/rich` subpath. It owns:

- the format type registries (`defineInline`, `defineBlock`, `defineElement`)
- the `RichAttachment` passed to `createEditor`, which installs the store's extension and attaches to the `RichBridge`
- the `LineStyler` that turns store records plus specs into resolved per-line layout input
- marker evaluation and element content
- the pending-invalidation queue, mapped through transactions and flushed after layout remaps

Contracts: overview C1 (`LineStyler`, `RichBridge`, `RichAttachment`), C8 (the store, consumed) and C9 (produced).

## Non-goals

- No layout, rendering, view or editor edits.
- No data-model changes (those are p03; consume its API).
- No toolbar, and no built-in bold, list or other commands.

## File-level changes

### `src/rich/styles.ts`

- **`validateInlineStyle` and `validateBlockLayout`.** `fontSize` must be in [1, 400], `fontWeight` in [1, 1000] (or the strings), and `indent`, `spaceBefore` and `spaceAfter` in [0, 4000]. `lineSpacing` below 0.5 is clamped to 0.5; the design gives no reject rule, so record that decision in a comment. An invalid result produces a validation error.
- **`mergeInline(a, b)`.** Later definitions win per property.
- **`validateElementSize`.** `width` must be in (0, 4000] and `height` in (0, 10000]; `ascent` must be in [0, height] and defaults to `height`.

### `src/rich/styler.ts`, `createStyler(deps)`

`deps` contains the store, the registry, the bridge and the definition order.

- **`line(n, doc)`.**
  - Choose the records: when `doc === bridge.state.doc`, use `state.field(store.field)`. Otherwise use the composition mapping (below), cached per `doc` identity.
  - Collect the line's inline ranges and resolve each defined type's `style(value)` inside `bridge.readOnly`. Merge per position in type-definition order into sorted, non-overlapping `RichStyleSpan`s. Skip undefined types.
  - The block layout is the merge of the defined block types' `layout(value)` in definition order.
  - Elements: live records whose type is defined. `measure(maxWidth)` calls `spec.measure(value, { maxWidth })` under `readOnly` and validates the result.
  - A resolver that throws or returns an invalid value → `bridge.reportError(error)`, and that run or line falls back (the span is omitted, the block is `null`, the element is treated as plain text by not listing it). Never throw out of `line()`.
- **`block(n, doc)`** is the same block resolution only.
- **`markers(from, to, doc)`** calls `spec.marker(value, { line, state })` under `readOnly` for each line with a defined block type that has `marker`. The first non-null marker in definition order wins.
- **`elementContent(id)`** returns `{ type, pos, value, content: spec.content(value), interactive, label }` under `readOnly`. When `content.kind === 'canvas'` and `spec.interactive`, return `interactive: false` and report `Error('interactive applies to dom element content only')` once per element type.
- **Composition mapping** (§4.1 IME). With `range = bridge.compositionRange()` and `insertLen = doc.length − state.doc.length + (range.to − range.from)`, let `P = ChangeSet.of({ from: range.from, to: range.to, insert: doc.sliceString(range.from, range.from + insertLen) }, state.doc.length)`, and use `store.mapForPresentation(fields, P, doc)`. These records are never dispatched.
- **Element edges.** `elementEdges(from, to)`: for the committed doc, `[pos, pos + 1]` of the live, defined elements in range, sorted.

### `src/rich/invalidation.ts`, `createInvalidationQueue()`

- **Entries.** Each entry is `{ from, to }`.
- **`noteTransaction(tr, store)`** first maps every entry through `tr.changes` (from with assoc −1, to with assoc 1). When the field changed (`tr.startState.field !== tr.state.field`), it then appends `store.invalidationRanges(tr)`.
- **`add(from, to)`** appends an entry; it is used for `invalidate` and for define and dispose with the whole document.
- **`flush(doc, state, compositionRange, bridge)`.**
  - When `doc !== state.doc`, first map each entry through `P` (as in the styler).
  - Widen each entry to whole lines of `doc`, then call `bridge.invalidateLines(from, to)` once per merged line range, and clear the queue.
  - Entries are never discarded unflushed.

### `src/rich/index.ts`, `richText(options)`

- **Return value.** Returns a `RichText` that is itself the `RichAttachment` (C9), with `attachment` returning `this` and `wrap` set to `options.wrap ?? true`.
- **Extension.** `extension = store.extension`.
- **`attach(bridge)`.**
  - A second call throws `Error('Rich text is already attached')`.
  - It subscribes `bridge.onTransaction(tr => { store.noteTransaction(tr); queue.noteTransaction(tr, store) })` and requests a frame when entries were added.
  - It calls `bridge.setStyler(styler)` and `bridge.setElementEdges(styler.elementEdges)`.
- **`detach()`** unsubscribes and clears the styler and edges.
- **`flushInvalidations(doc)`** calls `queue.flush(...)`.
- **Definitions.**
  - `defineInline`, `defineBlock` and `defineElement` reject a duplicate active type with `RangeError`.
  - Each appends to the definition order and queues a whole-document invalidation plus a frame when attached.
  - The disposer removes the definition and queues the same invalidation.
  - The registry view passed to `createRichStore` reads these maps live: `isElementType`, and `isInclusive`, which is `spec.inclusive ?? true` and `true` when undefined.
- **Writes.**
  - `effects` is passed through from the store.
  - `set`, `setElement` and `setBlock` dispatch the effect through `bridge.dispatch`, and throw `Error('Rich text is not attached')` before attach.
  - `load(json)`: `const spec = store.loadSpec(bridge.state, json)` (validation throws first), then `bridge.dispatch(spec)`, then `bridge.resetHistory()`.
- **Queries.** `toJSON(state)`, `inlineAt`, `inlineIn`, `blockAt` and `elementAt` delegate to the store.
- **`invalidate(from = 0, to = doc.length)`** queues and requests a frame.
- **Type exports.** Re-export the public types from `./types`.

## Pitfalls

- **Merged spans.** The styler merges inline types only. Do not merge `block.text` into the spans: the layout applies it as the base (C1 comment).
- **Purity.** Resolvers are assumed pure. Never call them outside `bridge.readOnly`, and never cache across a definition change (definition changes invalidate the whole document).
- **No layout calls from `noteTransaction`.** Only queue (§4.1).
- **Definition order.** It is the order of `define*` calls, and it is also the inline merge precedence (§6.2).
- **Boundary.** No DOM in `src/rich` apart from types.

## Test cases

### `test/rich/styler.test.ts`

Use a fake bridge over `EditorCore` or `EditorState`.

- **Inline precedence.** Two inline types overlapping with conflicting `fontSize` → the later-defined type wins, and the spans are split at the overlap boundaries.
- **Block.** `defineBlock('heading', { layout: v => ({ text: { fontSize: 28 }, spaceBefore: 8 }) })` → `line()` returns that block and spans without `fontSize`.
- **Undefined type.** Its records are skipped. After `defineInline`, it appears.
- **Throwing resolver** → `reportError` is called and the span is omitted.
- **Invalid `fontSize: 0`** → `reportError` is called and it falls back.
- **Elements.** `measure` is validated (width 5000 → reported and skipped), and the ascent defaults to the height.
- **Markers.** An ordered-list marker using `ctx.line` → the texts are `1.`/`2.`. The marker is evaluated only for the requested lines.
- **`elementContent`.** Canvas content with `interactive: true` → `interactive: false`, with one report per type even across two calls.
- **IME mapping.** A composition range at the caret before an element, with a presentation doc containing a 2-character preedit → the element `pos` is shifted by 2 in `line()`, and the store field is unchanged.

### `test/rich/invalidation.test.ts`

- **Mapping.** An entry `[0,1)` on line 0, then a transaction editing line 1 → after flush, `invalidateLines` is called for line 0, at the mapped position, and the entry is not discarded.
- **Field change.** A format-only transaction → a line range for the affected line.
- **Mixed transaction.** A newline inserted at 0 plus a color on `[3,4)` → flush calls `invalidateLines(2, 2)`.
- **Composing flush** maps through `P`.

### `test/rich/rich-text-api.test.ts`

- **Attach.** A second `attach` throws. `set` before attach throws `Rich text is not attached`.
- **Duplicate type.** `defineInline` of the same type twice throws. After the disposer runs, redefining succeeds. Define and dispose queue a whole-document invalidation (`invalidateLines(0, lastLine)` on flush).
- **`load`.** It dispatches, then calls `resetHistory` (a spy). An invalid JSON load throws, and neither `dispatch` nor `resetHistory` is called.
- **Defaults.** `wrap` defaults to `true`. `richText({ wrap: 800 }).wrap === 800`. `rt.attachment === rt`.

## Verification

- `npx vitest run test/rich` → exit 0, including p03's `store.test.ts`.
- `npx tsc --noEmit` → exit 0, apart from siblings' in-flight files.
- `npx vitest run test/boundary.test.ts` → exit 0.

## Done criteria

- All cases pass.
- The C9 surface is exact.
- Hashes and exit codes are logged.
