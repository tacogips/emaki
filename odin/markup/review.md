# Review: `odin/markup` (Djot Native Preview and Asset Discovery — Retry 11)

## Verdict

**APPROVED (`approved: true`)**

Reviewed the full `odin/markup/` implementation, tests, external consumer, Lean proofs and Oracle comparator, Quint model and strict ITF replay, `check.py` gate, Rust baseline (`6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-markup/src/{lib.rs,djot.rs,tests.rs,typeset.rs}` inspected one file at a time), `odin/markup/design.md` / `design-review.md`, prior `odin/markup/review.md`, and the fresh verification log `.raven/markup-djot-check.log` (`2026-12-16 01:47:03`, newer than every file under `odin/markup/`, last edit `01:38:35`; run directory `.raven/markup-djot-f7j3hz2e`, `manifest.json` `status: "PASSED"`, 77 commands, `ALL CHECKS PASSED`, exit 0).

All four blocking findings from the previous review have been cleanly resolved and independently verified with zero warnings, zero leaks, zero bad frees, and no regressions.

---

## Resolution of Prior Blocking Findings

1. **Opaque fenced blocks and colon divs inside blockquotes (`scan.odin`, `opaque.odin`, `emit.odin`, `markup.odin`, `render.odin`, `review_test.odin`, `consumer/main.odin`):**
   - `scan.odin:347-353` now recognizes opaque fences and colon divs at any quote depth (`qd >= 0`), passing `qd` to `run_opaque`.
   - `opaque.odin:96-363` strips exactly `qd` quote prefixes per interior line (`strip_quotes`/`body_line`), matches closers on stripped lines, terminates unclosed regions cleanly if quote depth drops (resuming scanning at the dropping line), propagates `quote_depth`, and keeps hidden images inert.
   - `Request.text` (`markup.odin:49-59`, `emit.odin:149-191`, `render.odin:165`) exposes the document-owned prefix-stripped body for quoted opaque requests (`source[body]` for unquoted requests) while preserving raw source `Request.body` spans; `render()` passes `req.text` to the provider.
   - Verified by 6 new tests in `review_test.odin` (`quoted_typst_div_is_opaque_and_hides_images`, `quoted_tilde_fence_is_inert_code`, `quoted_typst_fence_makes_a_request_without_prefixes`, `quoted_region_ends_when_the_quote_drops`, `nested_quoted_unknown_div_is_one_code_block`, `quoted_opaque_regions_survive_every_allocation_failure`) and `quoted_regions` in `consumer/main.odin`.

2. **Combined active nesting bounded by `limits.depth` (`scan.odin`, `opaque.odin`, `inline.odin`, `markup.qnt`, `review_test.odin`):**
   - Every `Group` records `cdepth = len(p.frames) + qd`.
   - `inline.odin` checks `p.cg.cdepth + len(p.stk) >= p.lim.depth` for `[`, `![`, `*`, `_`, `{-`, and `p.cg.cdepth + len(p.stk) + depth > p.lim.depth` for nested destination `(` and attribute `{`.
   - `opaque.odin` checks `base + 1 > p.lim.depth` for all fence and div openers and `base + len(lens) + 1 > p.lim.depth` for nested divs and inert fences inside divs.
   - `markup.qnt` models inert fence depth inside divs (`adv_div`) with the new directed trace `inertFenceDepthTest`, enforced in `check.py`.
   - Verified by `combined_nesting_is_bounded_by_the_depth_limit` in `review_test.odin` and `inertFenceDepthTest` in Quint/ITF replay.

3. **Block source anchors around media and display-math splits (`emit.odin`, `review_test.odin`):**
   - `touch_open` and `touch_close` (`emit.odin:56-74`) initialize resumed block `lo`/`line` on matched opening link/style delimiters and extend open block `hi` on matched closing link/style delimiters, while empty resumed paragraphs remain suppressed.
   - Verified by `anchors_include_delimiters_next_to_a_split` in `review_test.odin` (`[a](https://example.org)![](x)` `{0,24}`, `*a*![](x)` `{0,3}`, `![](x)*bold*` `{6,12}`, `![](x)[label](u)` `{6,16}`, `_a_![](x)_b_`, and `{-a-}$$`z`{-b-}`).

4. **Design checks, tracker contracts, replay completeness, proof scope, gate tightening, and budget order:**
   - `consumer/main.odin` installs `mem.Tracking_Allocator` as `context.allocator`, runs all work in `run_consumer()`, restores context, prints `consumer: leaks=0 bad_frees=0` (checked by `check.py`), exits nonzero on violation, and tests all nil/zero entry points (`source_text`, `blocks`, `requests`, `image_targets`, `destroy`, `render`, `view`, `result_destroy`).
   - `replay/main.odin` installs the outer `mem.Tracking_Allocator` (`replay: tracker leaks=0 bad_frees=0`, checked on all passing and mismatch runs) and checks `blocks[i]/lo` unconditionally for all blocks including `.Paragraph`.
   - `review_test.odin` adds display-math and image splits in list and quote contexts (`split_forms_in_heading_list_and_quote_contexts`) and ordered-marker charge-before-allocation (`ordered_marker_is_charged_before_allocation`, matching `scan.odin:631-644`).
   - `markup.odin:126-133` and `proofs/Verified.lean:6-9` accurately scope `step_width` to the inline tokenizer's main loop (with line-scanner progress covered by native tests and Lean `doc` oracle vectors).
   - `check.py` asserts exact local directory sets for all four audited packages (`library`, `consumer`, `oracle`, `replay`) and omits `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY` from non-test `odin build` calls (zero compiler warnings in the log).

---

## Fresh Verification Evidence (`.raven/markup-djot-check.log`)

- **Freshness & Isolation:** Ran after all edits in isolated `.raven/markup-djot-f7j3hz2e` (seed `194`, Odin `dev-2026-12-nightly:709b1cf`, Quint `0.35.0`, Lean `4.36.0`). All 77 commands exited with their expected status; `manifest.json` reports `status: "PASSED"`.
- **Package Boundaries & Linking:**
  - `deps.py` exact directory sets passed: `odin/markup` (`{"odin/markup"}`, production imports only `base:runtime`), `consumer` (`{"odin/markup", "odin/markup/consumer"}`), `oracle` (`{"odin/markup", "odin/markup/oracle"}`), `replay` (`{"odin/markup", "odin/markup/replay", "vendor/raven/quint-odin"}`).
  - All five `*_test.odin` files begin with `#+test`.
  - `otool -L` on `consumer-none` and `consumer-speed` links only `/usr/lib/libSystem.B.dylib`.
- **Native Odin Tests & External Consumer:**
  - 50/50 tests passed in both `-o:none -debug` and `-o:speed` with `-vet -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (all 9 Rust baseline fixtures mapped with hand-written expectations, `FailEveryAllocation` sweeps, linearity checks, renderer boundary tests, and Retry 11 tests).
  - External consumer passed in both modes with `consumer: leaks=0 bad_frees=0` and `consumer: ok`.
- **Lean Proofs & Oracle Vectors:**
  - `.raven/raven lean prove odin/markup/proofs/Verified.lean`: `axiom audit ok` (70 declarations, 45 theorems, only `propext`, `Classical.choice`, `Quot.sound`).
  - `-DwarningAsError=true` olean build and explicit `#print axioms` audit passed on all 18 named theorems.
  - All 1,584 Lean-generated Oracle vectors (`step=1305 budget=222 merge=32 lf=11 split=5 doc=9`) matched production with `bad=0` in both `-o:none` and `-o:speed`.
- **Quint & Strict ITF Replay:**
  - `raven quint check`, `quint typecheck`, Rust `safe` (2000 samples × 40 steps, seed 194), 8/8 directed tests (118 states across all 4 modes, `exposed=5`, `suppressed=7`, `typed_close=1`, `untyped_close=4`, `inline_math=5`, `depth_errors=4`, `resets=4`, `asserts=23`), 100 random traces (4100 states, `appends=2481`, `resets=1519`, `exposed=222`, `suppressed=580`, `typed_close=33`, `depth_errors=28`), and 6/6 reachability witnesses (`no_target`, `no_request`, `no_failure`, `no_tentative_code`, `no_typed_close`, `no_inert_fence`) all passed as required, with `leaks=0 bad_frees=0` in both modes.
- **Negative Controls (All Executed After Positive Baseline, Zero False Positives):**
  - All 6 Oracle family tamper controls (`step`, `budget`, `merge`, `lf`, `split`, `doc`) exited 1 with exact tampered line and `bad=1` in both modes.
  - All 4 ITF controls (`target.itf.json` `STATE_MISMATCH` on `targets[0]`, `request-line.itf.json` `STATE_MISMATCH` on `requests[0]/line`, `input-token.itf.json` `STATE_MISMATCH`, `malformed.itf.json` `DECODE` `Missing_Field: m`) failed distinctly with `replay: tracker leaks=0 bad_frees=0` in both modes.
  - `raven quint shrink` minimized `target.itf.json` to step 8 and re-verified the shrunk mismatch.
  - Lean false-theorem control passed on the pristine copy and failed at exact line `209` (`Tactic decide proved that the proposition stepWidth 0 1 1 1 = 0 is false`).
  - Quint conjunction control produced a 10-state violating witness that replayed cleanly against production in both modes, followed by pristine `safe` re-check.
  - Clean vs leaky `odin test` controls passed clean and failed leaky in both modes, naming `leak_probe.parse_then_leaky` with 5 leaks (`1.93KiB`).

---

## Non-Blocking Notes

- **Quoted typeset `aux_copy` ordering (`opaque.odin:317`):** For closed quoted typeset blocks, `aux_copy` stages `Request.text` into `st.chunks` before `emit_typeset_block` checks `limits.requests` / `limits.blocks` / `limits.cooked_bytes`. Cleanup on `.Output_Limit` frees `st.chunks` with zero leaks; only simultaneous OOM + output-limit precedence is affected.
- **Documented limitations (`implementation.md`, `tests.md`):** Multi-line inline/display math inside a quote or list continuation retains raw continuation prefixes in `Request.text`, Quint replay does not assert exact block text or quoted regions (covered by native tests and consumer), and the pre-verify "unverified" status banner in `implementation.md`/`tests.md` reflects the command-refused implementation turn and is superseded by the fresh `.raven/markup-djot-check.log`.

## Behavior mappings added after the reviews above, not yet reviewed

These entries record facts for a later reviewer and carry no verdict.

- Raster checks. `odin/typeset/migration_test.odin` applies the Rust `verify_rasters` assertions to the Rust raster examples through the real provider.
- Visible content. The same file compares translated pages with hand written Typst documents under the Rust wrapper header. Rust pixels were not measured.
- Engine and encoder. The pinned compiler process replaces the linked Typst crates, so PNG bytes are not compared. This is an intentional replacement.
- Typst text. Rust compiled source as Typst markup. The closed grammar keeps quotes and dashes literal, which `typst_quotes_and_dashes_stay_literal_unlike_the_historical_markup` measures. Source inspection shows that list, enum and comment lines also stay literal. This is a behavior difference.
- Accepted subset. Rust allowed layout calls such as `list`, `table` and `grid` and most MiTeX commands. The closed grammar shows them as source. This follows `odin/typeset/design.md` and is narrower than Rust.
- Fonts. Rust added the macOS Hiragino face for CJK text. `run.odin` passes `--ignore-system-fonts` and no font path, so CJK glyphs inside typeset pages have no supplied font. This comes from source inspection and no test measures the output.
- Inline math. The host composes the text reply, where Rust composed it inside `parse_with_inline_math`.

## Integrated path evidence added for the djot, lib and tests rows

These mappings cover the new integrated tests. Their earlier verification runs with `mise run verify:markup` and `mise run verify:typeset` passed 50 of 50 markup tests and 52 of 52 typeset tests in `-o:none` and `-o:speed` with memory tracking, and an independent read only review approved them. This acceptfirst tree was not rerun by the author of this note.

- `odin/typeset/cache_test.odin` `every_fixture_request_matches_direct_cold_and_warm` covers every request of seven fixtures and the alt free image blocks of `tests/typeset/fixtures/altfree.dj`. It maps the Rust `images_without_alt_remain_visible` and the per fixture raster checks to the integrated document, render and cache path.
- `odin/typeset/process_test.odin` `latex_page_layout_matches_an_independent_typst_document` maps the Rust standalone LaTeX page to decoded pixels compared with an authored Typst page and ink bands.
- Residual mismatch is that Rust raster bytes are not reproduced because the typesetting engine was replaced by the pinned Typst compiler.
