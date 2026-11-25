# richtext-p06-render: per-run fonts, rows, highlights, underline and strike, block backgrounds, markers and the caret side in the renderer

- **Wave:** 3
- **dependsOn:** `richtext-p01-core-contracts-plugin`, `richtext-p04-rich-layout`
- **Design:** §6.2 (precedence and layers), §7.7 (consumer list), §8.1–§8.3, §4.1 item 5 (render keys)
- **writePaths:**
  - `src/render/text-pass.ts`
  - `src/render/decoration-pass.ts`
  - `src/render/renderer.ts`
  - `src/render/types.ts`
  - `test/render/rich-glyphs.test.ts`
  - `impl-plans/progress/richtext-p06-render.md`
  - `tmp/rich-text-20261125/richtext-p06-render` (artifact root)
- **sharedPaths:** none

## Intent and context

The renderer must draw the rich `ShapedLine`s produced by p04:

- glyphs in each run's own font, at its row offset
- inline highlight, underline and strike
- block backgrounds
- list markers
- the caret on the correct side of a soft row boundary

Line-format and mark decorations must use the real line and row heights. Without rich lines (no `rows`), output must be identical to today's. Contract: overview C6, which consumes C5.

## Non-goals

- No changes to the atlas: its key already includes the font, `lineHeight` and `baseline` (`atlas.ts:96`).
- No changes to the view or the widget layer.
- No new GL program or shader.

## File-level changes

### `src/render/types.ts`

`RenderInput` gains `cursorSide?: -1 | 1` and `markers?: readonly RichMarker[]`.

### `src/render/text-pass.ts`

- **`drawRun`.** When `run.font` is set, request cells with `font: { font: run.font, lineHeight: run.box, baseline: run.baseline }` and place quads at `y + (run.y ?? 0)` instead of using `this.layout.font`.
  - Tint: `run.style` is the layout's merge of `block.text` and the span style (p04). If `run.style.color` is set, it replaces the token color as the base. `tintAt` then applies line-format and mark colors on top, giving the §6.2 order: default < token < block text < inline < line format < mark.
  - Element runs (`run.element`) draw no glyphs.
- **`rebuildTextSegments`.** When `layout.rich`, do not filter chunks by horizontal scroll (§8.1).
- **`styleHash`.** Include nothing new: the segment identity is `runs` and a reshape creates new runs. Add `layout.styleRevision` to the decoration hash only if needed for marker or highlight quads drawn here.

### `src/render/decoration-pass.ts`

- **Line extents.** Replace each `this.layout.font.lineHeight` used for line formats, bars and gutter markers with `this.layout.lineHeight(format.line)` (the full line).
- **Row-sized decorations.**
  - Mark labels use the row rect from `coordsAtPos`.
  - `animatedRects` uses rows when `line.rows` exists (one rect per row piece, row height).
- **New background passes, in the §6.2 order: block background, then line backgrounds, then inline highlight, then static mark backgrounds.**
  - Block background (`ShapedLine.background`) spans the full line height across the text area.
  - Inline highlight (`run.style.highlight`) covers each row piece of the run, at row height.
- **New overlay pass, before the existing static underline and strike.** Inline underline at `rowBaseline + max(1, round(s/14))` and strike at `rowBaseline − 0.3 × s`, both with thickness `max(1, round(s/14))`. The color falls back to the run color, where `s` is the run font size (derive it from `run.box × base.size / base.lineHeight`, or carry it from the style).
- **Markers.** For `feedback.markers`, draw `marker.text` on the first row's baseline, right-aligned to `textLeft + indent − 6`, through the existing `labelRun` and `drawRun` mechanism in `overlayText`, clipped at the text-area edge.
- **Cursor.** `coordsAtPos(feedback.cursor, view, feedback.cursorSide ?? 1)`.

### `src/render/renderer.ts`

- **Cache keys.** Include `layout.styleRevision` in `viewportKey` (or `key`) and in the background and overlay keys.
- **Overscan.** Use a rich-aware value: `this.layout.font.lineHeight` stays as the plain-path overscan unit, and in rich mode keep the same pixel overscan. Do not compute it per line.
- **Overlay key.** Include `cursorSide` and a markers key in the overlay key.

## Pitfalls

- **Keep the legacy expressions.** Every changed `font.lineHeight` site must keep its legacy expression when `!layout.rich`. Prefer `layout.lineHeight(n)`, which returns `font.lineHeight` in plain mode, so the expression stays numerically identical.
- **Font strings.** Do not build font strings in the renderer. Use `run.font` exactly as provided by the layout, so that atlas keys and measurement agree.
- **Tinting.** Do not double-tint: `tintAt` already applies line-format and mark colors, and the run style color is the base it starts from.
- **Element runs.** Their width must still advance the following runs (the layout already does this). Do not draw them.

## Test cases (`test/render/rich-glyphs.test.ts`)

Use the `recordingGL` and `rasterizer` from `test/support/recording-gl.ts`, a `CanvasRenderer` with a `TextLayout` and a fake `LineStyler` (the same approach as `test/render/glyph-placement.test.ts` and `test/render/font-variants.test.ts`).

- **Atlas requests.** For a 32px run, the requests carry `font.font === run.font`, `lineHeight === run.box` and `baseline === run.baseline`, and quads are placed at the row top.
- **Inline highlight.** It emits one background quad per row piece, with the row height.
- **Underline and strike.** The quads sit at the rules above, with the thickness for `s = 28` equal to 2.
- **Block background.** It spans the full `lineHeight(line)`, including `spaceBefore` and `spaceAfter`.
- **Markers.** `markers: [{ line: 0, text: '1.' }]` with `indent: 24` → the label glyph quads end at ≤ `gutter + 24 − 6`.
- **Caret side.** `cursorSide: -1` at a soft boundary → the caret quad is on the first row's right edge, and `1` → on the second row's left edge.
- **Line-format background** on a rich line covers `lineHeight(line)`, not `font.lineHeight`.
- **Plain regression.** The same document without a styler produces the identical command list as before. Compare against a renderer run with no styler; that requires the existing glyph-placement expectations to be unchanged.

## Verification

- `npx vitest run test/render` → exit 0. All existing render tests are unmodified.
- `npx tsc --noEmit` → exit 0, apart from siblings' in-flight files.

## Done criteria

- All cases pass.
- `grep -n "font.lineHeight" src/render` shows only plain-path uses, each listed in the progress log with a justification.
- Hashes and exit codes are logged.
