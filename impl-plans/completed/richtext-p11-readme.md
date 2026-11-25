# richtext-p11-readme: document the rich-text extension points

- **Wave:** 5
- **dependsOn:** `richtext-p09-editor-wiring`
- **Design:** §10 (public surface), §15 step 6, AC8
- **writePaths:**
  - `README.md`
  - `impl-plans/progress/richtext-p11-readme.md`
  - `tmp/rich-text-20261125/richtext-p11-readme` (artifact root)
- **sharedPaths:** none

## Intent and context

The README must document the new host-facing surface accurately, against the code as it stands after p09. Imitate the tone and density of the existing `## emaki/board` and `## Plugins and widgets` sections. Before writing each claim, read the final signatures in `src/rich/index.ts`, `src/types.ts` and `src/editor.ts`.

## Non-goals

- No API changes.
- No rewrite of unrelated sections.
- No marketing text.

## File-level changes (`README.md`)

1. **New section `## emaki/rich`**, placed after `## emaki/board`. It contains:
   - a short `createEditor(host, { rich: richText({ wrap }) })` example
   - `defineInline`, `defineBlock` and `defineElement`, with the `InlineStyle`, `BlockLayout`, `BlockMarker` and `ElementSpec` fields and their limits
   - writing formats through `effects`, `set`, `setElement` and `setBlock`, and that elements are U+FFFC placeholders
   - undo/redo behavior (format data is part of history; edits excluded from history win), in one paragraph
   - `toJSON` and `load` (load resets history)
   - wrapping, overflow and the opt-in/zero-cost statement
   - what is left to the host: paging, the rich clipboard, tables, stored marks and the toolbar, per user-QA #1–#3 and #7
2. **`## Decorations and precedence`.** Add one paragraph on the rich-mode precedence (§6.2).
3. **`## Plugins and widgets`.**
   - Replace "it cannot edit the document" with "it edits only through commands".
   - Document `command`, `runCommand`, `keymap`, `on` (the events and the `PointerHit`/`ElementHit` geometry), `renderLayer` and `lineHeight`, plus the read-only-phase rule.
   - Add `EditorHandle.runCommand` and `lineHeight`.
4. **`## Composition and diff`.** Mention the `emaki/rich` subpath.
5. **`## Scripts and metrics`.** Mention `examples/rich-text`.

## Pitfalls

- Every method name, option and limit must match the code exactly. Grep each one before writing it.
- Do not promise vim support in rich mode (user-QA #4).

## Verification

- `grep -n "emaki/rich\|runCommand\|renderLayer\|defineInline\|toJSON" README.md` → every term is present.
- For each documented API name, `grep -rn "<name>" src` → each documented symbol exists. Record the commands and outputs in `tmp/rich-text-20261125/richtext-p11-readme/api-check.log`.
- `npx vitest run test/boundary.test.ts` → exit 0 (the README itself is not scanned, but run it as a sanity check).

## Done criteria

- All five README changes are present.
- The API check log shows no undocumented or misnamed symbol.
- Hashes are logged.
