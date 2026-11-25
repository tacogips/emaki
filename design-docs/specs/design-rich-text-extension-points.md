# Design: rich-text extension points (`emaki/rich` and plugin host additions)

**Status.** Draft for implementation (revision 7). Revision 2 addressed design-review findings RT-D01 to RT-D07. Revision 3 addressed follow-ups on RT-D01 to RT-D06. Revision 4 addressed follow-ups on RT-D02 to RT-D04. Revisions 5 to 7 address the RT-D02 follow-ups on edits excluded from history: revision 6 replaced revision 5's key ownership with a conditional restore, and revision 7 limits unconditional block restoration to lines the historical action removed. §16 and §16.1 to §16.5 record where each one is resolved.

**Scope.** Generic, opt-in primitives that let a host build a rich text editor in the style of canvas-editor (https://github.com/Hufe921/canvas-editor, used as a feature-set reference only, with no code copied) entirely through plugins and host-defined formats:

- metric-affecting inline formats
- block (line) formats
- inline and block replaced elements
- format data that is part of undo history and can be serialized
- commands, key bindings, event listeners and render layers on the plugin host
- soft wrapping with variable line heights

The scope also covers one proof example (`examples/rich-text`), tests and README.

**Non-goals.** emaki does not gain:

- a rich-text document model
- a toolbar
- built-in bold/italic/table/list commands
- pagination
- a rich clipboard
- a LaTeX or table engine

Vim, diff and board behavior in rich mode is not claimed (rich mode is opt-in and those consumers do not enable it).

## 1. Baseline (HEAD 1af490a)

| Area | Current behavior | Gap for rich text |
| --- | --- | --- |
| Font | One `LayoutFont` per editor (`src/layout/layout.ts:9,54`, `src/editor.ts:65,77`). Bold and italic are font variants of the same family and size (`layout.ts:170-187`, `render/text-pass.ts:43-57`). | No per-run family, size or numeric weight, and no baseline shift. |
| Line height | Every text row is `font.lineHeight`. The heightmap adds only block-widget space (`src/layout/heightmap.ts:70-113`). Many consumers read `layout.font.lineHeight` directly: `renderer.ts:259`, `decoration-pass.ts:31,59-69,112,128`, `widget-layer.ts:64,69`, `view-host.ts:105`, `layout.ts:412,530`. | No variable line heights. |
| Wrapping | None. One document line is one row, and the view scrolls horizontally (`view-host.ts:116`). | No soft wrap, so no alignment, indent or justify. |
| Marks and line formats (`src/types.ts:10-23`, `src/decor/*`) | Presentation only. Owner-scoped and mapped through edits outside CodeMirror history (`decor/marks.ts:28-37`, `plugin/runtime.ts:50`). | Not undoable, not serializable, and they do not affect metrics. |
| Widgets (`src/plugin/widgets.ts`, `src/view/widget-layer.ts`) | Block widgets above or below a line, and end-of-line widgets. | No in-flow (atomic) inline elements, and no host hit testing. |
| Plugin host (`src/types.ts:40-51`) | Read-only: marks, line formats, widgets, animated marks, coordinates, theme. | No commands, key bindings, event listeners or render layers. The host cannot edit the document. |
| Key bindings | `EditorCore.addKeymap`/`runKeymaps` exist (`core/editor-core.ts:117-133`) but are not exposed to plugins. | Need to be exposed to plugins. |
| History | The CodeMirror `history()` sits in a compartment with a byte budget (`core/editor-core.ts:47,75-86`, `core/undo-budget.ts`). `invertedEffects` is available from the pinned `@codemirror/commands` 6.11.1. | Can carry format effects (§5.4). |

The test-count baseline on 1af490a could not be measured in the design sandbox, because `npm run check` and `npm test` were denied by the permission mode. The last recorded counts are `npm test` 1615/1615 and `test/vim` 1278/1278 at 9dba0a3. V0 (§13) makes measuring and recording the 1af490a counts the first step of implementation, before any edit.

## 2. Goals

1. Hosts register inline formats that set family, size, weight, italic, color, highlight, underline, strike and baseline shift. Layout, caret, selection, hit testing and wrapping stay correct across mixed sizes.
2. Hosts register block formats that set the line's base text style (heading metrics), alignment (including justify), indent, spacing and list markers.
3. Hosts register inline and block elements with host-defined measure, content, interactivity and pointer handling.
4. Format data is part of the editor state. It maps through edits, follows undo and redo, and round-trips through JSON.
5. Plugins add commands, key bindings, event listeners and render layers without core changes.
6. Nothing changes when rich mode is off. The existing monospace path keeps its arithmetic, caches and tests unchanged.

## 3. Feature survey → extension points

The canvas-editor categories enumerated in the intake are authoritative. The remote repository was not fetched.

| canvas-editor category | Supported through | Left to the host |
| --- | --- | --- |
| Bold, italic, underline, strikethrough | Inline format → `InlineStyle.fontWeight/fontStyle/underline/strike` (§6.1) | Toggle commands and the toolbar |
| Font family, size, color, highlight | Inline format → `fontFamily/fontSize/color/highlight` | Font loading. The editor re-rasterizes on `document.fonts` `loadingdone`, as it already does. |
| Superscript and subscript | Inline format → `fontSize` + `baselineShift` | Choosing the size ratio and shift |
| Titles and headings | Block format → `BlockLayout.text` (base style for the line) + spacing | Heading levels and their values |
| Alignment (left/center/right/justify) | Block format → `BlockLayout.align` (§7.4) | — |
| Row margin, line height, indentation | Block format → `spaceBefore/spaceAfter/lineSpacing/indent` | — |
| Lists (ordered/unordered) | Block format → `indent` + `marker()` (drawn per frame, §8.3) | Numbering, and Enter/Tab list behavior through commands |
| Images | Inline element (`display: 'inline'`) with DOM or canvas content (§7.6) | Image loading, then `rich.invalidate` after the size is known |
| Hyperlinks | Inline format (color + underline) + `pointerdown` listener (§9.3) | Opening links and the edit dialog |
| Tables | Block element whose cell model lives in the element value; interactive DOM content edits cells and dispatches value changes through a command | Table model, cell editing UI, merge/split. Not demonstrated in the example (separator is used instead). |
| Separator, page break | Block element (`display: 'block'`) | The page-break meaning, if the host paginates |
| Checkbox and form controls | Inline element with `interactive: true` DOM, or a `pointerdown` listener + command that updates the value | Control semantics |
| LaTeX | Inline or block element whose content renders the formula | The LaTeX renderer |
| Code block | Block format (`text.fontFamily`, background) | Highlighting inside rich mode. Languages still apply to the whole editor. |
| Header, footer, page number, watermark | Render layer (§9.4), `lineTop`/`lineHeight` | Content and placement |
| Paging | Render layer for page boundaries + existing block widgets as spacers. Rows of one document line are never split across pages by emaki. | Page model and spacer computation (user-QA #2) |
| Search and replace | `state.doc` (U+FFFC stands for elements), marks for hits, `scrollTo`, commands to replace | Search UI and matching |
| Context menu | `contextmenu` listener with the hit position and element (§9.3) | Menu DOM |
| Shortcuts | `host.keymap` bound to command ids (§9.2) | Choosing the bindings |
| Plugin API, command API, event listeners | §9 | — |
| Clipboard with formats | Not provided. Copy and paste stay plain text, and elements copy as U+FFFC (user-QA #1). | Everything |
| Format continuation at a collapsed caret ("stored marks") | Not provided as an API. Inline formats are end-inclusive by default (§5.3), and hosts can add effects to input transactions through `EditorOptions.extensions` (`EditorState.transactionExtender`). | Pending-format UI |

## 4. Architecture and module ownership

**R1. Core owns geometry; `emaki/rich` owns format data.** Row breaking, per-run metrics, variable heights, element boxes, coordinates and hit testing need the layout's width indexes and caches, so they live in `src/layout`, `src/render`, `src/view` and `src/input`. The format StateField, effects, type registries, style resolution and serialization live in a new `src/rich/` and are exported as the subpath `emaki/rich` (`package.json` `"./rich": "./src/rich/index.ts"`). Plugin host additions (§9) are general-purpose and live in core.

**R2. Opt-in through one option.** `createEditor(host, { rich: richText(options) })`. Without `rich`:

- no StateField or `invertedEffects` is installed
- `TextLayout` has no line styler
- the heightmap has no text-height entries
- no overlay canvas exists

Every new consumer accessor (`layout.lineHeight(n)`, `layout.rowAt(...)`) starts with one branch, so that its result is identical to today's `font.lineHeight` arithmetic when rich mode is off. The plugin host additions cost nothing until they are called: the overlay canvas is created when the first render layer is registered, and pointer listeners check a listener count before computing a position.

**R3. The core ↔ rich seam is an internal interface.** `src/types.ts` gains `RichAttachment`, an opaque object that `richText()` returns. It carries:

- the CodeMirror `Extension` added to the editor state
- `attach(bridge)`, called once by `createEditor`. A `RichAttachment` attached a second time throws `Error('Rich text is already attached')`.

`RichBridge` (core → rich) exposes:

- `state`
- `dispatch`
- `onTransaction(cb)`, which is `EditorCore.onTransaction` (`core/editor-core.ts:97`). It sees every committed transaction, whichever path dispatched it: commands, host `dispatch`, `load`, undo and redo.
- `resetHistory()`, which is `EditorCore.resetHistory`
- `invalidateLines(fromLine, toLine)`
- `requestFrame()`
- `setStyler(styler)`
- `setElementEdges(fn | null)` (§7.6)

`LineStyler` (rich → core) is called by layout for each line it shapes, given the line number and the presentation document (§4.1). It returns that line's resolved layout input:

- block layout
- inline style spans
- element boxes with their stable ids

It also provides per-frame `markers(lines)` and `elementContent(id)`. These types are exported from `emaki/engine` only.

### 4.1 Data flow: format change → pixels, and IME preedit

**Committed changes (RT-D04, revisions 3 and 4: ordering).** Dirty ranges are recorded when the transaction commits, and are applied only once the layout cache is on the same document. No rich-mode geometry is read before that point.

The existing order inside one dispatch:

1. `EditorCore.onTransaction` (`core/editor-core.ts:65-66`).
2. `publish`, which runs subscribers in registration order:
   1. The `ViewHost` subscriber (`view/view-host.ts:48-50`). It is constructed first (`editor.ts:92`), and on `selectionSet` it calls `keepCaretVisible`.
   2. The `InputController` subscriber (`input/input.ts:98-104`). It calls `onPresentation`, which calls `layout.setText(p.doc, p.changes)` (`editor.ts:95-97`). That remaps the shape cache, moving retained lines to their new indices (`layout/layout.ts:128-153`).
   3. The `PointerController` subscriber, then the editor subscriber (`editor.ts:108-112`).

The rich path uses that order:

1. **Record (in `onTransaction`).**
   - **Map pending entries.** Pending entries are position ranges `{ from, to }` in `tr.startState.doc` coordinates. Each is mapped through `tr.changes` (from with assoc −1, to with assoc 1), so the pending list is always in `tr.state.doc` coordinates. An entry is never discarded because a later document arrived. For example, a `rich.invalidate` for an image on line 0 followed by an unrelated edit on line 1 is still applied, at its mapped position.
   - **Add new entries.** When `tr.startState.field(F) !== tr.state.field(F)`, it appends the ranges of every format, element and restore effect (§5.4) and of every block record that was added, removed or changed. All are in `tr.state.doc` coordinates.
   - **Leave the layout alone.** It does not touch the layout here, because the cache still holds the previous document's line indices.
   - **Other sources.** `rich.invalidate(from, to)` and type define and dispose (whole document) append to the same list in the current `state.doc` coordinates.
2. **Apply (`rich.flushInvalidations(p)`).** The editor calls it in `onPresentation` immediately after `layout.setText(p.doc, p.changes)`. Every `onPresentation` call runs it, including format-only, selection-only, undo and redo transactions (`input.ts:98-105` publishes on every update). `renderEditorFrame` also calls it as its first step, before `p.input.flushBridge()` (`editor-frame.ts:22`), which reads caret coordinates to position the IME textarea.
   - **Not composing** (`p.doc === state.doc`): each pending range is widened to whole lines of `p.doc` and applied as `layout.invalidateLines(fromLine, toLine)`.
   - **Composing:** each range is first mapped into presentation coordinates through the preedit ChangeSet `P` described below.
   - The list is then emptied. `invalidateLines` drops those lines' shape-cache entries and measured heights on the cache that has already been remapped to the new indices, and it increments `layout.styleRevision`.

   Consequence for a mixed transaction: in `a\nb\nc`, one dispatch inserts `\n` at 0 and colors `b` at `[3,4)`. First `setText` moves the cached old line 1 (`b`) to line 2. Then `invalidateLines(2, 2)` evicts it, and the next frame reshapes `b` in red at its new position. Records that only shifted with unchanged text keep their line-relative styling, so their remapped cache entries stay valid.
3. **Caret visibility after the flush (revision 4).** In rich mode, `ViewHost`'s own `selectionSet` subscriber does not evaluate geometry. It only sets `caretPending`, because it runs before `setText` and the flush. After `flushInvalidations`, the editor's `onPresentation` calls `view.flushCaret()`, which runs `keepCaretVisible` with rich geometry (`coordsAtPos(head, view, assoc)` for the row and `lineHeight(line)`) once `caretPending` is set. Calls made after the dispatch has returned (`scrollCaret` from the keyboard and input handlers, `input.ts:263,310`) already see the flushed layout, and their behavior is unchanged. Plain mode keeps the existing immediate evaluation.
4. **Retained geometry is shifted, never left stale (revision 4).** When `setText` keeps a cached line and moves it by `delta` (`layout/layout.ts:144-148`), it shifts every position-bearing field of the cached `ShapedLine` by the same `delta`:
   - `runs[].from/to` (as today)
   - `rows[].from/to`
   - element runs' positions

   The line's measured height moves with the entry. Row `top`, `x`, `width` and `height` are line-relative and need no change. Element boxes and hit results are derived from these fields per call, never cached across `setText`, so a retained line hit-tests to its new offsets. In `a\nb\nc` with `\n` inserted at 0, the retained `c` row becomes `[5,6]`.
5. **Render keys.** Reshaping gives each line a new `runs` array, so the segment cache (keyed by `runs` identity, `render/segments.ts:34-38`) misses, even when geometry is unchanged. `layout.styleRevision` is part of the renderer's text, background and overlay keys (`render/renderer.ts:239-244`), so highlight, underline and marker quads are rebuilt as well.
6. **Frame.** `bridge.requestFrame()`, which is `scheduler.invalidateText('annotations')`. Because `renderEditorFrame` flushes first, nothing pending survives into a painted frame.

**IME preedit (RT-D04).** During composition, layout shapes the presentation document `p.doc`: `state.doc` with `compositionRange` replaced by the preedit (`input/input.ts:134-146`, `editor.ts:94-97`). The styler resolves records in presentation coordinates:

- **Mapping.** When `p.doc !== state.doc`, the styler maps the committed records through `P = ChangeSet.of({ from: range.from, to: range.to, insert: preedit }, state.doc.length)`. It uses exactly the mapping rules of §5.3 and caches the result per `p.doc` identity. The preedit therefore takes the formats it would take if it were typed, an element or styled suffix after the caret moves with the preedit, and an element inside the replaced range is hidden for the duration.
- **Isolation.** The mapped records are transient. They never enter the StateField, history or `toJSON`.
- **Commit.** Commit dispatches the real insertion (`input.ts:206`). The field maps through the same rules, so the committed styling equals the preview, and the `onTransaction` path invalidates as usual.
- **Cancel.** The presentation reverts to `state.doc`. `layout.setText` reshapes the composition line, which then uses the committed records again.

**R4. The wrap setting belongs to rich mode.** `richText({ wrap })`:

- `wrap: true` (default) wraps at the text-area width (viewport width minus gutter).
- `wrap: <number>` wraps at that fixed width in CSS px (page width).
- `wrap: false` keeps a single row per line, so the rich styles apply without wrapping.

**Overflow stays reachable (RT-D05).** Horizontal scroll is not disabled in any mode. `ShapedLine.width` is the widest row extent (`row.x + row.width`), and `layout.widestShaped` therefore tracks it. `ViewHost.clampScroll` (`view-host.ts:116`) keeps clamping `scrollLeft` to `widestShaped − textWidth`.

- **Viewport wrap:** the range is 0 unless an element wider than the row overflows. Elements are never clamped (§7.6).
- **Fixed wrap wider than the viewport:** for example `wrap: 800` in a 400px text area. The page scrolls horizontally, and content is reachable after a resize.

## 5. Format data model (`src/rich/store.ts`)

### 5.1 Types

```ts
type Json = null | boolean | number | string | Json[] | { [key: string]: Json };
interface InlineFormat { type: string; from: number; to: number; value: Json }
interface ElementRecord { id: number; type: string; pos: number; value: Json }   // covers [pos, pos + 1), which must be U+FFFC
interface BlockFormat { line: number; type: string; value: Json }               // line: 0-based
interface RichFormatsJSON { version: 1;
  inline: { type: string; from: number; to: number; value: Json }[];
  elements: { pos: number; type: string; value: Json }[];
  block: { line: number; type: string; value: Json }[] }
```

The field holds three independent collections: inline ranges, element records and block records.

- **Element records (RT-D01).** An element record is not an inline range. There is exactly one record per placeholder position, and records never merge, even when adjacent and deep-equal.
- **Element ids.** The id is engine-assigned from a per-editor counter that is never reused. It is stable while the record survives, so widget DOM persists across edits that move it.

Values must be JSON: plain objects and arrays, finite numbers, strings, booleans and null. Anything else throws `RangeError('Invalid format value')`. The field stores frozen deep copies.

### 5.2 Writes are transactions

`rich.effects.inline(type, from, to, value | null)`, `rich.effects.element(type, pos, value | null)` and `rich.effects.block(type, pos, value | null)` return `StateEffect`s. Hosts and commands dispatch them alone or together with changes.

- Effect positions refer to the transaction's resulting document. The field maps existing data through `tr.changes` first and then applies effects.
- **Inline effects:**
  - Setting type T on `[from, to)` replaces T on that range: existing T ranges are split or trimmed.
  - `null` removes T from the range.
  - Other types are untouched.
  - Adjacent or overlapping ranges of the same type with deep-equal values are merged.
  - `from >= to` and out-of-range positions throw `RangeError`.
- **Block effects:**
  - `pos` is any position in the line and is normalized to the line start.
  - At most one value per type per line. `null` removes it.
- **Element effects (RT-D01):**
  - `pos` must hold U+FFFC in the resulting document. Otherwise the effect throws `RangeError('Element must be placed on U+FFFC')`.
  - Setting an element at a `pos` that already has a record replaces it with a new id and value, so the last effect in the transaction wins. `null` removes the record.
  - `effects.inline` with a type defined by `defineElement` throws `RangeError`. Elements are written only through `effects.element`.
  - Ordinary inline formats may span element positions. They do not style the element box.
- `rich.set(...)`, `rich.setElement(...)`, `rich.setBlock(...)` and `rich.load(...)` are conveniences that dispatch through the attached editor. `load` is specified in §5.5.

### 5.3 Mapping through edits

- **Inline ranges:**
  - `from` maps with assoc 1.
  - `to` maps with assoc −1, or with assoc 1 when the type is inclusive. `InlineFormatSpec.inclusive` defaults to true: typing at a range's end extends it, and typing at its start does not.
  - Ranges that become empty are dropped.
- **Element records (RT-D01):**
  - `pos` maps with assoc 1 and `MapMode.TrackAfter`. A record survives only if its own placeholder character was not deleted or replaced.
  - Replacing the placeholder with other text, even text that contains a new U+FFFC, drops the record. A U+FFFC inserted next to an element creates no record.
  - Insertion immediately before or after the placeholder moves the record and keeps its id.
- **Block formats (RT-D03, revision 4: line identity is the line's boundaries, not its characters).** Old line ℓ has a start `s`, a start boundary (the `\n` at `s − 1`, or the document start when `s = 0`) and an end boundary (its terminating `\n` at `e`, or the document end). Editing the characters inside a line never decides its identity. ℓ's records are dropped only in two structural cases. Otherwise they survive and attach to the line `newDoc.lineAt(p).from`, where `p = mapPos(s, 1)`.
  - **(a) Join.** `s > 0`, ℓ's start-boundary `\n` was deleted or replaced (`mapPos(s − 1, 1, MapMode.TrackAfter) === null`), and `p` is not a line start in the new document (`p > 0` and `newDoc` has no `\n` at `p − 1`). Text from before ℓ now runs into ℓ's text, and the earlier line's records win.
  - **(b) Removal.** Every character of ℓ, including one boundary, was deleted. For a line that is not the last, that is `[s, e + 1)`, its content plus terminator. For the last line with `s > 0`, it is `[s − 1, e)`, its preceding `\n` plus content. "Deleted" means each position in the range lies inside a deleted range of `tr.changes`. A single-line document's line 0 is never removed, so its records survive select-all and delete.
  - **Collisions.** If, after attachment, two surviving records of one type land on one new line, the record from the earlier old line wins. The rules above make this unreachable through the cases below. It is kept as a deterministic safety rule.

  Outcomes:
  - **First-character edit (revision 4):** heading on `abc`, delete `[0,1)` or replace it with `A`. No boundary changed, so the line keeps its heading as `bc` or `Abc`. The same holds for a line in the middle of a document.
  - **True join** (`a\nb`, heading on line 0, list on line 1, delete `[1,2)`): the `\n` is deleted and `p = 1` is not a line start, so (a) drops line 1's list. Line 0 keeps its heading. Only the first line's records survive, even when the first line has no format of the second line's type.
  - **Replacement that keeps the line** (replace `[0,2)` of `a\nb` with `long\n`): line 1's boundary was replaced, but `p = 5` is a line start, so `b` keeps its list. Line 0 is removed by (b), because `[0,2)` was deleted.
  - **Deleting a whole line** (`b\n` in `a\nb\nc`): line 1 is removed by (b). `c`'s boundary was deleted, but `p = 2` is a line start, so `c` keeps its own records.
  - **Joining an empty line with the next** (deleting the empty line's terminator): the empty line is removed by (b), and the next line keeps its records.
  - **Deleting a last line together with its newline:** (a) or (b) drops it.
  - **Split:**
    - A newline typed in the middle or at the end of a line leaves the records on the original line, and the new line has none: no old line maps to it.
    - A newline inserted exactly at `s` moves the records with the text to the next line (`p = s + 1` is that line's start). The new empty line above has no records.
    - Typing at `s`, or typing into an empty formatted line, keeps the records (`lineAt(p).from = s`).
  - **Where this rule applies.** It is applied by the field (which has `tr.newDoc`) and by the IME presentation mapping (which has `p.doc`).
  - **History effects (revision 6).** `StateEffect.map` receives no document. The `restore` effect therefore stores two anchors for each line it records (both its `before` and its `after` block records, §5.4):
    - the start boundary `b = s − 1`, mapped with `MapMode.TrackAfter` (null once that `\n` is deleted; absent when `s = 0`)
    - `p = s`, mapped with assoc 1

    When the restore is applied, which is when the restored document is available, the recorded line resolves to `restoredDoc.lineAt(p).from` exactly as rule (a) does: it resolves when `s = 0`, when the boundary survived, or when `p` is a line start. Otherwise the line was joined away and resolves to nothing, and its records are not reinstated.
    - **Prefix:** an excluded edit that inserts text at the start of a surviving line (`x` at 2 in `a\nB`) keeps the boundary, so the line resolves to `lineAt(3).from = 2`, the same line.
    - **Join:** an excluded join deletes the boundary, and `p = 1` is not a line start, so the line resolves to nothing.
    - **Ordinary undo and redo** always resolve to the exact restored lines.
  - **Host behavior.** The existing presentation-only `LineFormatSet` keeps its own rule (`decor/line-formats.ts:22`). Hosts implement "Enter continues the list" as a command.
- **Format data is document data:**
  - Removing a plugin or a format type definition does not delete stored data.
  - A stored type without a definition is not rendered (its text uses the line's base style) and still round-trips.
  - `load` keeps unknown types (user-QA #6).

### 5.4 Undo and redo

CodeMirror history stays the authority. The field registers one `invertedEffects` function. It produces a single internal `restore` effect, a region snapshot rather than a per-write inverse (RT-D02), for every transaction that is eligible.

**Eligibility (revision 4).** The forward field staying unchanged does not make a transaction ineligible: forward deletion and inverse insertion are not symmetric at inclusive boundaries. A transaction is eligible when either holds:

- it carries any rich effect (format, element, block or restore), or
- it changes text, and some changed range `[fromA, toA]` (closed, in `tr.startState`) intersects or touches a record in `tr.startState.field(F)`. That means one of:
  - an inline range with `from ≤ toA && to ≥ fromA`
  - an element with `pos ≤ toA && pos + 1 ≥ fromA`
  - a block record on any line from `lineAt(fromA)` to `lineAt(toA)`

For example, in `ab` with end-inclusive bold `[0,1)` and `b` plain, deleting `[1,2)` leaves the field unchanged but touches the bold range at 1, so a restore is recorded. Plain-text edits that touch no record record nothing. Normal typing inclusivity is unchanged, because eligibility affects only what history stores.

1. **Region.** The region is a closed range `[rf, rt]` in `tr.startState` coordinates (the document after an undo). It is the smallest range that covers:
   - every changed range `fromA..toA`
   - every effect range of the transaction mapped back through `tr.changes.invert(tr.startState.doc)` (from with assoc −1, to with assoc 1)

   The region may be collapsed. For example, inserting `b` after `a` and bolding `[1,2)` in the same transaction gives `[1,1]`.
2. **Restore value (revision 6).** It is stored entirely in `tr.startState` coordinates, the document produced by undo, and it holds:
   - **`before`:** the records of `tr.startState.field(F)` in the region:
     - every inline range with `from ≤ rt && to ≥ rf` (intersecting or touching)
     - every element record with `rf ≤ pos ≤ rt`
     - the block records of the lines from `lineAt(rf)` to `lineAt(rt)`
   - **`after`:** the corresponding records of `tr.state.field(F)` (the historical action's result), mapped back into `tr.startState` coordinates through `tr.changes.invert(tr.startState.doc)`. Inline ranges map exclusively (step 4a). Records lying only on text that `tr` inserted collapse and are dropped, because that text does not exist after undo. Block records are carried with their §5.3 anchors.
   - **`reinserted`:** the ranges `[fromA, toA)` with `toA > fromA`, meaning the text `tr` deleted, which the undo transaction re-inserts.
   - **`recreated` (revision 7):** the set of `before` lines that the historical action itself removed, by the §5.3 join rule (a) or removal rule (b), evaluated on `tr`. Undo recreates exactly these lines. A line whose start or first characters `tr` deleted, but which survived as a line, is not in this set. The flag is stored on the line's `before` block records, travels with their anchors through `restore.map`, and resolves to a line in the restored document like any other block record (§5.3, history effects).
3. **Applying `restore`: a conditional restore (revision 6).** In the undo or redo transaction, after the field has mapped its live data through that transaction's changes, `restore` works per position for inline types and elements, and per resolved line for block types. For each format type, within the region:
   - **Unconditional cases:**
     - *Inline types and elements:* positions inside `reinserted` get `before`. That text exists only because of this undo, so nothing else can own its formatting.
     - *Block types (revision 7):* lines in `recreated` get `before`. These lines exist only because of this undo.
     - Re-inserted characters do not by themselves make a line unconditional: a line that survived `tr` always goes through the comparison below, even when undo re-inserts its first characters.
   - **Surviving text and lines where the historical result still stands:** the live value of the type is deep-equal to `after`, with absent equal to absent, and for elements the same id. The result is `before`. This undoes exactly what the historical action did.
   - **Surviving text and lines where the live value differs from `after`:** the live value is kept. Something excluded from history (a set, a different value, or a clear) changed that position after the historical action, and the excluded change wins.

   **Construction rules:**
   - Resulting inline coverage is built from maximal spans. No merging with neighbors happens during a restore.
   - Element results require U+FFFC at `pos`.
   - Block results go to the line that the record's anchors resolve to in the restored document (§5.3, history effects). A recorded line that resolves to nothing contributes nothing.

   **Why the clear case needs no mapping:** the condition is evaluated against live data at undo time. A text-free excluded transaction, which CodeMirror does not map history through (`index.js:240-241`), still prevents the restore wherever it changed a value. That transaction stays out of the undo stack.

   **Without excluded edits** in between, every surviving position still holds `after`, so the whole region becomes `before`, which is exactly `tr.startState`. Records outside the region were only shifted by `tr`, and the inverse changes reverse that shift.

   **Worked examples:**
   - **Excluded insertion with its own format.** Bold `a`; delete `a` (history); one excluded transaction inserts `z` with italic `[0,1)`.
     - Undo gives `za`: `a` is reinserted text and becomes `before` (bold). For `z`, live italic differs from `after` (none), so the italic is kept; live bold equals `after` (none) and the mapped `before` has no bold on `z`, so `z` stays unbolded. Result: italic `[0,1)` and bold `[1,2)`.
     - Redo gives `z` with italic `[0,1)` and no bold.
   - **Excluded clear (revision 6).** Red on `a`; set blue on `a` (history); clear the color on `[0,1)` in an excluded, text-free transaction.
     - Undo leaves `a` uncolored, because live (none) differs from `after` (blue).
     - The undo transaction changed nothing, so its own restore records `before = after = none`. Redo leaves `a` uncolored, and a second undo leaves it uncolored again.
   - **Excluded join.** `a\nb` with a list on line 1; replace `b` with `B` (history); delete the `\n` in an excluded transaction.
     - Undo gives `ab` with no list: line 1 resolves to nothing, and line 0's live value (none) equals `after` (none), so it becomes `before` (none).
     - Redo gives `aB` with no list.
   - **Excluded block clear on a surviving line (revision 7).** `a\nbc` with a list on line 1; delete `b` at `[2,3)` (history), which leaves `a\nc` with the list, because the line survived; clear the list in an excluded, text-free transaction.
     - Undo re-inserts `b` at the line's start, giving `a\nbc`. Line 1 is not in `recreated`, so it is compared: live (none) differs from `after` (list), so the line stays without a list.
     - Redo gives `a\nc` without a list. The undo's restore records `before = after = none` for the line.
     - A second undo gives `a\nbc` without a list.
   - **Control: undo recreates a deleted formatted line (revision 7).** `a\nb\nc` with a list on line 1; delete `b\n` at `[2,4)` (history), which removes line 1 by rule (b).
     - Undo gives `a\nb\nc`. Line 1 is in `recreated`, so it gets its list unconditionally.
     - Redo gives `a\nc`, and the second undo restores the list again.
     - The same holds for a true join (`a\nb`, list on line 1, delete `[1,2)`): line 1 is in `recreated`, and undo restores its list.
   - **Excluded prefix on a surviving line (revision 6).** `a\nb` with a list on line 1; replace `b` with `B` (history); insert `x` at 2 in an excluded transaction.
     - Undo gives `a\nxb`. Line 1 resolves through its surviving boundary to the line starting at 2. Its live list equals `after`, so it becomes `before`, and the list stays on line 1.
     - Redo gives `a\nxB` with the list on line 1.
4. **Redo.** `invertedEffects` runs on the undo transaction as well, under the same eligibility rule, so the redo branch gets the mirror snapshot: the post-`tr` state of the region. Undoing the mixed insert-and-format example yields plain `a`, and redo yields `ab` with `[1,2)` bold. Deleting formatted text and undoing restores text and formats, and redo removes them again.
   - **Partial bold (revision 4):** in `ab` with bold `[0,1)`, delete `[1,2)`.
     - Undo re-inserts `b`, and forward mapping would extend bold to `[0,2)`. On re-inserted `b` the result is `before`, which has no bold. On surviving `a`, live bold equals `after` (bold), so the result is `before` (bold). The result is bold exactly `[0,1)`.
     - The undo transaction is itself eligible (its insertion touches bold at 1). Redo deletes `b` and restores bold `[0,1)`.
4a. **Snapshot records map exclusively (revision 4).** Inside `restore.map`, the `before` and `after` inline ranges and the `reinserted` ranges all map `from` with assoc 1 and `to` with assoc −1, whatever its type's `inclusive` setting. Inclusivity describes how live text grows while typing. A snapshot describes exact historical coverage, and text inserted at its edges by a mapping (CodeMirror grouping, or an excluded edit) was not covered.
   - **Grouped example:** in `ab` with bold `[0,1)`, two adjacent Backspaces join into one event.
     - The second event's snapshot bold `[0,1)` (in `a` coordinates) is mapped through the first event's inverse (insert `b` at 1) to bold `[0,1)`, not `[0,2)`.
     - Its region becomes `[0,2]`. Undo applies the newer restore, then the older one (CodeMirror concatenates mapped new effects before the previous event's, `index.js:508`), and the result is `ab` with bold exactly `[0,1)`.
     - Redo returns to the empty document.
   - Element and block snapshot records map as stated in §5.3 and step 5.
5. **Later edits: coordinate spaces in the pinned history (RT-D02, revision 3).** `restore` values are in the event's post-undo coordinates, which is the convention CodeMirror itself uses. The pinned `@codemirror/commands` 6.11.1 calls `StateEffect.map` on stored effects in two ways:
   - **(a) Grouping** (`index.js:508`). A new event's fresh effects are mapped through `lastEvent.changes`. That ChangeSet is defined over the new effect's own post-undo document and yields the combined event's post-undo coordinates. This is correct as given.
   - **(b) Event mapping** (`mapEvent`, `index.js:484-486`). This runs for `addToHistory: false` edits through `addMappingToBranch` (`:241`, `:460-478`), and when an undo or redo pops and re-maps the rest of the branch (`:546-547`). It passes `mapping`, which is defined over the event's pre-undo document, while it correctly maps the event's own `startSelection` with `before = mapping.mapDesc(event.changes, true)`. Applying `mapping` directly to post-undo coordinates is wrong, and it throws when the lengths differ. For example: delete a formatted `a`, then insert `z` at 0 without history, and mapping position 1 over a length-0 map throws.

   **The fix: a history adapter, `src/rich/history-adapter.ts`.** It is pinned to `@codemirror/commands` 6.11.1 and reads `historyField` `done`/`undone` events (`changes`, `effects`), the same internal layout `core/undo-budget.ts` already depends on. It keeps a `WeakMap<RestoreValue, ChangeDesc>` from each stored `restore` value to the inverse changes of the event that holds it.
   - **Registration.** After every committed transaction (`bridge.onTransaction`, reading `tr.state.field(historyField)`), the adapter walks both branches from the top. It registers every `restore` value of each event it has not seen before (by event identity), pointing it at that event's `changes.desc`, and stops at the first event it has already seen. A grouped event is a new identity, so its inherited effects are re-registered against the combined changes. Trimming (`core/editor-core.ts:75-86`) keeps event identities, and `resetHistory` empties the branches.
   - **`restore.map(value, mapping)`:**
     - **Registered value (path b).** Let `owner` be the registered desc, with `owner.length === mapping.length` (CodeMirror maps `event.changes` with the same `mapping`). The adapter maps the region and all stored ranges and anchors with `postMap = mapping.mapDesc(owner, true)`, which is exactly the desc CodeMirror calls `before` and uses for `startSelection`. It registers the result against `owner.mapDesc(mapping)`, the desc of `event.changes.map(mapping)`.
     - **Unregistered value (path a).** These are fresh effects of the transaction being recorded. They are mapped with `mapping` as given.
     - **Mismatch.** A registered value whose `owner.length` differs from `mapping.length` cannot occur with the pinned version. The adapter test pins all three call sites, and an unexpected layout throws `Error('Unsupported CodeMirror history layout')` from the adapter's registration, the same way `trimUndoHistory` does (`core/undo-budget.ts:25`). Dispatch itself is never made to fail.
   - **Mapping rules inside `map`.**
     - `before` and `after` inline ranges and the `reinserted` ranges map exclusively (step 4a).
     - Element records use the §5.3 `TrackAfter` rule.
     - Block records carry their two anchors (§5.3, history effects).
     - Records whose anchors are deleted are dropped.
     - The region endpoints map with assoc −1 and 1.
   - **Application never throws.** A stored record that no longer fits the document when applied (an element `pos` not on U+FFFC, a range out of bounds, a line that resolves to nothing) contributes nothing. Excluded edits are kept, nothing is clamped, and no history is discarded.

   `restore` is internal. It is not exported and is exempt from the `from < to` validation of public effects.

Format-only transactions are their own history events (`isolateHistory.of('full')`). Snapshots are charged by the existing byte budget, because `retainedBytes` walks effect values generically (`core/undo-budget.ts:8-20`). Vim's undo goes through the same `core.undo()`, so it behaves the same.

### 5.5 Queries and serialization

All queries are pure functions of an `EditorState` and are usable from commands and plugins:

- `rich.inlineAt(state, pos)` returns the formats covering `pos`. At a range end it includes inclusive types. This is the toolbar's "active" state.
- `rich.inlineIn(state, from, to)`
- `rich.blockAt(state, line)` returns a `type → value` record.
- `rich.elementAt(state, pos)` returns the element record whose placeholder is at `pos`, or null.
- `rich.toJSON(state)` returns `RichFormatsJSON`. Inline entries are sorted by `from`, then `type`. Elements and blocks are sorted by position. Ids are not serialized.

**`rich.load(json)` is a document-open operation (RT-D02).**

1. **Validation, before any dispatch:**
   - the version
   - every position against the current document
   - every element `pos` holds U+FFFC, and element positions are not duplicated
   - block lines are in range, with no duplicate type per line
   - every value is JSON

   A violation throws `RangeError`, and neither state nor history changes.
2. **On success:**
   1. It dispatches one transaction that replaces all field data, annotated with `Transaction.addToHistory.of(false)`. Element ids are fresh.
   2. It then calls `bridge.resetHistory()`, which clears both the undo and redo branches. No earlier event can restore stale formats over loaded data.

The intended sequence is `editor.setDoc(text); rich.load(json)`. The doc text plus `RichFormatsJSON` is the complete rich document.

## 6. Style model (`src/rich/styles.ts`)

### 6.1 Specs

```ts
interface InlineStyle { fontFamily?: string; fontSize?: number; fontWeight?: number | 'normal' | 'bold'; fontStyle?: 'normal' | 'italic';
  color?: Rgba; highlight?: Rgba; underline?: { color?: Rgba }; strike?: { color?: Rgba }; baselineShift?: number /* CSS px, positive raises */ }
interface InlineFormatSpec { style(value: Json): InlineStyle; inclusive?: boolean }
interface BlockLayout { text?: InlineStyle; align?: 'left' | 'center' | 'right' | 'justify'; indent?: number; spaceBefore?: number; spaceAfter?: number;
  lineSpacing?: number /* multiplier ≥ 0.5, default 1 */; background?: Rgba }
interface BlockMarker { text: string; style?: InlineStyle }
interface BlockFormatSpec { layout?(value: Json): BlockLayout; marker?(value: Json, ctx: { line: number; state: EditorState }): BlockMarker | null }
interface ElementSpec { display: 'inline' | 'block'; measure(value: Json, ctx: { maxWidth: number }): { width: number; height: number; ascent?: number };
  content(value: Json): WidgetContent; interactive?: boolean /* DOM content only, §8.4 */; label?(value: Json): string }
```

`rich.defineInline/defineBlock/defineElement(type, spec)` return a disposer. Redefining an active type throws `RangeError`. Defining or disposing a type invalidates every shaped line that uses it.

- **Validation:**
  - `fontSize` must be in [1, 400].
  - `fontWeight` must be in [1, 1000].
  - `indent`, `spaceBefore` and `spaceAfter` must be in [0, 4000].
  - Element `width` must be in (0, 4000] and `height` in (0, 10000], the same limits as the existing widgets (`plugin/widgets.ts:23`).
  - `ascent` must be in [0, height] and defaults to height (the element sits on the baseline).
  - A resolver that throws or returns invalid values is reported through the editor's error path. The affected run or line then falls back to the base style, and the editor does not throw.
- **Purity:** `style`, `layout` and `measure` must be pure functions of their inputs. Results are cached with the shaped line. A host whose element size changes later (for example an image that finishes loading) calls `rich.invalidate(from, to)`. `marker` is evaluated every frame for visible lines only, so ordered numbering may depend on other lines without invalidating layout.

### 6.2 Precedence in rich mode

| Property | Order (later wins) |
| --- | --- |
| Font (family, size, weight, style) | Editor base font < block `layout.text` < inline formats in type-definition order < plugin mark `fontWeight`/`fontStyle` |
| Text color | Default < syntax token < block `text.color` < inline `color` < plugin line-format `color` < plugin mark `color` |
| Opacity | Unchanged: line opacity × mark opacity |
| Background layer | Editor background, block `background`, plugin line backgrounds, inline `highlight`, static mark backgrounds, selection, animated mark backgrounds, glow |
| Overlay layer | Inline underline/strike, then the existing order (static underline/strike, composition, cursor, ...) |

The run's CSS font is `${style} ${weight} ${size}px ${family}`.

## 7. Rich layout (core, `src/layout/`)

### 7.1 Data contract

All new fields are optional, so non-rich lines are unchanged.

- `ShapedRun` gains:
  - `font?: string` (complete CSS font)
  - `box?: number` (run line-box height)
  - `baseline?: number` (run ascent within its box)
  - `y?: number` (run top relative to the line top)
  - `row?: number`
  - `element?: { id: number; type: string }`
- `ShapedLine` gains:
  - `rows?: readonly { from: number; to: number; top: number; height: number; baseline: number; x: number /* alignment + indent offset */; width: number }[]`
  - `height?: number`
- `TextLayout` gains:
  - `lineHeight(line)`: total text height, which is `font.lineHeight` without rows
  - `rowAt(line, pos, side)`
  - `coordsAtPos(pos, view, side?: -1 | 1)`: `side` defaults to 1, so existing callers are unchanged
  - `hitAt(coords, view) → { pos, side } | null`
  - `adjacentRow(pos, side, dir: -1 | 1) → { line, row } | null`
  - `elementBoxes(fromLine, toLine) → { id, type, pos, left, top, width, height }[]` (§7.7)
  - `styleRevision`
  - `setStyler(styler | null)`
  - `setWrapWidth(px | null)`
  - `setElementEdges(fn | null)`
  - `invalidateLines(from, to)`

### 7.2 Metrics (deterministic)

- **Runs:** a run with font size `s` has `box = s × base.lineHeight / base.size` and `baseline = s × base.baseline / base.size`. Measured font bounding boxes are not used. This keeps layout identical across browsers and in jsdom, and it means a rich line that contains only base-style text has exactly the base row height.
- **Elements:** an element's box is its measured `height`, with `baseline = ascent`.
- **Rows:**
  - `ascent = max(run.baseline + max(0, shift))`
  - `descent = max(run.box − run.baseline + max(0, −shift))`
  - `height = (ascent + descent) × lineSpacing`, with the extra leading split equally above and below
  - an empty line has one row sized from the block's text style
- **Lines:** `lineHeight = spaceBefore + Σ row heights + spaceAfter`.

### 7.3 Row breaking

- **Rows and wrap width:** text is split into style runs, and runs are packed into rows of width `wrapWidth − indent`.
- **Break opportunities:**
  - after whitespace
  - between CJK ideographs and kana
  - on both sides of an element
- **Overlong pieces:**
  - A word longer than the row breaks at a grapheme boundary.
  - A block-display element always occupies its own row. Text before it and after it on the same line forms separate rows.
- **Tabs:** tabs advance to the next multiple of 4 base-font spaces, measured from the row start.
- **Unsupported input:** RTL text keeps today's degraded status (`rtlUnsupported`).

### 7.4 Alignment and indent

Row `x` is `indent + max(0, offset)`, where `offset` is:

- 0 for left
- `(avail − rowWidth) / 2` for center
- `avail − rowWidth` for right

The offset is clamped at 0 (RT-D05, revision 3). A row wider than `avail`, such as an oversized element, starts at `indent` under every alignment and overflows only to the right. The row's leading edge, and the caret before an element in it, stays inside the nonnegative scroll range, and the trailing edge is reached through the `widestShaped` range (§4 R4). Rows that fit are aligned exactly as before.

Justify applies to every row except the line's last row and rows that end in a block element. Runs are split at whitespace, and the slack is distributed equally among the whitespace gaps by offsetting the following runs. Caret positions inside a widened gap belong to the gap's end.

### 7.5 Heightmap

`Heightmap` gains `setTextHeights(entries: { line; height }[])`. Entries are sparse: only lines whose height differs from `lineHeight`. `lineTop`, `totalHeight` and `lineAtHeight` include them, and the `'text'` region spans the full text height. With no entries, the arithmetic and revision behavior are unchanged.

- **Estimates:** a line that has not been shaped gets an estimated height:
  - spacing plus rows × the block text box
  - rows = `max(1, ceil(length × spaceAdvance × sizeRatio / avail))`
- **When heights are replaced:** a measured height replaces the estimate when the line is shaped. Text heights are remapped on `setText` the same way the shape cache is, and changed lines fall back to their estimates.
- **Scroll anchoring:** when a height above the first visible line changes, `scrollTop` moves by the same delta, so the first visible line stays still.
- **Width changes:** changing the wrap width invalidates every shaped line and estimate.

### 7.6 Elements in layout

An element run is atomic: exactly one U+FFFC, with width and box from `measure`, `maxWidth` set to the row's available width, and no glyphs. Its record must be live and its type defined. A width larger than `maxWidth` is not clamped: the element takes a row of its own, and horizontal scroll covers the overflow (§4 R4).

**Element edges are authoritative (RT-D01).** In rich mode, `pos` and `pos + 1` of every live element record are cluster boundaries for:

- caret movement and deletion (`input/keyboard.ts` `lineBoundary`, `boundaryAt`, `delete`)
- selection snapping (`input/accessibility.ts` `boundary`/`readSelection`, pointer `boundaryAt`)
- layout clusters (`TextLayout.boundary`, `clustersForLine`)
- hit testing

These edges override the Unicode grapheme segmentation that would otherwise group U+FFFC with a following combining mark (U+FFFC U+0301 is one grapheme). The trailing mark becomes its own cluster and renders as a glyph on its own.

- **Mechanism.** `EditorCore` gains `setElementEdges(fn: ((from, to) => readonly number[]) | null)`, set by the rich attachment through the bridge. It returns the sorted edge positions in a range. The boundary functions consult it only when it is set, so without rich mode the existing segmentation is untouched.
- **Native fallback reconciliation (RT-D01, revision 3).** `InputController.input`'s splice path (`input/input.ts:294-303`) diffs the textarea against the window and snaps the splice ends with `boundary(old.value, from, -1)` and `boundary(old.value, a, 1)`. In rich mode, both snaps honor element edges: the live edges inside `[old.start, old.end]`, translated to window-local offsets.
  - A splice end that falls on an element edge stays there, instead of expanding to the grapheme that would include the placeholder.
  - **Combining mark changed:** for U+FFFC U+0301 → U+FFFC U+0300, the first difference is offset 1, which is an edge. The splice is `[1,2)` → U+0300, the placeholder is untouched, and the element keeps its id.
  - **Placeholder changed:** when the diff covers the placeholder itself (U+FFFC U+0301 → `x` U+0301), the splice includes `[0,1)`, and §5.3 drops the record as a genuine replacement.
  - The window-local `boundary` helper takes an optional sorted edge list. Without rich mode it receives none, so the plain splice is byte-for-byte the current behavior.
  - The same edge list is passed to `AccessibilityBridge.readSelection` (`input/accessibility.ts:118-128`), so native selection changes snap to element edges too.
- **Deletion.** Delete at `pos` removes exactly `[pos, pos + 1)`. Backspace at `pos + 1` removes exactly `[pos, pos + 1)`. An adjacent combining mark stays.
- **Placeholders that are not elements.** A U+FFFC without a live record, or with an undefined type, is ordinary text: it renders as a normal glyph and follows normal grapheme rules.

### 7.7 Coordinates and hit testing

These rules hold in rich mode (RT-D05). A position `b` at a soft row boundary (`b = rows[r].to = rows[r + 1].from`) has two visual locations:

- side −1: the end of row `r`
- side 1: the start of row `r + 1`

The caret's side is the CodeMirror `SelectionRange.assoc` of the main selection head. A head with assoc 0 is treated as side 1. The side matters only at soft boundaries. Everywhere else both sides resolve to the same row.

- **`coordsAtPos(pos, view, side = 1)`** returns the row selected by `pos` and `side`: left is `row.x + advance`, top and bottom are the row's top and bottom. Existing callers (`EditorHandle`, plugin host, `SurfaceBridge`) pass no side and get side 1. The renderer's cursor, `ViewHost.localCaret`, `keepCaretVisible` and the IME textarea position pass the head's assoc.
- **`hitAt(coords, view) → { pos, side }`:**
  1. The y coordinate selects the line through the heightmap, then the row. Spacing above the first row maps to the first row, and spacing below the last row maps to the last row.
  2. Within the row `[row.from, row.to]`, the result is the nearest boundary using the cluster edges of §7.6. Left of `row.x` it is `row.from`, and right of the row it is `row.to`.
  3. `side` is −1 when the result is `row.to` of a row that is not the line's last, and 1 otherwise.

  So the right half of an element on its own row gives `pos + 1` with side −1 (the caret at the element's right edge on that row), and the left half gives `pos` with side 1. `PointerController` dispatches `EditorSelection.cursor(pos, side)` (and the same for the drag head). The plain `posAtCoords` returns `hitAt(...).pos`.
- **`rangeRects`** uses row-local endpoints. On each row, the piece is `[max(from, row.from), min(to, row.to)]`. The range start is resolved with side 1 and the range end with side −1, so a range ending exactly at a soft boundary paints nothing on the next row. Each rect has the full row height. A selection that continues past the line end adds 8px to its last row, as today.
- **Vertical motion (`input/keyboard.ts`).** In rich mode, ArrowUp and ArrowDown do not sample coordinates:
  1. They take the caret's x (`coordsAtPos(head, view, assoc).left`).
  2. They ask `layout.adjacentRow(head, assoc, dir)` for the adjacent visual row in document order: the next or previous row in the same line, otherwise the last or first row of the neighboring line. Line spacing and block-widget space lie between rows and are never targets, so they are crossed in one step.
  3. They hit-test x within that row (step 2 of `hitAt`), giving `pos` and `side`.

  At the first or last row of the document, the caret stays. With Shift, the same target becomes the head. Home and End keep document-line semantics. Without rich mode, the existing coordinate-sampling code path runs unchanged.
- **Element hit geometry.** `layout.elementBoxes(fromLine, toLine)` returns the visible element boxes in viewport-local CSS px: the same origin as render-layer `info`, the top-left of the editor viewport including the gutter, after scroll. `WidgetLayer` positions element wrappers from this list (§8.4), and pointer events report it (§9.3), so the box a host draws in is exactly the box it hit-tests against.
- **Consumers that switch from `font.lineHeight` to `lineHeight(line)` or the row rect:**
  - renderer overscan
  - line-format backgrounds, bars and gutter markers (the full line height)
  - mark labels (the row)
  - widget-layer block positions below a line, and end-of-line widgets (the last row)
  - `ViewHost.keepCaretVisible` (the caret row)
  - `layout.visible()`

## 8. Rendering (core, `src/render/`, `src/view/`)

### 8.1 Glyphs

`drawRun` requests cells with `{ font: run.font, lineHeight: run.box, baseline: run.baseline }` at `y = run.y`. The atlas key already includes the font string, line height and baseline (`render/atlas.ts:96`), so mixed fonts need no new atlas structure. They share the existing 16MB cap, and the atlas resets as before when full (risk K3).

- **Per-run measurement:** measurement for a run uses `run.font` instead of `variant + base font`.
- **Segment identity:** segment cache identity stays the `runs` array, so a reshaped line rebuilds its segments.
- **Wrapping:** in wrap mode, chunks are not filtered by horizontal scroll.

### 8.2 Decorations

- **Highlights and lines:**
  - Inline `highlight` draws a quad over each row piece of its range, with the row's height.
  - Underline sits at `rowBaseline + max(1, round(s / 14))`, and strike at `rowBaseline − 0.3 × s`. Their thickness is `max(1, round(s / 14))` and their color falls back to the run color.
- **Selected elements:** an element whose range is inside the selection gets the class `emaki-selected` on its widget wrapper. Selection quads are drawn under the DOM element.

### 8.3 List markers

Each frame, for visible lines with a `marker`, the text is drawn on the first row's baseline, right-aligned to `textLeft + indent − 6px`, in the marker style (default: the line's text style). Markers do not affect layout. They are clipped at the text-area edge.

### 8.4 Element content

`WidgetLayer.update` gains an `inlines` list of `{ id, box, content, interactive, label }` for visible element runs. Each `box` comes from `layout.elementBoxes` (§7.7). The list is keyed by the element record's stable `id`, so the DOM survives edits that move it.

**`ElementSpec.interactive` applies to DOM content only (RT-D06, revision 3).**

- **DOM content** (`kind: 'dom'`) with `interactive: true` gets a wrapper with `pointer-events: auto`, and its own elements receive native events.
- **Canvas content** (`kind: 'canvas'`) always gets a wrapper with `pointer-events: none`, whatever `interactive` says. Its pointer events therefore always reach the editor canvas and the `PluginHost.on` listeners (§9.3), with box-relative coordinates and normal caret fallback. A canvas element resolved with `interactive: true` is reported once per element type through the editor's error path (`'interactive applies to dom element content only'`). It is never registered in a way that silently swallows hits.

The existing block and end-of-line widgets (`BlockWidgetSpec`/`EolWidgetSpec.interactive`) keep their current behavior. Mounting, hysteresis, canvas `draw`/`version` and the ledger behave exactly like existing widgets. Non-interactive wrappers keep `pointer-events: none`, so hit testing passes through to the canvas.

## 9. Plugin host additions (core, `src/plugin/runtime.ts`, `src/types.ts`)

All registrations below are owner-scoped to the plugin. They are removed when the plugin is removed or fails, like marks and widgets today. A throwing command, listener or layer is reported and its plugin is removed (`runtime.ts:46-48` semantics).

### 9.1 Commands

```ts
interface CommandContext { readonly state: EditorState; dispatch(spec: TransactionSpec): void; focus(): void }
PluginHost.command(id: string, run: (ctx: CommandContext, args?: unknown) => boolean): () => void
PluginHost.runCommand(id: string, args?: unknown): boolean
EditorHandle.runCommand(id: string, args?: unknown): boolean   // false when unknown
```

- **Id rule:** ids are non-empty strings of at most 128 characters. Registering an active id again throws `RangeError`.
- **Write access:** commands are the only write path a plugin has. The README sentence "it cannot edit the document" becomes "it edits only through commands".

**Guard at the hook-to-command boundary (RT-D07).** `PluginRuntime` keeps a read-only phase depth. It is incremented around every call into plugin or host code made from a frame or update path:

- `docChanged`, `viewportChanged`, `frame` and `destroy`
- animated-mark providers
- render-layer `draw`/`version`
- rich `style`/`layout`/`measure`/`marker` resolvers and canvas element `draw`/`version`

`runCommand` (both `PluginHost` and `EditorHandle`) checks the guard before it invokes the handler. If the depth is above zero, or `EditorCore` is dispatching (for example inside an `EditorHandle.onUpdate` callback), the call is rejected:

- The handler does not run, nothing is dispatched, and `runCommand` returns false.
- The rejection is reported once per call site, through the runtime's error path with `Error('Command rejected during a read-only phase: <id>')`.
- Neither the calling plugin nor the command's owner is removed.

**Context lifetime.** A `CommandContext` is valid only while its handler runs synchronously. After the handler returns, its `dispatch` throws `Error('Command context expired')`, so a context stashed by a hook cannot write later.

**Allowed entry points:**

- `EditorHandle.runCommand` from host code outside update callbacks and frames (toolbar buttons)
- key bindings (§9.2, run from `keydown`)
- plugin event listeners (§9.3, run from DOM events)
- host DOM handlers inside interactive element content

A throwing handler is reported, its owner is removed, and `runCommand` returns false.

### 9.2 Key bindings

`PluginHost.keymap(bindings: readonly { key: string; command: string; args?: unknown }[], precedence?: 'highest' | 'default'): () => void` registers through `EditorCore.addKeymap`, using the existing key syntax such as `Mod-b` (`editor-core.ts:160-177`). A binding runs `runCommand`, and it is unhandled when the command returns false. Dispatch order is unchanged: highest keymaps, then the modal hook, then default keymaps, then the built-in keyboard.

### 9.3 Event listeners

`PluginHost.on(type, listener): () => void`, where `type` is one of:

- `'pointerdown' | 'dblclick' | 'contextmenu'`: the listener receives `{ event, pos: number | null, side: -1 | 1, element?: { id; type; pos; value; box: { left; top; width; height }; x; y } }`.
- `'focus' | 'blur'`: the listener receives `{}`.

**Element hit geometry (RT-D06).**

- **Coordinates.** `element.box` is the element's box from `layout.elementBoxes`. It is in viewport-local CSS px in layout space: the top-left of the editor viewport including the gutter, after scroll and after the editor `scale` conversion (`view-host.ts:28-31`). `x` and `y` are the pointer position relative to the box's top-left, in the same units. They are the same box and units that the content's canvas `draw` receives (`info.width`/`info.height`).
- **When `element` is present.** In rich mode, when the pointer lies inside an element box. `pos` and `side` are the normal `hitAt` result, so a host can inspect a region and fall back to the default.

**Delivery and consumption.**

- **Canvas events.** Pointer listeners receive only events that reach the editor canvas. Non-interactive element wrappers have `pointer-events: none`, so their clicks arrive here with `element` set.
- **Order.** Listeners run in registration order before `PointerController`'s default handling.
- **Consuming.** A listener that returns true consumes the event: the editor calls `preventDefault()` and skips caret placement and selection. Otherwise the default runs and places the caret at `{ pos, side }`.
- **Interactive content.** For elements with DOM content and `interactive: true` (the flag applies only to DOM content, §8.4), the DOM content receives native events directly. Canvas element content always routes through the canvas and these listeners. Those events never reach the canvas or these listeners, and the editor does not interfere with them.
- **Context menu.** `contextmenu` is new. Without a listener, the native menu behaves as today.

### 9.4 Render layers

`PluginHost.renderLayer({ draw(ctx, info): boolean | void; version?(): unknown }): () => void`.

- **Placement:** layers draw, in registration order, on one 2D overlay canvas. The canvas is created lazily, sized to the editor viewport, and placed above the WebGL canvas and below the widget layer, with `pointer-events: none` and its pixels reserved in the ledger.
- **`info`:** `{ width, height, dpr, frameMs, scrollTop, scrollLeft, gutter, contentHeight, fromLine, toLine, lineTop(line), lineHeight(line) }`. Coordinates are CSS px relative to the viewport's top-left corner.
- **Redraw:** the overlay is redrawn when the viewport, document revision, heightmap revision or the layer set changes, when any `version()` changes, or when the previous `draw` returned true (animating).

### 9.5 Geometry for hosts

`PluginHost.lineHeight(line)` and `EditorHandle.lineHeight(line)` return the text height of a line, excluding block widgets. Hosts use them for paging and header/footer placement.

## 10. Public surface

- **`.` (`src/index.ts`):**
  - type exports `CommandContext`, `RenderLayerSpec`, `RenderLayerInfo`, `EditorEventMap`, `RichAttachment`
  - `EditorOptions.rich?: RichAttachment`
  - `EditorHandle.runCommand` and `EditorHandle.lineHeight`
- **`emaki/rich`:**
  - `richText(options)` returning `RichText`: `defineInline`, `defineBlock`, `defineElement`, `effects` (`inline`, `element`, `block`), `set`, `setElement`, `setBlock`, `load`, `toJSON`, `inlineAt`, `inlineIn`, `elementAt`, `blockAt`, `invalidate`, `attachment`
  - the types from §5.1 and §6.1
- **`emaki/engine`:** additionally exports `RichBridge` and `LineStyler`.

## 11. Example and tests

**Example: `examples/rich-text/`**

- **Files:** `index.html`, `main.ts`, `formats.ts`, `elements.ts`, `commands.ts`. It uses only `emaki` and `emaki/rich` exports.
- **Formats:**
  - inline: `bold`, `italic`, `underline`, `color`, `size`
  - block: `heading` (levels 1–3), `align`, `list` (bullet and ordered, with markers)
- **Elements:**
  - `image`: inline, with DOM `<img>`
  - `separator`: block, with canvas content
- **Commands:** host-defined commands (`format.toggle`, `block.set`, `insert.image`, `insert.separator`) bound to `Mod-b`, `Mod-i`, `Mod-u` and others, plus a small toolbar built from `editor.onUpdate` and `rich.inlineAt`.
- **Render layer:** a watermark.
- **Build:** the example joins `vite.config.ts` inputs and gets a link in `examples/index.html`, so `npm run build` covers it.

**Tests**

- `test/rich/store.test.ts`:
  - inline effects, mapping and inclusivity
  - toJSON/load round trip, rejection and retention of unknown types
  - **elements (RT-D01):**
    - `[0,1)` and `[1,2)` with equal image values stay two records with distinct ids
    - replacing the first placeholder with `x` (or with a new U+FFFC) drops its record, and the second keeps its id
    - insertion before or after keeps the id
    - setting an element twice at one `pos` keeps only the last
    - `effects.inline` with an element type throws, and so does an element on a non-U+FFFC position
    - load rejects duplicate element positions
  - **undo and redo (RT-D02):**
    - deleting formatted text and undoing restores text and formats, and redo removes them
    - from `a`, insert `b` and bold `[1,2)` in one transaction; undo gives plain `a` with no throw, and redo gives `ab` with bold `[1,2)`
    - deleting an element and undoing restores the record with its original id
    - **excluded edit after a recorded deletion (revision 3):** from bold `a`, delete `[0,1)` in history, then dispatch `z` at 0 with `addToHistory: false`. The dispatch commits without throwing. Undo re-inserts `a` with its bold restored on exactly the re-inserted `a` and keeps `z`. Redo removes `a` again and keeps `z`. The adapter's `before` desc equals CodeMirror's `startSelection` mapping in the same scenario.
    - **excluded insertion with its own format (revision 5):** bold `a`; delete `[0,1)` in history; one excluded transaction inserts `z` at 0 and sets italic `[0,1)`.
      - undo gives `za`, italic exactly `[0,1)` and bold exactly `[1,2)`
      - redo gives `z`, italic `[0,1)` and no bold
      - a second undo gives the first undo's state again
    - **excluded join after a historical edit (revision 5):** `a\nb` with a list on line 1; replace `[2,3)` with `B` in history (the list stays on line 1); one excluded transaction deletes `[1,2)`, and the join drops the list.
      - undo gives `ab` with no block record on any line
      - redo gives `aB` with no block record
    - **excluded write over historical coverage (revision 6 wording):** bold value v1 on `[0,3)` of `abc`; delete `[1,2)` in history (`ac`, bold v1 `[0,2)`); an excluded transaction sets bold v2 on `[0,2)`. Undo gives `abc`: re-inserted `b` gets v1, and `a` and `c` keep v2 because live differs from `after`.
    - **excluded clear (revision 6):** red on `a`; set blue on `[0,1)` in history; clear the color on `[0,1)` in an excluded, text-free transaction.
      - the excluded transaction adds no undo event (`undoDepth` unchanged)
      - undo leaves `a` with no color
      - redo leaves no color, and a second undo leaves no color
      - control case without the excluded clear: undo gives red, and redo gives blue
    - **excluded block clear on a surviving line (revision 7):** `a\nbc` with a list on line 1; delete `[2,3)` in history (`a\nc`, list kept); clear the list in an excluded, text-free transaction.
      - undo gives `a\nbc` with no block record on line 1
      - redo gives `a\nc` with no list
      - a second undo gives `a\nbc` with no list
      - `undoDepth` is unchanged by the clear
    - **control, recreated line (revision 7):** `a\nb\nc` with a list on line 1; delete `[2,4)` in history.
      - undo gives `a\nb\nc` with the list on line 1
      - redo gives `a\nc`
      - a second undo restores the list
      - the true-join variant (`a\nb`, delete `[1,2)`) also restores the list on undo
    - **excluded prefix on a surviving line (revision 6):** `a\nb` with a list on line 1; replace `[2,3)` with `B` in history; one excluded transaction inserts `x` at 2.
      - undo gives `a\nxb` with the list on line 1
      - redo gives `a\nxB` with the list on line 1
      - a second undo gives `a\nxb` with the list on line 1
      - the excluded-join case above still gives no list
    - **grouped edits (revision 3):** in `ab` with bold `[0,2)`, two adjacent Backspaces (`delete.backward`, within `newGroupDelay`) join into one event. One undo restores `ab` with bold `[0,2)`, and one redo returns to empty.
    - **partial bold, isolated (revision 4):** in `ab` with end-inclusive bold `[0,1)` and `b` plain, delete `[1,2)`.
      - the transaction records one restore although the field is unchanged
      - undo gives `ab` with bold exactly `[0,1)`
      - redo gives `a` with bold `[0,1)`
      - a second undo again gives bold exactly `[0,1)`
    - **partial bold, grouped (revision 4):** the same start, two adjacent Backspaces joined into one event. Undo gives `ab` with bold exactly `[0,1)`, and redo gives the empty document with no records.
    - **typing inclusivity unchanged (revision 4):** typing `x` at 1 after bold `[0,1)` gives bold `[0,2)`, and undo gives bold `[0,1)`.
    - **no-touch edit (revision 4):** an edit that touches no record records no restore (its event has no effects).
    - **grouped edit, then excluded edit:** the same grouped event followed by an excluded insertion before it; undo and redo give exact text and formats, which shows that re-registration against the combined changes is used.
    - **adapter pin:** registration throws `Unsupported CodeMirror history layout` on a synthetic history value without `done`/`undone`, `changes` and `effects`.
  - **load and history (RT-D02):**
    - load, then an undoable format change, then a second load: undo and redo both report false, and the loaded data stays
    - a rejected load changes neither state nor history depth (`undoDepth`/`redoDepth`)
  - **block joins and splits (RT-D03):**
    - in `a\nb` with a heading on line 0 and a list on line 1, deleting `[1,2)` leaves only the heading
    - undo restores the heading on line 0 and the list on line 1, and redo leaves only the heading
    - a list on line 1 only, joined: line 0 has no format afterwards, and undo restores the list
    - Enter mid-line or at the end keeps formats on the original line; Enter at the line start moves them with the text; typing at the line start keeps them
    - **replacement that keeps the line (revision 3):** in `a\nb` with a list on `b`, replace `[0,2)` with `long\n`. The result is `long\nb`, and `b` keeps its list. Undo restores `a\nb` with the list on line 1, and redo returns to `long\nb` with the list.
    - **first-character edits (revision 4):**
      - with a heading on single-line `abc`, deleting `[0,1)` keeps the heading on `bc`, and replacing `[0,1)` with `A` keeps it on `Abc`; undo and redo keep it in each state
      - the same on line 1 of `x\nabc`
      - with a heading on single-line `abc`, select-all delete keeps the heading on the empty line 0
    - deleting a whole middle line `b\n` in `a\nb\nc` leaves `c`'s formats intact
    - typing into an empty heading line keeps the heading
    - joining an empty line with the next keeps the next line's formats
- `test/input/rich-fallback.test.ts` (RT-D01, revision 3):
  - **mark-only splice:** with a live element at U+FFFC followed by U+0301, set the textarea value to U+FFFC U+0300 and fire a noncancelable `input`. The dispatched change is exactly `[1,2)` → U+0300, the element keeps its id, and the text is U+FFFC U+0300.
  - **placeholder splice:** setting the value to `x` U+0301 drops the element record.
  - **plain mode:** without rich mode, the same inputs produce the current grapheme-expanded splice.
- `test/layout/rich-layout.test.ts`:
  - mixed-size row metrics
  - wrapping, including overlong words and CJK
  - center, right and justify offsets
  - indent and spacing
  - `coordsAtPos`/`hitAt` round trips across rows and sizes
  - `rangeRects` per row, with an end at a soft boundary painting nothing on the next row
  - `wrap: false`
  - **elements (RT-D01, RT-D05):**
    - for U+FFFC U+0301, Delete at the element removes one character and leaves U+0301; Backspace after the element does the same; boundary snapping stops at `pos + 1`
    - a block separator on its own row followed by text on the same line: a click on the right half gives `pos + 1` side −1 with the caret on the separator row; a click on the left half gives `pos` side 1
  - **vertical motion (RT-D05):** with `spaceAfter: 8` on line 0 and a block widget below it, ArrowDown from line 0's last row reaches line 1's first row in one press, and ArrowUp returns
  - **overflow (RT-D05):** with `wrap: 800` in a 400px text area, `widestShaped` allows `scrollLeft` to reach the row end, and after a resize to 900px the range shrinks; an element wider than `maxWidth` stays reachable by horizontal scroll
  - **oversized aligned element (RT-D05, revision 3):** with 400px available, zero indent and a 600px element under `center` and under `right`:
    - the row `x` is 0
    - `scrollLeft` 0 shows the leading edge, and a click there gives `pos` side 1
    - `scrollLeft` 200 shows the trailing edge, and a click there gives `pos + 1` side −1
    - a fitting 200px element is still centered at 100 and right-aligned at 200
- `test/layout/heightmap.test.ts` (extended): text heights, estimates and anchoring.
- `test/input/rich-ime.test.ts` (RT-D04): on a line `ab` + element + styled `cd` with the caret after `b`:
  - during a multi-character `compositionupdate`, the element box and the styled suffix move right by the preedit width, with the suffix still styled
  - cancel restores the original geometry
  - commit produces the same geometry from committed state
  - `toJSON` and history never contain transient records
- `test/plugin/commands.test.ts`:
  - commands, keymap binding and precedence
  - duplicate ids, isolation
  - event listeners consuming pointerdown and contextmenu
  - render layer lifecycle and redraw triggers
  - **read-only guard (RT-D07):** `runCommand` from `frame`, `viewportChanged`, `docChanged` and an `onUpdate` callback returns false, does not run the handler and leaves the document unchanged, and the caller and owner both stay attached; the same command from `EditorHandle.runCommand`, a keymap and a pointerdown listener dispatches; a stashed `CommandContext.dispatch` throws after its handler returns
  - **element hit geometry (RT-D06):** a canvas element whose left 12px toggles a value, in a wrapped mixed-size row after a scroll:
    - a click inside the left 12px reports `x < 12`, the listener consumes it and the value toggles
    - a click further right is not consumed and places the caret at `{ pos, side }`
    - an interactive DOM element's input receives its native click, and no listener is called
    - **interactive flag on canvas content (revision 3):** the same canvas element registered with `interactive: true` still has a `pointer-events: none` wrapper, delivers the consumed and fallback hits exactly as above, and reports the flag once through the error path
- `test/render/rich-glyphs.test.ts`:
  - atlas requests carry per-run font, box and baseline
  - highlight, underline and marker quads
  - **warmed-cache repaint (RT-D04):** render a styled line, dispatch a color-only effect with no doc or selection change, and the next frame's text instances carry the new color; undo restores the old color the same way; a block `align` change moves the row without any doc change
  - **mixed shift-and-format transaction (RT-D04, revision 3):**
    - warm the cache for `a\nb\nc`, then in one dispatch insert `\n` at 0 and color `[3,4)` (`b`) red
    - the next frame shows `b` red on line 2, and `c` on line 3 is not reshaped (its remapped cache entry is reused)
    - undo shows `b` uncolored on line 1, and redo shows it red on line 2 again
    - the same case with a heading set on `b` updates `lineHeight(2)` on the next frame
  - **retained-line hit round trip (RT-D04, revision 4):** after that dispatch, without reshaping `c`:
    - `c`'s cached row range is `[5,6]`
    - `hitAt` on `c`'s row returns 5 or 6
    - `coordsAtPos(5)` lies on line 3
  - **caret evaluation after the flush (RT-D04, revision 4):** in rich mode with variable line heights, a host dispatch inserts a tall heading line before the caret line and moves the selection into new content far below.
    - after the dispatch, `scrollTop` brings the caret row into view, using the post-`setText`, post-flush layout
    - `ViewHost`'s early subscriber reads no geometry; a spy confirms `keepCaretVisible` ran after `flushInvalidations`
    - plain mode keeps immediate evaluation
  - **pending remeasure survives an unrelated edit (RT-D04, revision 4):** call `rich.invalidate` for an image on line 0 after its `measure` result changes, then dispatch an edit on line 1 before any frame. The next frame shows the image box at the new size, and the pending range has been mapped, not discarded.
- `test/examples/rich-text.test.ts`, with the same harness as `showcase-plugins.test.ts`:
  - bold, italic, underline, color and font size change run fonts and metrics
  - a heading line is taller
  - center alignment offsets the row
  - list markers are drawn
  - the image element widget is mounted at its box
  - the separator occupies its own row
  - `Mod-b` runs the host command
  - undo restores formats
  - JSON round trip

Existing core, vim, board, diff, language, plugin, decor, layout, render, input and view suites stay unchanged and green.

## 12. Decisions

| Id | Decision | Rationale and rejected alternatives |
| --- | --- | --- |
| R1 | Core owns geometry; `emaki/rich` owns format data (§4). | Row breaking needs the layout's internal width indexes. Putting format data in a subpath keeps plain editors free of it. Rejected: a separate rich layout class duplicating `TextLayout` (two code paths to keep in sync for coordinates and caching). |
| R2 | Rich mode is enabled by one `EditorOptions.rich` attachment; otherwise nothing changes. | This is the zero-cost requirement. Rejected: switching modes automatically when a plugin defines a format (it would reconfigure state and layout mid-session). |
| R3 | Format data lives in a CodeMirror StateField with `invertedEffects`. | Formats then follow undo and redo, including formats lost to a deletion. Rejected: marks and line formats with a host-supplied history hook (two histories that drift apart). |
| R4 | Plugin marks and line formats stay presentation-only and unchanged. Metric-affecting data comes only from rich formats. | Marks are ephemeral, owner-scoped and outside history. Making them metric-affecting would tie layout to plugin lifecycles. |
| R5 | Elements are U+FFFC placeholders, each with one independent element record that is mapped with `TrackAfter` and never merged. Element edges override grapheme segmentation in rich mode. | Atomicity, deletion, undo and mapping follow the placeholder character. A replaced placeholder loses its record, and an adjacent combining mark is not deleted with the element. Search and plain-text copy see one character. Rejected: zero-width anchors (no caret stop, and they need special mapping), and treating elements as inline ranges (they merge and map by endpoints). |
| R6 | Elements render through the existing widget layer, keyed by a stable record id. | Reuses DOM/canvas content, hysteresis and the ledger. Images stay out of the glyph atlas. |
| R12 | History inverses are region snapshots (`restore`), and `load` resets history. | Per-write inverses collapse on new text, and stale events could overwrite loaded data. A snapshot of `tr.startState` over the affected region restores exactly and is symmetric for redo. |
| R13 (revision 4) | A block line's identity is its boundaries. Records are dropped only on a join (start boundary deleted and `mapPos(s, 1)` is not a line start in the new document) or a removal (all of the line's characters plus one boundary deleted). Otherwise they attach to `lineAt(mapPos(s, 1))`. | Character edits inside a line, including its first character, never strip its formats. True joins keep the first line's formats, replacements that keep a line keep its formats, and split behavior is unchanged. Revisions 2 and 3 tied identity to particular characters and failed opposite cases. |
| R14 (revision 4) | Pending invalidations are position ranges mapped through every transaction until flushed, and never discarded. The flush runs in `onPresentation` after `layout.setText` and first in each frame. Rich-mode caret visibility is evaluated after the flush. Retained lines shift all position-bearing fields. `layout.styleRevision` is in the render keys. IME uses transient mapping through the preedit ChangeSet. | No rich geometry is read from a stale layout, retained rows hit-test to current offsets, a remeasure survives intervening edits, and every dispatch path repaints. |
| R20 (revisions 6 and 7, replaces the revision-5 key ownership) | Conditional restore. A restore stores `before`, `after`, `reinserted` and `recreated`, all in post-undo coordinates. Inline and element positions become `before` when they are re-inserted text or still hold `after`. Block lines become `before` only when the historical action removed the line (`recreated`) or when the line still holds `after`. Otherwise the live value is kept. Block lines resolve through their boundary anchors in the restored document. | History undoes only what the historical action did and still stands. Excluded sets, overwrites and clears (including text-free clears that CodeMirror never maps) win, excluded joins are not resurrected, and prefixed surviving lines keep their formats. Exact inclusive-boundary and grouped results are unchanged, and no record keys are needed. |
| R19 | A restore is recorded whenever a transaction carries rich effects or its changed ranges touch a record, even if the forward field is unchanged. Snapshot inline ranges map exclusively. | Undo restores exact coverage at inclusive boundaries in both isolated and grouped history, while live typing inclusivity is unchanged. |
| R17 | `src/rich/history-adapter.ts`, pinned to `@codemirror/commands` 6.11.1, registers each `restore` value against its event's inverse changes. On event mapping it converts the pre-undo `mapping` into post-undo coordinates (`mapping.mapDesc(owner, true)`). | CodeMirror maps stored effects with a pre-undo map but groups them with post-undo maps. The adapter makes both paths exact without patching CodeMirror, clamping offsets or dropping history. emaki already pins this internal layout (`core/undo-budget.ts`). |
| R18 | Alignment offsets are clamped at 0. `ElementSpec.interactive` applies to DOM content only, and canvas content always routes through the editor canvas. Native fallback splices honor element edges. | Oversized rows stay reachable, canvas elements never swallow hits, and native input cannot replace a placeholder it did not change. |
| R15 | Soft-boundary caret side uses `SelectionRange.assoc`. Vertical motion is row enumeration. Horizontal scroll follows the widest row. | Both visual sides are reachable, spacing never traps the caret, and fixed-width or oversized content stays reachable. |
| R16 | The read-only guard lives in `PluginRuntime` at `runCommand`, and command contexts expire. | `EditorCore`'s re-entrancy check does not cover frame and viewport hooks. |
| R7 | Metrics are proportional to the base font (§7.2), not measured font bounding boxes. | Deterministic in jsdom and across browsers. A base-style rich line equals the non-rich row height. |
| R8 | Plugins write only through commands. | Keeps hooks read-only (no re-entrant dispatch) while giving shortcuts and toolbars one path. |
| R9 | Render layers draw on one lazily created 2D overlay canvas above text. | Enough for watermark, header/footer and page boundaries. Rejected: injecting into the GL passes (couples host drawing to atlas and geometry internals) and a canvas below text (hidden by the editor background). |
| R10 | Pagination, rich clipboard, stored marks, a table model and LaTeX are left to the host (user-QA #1–#3, #7). | Not generic primitives. The listed primitives are enough to build them. |
| R11 | The example joins the vite build. | Matches the other examples, and `npm run build` checks that it type-checks and bundles. |

## 13. Verification

- **V0:** Before any edit, run `npm run check` and `npm test` on 1af490a and record the exit status and test counts (overall and `test/vim`) in the first plan's progress file. This becomes the no-regression baseline.
- **V1:** `npm run check && npm test` pass, with test counts equal to or above V0 and no existing test modified, except additive changes in `test/layout/heightmap.test.ts`.
- **V2:** `npx vitest run test/rich test/examples/rich-text.test.ts test/layout/rich-layout.test.ts test/input/rich-ime.test.ts test/input/rich-fallback.test.ts test/plugin/commands.test.ts test/render/rich-glyphs.test.ts` pass, including every revision-2 and revision-3 regression listed in §11.
- **V3:** `npm run build` passes with the rich-text example included.
- **V4:** `npm run perf` on the non-rich fixtures: keystroke, scroll and first-paint metrics are within run-to-run noise of a baseline run on 1af490a (recorded before and after).
- **V5:** `node scripts/bundle-size.mjs`: record the gzip size of `.` before and after. `emaki/rich` is reported separately. There is no fixed budget, but growth is reported.
- **V6 (manual or e2e, if available):** in `examples/rich-text`, mixed sizes, wrapping, alignment, list markers, image and separator render. Clicking and arrow keys land on the expected rows.

## 14. Risks

| Id | Risk | Mitigation |
| --- | --- | --- |
| K1 | Consumers that still read `font.lineHeight` break rich geometry (caret, widgets, IME position). | §7.7 lists every consumer. A grep check in review for `font.lineHeight` outside the accessors. Rich-layout tests cover coordinates, widgets and caret visibility. |
| K2 | The non-rich hot path slows down. | Single-branch accessors, no styler, sparse heightmap entries, and V4. |
| K3 | Atlas pressure from many fonts and sizes in a shared GL context. | Existing atlas key and 16MB cap with reset. Document it; the example uses few combinations. |
| K4 | Estimated heights cause scroll jumps. | Anchoring to the first visible line (§7.5). |
| K5 | Format effects interact with the history byte budget or the vim undo grouping. | The same `core.undo()`, the byte budget charges effects, and store tests cover undo after deletions. |
| K6 | Scope creep toward a rich-text model. | §3 "left to host" column, R10, and review against this document. |
| K7 | Parallel implementers conflict on `src/types.ts`, `layout.ts` and `editor.ts`. | Plans follow the dependency order in §15. Contracts in §5–§9 are pinned before wave 2. |
| K8 | Region snapshots are large for transactions that touch long formatted ranges (for example select-all and delete). Under revision 4 eligibility, typing at or inside formatted text records one small snapshot per keystroke, and grouped events concatenate them. | Snapshots hold only records touching the region (usually a few). The existing byte budget charges them and trims depth. Store tests check correctness, not size. V4 `npm run perf` covers the plain path only. |
| K9 | The element-edge override diverges from the textarea's own caret movement, which the browser does with plain graphemes. | The native fallback splice and `readSelection` snap with element edges (§7.6), so emaki's document stays correct. Covered by `test/input/rich-fallback.test.ts`. |
| K10 | The history adapter depends on internal `@codemirror/commands` 6.11.1 fields and call sites. | Same pinning discipline as `core/undo-budget.ts`: exact peer version, a layout check that throws on mismatch, and tests for the grouping, event-mapping and pop paths. A `@codemirror/commands` upgrade must rerun them. |

## 16. Review feedback addressed (revision 2)

| Finding | Severity | Resolution |
| --- | --- | --- |
| RT-D01 | high | §5.1 independent `ElementRecord` collection; §5.2 `effects.element`, last write wins per `pos`, no merging; §5.3 `TrackAfter` mapping drops replaced placeholders; §5.4 and §5.5 ids restored on undo, load rejects duplicates; §7.6 element edges authoritative; §11 regressions |
| RT-D02 | high | §5.4 region `restore` snapshot (collapsed regions allowed, symmetric redo); §5.5 load validates first, then dispatches and calls `resetHistory`; §11 mixed insert-and-format and load-with-history cases |
| RT-D03 | mid | §5.3 assoc 1 + `TrackBefore` + normalization, with first-line-wins joins and split rules; §5.4 undo restores both lines; §11 join, split and undo/redo cases |
| RT-D04 | high | §4.1 `onTransaction` field-identity detection, then `invalidateLines`, `styleRevision` in render keys and `requestFrame`; IME transient mapping through the preedit ChangeSet; §11 warmed-cache and IME regressions |
| RT-D05 | mid | §7.7 assoc-based caret side, `hitAt`, row-local `rangeRects`, `adjacentRow` vertical motion; §4 R4 and §7.6 reachable overflow; §11 three cases |
| RT-D06 | mid | §7.7 `elementBoxes` as the shared geometry; §9.3 `element.box` and box-relative `x`/`y` in viewport-local CSS px, canvas-only delivery, interactive DOM untouched; §11 two-region case |
| RT-D07 | mid | §9.1 `PluginRuntime` read-only phase guard checked before the handler, rejection without removal, context expiry, allowed entry points; §11 cases |

### 16.1 Revision 3 (review comm-021009)

| Finding | Severity | Resolution |
| --- | --- | --- |
| RT-D01 | high | §7.6 native fallback splice and `readSelection` snap with element edges; §11 `test/input/rich-fallback.test.ts` (mark-only splice keeps the id, placeholder splice drops it, plain mode unchanged) |
| RT-D02 | high | §5.4 step 5 names both pinned CodeMirror map paths (grouping `index.js:508` in post-undo coordinates; `mapEvent` `:484-486` with a pre-undo map). The `history-adapter.ts` registry converts with `mapping.mapDesc(owner, true)` and re-registers grouped events; application never throws (R17, K10). §11 excluded-edit, grouped, grouped-then-excluded and adapter-pin cases. |
| RT-D03 | mid | §5.3 anchor-character rule decided on the resulting document (R13 revision 3); §11 replacement-keeps-line, whole-line delete, empty-line typing and empty-line join cases |
| RT-D04 | high | §4.1 record in `onTransaction`, then flush after `layout.setText` in `onPresentation` and before each frame (R14 revision 3); §11 mixed shift-and-format case, including undo/redo and height |
| RT-D05 | mid | §7.4 offset clamped at 0; §11 oversized center/right element case |
| RT-D06 | mid | §8.4 and §9.3 `interactive` applies to DOM content only; canvas wrappers stay `pointer-events: none` and the flag is reported; §11 interactive-canvas case |

### 16.2 Revision 4 (review comm-021011)

The reviewer recorded RT-D01, RT-D05, RT-D06 and RT-D07 as resolved.

| Finding | Severity | Resolution |
| --- | --- | --- |
| RT-D02 | high | §5.4 eligibility (rich effects, or changed ranges touching records, regardless of forward field equality); step 4 partial-bold walk-through; step 4a exclusive snapshot mapping for grouped and excluded paths (R19); §11 isolated and grouped partial-bold, typing-inclusivity and no-touch cases |
| RT-D03 | mid | §5.3 boundary-identity rule with join (a) and removal (b) (R13 revision 4); first-character edits keep formats; separator replacement, true join, whole-line deletion and split outcomes retained; §11 first-character delete, replace and undo/redo cases |
| RT-D04 | high | §4.1 actual subscriber order (`ViewHost` first); pending ranges mapped through each transaction, never discarded; flush first in `renderEditorFrame` before `flushBridge`; rich-mode caret evaluation deferred to `view.flushCaret()` after the flush; retained `rows` and element positions shifted by `setText` (R14 revision 4); §11 retained-line hit, caret-after-flush and pending-remeasure cases |

### 16.3 Revision 5 (review comm-021013)

The reviewer recorded RT-D01 and RT-D03 to RT-D07 as resolved.

| Finding | Severity | Resolution |
| --- | --- | --- |
| RT-D02 | high | Superseded by §16.4. §11 cases for excluded insertion with italic, excluded join and excluded overwrite. |

### 16.4 Revision 6 (review comm-021015)

The reviewer recorded RT-D01 and RT-D03 to RT-D07 as resolved.

| Finding | Severity | Resolution |
| --- | --- | --- |
| RT-D02 | high | §5.4 steps 2-3 conditional restore (`before`, `after`, `reinserted`; a position becomes `before` only when it is re-inserted or still holds `after`). Excluded clears win without any mapping, and text-free excluded transactions stay out of the undo stack. §5.3 history block anchors (boundary `TrackAfter` plus `p`) resolve a prefixed surviving line to the same line and a joined line to nothing. The revision-5 keys are removed (R20 revision 6). §11 excluded-clear and excluded-prefix cases, with undo, redo and second undo. The italic-insertion, excluded-join, inclusive-boundary, grouped and excluded plain-insertion cases are unchanged. |

### 16.5 Revision 7 (review comm-021017)

| Finding | Severity | Resolution |
| --- | --- | --- |
| RT-D02 | high | §5.4 step 2 adds `recreated`, the `before` lines the historical action removed by §5.3 rule (a) or (b). In step 3, block lines get `before` unconditionally only when they are in `recreated`. A surviving line always goes through the live-versus-`after` comparison, even when undo re-inserts its first characters, so an excluded block clear is preserved. Worked examples and §11 cover the surviving-line block clear (undo, redo, second undo, unchanged `undoDepth`) and the recreated-line control (rule (b) deletion and true join). Inline re-inserted text, inline clear, prefix and join cases are unchanged (R20 revision 7). |

## 15. Suggested dependency order for implementation plans

1. Contracts: `src/types.ts` additions, the `src/rich/` types, and `Heightmap.setTextHeights`.
2. Plugin host additions (§9), and in parallel the rich store, styles and serialization (§5–§6).
3. Rich layout (§7).
4. Render, widget-layer, view and input consumers (§7.7, §8).
5. Editor wiring, exports and `package.json`.
6. Example, example tests and README ("Rich text" section, plus updates to "Plugins and widgets" and "Decorations and precedence").

Open questions with defaults are in `design-docs/user-qa/rich-text-qa.md`.
