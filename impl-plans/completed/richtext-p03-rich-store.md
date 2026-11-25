# richtext-p03-rich-store: format StateField, mapping, conditional undo/redo restore, history adapter, load and serialization

- **Wave:** 2
- **dependsOn:** `richtext-p01-core-contracts-plugin`
- **Design:** §5.1–§5.5 (all of it, including revisions 2–7), §12 R3, R5, R12, R13, R17, R19 and R20, §14 K5, K8 and K10
- **writePaths:**
  - `src/rich/types.ts`
  - `src/rich/store.ts`
  - `src/rich/history-adapter.ts`
  - `test/rich/store.test.ts`
  - `impl-plans/progress/richtext-p03-rich-store.md`
  - `tmp/rich-text-20261125/richtext-p03-rich-store` (artifact root)
- **sharedPaths:** none

## Intent and context

Format data is document data, so it lives in one CodeMirror `StateField` with CodeMirror history as the authority. This plan implements the data model and everything that keeps it correct across edits, undo and redo, edits excluded from history, and load. Style resolution, the registry and the attachment are p08.

The store is constructed with a small registry view, so it can tell element types from inline types and knows each type's inclusivity. Contract: overview C8. Read design §5 completely before starting; every rule below is spelled out there with worked examples.

## Non-goals

- No style resolution, layout, `richText()` or rendering.
- No changes to `src/core/**` (`EditorCore.onTransaction` and `resetHistory` already exist).
- Do not patch `node_modules`.

## File-level changes

### `src/rich/types.ts`

Public data and spec types, used by p08 and the public API:

- `Json = JsonValue`
- `InlineFormat`, `ElementRecord`, `BlockFormat`, `RichFormatsJSON` (version 1, with `inline`, `elements` and `block` arrays)
- `InlineFormatSpec`, `BlockFormatSpec`, `ElementSpec`, `RichTextOptions`, exactly as in §5.1 and §6.1
- the aliases `InlineStyle = RichInlineStyle`, `BlockLayout = RichBlockLayout` and `BlockMarker`

`BlockFormatSpec.marker` returns `{ text: string; style?: InlineStyle } | null`.

### `src/rich/store.ts`, `createRichStore(registry)`

- **Field value `RichFields`.**
  - Inline ranges are sorted by `from`, then type.
  - Element records are sorted by `pos`, with a unique `pos` and an id from a per-store counter that is never reused.
  - Block records are `{ pos: lineStart, type, value }`.
  - Values are frozen deep copies, validated as JSON. Non-JSON input throws `RangeError('Invalid format value')`.
- **Effects** (§5.2). Positions refer to the *resulting* document, so the field maps first and applies effects afterwards.
  - `inline`: replace type T on `[from, to)`, splitting or trimming existing T ranges. `null` removes it. Adjacent or overlapping equal values merge. `from >= to` or out-of-range positions throw `RangeError`. An element type throws `RangeError`.
  - `element`: `pos` must hold U+FFFC in the new doc, otherwise `RangeError('Element must be placed on U+FFFC')`. A set at an occupied `pos` replaces the record with a new id, so the last effect wins. `null` removes it.
  - `block`: `pos` is normalized to its line start, with one value per type per line.
- **Mapping** (§5.3):
  - Inline: `from` with assoc 1; `to` with assoc −1, or 1 when `registry.isInclusive(type)` (true for unknown types). Ranges that become empty are dropped.
  - Elements: `mapPos(pos, 1, MapMode.TrackAfter)`; `null` drops the record. Never merge, never move onto a new U+FFFC.
  - Blocks: the boundary-identity rule, with join (a) and removal (b), decided on `tr.newDoc`, attaching to `lineAt(mapPos(s, 1)).from`. A single-line document's line 0 is never removed. Collisions keep the earlier old line.
  - Export the mapping as `mapForPresentation(fields, changes, newDoc)`, so that p08 applies identical rules to the IME preedit. It is pure and assigns no new ids.
- **Format-only isolation.** A `transactionExtender` adds `isolateHistory.of('full')` when a transaction has rich effects and no doc change.
- **`invertedEffects`** (§5.4). Eligibility: the transaction has any rich effect (including `restore`), or a changed range `[fromA, toA]` touches a record (inline `from ≤ toA && to ≥ fromA`; element `pos ≤ toA && pos + 1 ≥ fromA`; block on lines `lineAt(fromA)..lineAt(toA)`). Eligible transactions produce one internal `restore` effect, all in `tr.startState` coordinates:
  - `region [rf, rt]`, which may be collapsed
  - `before`: the startState records in the region
  - `after`: the tr.state records mapped back through `tr.changes.invert(startDoc)`; inline ranges map exclusively and collapsed ones are dropped
  - `reinserted`: the deleted `[fromA, toA)` ranges
  - `recreated`: the before-lines that `tr` removed by rule (a) or (b), as a flag on those before block records
  - Block records carry two anchors: the boundary `s − 1` and `s`.
- **Applying `restore`** (step 3), after mapping, per type within the region:
  - Inline and elements on `reinserted` positions, and block lines in `recreated`, get `before` unconditionally.
  - On surviving positions and lines whose live value deep-equals `after` (absent equals absent; elements compare by id), the result is `before`.
  - Otherwise the live value is kept.
  - Build maximal spans with no merging. Elements require U+FFFC. Block lines resolve through the anchors exactly as rule (a), and a line that resolves to nothing contributes nothing. Never throw.
- **`restore.map`.** Delegates to the history adapter (below). `before`, `after` and `reinserted` inline ranges map exclusively (from with assoc 1, to with assoc −1). Elements use TrackAfter, block anchors use (TrackAfter, assoc 1), and the region endpoints use assoc −1 and 1.
- **Queries.** `inlineAt` includes inclusive types at a range end. `inlineIn`, `blockAt(state, line)` (returns a `type → value` record), `elementAt`, `elementsIn`. `toJSON`: inline sorted by `from` then type; elements and blocks by position; no ids.
- **`loadSpec(state, json)`.**
  - Validate the version (1), every position, that each element `pos` holds U+FFFC with no duplicate positions, block lines in range with no duplicate type per line, and JSON values. Any violation throws `RangeError` before returning.
  - Return `{ effects: <internal replace-all effect>, annotations: Transaction.addToHistory.of(false) }` with fresh element ids.
  - The caller (p08) dispatches it and then calls `resetHistory`.
- **`invalidationRanges(tr)`** returns the `tr.state.doc` ranges of every rich effect (including applied restores) and of every block record added, removed or changed.
- **`noteTransaction(tr)`** forwards to the adapter's registration.

### `src/rich/history-adapter.ts` (§5.4 step 5, R17)

- **Pinned version.** State in a top comment that it is pinned to `@codemirror/commands` 6.11.1 (imitate `src/core/undo-budget.ts:trimUndoHistory`).
- **Registration.** Keep a `WeakMap<RestoreValue, ChangeDesc>`. After every committed transaction, read `historyField` `done` and `undone` from the top down. Register each `restore` value in each event not yet seen (tracked in a `WeakSet` of events) against `event.changes.desc`, and stop at the first event already seen. Throw `Error('Unsupported CodeMirror history layout')` when `done`, `undone`, `changes` or `effects` are missing.
- **`mapRestore(value, mapping)`:**
  - **Registered value.** `owner.length === mapping.length` is required. Map with `postMap = mapping.mapDesc(owner, true)`, then register the result against `owner.mapDesc(mapping)`.
  - **Unregistered value** (a fresh grouping value) → map with `mapping` as given.

## Pitfalls

- **Coordinate spaces for effects.** Effects in a single transaction spec refer to the post-change document, so the field maps existing data through `tr.changes` before applying effects.
- **Exclusive mapping is for snapshots only.** Never use exclusive mapping for live records, where inclusivity applies. Never use inclusive mapping for snapshots.
- **No document in `StateEffect.map`.** Block snapshot resolution needs the document, so it happens in apply, not in `map`.
- **Text-free excluded transactions.** CodeMirror never calls `map` for them (`index.js:240-241`). Correctness for excluded clears comes from the live-versus-`after` comparison at apply time.
- **Element ids.** They must survive mapping and restore (the same id comes back on undo of a deletion), and no id may be live twice.
- **Shared history byte budget.** Do not create large snapshots: only records touching the region. The budget charges them automatically.

## Test cases (`test/rich/store.test.ts`)

Use `EditorCore` from `src/core/editor-core.ts` with `extensions: store.extension`, register `core.onTransaction(tr => store.noteTransaction(tr))`, and use a registry stub with `image` as an element type and `bold`/`color`/`italic` as inclusive inline types. Implement every case listed in design §11 under `test/rich/store.test.ts`, verbatim, with exact text and record assertions. In summary:

- **Inline:** set, split, merge, null removal, inclusive and non-inclusive typing at the end, queries, `toJSON` order.
- **Elements (RT-D01):**
  - adjacent equal images stay two records with distinct ids
  - a replaced placeholder drops its record, including replacement by a new U+FFFC
  - insertion before or after keeps the id
  - the last set at one `pos` wins
  - `effects.inline` with an element type throws
  - an element on a non-U+FFFC position throws
  - load rejects duplicate positions
- **Undo and redo (RT-D02):**
  - formatted deletion
  - mixed insert-and-format (no throw; undo gives plain `a`, redo gives bold `[1,2)`)
  - element deletion restores the same id
  - excluded insertion after a recorded deletion (commits, undo gives `za`, bold only on `a`)
  - grouped Backspaces
  - grouped then excluded
  - partial bold isolated and grouped (bold exactly `[0,1)`)
  - typing inclusivity unchanged
  - a no-touch edit records no effects
  - excluded insertion with italic
  - excluded write over historical coverage
  - excluded clear (with an `undoDepth` check and a control without the clear: red then blue)
  - excluded block clear on a surviving line (`a\nbc`) plus the recreated-line controls (rule (b) and a true join)
  - excluded join
  - excluded prefix (`a\nxb` keeps the list)
  - adapter pin (a synthetic history value throws the layout error)
- **Load:**
  - load, edit, load: undo and redo both report false and the data is kept (the test calls `core.resetHistory()` after dispatching `loadSpec`, as p08 will)
  - a rejected load changes neither state nor `undoDepth`/`redoDepth`
  - unknown types are retained and round-trip
- **Blocks (RT-D03):**
  - true join with a heading and a list
  - list-only join, then undo
  - Enter in the middle, at the end and at the start; typing at the start
  - replacement that keeps the line (`long\n`)
  - whole middle-line deletion
  - typing into an empty heading line
  - joining an empty line
  - first-character delete and replace with undo/redo
  - select-all on a single line keeps the heading
- **`mapForPresentation`:** a preedit inserted before an element moves the element, the inclusive end extends over the preedit, and no ids change.

## Verification

- `npx vitest run test/rich/store.test.ts` → exit 0, with every listed case present by name.
- `npx tsc --noEmit` → exit 0, apart from siblings' in-flight files.
- `npx vitest run test/boundary.test.ts` → exit 0. The only imports are `@codemirror/state`, `@codemirror/commands` and relative paths.

## Done criteria

- All cases pass.
- No file outside `writePaths` changed.
- The progress log contains a table mapping each design §11 store case to its test name, with hashes and exit codes.
