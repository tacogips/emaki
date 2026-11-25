# richtext-p02-heightmap: variable text heights in the heightmap

- **Wave:** 1
- **dependsOn:** none
- **Design:** §7.5 (heightmap), §4 R2 (no cost when unused)
- **writePaths:**
  - `src/layout/heightmap.ts`
  - `test/layout/heightmap.test.ts`
  - `impl-plans/progress/richtext-p02-heightmap.md`
  - `tmp/rich-text-20261125/richtext-p02-heightmap` (artifact root)
- **sharedPaths:** none

## Intent and context

Rich lines have variable heights (wrapped rows, mixed sizes, spacing). `Heightmap` today models `line * lineHeight` plus sparse block entries (`src/layout/heightmap.ts:Heightmap`). Add sparse per-line *text heights* (overview C3), so that `lineTop`, `totalHeight` and `lineAtHeight` account for them. Estimates, measurement, remapping and scroll anchoring are owned by the layout (p04). This plan only stores and queries the heights.

**Before any edit:** if the serial preflight did not run (no `tmp/rich-text-20261125/preflight/test.log`), run `npx vitest run` and save it as `baseline-test.log` under your artifact root, labeled "possibly concurrent".

## Non-goals

- No estimate logic and no remapping on document edits; the layout pushes a full replacement.
- No API changes to `setBlocks`.

## File-level changes (`src/layout/heightmap.ts`)

- **`setTextHeights(entries)`.**
  - Validate each entry: an integer `line ≥ 0` and a finite `height > 0`, otherwise `RangeError('Invalid text height')`.
  - Ignore `line ≥ lineCount`, and ignore entries whose height equals `lineHeight`.
  - Merge with the block entries into one sorted structure (or a parallel prefix), so that `lineTop` stays a binary search.
  - Bump `version` only when the effective set changed.
- **`textHeight(line)`** returns the entry, or `lineHeight` when there is none.
- **Arithmetic.**
  - `lineTop(line) = line * lineHeight + Σ(extra text heights of lines < line) + Σ(blocks above and below for lines < line) + blockAbove(line)`, where extra = `height − lineHeight`.
  - `totalHeight` includes extras.
  - `lineAtHeight` returns region `'text'` across `[top, top + textHeight)`, then `'below'`.
  - Recommended structure: extend `BlockEntry` with `extra` (text extra) and treat entries with any non-zero field uniformly, so that the prefix array covers `above + extra + below`. `setBlocks` must preserve existing extras for the same line, and `setTextHeights` must preserve blocks.
- **`setLineCount`.** Drop entries with `line ≥ count`. Keep the existing rule that the revision is bumped only when entries existed.
- **Fast path.** With no text heights, every computation and revision change must be identical to today. The existing `test/layout/heightmap.test.ts` cases must pass unmodified.

## Pitfalls

- `setBlocks` currently filters entries with `above === 0 && below === 0` (`heightmap.ts:59`). It must not discard a line that has only a text extra.
- `lineAtHeight` uses `lineHeight` per line between blocks (`heightmap.ts:109,112`). Lines without an entry still use the uniform formula. Do not loop over all lines.
- Do not change the constructor or `setLineHeight` semantics. A changed `lineHeight` changes which heights count as "equal"; recompute the extras from the stored absolute heights.

## Test cases (append to `test/layout/heightmap.test.ts`; do not edit existing cases)

- **`lineTop` with text heights.** `lineHeight 20`, 5 lines, `setTextHeights([{line: 1, height: 50}])` → `lineTop(1) === 20`, `textHeight(1) === 50`, `lineTop(2) === 70` and `totalHeight() === 130`.
- **`lineAtHeight` regions.** At `y = 40`, the result is line 1, region `'text'`. At `y = 69.9`, line 1. At `y = 70`, line 2.
- **Blocks and text heights together.** `setBlocks([{line: 1, above: 10, below: 0}])` plus a text height of 50 on line 1 → `lineTop(1) === 30` and `lineTop(2) === 80`. The order of the two calls does not matter.
- **Revision.** Setting the same heights twice → the revision is unchanged. An entry equal to `lineHeight` → no entry and no revision bump.
- **`setLineCount(2)`** drops the entry on line 3. `textHeight(3)` after re-growing → `lineHeight`.
- **Validation.** A negative height, `NaN` or a non-integer line → `RangeError`.
- **Fast path.** With no text heights, `revision` behavior on `setLineCount` matches the existing "keeps revision without blocks" test.

## Verification

- `npx vitest run test/layout/heightmap.test.ts test/render/heightmap-geometry.test.ts test/input/vertical-motion.test.ts` → exit 0.
- `npx tsc --noEmit` → exit 0, apart from siblings' in-flight files.

## Done criteria

- All cases pass.
- The existing cases are unmodified (`git diff 1af490a -- test/layout/heightmap.test.ts` shows additions only).
- The progress log records hashes and exit codes.
