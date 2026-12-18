# Implementation Review (Attempt 3): `odin/font_catalog`

Verdict: **APPROVED** (`approved: true`)

Independently reviewed the full diff (`odin/font_catalog/*`, `odin/rich_layout/{build,cache,native,plan_types,regression_native_test}.odin`, `tests/rich_layout_integration/native_test.odin`), the approved design (`odin/font_catalog/design.md`), formal proofs (`odin/font_catalog/proofs/FontResolution.lean`, `odin/font_catalog/resolve.qnt`), historical baseline (`git show 6937479572a8e8fa83aecd514469fa73a44d409d`), prior review (`odin/font_catalog/review.md`), and the fresh verification log (`~/.builds/raven/emaki-aa08b52a26b3791a/font-resolution-verify.log`, completed `2026-12-18 20:09:56`, strictly newer than every modified/added source file, latest mtime `2026-12-18 19:42:12`) plus all 15 per-stage control logs and all 3 mutation diffs under `~/.builds/raven/emaki-aa08b52a26b3791a/font-resolution.t_tgrzuw/controls/`.

---

## Scope & Isolation Verification

- **Repository scope (`git status --untracked-files=all --short`, `git submodule status`):**
  - New package files strictly under `odin/font_catalog/`.
  - Edits outside `odin/font_catalog/` strictly limited to `odin/rich_layout/{build,cache,native,plan_types,regression_native_test}.odin` and `tests/rich_layout_integration/native_test.odin`.
  - No edits to other packages, caret/boundary optimization, submodules (`vendor/gekko`, `vendor/raven`), reference fixtures, workflows, or command gates.
  - Existing fallback test intent preserved: only the private `pick_family` unit test in `odin/rich_layout/regression_native_test.odin` was replaced with stricter live shaped-line assertions.
- **Platform isolation (`darwin_imports.py`):**
  - `python3 -B .agents/skills/odin-package-design/scripts/darwin_imports.py odin/font_catalog`: exit 0 (`Darwin imports checked in 4 production files`).
  - `python3 -B .agents/skills/odin-package-design/scripts/darwin_imports.py odin/rich_layout`: exit 0 (`Darwin imports checked in 13 production files`).
  - `odin/font_catalog/catalog.odin` imports only `base:runtime`, `core:unicode`, `core:unicode/utf8`, and `../typography`; CoreFoundation/CoreText imports are isolated to `#+build darwin` `catalog_darwin.odin`. No mutable global state in production paths (diagnostic ledgers are private thread-local counters).

---

## Fresh Verification Log & Control Evidence

Log: `~/.builds/raven/emaki-aa08b52a26b3791a/font-resolution-verify.log` (`passed: true`, every command exit 0, contract hash verified against `.raven/font-resolution-contract.json`, input snapshot unchanged):

1. **Lean proof audit:** `.raven/raven lean prove odin/font_catalog/proofs/FontResolution.lean` -> exit 0 (`axiom audit ok: odin/font_catalog/proofs/FontResolution.lean (67 declarations, 23 theorems, only propext/Classical.choice/Quot.sound)`).
2. **Quint model check:** `.raven/raven quint check odin/font_catalog/resolve.qnt` -> exit 0.
3. **Dependency closure & test exclusion:** `deps.py odin/font_catalog/consumer --collection emaki=odin --require odin/font_catalog --require odin/typography --require odin/rich_layout --forbid-tests-under odin/font_catalog` -> exit 0.
4. **Unit tests (`-o:none` and `-o:speed`, seed `12345`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`):**
   - `-o:none`: exit 0 (`Finished 41 tests in 1m9.961804s. All tests were successful.`).
   - `-o:speed`: exit 0 (`Finished 41 tests in 6.629947s. All tests were successful.`).
   - All 41 tests accounted for: 10 in `catalog_test.odin`, 26 in `catalog_independent_test.odin`, 5 in `catalog_darwin_test.odin`.
5. **External consumer (`-o:none` and `-o:speed`, `MTL_DEBUG_LAYER=1`):**
   - Both modes exit 0, print `FONT_VECTOR=[0, 1, 1, 2, 2, 2, 1, 1, 0, 2, 0, 1, 0, 0]` and exactly one `FONT_RESOLUTION_CONSUMER_OK`.
   - Exercises all 14 differential rows, independent CoreText mono/system references, glyph IDs, face indices, byte starts, advances, row geometry, Japanese per-glyph fallback, `build_commands` cold/warm cache, successful same-key refresh flush, and preserved cache/catalog on `.Out_Of_Memory` refresh failure.
6. **Production Quint replay:** `.raven/raven quint test odin/font_catalog/resolve.qnt safe 100 60 12345` with `RAVEN_RUNNER=odin/font_catalog/replay` -> exit 0 (`[ok] No violation found`, `Replayed 100 traces`, under `mem.Tracking_Allocator` with 0 leaks / 0 bad frees). Driver decodes only `op`/`source`/`query`, observes `active`/`epoch`/`drops` from live production calls and batch-tagged allocator frees, and compares all 17 fields including `before*` witnesses.
7. **Full rich-layout regression (`mise run test:rich-layout`):** exit 0:
   - `tests/rich_layout_oracle/check.py`: Matched 1024 Rust rich rows (x2).
   - `deps.py odin/rich_layout --forbid-tests-under odin`: exit 0.
   - `.raven/raven lean prove odin/rich_layout/proofs/Layout.lean`: exit 0 (`249 declarations, 154 theorems`).
   - `odin test odin/rich_layout` (`-debug` and `-o:speed`, `FAIL_ON_BAD_MEMORY=true`): exit 0, 103 tests passed in both modes.
   - `odin test tests/rich_layout_integration` (`-debug` and `-o:speed`, `FAIL_ON_BAD_MEMORY=true`): exit 0, 7 tests passed in both modes.
8. **Executable negative controls (`controls.py .../font-resolution.t_tgrzuw/controls`):** exit 0, `FONT_RESOLUTION_CONTROLS_OK`. Inspected every stage log and unified diff:
   - `lean-vectors.log`: exit 0, `[0, 1, 1, 2, 2, 2, 1, 1, 0, 2, 0, 1, 0, 0]`, matched consumer `FONT_VECTOR`.
   - `baseline-build.log` / `baseline-run.log`: exit 0, `FONT_RESOLUTION_CONSUMER_OK`.
   - `alias`: single-site mutation in `odin/font_catalog/catalog.odin:586` (`if is_system` -> `if is_system && key == "never-a-system-alias"`), compiled cleanly (exit 0), exited 1 with exact line `FONT_RESOLUTION_CONSUMER_FAIL alias precedence: system-ui stops before Menlo` and no success marker; restored build/run exited 0.
   - `missing`: single-site mutation in `odin/font_catalog/catalog.odin:631` (return on ordinary miss), compiled cleanly (exit 0), exited 1 with exact line `FONT_RESOLUTION_CONSUMER_FAIL missing-family fallback: Missing, Menlo resolves Menlo` and no success marker; restored build/run exited 0.
   - `shaped-menlo`: single-site mutation in `odin/rich_layout/native.odin:367` (forces `nf.selection.kind = .System` bypassing installed Menlo into the system shaping path), compiled cleanly (exit 0), passed catalog and `FONT_VECTOR` assertions, and exited 1 in live shaping with exact line `FONT_RESOLUTION_CONSUMER_FAIL shaped Menlo: faces at 13 are Menlo` and no success marker; restored build/run exited 0.

---

## Resolution of All Prior Review Findings

- **Prior Blocking Finding 1 (omitted `rich_layout` regression tests):** **Resolved.**
  - `catalog_cache_refresh_keeps_plan_snapshot` (`odin/rich_layout/regression_native_test.odin:683-738`) verifies warm `build_commands` hits, `expect_catalog_plans_equal` across cached (`build_commands`), uncached (`build`), and refreshed plans (faces, sizes, heights, row geometry, glyph IDs, face indices, advances, origins), `is_current` invalidation on changed `font_key`, `workspace_cache_clear` retaining `w.catalog` without re-enumeration, `workspace_refresh_fonts` flushing cache on same key while existing `Plan` snapshots survive intact, OOM refresh failure preserving catalog/cache/warm hits/plan, and nil/unready workspace `.Invalid_Data` guards.
  - `catalog_native_fonts_verify_family_and_size` (`odin/rich_layout/regression_native_test.odin:768-795`) directly inspects `w.fonts.base` size and `verify_native_family`, calls `font_for(nf, 23.5, true, true)` and verifies its size and family, confirms `verify_native_name(nf, "Georgia")` and `verify_native_family(nf, other)` reject mismatches with `.Native`, and checks `cf_ledger_balance`.
  - `catalog_generic_slots_and_false_style_overrides` (`odin/rich_layout/regression_native_test.odin:798-868`) independently enumerates CoreText families for `.Sans` and `.Serif` and matches shaped faces/advances/glyphs against explicit named builds, and verifies both explicit false (`Normal`/upright) resets from bold+italic base and explicit true (`Bold`/`Italic`) overrides across rich spans, line formats, and marks.
  - `catalog_preflight_does_not_refresh` (`odin/rich_layout/regression_native_test.odin:741-765`) confirms `.System`, size > 4096, NaN `line_height`, embedded NUL, invalid UTF-8, and invalid `Font_Kind(255)` perform zero enumerations and leave `w.catalog` unready at generation 0.
  - `catalog_list_build_allocation_failures_preserve_plan`, `catalog_cold_list_allocation_sweep_balances_native_objects`, and `catalog_refresh_allocation_sweep_preserves_publication` (`odin/rich_layout/regression_native_test.odin:871-999`) sweep injected allocation failures through warm list builds, cold list builds, and `workspace_refresh_fonts`, asserting plan/catalog/cache preservation, recovery, and balanced `cf_ledger_balance`.
- **Prior Blocking Finding 2 (enumeration test counter & `native_ledger` assertions):** **Resolved.**
  - Private thread-local `catalog_refresh_count` added in `odin/rich_layout/native.odin:112-113` (incremented at both `fc.refresh` call sites in `native.odin:355` and `plan_types.odin:446`) and asserted in `family_fallback_shapes_the_verified_catalog_choice`, `catalog_cache_refresh_keeps_plan_snapshot`, and `catalog_preflight_does_not_refresh`.
  - `catalog_darwin_test.odin:darwin_refresh_failure_preserves_publication_and_balances` (`lines 109-126`) asserts `native_ledger` enumeration/acquisition/release balance on OOM refresh and zero enumerations on nil-allocator and max-generation rejections.
- **Prior Non-Blocking Notes 1–4:** **All Resolved.**
  - O(N) staged open-addressed deduplication in `catalog.odin:322-383` (exercised by `battery_interleaved_duplicates_and_replacement_replay` and all limit/OOM sweeps).
  - Defensive bounds guard `if dst != nil && n + w <= len(dst)` in `lower_emit` (`catalog.odin:151`).
  - Anomaly Rune attribution comment in `catalog.odin:1-2`.
  - Fail-fast `!finite32(font.line_height)` preflight check in `odin/rich_layout/build.odin:67`.

---

## Delivery Note

No blocking findings remain. Per `.riela/workflows/font-resolution/README.md` and `design.md` gate 5, the repository-wide `mise run test` delivery check remains owned by the coordinator at integration/commit time.
