# rich-text-20261125: generic rich-text extension points (design revision 7)

**Source of truth:** `design-docs/specs/design-rich-text-extension-points.md` (revision 7, accepted in comm-021019), together with the defaults in `design-docs/user-qa/rich-text-qa.md` (#1–#7).

**Base:** local `main` at `1af490a4899036f037c27d260a62e5d800ca8830`. Do not integrate `origin/main`. Do not push. Serial finalization makes one local commit.

**User intent.** A host must be able to build a canvas-editor-like rich text editor on emaki purely through plugins and host-defined formats. That requires:

- metric-affecting inline formats
- block formats
- inline and block elements
- undoable, serializable format data
- commands, key bindings, events and render layers
- soft wrap

emaki itself gains no toolbar, rich-text document model or bold/italic/table commands. Everything is opt-in through `createEditor(host, { rich: richText(...) })`, and without it the plain monospace path must behave byte-for-byte as today.

## Plans, waves and the DAG

| Wave | planId | dependsOn | Owns (summary) |
| --- | --- | --- | --- |
| 1 | `richtext-p01-core-contracts-plugin` | – | `src/types.ts`, `src/plugin/runtime.ts`, `test/plugin/commands.test.ts` |
| 1 | `richtext-p02-heightmap` | – | `src/layout/heightmap.ts`, `test/layout/heightmap.test.ts` |
| 1 | `richtext-p05-input-edges` | – | `src/core/editor-core.ts`, `src/input/{keyboard,accessibility,input,pointer}.ts`, `test/input/rich-edges.test.ts`, `test/input/rich-fallback.test.ts` |
| 2 | `richtext-p03-rich-store` | p01 | `src/rich/types.ts`, `src/rich/store.ts`, `src/rich/history-adapter.ts`, `test/rich/store.test.ts` |
| 2 | `richtext-p04-rich-layout` | p01, p02 | `src/layout/layout.ts`, `src/layout/rich-flow.ts`, `test/layout/rich-layout.test.ts` |
| 3 | `richtext-p06-render` | p01, p04 | `src/render/{text-pass,decoration-pass,renderer,types}.ts`, `test/render/rich-glyphs.test.ts` |
| 3 | `richtext-p07-view` | p01, p04, p05 | `src/view/{view-host,widget-layer,layer-canvas,index}.ts`, `test/view/rich-view.test.ts` |
| 3 | `richtext-p08-rich-api-styler` | p01, p03 | `src/rich/{styles,styler,invalidation,index}.ts`, `test/rich/{styler,invalidation,rich-text-api}.test.ts` |
| 4 | `richtext-p09-editor-wiring` | p01–p08 | `src/editor.ts`, `src/editor-frame.ts`, `src/index.ts`, `package.json`, `scripts/bundle-size.mjs`, `test/rich/editor-integration.test.ts`, `test/input/rich-ime.test.ts` |
| 5 | `richtext-p10-example` | p09 | `examples/rich-text/`, `examples/index.html`, `vite.config.ts`, `test/examples/rich-text.test.ts` |
| 5 | `richtext-p11-readme` | p09 | `README.md` |

Each plan also owns `impl-plans/progress/<planId>.md` and its evidence root `tmp/rich-text-20261125/<planId>` (an artifact root).

## Pinned cross-plan contracts

Signatures are pinned here and must not be changed by dependents. A defect in a contract is logged as a blocker in the discovering plan's progress file and repaired serially.

### C1 (owner p01, `src/types.ts`; additive only)

```ts
export type JsonValue = null | boolean | number | string | JsonValue[] | { [key: string]: JsonValue };
export interface RichInlineStyle { fontFamily?: string; fontSize?: number; fontWeight?: number | 'normal' | 'bold'; fontStyle?: 'normal' | 'italic';
  color?: Rgba; highlight?: Rgba; underline?: { color?: Rgba }; strike?: { color?: Rgba }; baselineShift?: number }
export interface RichBlockLayout { text?: RichInlineStyle; align?: 'left' | 'center' | 'right' | 'justify'; indent?: number;
  spaceBefore?: number; spaceAfter?: number; lineSpacing?: number; background?: Rgba }
export interface RichStyleSpan { from: number; to: number; style: RichInlineStyle }        // absolute positions in the doc passed to line(); sorted, non-overlapping, inline formats already merged in definition order (block text NOT merged in)
export interface RichElementInput { id: number; type: string; pos: number; display: 'inline' | 'block';
  measure(maxWidth: number): { width: number; height: number; ascent: number } }     // already validated; ascent defaulted to height
export interface RichLineInput { block: RichBlockLayout | null; spans: readonly RichStyleSpan[]; elements: readonly RichElementInput[] }
export interface RichMarker { line: number; text: string; style?: RichInlineStyle }
export interface RichElementContent { type: string; pos: number; value: JsonValue; content: WidgetContent; interactive: boolean; label?: string }
export type ElementEdges = (from: number, to: number) => readonly number[];          // sorted edge positions (pos and pos+1 of live elements) in [from, to]
export interface LineStyler {
  line(line: number, doc: Text): RichLineInput;                 // doc = the presentation document being shaped
  block(line: number, doc: Text): RichBlockLayout | null;       // cheap; used for height estimates
  markers(fromLine: number, toLine: number, doc: Text): readonly RichMarker[];
  elementContent(id: number): RichElementContent | null;
}
export interface RichBridge {
  readonly state: EditorState; dispatch(spec: TransactionSpec): void;
  onTransaction(cb: (tr: Transaction) => void): () => void; resetHistory(): void; compositionRange(): Range | null;
  requestFrame(): void; setStyler(styler: LineStyler | null): void; setElementEdges(fn: ElementEdges | null): void;
  invalidateLines(fromLine: number, toLine: number): void; readOnly<T>(fn: () => T): T; reportError(error: unknown): void;
}
export interface RichAttachment {
  readonly extension: Extension; readonly wrap: boolean | number;
  attach(bridge: RichBridge): void;        // second call throws Error('Rich text is already attached')
  flushInvalidations(doc: Text): void;     // editor calls it after layout.setText(p.doc) and first in every frame
  detach(): void;                          // editor destroy
}
export interface CommandContext { readonly state: EditorState; dispatch(spec: TransactionSpec): void; focus(): void }
export type CommandHandler = (ctx: CommandContext, args?: unknown) => boolean;
export interface KeyBindingSpec { key: string; command: string; args?: unknown }
export interface ElementHit { id: number; type: string; pos: number; value: JsonValue; box: { left: number; top: number; width: number; height: number }; x: number; y: number }
export interface PointerHit { event: MouseEvent; pos: number | null; side: -1 | 1; element?: ElementHit }
export interface EditorEventMap { pointerdown: PointerHit; dblclick: PointerHit; contextmenu: PointerHit; focus: Record<string, never>; blur: Record<string, never> }
export interface RenderLayerInfo { width: number; height: number; dpr: number; frameMs: number; scrollTop: number; scrollLeft: number; gutter: number;
  contentHeight: number; fromLine: number; toLine: number; lineTop(line: number): number; lineHeight(line: number): number }
export interface RenderLayerSpec { draw(ctx: CanvasRenderingContext2D, info: RenderLayerInfo): boolean | void; version?(): unknown }
// PluginHost gains (required members):
//   command(id: string, run: CommandHandler): () => void; runCommand(id: string, args?: unknown): boolean;
//   keymap(bindings: readonly KeyBindingSpec[], precedence?: 'highest' | 'default'): () => void;
//   on<K extends keyof EditorEventMap>(type: K, listener: (event: EditorEventMap[K]) => boolean | void): () => void;
//   renderLayer(spec: RenderLayerSpec): () => void; lineHeight(line: number): number;
```

### C2 (owner p01, `src/plugin/runtime.ts`, the `PluginRuntime` additions)

- **New `Options` fields, all optional so existing call sites compile:**
  - `dispatch?(spec: TransactionSpec): void`
  - `focus?(): void`
  - `isDispatching?(): boolean`
  - `addKeymap?(bindings: readonly { key: string; run(): boolean }[], precedence: 'highest' | 'default'): () => void`
  - `lineHeight?(line: number): number`
- **New methods:**
  - `runCommand(id: string, args?: unknown): boolean`
  - `emit<K extends keyof EditorEventMap>(type: K, event: EditorEventMap[K]): boolean` (true when consumed)
  - `hasListeners(type: keyof EditorEventMap): boolean`
  - `drawLayers(ctx: CanvasRenderingContext2D, info: RenderLayerInfo): boolean` (true while animating)
  - `readonly layerCount: number`
  - `readonly layerRevision: number`
  - `layerVersions(): readonly unknown[]`
  - `readOnly<T>(fn: () => T): T`

### C3 (owner p02, `src/layout/heightmap.ts`)

- `setTextHeights(entries: readonly { line: number; height: number }[]): void` replaces all text-height entries. Entries equal to `lineHeight` are ignored, and the revision is bumped only on an actual change.
- `textHeight(line: number): number` returns the entry, or `lineHeight` when there is none.
- `lineTop`, `totalHeight` and `lineAtHeight` include text heights, and the `'text'` region spans `textHeight(line)`.

### C4 (owner p05, `src/core/editor-core.ts`)

- **`SurfaceBridge`:**
  - `coordsAtPos(pos: number, side?: -1 | 1): Rect | null` (the parameter is optional)
  - optional `hitAt?(coords: { x: number; y: number }): { pos: number; side: -1 | 1 } | null`
  - optional `verticalTarget?(head: number, assoc: -1 | 1, dir: -1 | 1): { pos: number; side: -1 | 1 } | null | undefined`. `undefined` means "not rich; use the legacy path", and `null` means "at a document edge; stay".
- **`EditorCore` gains:**
  - `coordsAtPos(pos, side?)`
  - `hitAt(coords): { pos: number; side: -1 | 1 } | null`, falling back to `posAtCoords` with side 1
  - `verticalTarget(head, assoc, dir)`, which forwards and returns `undefined` when the bridge lacks it
  - `setElementEdges(fn: ElementEdges | null): void`
  - `elementEdges(from: number, to: number): readonly number[]`, empty when unset
  - `get isDispatching(): boolean`
- **Boundary helpers** take an optional trailing `edges?: readonly number[]`:
  - `accessibility.ts:boundary(text, pos, bias, edges?)`, where the edges are text-local
  - `keyboard.ts:lineBoundary(doc, pos, bias, edges?)` and `boundaryAt(doc, pos, bias, edges?)`, where the edges are absolute
- **`PointerOptions`** gains `intercept?(type: 'pointerdown' | 'dblclick' | 'contextmenu', event: MouseEvent, hit: { pos: number | null; side: -1 | 1 }): boolean`.

### C5 (owner p04, `src/layout/layout.ts`; additive, optional fields)

```ts
export interface ShapedRow { from: number; to: number; top: number; height: number; baseline: number; x: number; width: number }   // top/x line-relative; from/to absolute
// ShapedRun += { font?: string; box?: number; baseline?: number; y?: number; row?: number; element?: { id: number; type: string }; style?: RichInlineStyle }
// ShapedLine += { rows?: readonly ShapedRow[]; height?: number; background?: Rgba }
// TextLayout +=
//   readonly rich: boolean; readonly styleRevision: number;
//   setStyler(styler: LineStyler | null): void; setWrapWidth(px: number | null): void; setElementEdges(fn: ElementEdges | null): void;
//   invalidateLines(fromLine: number, toLine: number): void; takeHeightCorrections(): { line: number; delta: number }[];
//   lineHeight(line: number): number; rowAt(pos: number, side?: -1 | 1): { line: number; row: number } | null;
//   coordsAtPos(pos: number, view: LayoutViewport, side?: -1 | 1): Rect | null;
//   hitAt(coords: { x: number; y: number }, view: LayoutViewport): { pos: number; side: -1 | 1 } | null;
//   hitInRow(target: { line: number; row: number }, x: number, view: LayoutViewport): { pos: number; side: -1 | 1 };
//   adjacentRow(pos: number, side: -1 | 1, dir: -1 | 1): { line: number; row: number } | null;
//   elementBoxes(fromLine: number, toLine: number, view: LayoutViewport): { id: number; type: string; pos: number; left: number; top: number; width: number; height: number }[];
```

### C6 (owner p06, `src/render/types.ts`)

`RenderInput` gains `cursorSide?: -1 | 1` and `markers?: readonly RichMarker[]`.

### C7 (owner p07)

- **`ViewHost`:**
  - `flushCaret(): void`
  - `applyHeightCorrections(corrections: readonly { line: number; delta: number }[]): void`
  - the bridge implements `hitAt` and `verticalTarget`. Both return `undefined` or delegate to the legacy path when `!layout.rich`.
  - `coordsAtPos` forwards `side`.
- **`WidgetLayer`:**
  - `get container(): HTMLElement`
  - `update()` accepts `inlines?: readonly InlineWidget[]` and `guard?: <T>(fn: () => T) => T`, where `InlineWidget = { id: string; box: { left: number; top: number; width: number; height: number }; content: WidgetContent; interactive: boolean; label?: string; selected: boolean }`, and the box is viewport-local CSS px.
- **`LayerCanvas`** (`src/view/layer-canvas.ts`):
  - `new LayerCanvas(host: HTMLElement, ledger: ResourceLedger, before: Element)`
  - `update(input: { view: LayoutViewport; dpr: number; key: string; count: number; versions: readonly unknown[]; draw(ctx: CanvasRenderingContext2D): boolean }): { animating: boolean }`
  - `dispose(): void`

### C8 (owner p03, `src/rich/store.ts`)

- **Constructor and fields:**
  - `createRichStore(registry: { isElementType(type: string): boolean; isInclusive(type: string): boolean }): RichStore`
  - `RichStore.field`, a `StateField<RichFields>`
  - `RichStore.extension`: the field, `invertedEffects`, and a `transactionExtender` that adds `isolateHistory.of('full')` to format-only transactions
  - `effects.inline(type, from, to, value | null)`, `effects.element(type, pos, value | null)`, `effects.block(type, pos, value | null)`
  - `noteTransaction(tr: Transaction): void`, the history-adapter registration
- **Queries:** `inlineAt(state, pos)`, `inlineIn(state, from, to)`, `blockAt(state, line)`, `elementAt(state, pos)`, `elementsIn(state, from, to)`, `toJSON(state)`
- **Load and mapping:**
  - `loadSpec(state, json): TransactionSpec`, which throws `RangeError` before returning when invalid
  - `mapForPresentation(fields: RichFields, changes: ChangeSet, newDoc: Text): RichFields`, transient and using the §5.3 rules
  - `invalidationRanges(tr: Transaction): { from: number; to: number }[]`, in `tr.state.doc` coordinates
- **`RichFields`:** `{ inline: readonly InlineFormat[]; elements: readonly ElementRecord[]; blocks: readonly { pos: number; type: string; value: JsonValue }[] }`, where `pos` is a line start

### C9 (owner p08, `src/rich/index.ts`)

- `richText(options?: { wrap?: boolean | number }): RichText`
- `RichText extends RichAttachment`, adding:
  - `attachment: RichAttachment` (returns itself)
  - `defineInline`, `defineBlock`, `defineElement` (each returns a disposer)
  - `effects`
  - `set`, `setElement`, `setBlock`, `load` (these throw `Error('Rich text is not attached')` before attach)
  - `toJSON(state)`, `inlineAt`, `inlineIn`, `blockAt`, `elementAt`
  - `invalidate(from?: number, to?: number)`

## Global invariants (every plan)

- **Plain path is unchanged.** Without `rich`, no styler, no text heights, no overlay canvas and no changed arithmetic. Every existing test passes unmodified. The only existing test file that may be edited is `test/layout/heightmap.test.ts`, and only additively.
- **Boundary.** Files under `src/` import only relative paths, `@codemirror/state` and `@codemirror/commands`. No `.ts`, `.mjs` or `.html` file may contain the strings `solid` + `-js`, `vac` + `tr`, or `/` + `editor/`. This is enforced by `test/boundary.test.ts`; check new test names and paths too.
- **No new dependencies.** `package.json` changes only in p09, and only by adding the `"./rich"` export.
- **Evidence** goes under `tmp/rich-text-20261125/<planId>/` as `.log`, `.txt` or `.json` files only.
- **No git operations by workers.** No branches, worktrees, stashes, commits or pushes.
- **Never edit** `design-docs/**`, `impl-plans/active/**` or other plans' progress files.

## Edit discipline (shared working directory)

- Before each edit, read the file fresh and record `shasum -a 256 <file>` in your progress log. After the edit, record the new hash.
- If a file you own changed since your last read and the change is not yours, stop. Log the drift and do not overwrite it.
- Never edit outside your `writePaths`. A defect found in another plan's file goes into your progress log as a blocker, with a failing test case, for serial repair after the join.
- Siblings in the same wave are editing at the same time. If `npx tsc --noEmit` fails only in files owned by an in-flight sibling, record the output and rerun after that sibling's wave completes. Your own files must typecheck.

## Serial preflight (before wave 1; not a worker plan)

On untouched `1af490a`, write each command's log and exit status to `tmp/rich-text-20261125/preflight/`. This is design V0, V4 and V5:

- `npm run check > check.log`
- `npx vitest run > test.log`, recording the overall test count and the `test/vim` count from the reporter
- `npm run perf > perf.log`
- `node scripts/bundle-size.mjs --out bundle-before.json`

If preflight could not run before dispatch, p02 records `npx vitest run` as its first action, before editing, and labels it "possibly concurrent".

## Serial reconciliation (after wave 5; not a worker plan)

1. `npm run check && npx vitest run && npm run build`. All must exit 0, and the test count must be at or above the preflight count, with every preflight test still present.
2. `npx vitest run test/rich test/examples/rich-text.test.ts test/layout/rich-layout.test.ts test/input/rich-ime.test.ts test/input/rich-fallback.test.ts test/plugin/commands.test.ts test/render/rich-glyphs.test.ts`. This is design V2.
3. `npm run perf`. Plain-path metrics must be within run-to-run noise of `preflight/perf.log`. On a regression, rerun the baseline under the same load before concluding.
4. `node scripts/bundle-size.mjs --out tmp/rich-text-20261125/reconcile/bundle-after.json`. Report the gzip delta of `.` and the size of `./rich`.
5. `grep -n "font.lineHeight" src/render src/view src/layout`. Every remaining hit must be inside the plain-path branch of an accessor (design K1).
6. `git diff --name-only 1af490a -- test` lists only new files plus `test/layout/heightmap.test.ts`.
7. Make one local commit. Do not push.
