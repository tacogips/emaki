# richtext-p06-render progress

Status: incomplete; implementation requires continuation before review.

Implemented C6 input fields, per-run glyph font/box/baseline and position, rich segment visibility, style revision and cursor-side cache keys, rich background and decoration drawing, and preliminary markers. Existing render tests were not modified. Evidence hashes are in `tmp/rich-text-20261125/richtext-p06-render/{types.ts,text-pass.ts,renderer.ts,decoration-pass.ts}.before.sha256`, `edit-after.sha256`, `decoration-pass.revision-{before,after}.sha256`, `test-{before,after}.sha256`, and `final-hashes.sha256`.

Verification on the moving shared tree: `npx vitest run test/render` exit 0, 60/60; `npx tsc --noEmit` exit 1 due to `src/rich/index.ts` missing `./styler` and `src/rich/styles.ts` type errors (sibling-owned files). Complete logs: `tmp/rich-text-20261125/richtext-p06-render/{vitest,tsc}.log`.

Outstanding: implement and verify explicit normal plugin font overrides, marker measurement/style and clipping, and comprehensive plan test cases for atlas requests, row heights, backgrounds, markers and both caret sides. Audit rich decorations under horizontal scroll and compare plain regression. `grep -Rn 'font.lineHeight' src/render` is in `font-lineheight.log`: atlas references use the supplied per-request font, animatedRects line 35 is the plain branch, renderer overscan preserves the base unit; decoration-pass line 119 uses base metrics in rich mode and needs reconciliation with the stated audit criterion. No formal review has occurred.

## Continuation 1 ownership blockers

C5 cannot express explicit normal font-weight or font-style overrides: `fontVariantsForLine` drops normal, and `src/layout/rich-flow.ts` only applies bold/italic/numeric variants and cannot independently reset either property. Correct geometry requires a p04-owned variant contract and layout repair; changing glyph font only in p06 would leave measurement and wrapping inconsistent.

Marker placement requires the block indent independent of alignment and resolved marker font metrics. `ShapedRow.x` includes alignment and C5 exposes neither indent nor a resolved marker font; renderer-side font string construction is prohibited by the plan. Request a C5 contract repair or explicit ownership amendment before completing this plan.

`npx tsc --noEmit` continuation exit 1: sibling `src/rich/styles.ts:37-38` type errors; complete log `tmp/rich-text-20261125/richtext-p06-render/continuation1-tsc.log`. Formal reviews remain pending.

Continuation focused coverage added atlas request metrics, wrapped highlights and rules, full-height backgrounds, caret sides and marker bounds. `npx vitest run test/render` exit 0, 65/65 (`continuation1-vitest.log`); `npx tsc --noEmit` exit 0 (`continuation1-tsc-final.log`) on the then-current moving tree. The previous sibling type failure cleared. Test edit evidence: `agent-tests-v1-{before.txt,before.sha256,intent.txt,after.sha256}`. The contract blockers above and the remaining acceptance audit are unresolved.


## Integration review repair

Implementation status: incomplete; implementation_blocked: false. The explicit pre-change plain command-list comparison is not established. The previous ownership blockers are superseded by IR-W3-P06-SCOPE's accepted scope disposition. Formal test-integrity and adversarial reviews remain downstream.

IR-W3-P06-ROWX: glyph, highlight, underline and strike positions include row.x; horizontal scroll is applied once. Rich chunks are unfiltered and the widened view uses line.width, which includes row.x and row.width. New indent/scroll and right-alignment tests failed before the repair (review-negative.log, exit 1, two failed) and pass now. Marker font, box and baseline come from the first non-element row-zero run, with base fallback; text-area clipping uses the existing glyph flag. Marker bounds, metrics and caret-side tests pass. Existing glyph-placement and font-variants tests are unchanged (review-legacy-diff.log, exit 0) and pass in the render suite; they do not establish an identical pre-change command list.

Residual IR-W3-L1 (IR-W3-P06-SCOPE): explicit normal plugin font overrides are a layout concern outside p06. Residual IR-W3-L2: center/right list marker positioning includes alignment; explicit marker font needs a resolved-font contract.

Font-height audit: font-lineheight-final.log uses recursive grep because local grep requires -R for a directory. atlas.ts:94,96,125 uses the request font, which is the run font for rich text and base font for plain text. decoration-pass.ts:35 is exclusively the plain no-rows branch. decoration-pass.ts:119 uses base size/lineHeight ratio to derive rich rule size as explicitly permitted by the plan; fallback is base metrics. renderer.ts:259 keeps the specified base-font pixel overscan in both modes. Rich row, line and marker geometry otherwise uses layout-provided dimensions.

Final-source verification on the shared tree: npx vitest run test/render exit 0, 68/68 (review-final-vitest3.log); npx tsc --noEmit exit 0 (review-final-tsc.log); npm test exit 0, 1794/1794 (review-final-npm-test.log); grep -Rn 'font.lineHeight' src/render exit 0; legacy diff exit 0. Per-edit before/after hashes and intents are review-*-before.sha256, review-*-after.sha256 and review-*-intent.txt; review-final-hashes.log records final source hashes. Earlier review-final-vitest and review-final-vitest2 failures arose from selecting the gutter digit / clipped marker digit in the test and are superseded by the corrected visible-dot assertion.


## Plain regression continuation

Implementation-phase status: complete; implementation_blocked: false. This supersedes the earlier incomplete status and plain comparison gap. A temporary archive of local commit 1af490a4899036f037c27d260a62e5d800ca8830 produced the no-styler fixture command list in `plain-baseline-commands.json` (baseline test exit 0, 1/1, `plain-baseline2.log`; archive location in `plain-baseline-location.txt`). The same document, selection, line background, cursor, and horizontal scroll are asserted against those commands in `test/render/rich-glyphs.test.ts`. This compares recorded drawing commands, including geometry, colors and flags, on the same toolchain; it does not claim pixel-level browser equivalence. The prior IR-W3-P06-SCOPE plain-regression gap is resolved.

Final current-source checks on the shared tree: `npx vitest run test/render` exit 0, 69/69 (`plain-final-vitest.log`); `npx tsc --noEmit` exit 0 (`plain-final-tsc.log`); `npm test` exit 0, 1795/1795 (`plain-final-npm-test.log`); legacy render test diff exit 0 (`plain-final-legacy-diff.log`); recursive font-height audit exit 0 (`plain-final-font-audit.log`). `plain-final-source.sha256` and `plain-test-{before,after}.sha256` record source identities; the matching intent is `plain-test-intent.txt`. Formal test-integrity and adversarial reviews and serial integration remain downstream. IR-W3-L1 and IR-W3-L2 remain the low residuals recorded above.
