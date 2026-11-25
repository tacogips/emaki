# richtext-p04-rich-layout: rows, wrapping, mixed metrics, alignment, elements, coordinates and hit testing in TextLayout

- **Wave:** 2
- **dependsOn:** `richtext-p01-core-contracts-plugin`, `richtext-p02-heightmap`
- **Design:** §4 R4 (wrap and overflow), §4.1 item 4 (retained geometry shift), §7.1–§7.7, §12 R1, R7 and R15, §14 K1, K2 and K4
- **writePaths:**
  - `src/layout/layout.ts`
  - `src/layout/rich-flow.ts`
  - `test/layout/rich-layout.test.ts`
  - `impl-plans/progress/richtext-p04-rich-layout.md`
  - `tmp/rich-text-20261125/richtext-p04-rich-layout` (artifact root)
- **sharedPaths:** none

## Intent and context

Core owns rich geometry (R1). When a `LineStyler` is set, `TextLayout.shape(n)` produces rows with per-run fonts and metrics, element boxes, alignment, indent, spacing, justify and soft wrap. Every coordinate and hit-test API becomes row-aware. Without a styler (`rich === false`), every code path and result must be identical to today's. Contract: overview C5. Inputs come from `LineStyler` (overview C1).

## Non-goals

- No rendering, view or input edits (p06, p07, p05).
- No style resolution: the styler supplies already-merged spans and a block layout.
- No UAX#14 line breaking.
- No RTL support (keep `rtlUnsupported`).

## File-level changes

### `src/layout/rich-flow.ts` (new, pure functions, no DOM)

**`layoutRichLine(input): { runs, rows, width, height, background }`.** Inputs:

- the line's text and `from`
- `RichLineInput`
- a measure function `(text, font) => width`
- the base font (`size` parsed from `LayoutFont.font`, plus `lineHeight` and `baseline`)
- `avail` (the wrap width minus indent, or `Infinity` for `wrap: false`)
- an `isEdge(pos)` predicate

Responsibilities:

- **Fonts and metrics** (§6.2 and §7.2).
  - Each run's effective style is `run.style = { ...block.text, ...span.style }`, stored on the run so that the renderer reads color, highlight, underline and strike from it.
  - The run CSS font is `${style} ${weight} ${size}px ${family}`, built from `run.style` and falling back to the base font family and size.
  - `ShapedLine.background = block.background`.
  - **Plugin marks win last (§6.2).** The existing `fontVariants` ranges (from plugin marks, through `setFontVariants`) override `fontWeight` and `fontStyle` on the runs they cover. Split runs at the variant edges. `layout.ts` passes these ranges into `layoutRichLine` as an extra input.
  - `box = s × base.lineHeight / base.size` and `baseline = s × base.baseline / base.size`.
  - Elements: `box = height`, `baseline = ascent`, measured once with `maxWidth = avail`.
- **Row breaking** (§7.3).
  - Break after whitespace, between CJK ideographs and kana (`/[぀-ヿ㐀-鿿豈-﫿]/`), and on both sides of an element.
  - An overlong word breaks at a grapheme boundary.
  - A block-display element gets its own row.
  - Tabs advance to multiples of 4 base spaces measured from the row start.
- **Row metrics.** `ascent = max(run.baseline + max(0, shift))`, `descent = max(run.box − run.baseline + max(0, −shift))`, and `height = (ascent + descent) × lineSpacing` with the extra leading split equally above and below. An empty line gets one row from the block text style. `lineHeight = spaceBefore + Σ rows + spaceAfter`.
- **Alignment and justify** (§7.4).
  - `x = indent + max(0, offset)`.
  - Justify every row except the last and rows ending in a block element. Split runs at whitespace and distribute the slack equally over the gaps.
  - Caret positions inside a widened gap belong to the gap's end.

### `src/layout/layout.ts` (additive; the plain path is untouched)

- **Fields and API.** Add the C5 fields and API.
  - `rich` returns `styler !== null`.
  - `setStyler`, `setWrapWidth`, `setElementEdges` and `invalidateLines` evict the affected cache entries, increment `styleRevision`, and invalidate the affected measured heights and estimates.
- **`shape(n)` when rich.**
  - Call `styler.line(n, doc)` (the doc is `this.text`, which is the presentation document). Call `layoutRichLine` with measurement through `measureDirect` and per-run `font` selection: generalize `selectVariant` to accept a full font string when `run.font` is set.
  - Store the runs (with `font`, `box`, `baseline`, `y`, `row`, `element` and `style`), `rows`, `height` and `background` on the `ShapedLine`.
  - `line.width` is the widest `row.x + row.width`, so that `widestShaped` covers overflow (§4 R4).
  - Record the measured height. When it differs from the previous height (or the estimate) for a line above the last `visible()` query top, push `{ line, delta }` onto `heightCorrections`.
  - Push the heights to the heightmap through `heightmap.setTextHeights`, batched: mark dirty and flush at the start of `visible()`, `lineHeight()`, `coordsAtPos()` and `hitAt()`.
- **Estimates** (§7.5). For lines not yet shaped, the estimate is `spaceBefore + spaceAfter + rows × blockTextBox`, with `rows = max(1, ceil(length × spaceAdvance × sizeRatio / avail))`, computed from `styler.block(n, doc)`.
  - Recompute only the changed lines on `setText`, and all lines on `setStyler` or `setWrapWidth`.
  - Without a styler, push no entries.
- **`setText` remap** (`layout.ts:138-150`). When a cached line moves by `delta`, also shift `rows[].from/to` and element positions, and move its measured height to the new line index. Changed lines drop their measured height and fall back to the estimate.
- **`boundary(pos, bias)`.** Honor `elementEdges` (an edge inside a grapheme is a boundary). `clustersForLine` must split a cluster at an edge.
- **`lineHeight(line)`** returns `heightmap.textHeight(line)` when rich, else `font.lineHeight`.
- **Coordinates** (§7.7):
  - `rowAt(pos, side)`: at a soft boundary `b = rows[r].to = rows[r+1].from`, side −1 gives `r` and side 1 gives `r + 1`.
  - `coordsAtPos(pos, view, side = 1)`: left is `row.x + advance-within-row`, top and bottom come from the row.
  - `hitAt`: y selects the line, then the row (spacing maps to the first or last row), then x gives the nearest boundary within `[row.from, row.to]` using edges. Side is −1 when the result is `row.to` of a non-last row, else 1.
  - `hitInRow(target, x)` is the x step only.
  - `adjacentRow(pos, side, dir)`: the next or previous row in document order across lines; `null` at the document edges.
  - `posAtCoords` returns `hitAt(...)?.pos ?? null`.
  - `rangeRects`: row-local pieces, with the start at side 1 and the end at side −1, full row height, and the existing +8px past the line end.
  - `elementBoxes(fromLine, toLine, view)`: viewport-local boxes, `left = view.gutter + row.x + runX − scrollLeft` and `top = lineTop − scrollTop + row.top + baselineOffset`.
- **`visible()`** uses `lineHeight(i)` instead of `font.lineHeight`.
- **`takeHeightCorrections()`** returns and clears the queue.

## Pitfalls

- **Plain path untouched.** Every new branch must test `this.styler` first, and the existing code below it must stay byte-identical in behavior. `test/layout/text-cells.test.ts`, `test/render/*` and `test/input/vertical-motion.test.ts` must pass unmodified.
- **Run identity.** `runWidths`, `runClusters` and `geometryPartitions` are keyed by run identity. New rich runs must register `runClusters` and `runWidthIndex` exactly as `shape()` does today, or `textCells` and `offsetInRun` break.
- **Variant selection.** `selectVariant(run.variant)` builds `${variant} ${font}`. Rich runs must use `run.font` instead, and `advanceTables` must be keyed by the full font string.
- **Height pushes.** Do not push heights to the heightmap inside `shape()` per line; batch them (see above) or `lineTop` becomes quadratic.
- **No styler re-entry.** Never call the styler from `boundary()`, which is a hot path. Use only `elementEdges`.
- **Gap positions.** Positions inside a justify gap resolve to the gap's end in both `coordsAtPos` and `hitAt`.

## Test cases (`test/layout/rich-layout.test.ts`)

Use a `TextLayout` with `measureText: text => ({ width: text.length * 8 })` (scaled by font size where needed) and a fake `LineStyler` built in the test. This covers every rich-layout case in design §11:

- **Mixed metrics.** A base 16px line with a 32px span → row height `2 × base.lineHeight` and baseline from the 32px run. A base-only rich line has exactly `font.lineHeight`.
- **Wrapping.** Wrap at whitespace, overlong word break at a grapheme boundary, a CJK break, `wrap: false` gives a single row.
- **Alignment.** Center, right and justify offsets; indent; `spaceBefore`/`spaceAfter` included in `lineHeight`.
- **Coordinates.** `coordsAtPos`/`hitAt` round trips across rows and sizes. `rangeRects` per row, and an end at a soft boundary paints nothing on the next row.
- **Elements:**
  - U+FFFC U+0301 with edges: `boundary(pos + 1)` returns `pos + 1`
  - a block separator on its own row followed by text: right half → `pos + 1`, side −1, caret on the separator row; left half → `pos`, side 1
- **`adjacentRow`** across `spaceAfter: 8` (and a heightmap block) reaches the next line's first row.
- **Overflow:**
  - `setWrapWidth(800)` with a 400px view: `widestShaped ≥ 800`
  - an element wider than `maxWidth` overflows
  - oversized center and right: row `x` is 0 with 400px available and a 600px element, and a fitting 200px element is centered at 100 and right-aligned at 200
  - oversized element hit testing, for both center and right (RT-P03): with a `LayoutViewport` at scrollLeft 0, `hitAt` with x at the text-area left edge, on the element's leading edge → `{ pos, side: 1 }`. At scrollLeft 200, `hitAt` with x at the text-area right edge, on the element's trailing edge → `{ pos: pos + 1, side: -1 }`.
- **Retained shift.** Shape `a\nb\nc`, then `setText` with `\n` inserted at 0 → the retained `c` has rows `[5,6]` and is not reshaped (spy on `styler.line`). `hitAt` on its row returns 5 or 6.
- **Invalidation and corrections.** `invalidateLines` reshapes only those lines and increments `styleRevision`. A measured height change above the viewport appears in `takeHeightCorrections()`.
- **No styler.** All new methods mirror the legacy results (`lineHeight` is `font.lineHeight`, `hitAt` is `{posAtCoords, 1}`, `rows` is undefined).

## Verification

- `npx vitest run test/layout test/render test/input/vertical-motion.test.ts` → exit 0.
- `npx tsc --noEmit` → exit 0, apart from siblings' in-flight files.

## Done criteria

- All cases pass.
- No legacy test was modified.
- The progress log records hashes and exit codes, plus a note listing every new `if (this.styler)` branch point.
