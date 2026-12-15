# Catalog View Review

## Verdict

**REJECTED (`approved: false`)**

Independent review of the full diff (`odin/catalog_view/{nav,nav_test,view,view_test,regress_test}.odin`, `odin/pdf_reader/{frame,reader,registry,pages}.odin`, `tests/catalog-view/{check.py,proofs/Verified.lean,proofs/Oracle.lean,oracle/main.odin,consumer/main.odin,implementation.md,tests.md}`) against:
- Frozen Rust baseline `.raven/reference/page-catalog/{catalog_grid,catalog_view}.rs` (SHA-256 `36c7c856620c6172cbe7cb91534e34e33d0b47846ade07403cf14c0e0bb15b62` and `ea367f86df111a62a4b539b0d68f232c3c0485aace4c2950e690670d1cf3a0b6`),
- Approved `tests/catalog-view/design.md` and `tests/catalog-view/design-review.md`,
- Current untouched `odin/page_catalog/{range,grid,gesture}.odin`, `odin/pdf_cache/cache.odin`, `odin/page/model.odin`,
- Fresh verification log `.raven/catalog-view-workflow.log` (mtime `2026-12-16 06:01:37`) and stage artifacts `.raven/catalog-view-run.lg5wq0z8/{manifest.json,stages/*.log}` (mtime `05:54:15`, strictly newer than all Retry 18 edits: `odin/catalog_view/view.odin` at `05:43:11`, `odin/pdf_reader/pages.odin` at `05:43:13`, `odin/catalog_view/regress_test.odin` at `05:43:21`, `tests/catalog-view/implementation.md` at `05:43:30`). Only allowed paths (`odin/pdf_reader/`, `odin/catalog_view/`, `tests/catalog-view/`) were modified (`git diff --name-only` lists only `odin/pdf_reader/{frame,reader,registry}.odin`; `odin/page_catalog/` has an empty diff).

Retry 18 clamped finite negative `set_card_size` inputs to `[MIN_CARD, MAX_CARD]` (`view.odin:738, 745`), removed the redundant `v.dirty = true` assignment in `apply_outcome` (`view.odin:1042-1049`), replaced the `f32` round-trip in `push_rects_f64` with `trunc_u32_f64` (`odin/pdf_reader/pages.odin:73-86`), and added `test_card_size_clamps_instead_of_rejecting_finite_values` (`odin/catalog_view/regress_test.odin:544-567`). All 20 `check.py` stages (38/38 headless native tests in debug `-o:none` and `-o:speed` with `-vet` and memory tracking, 0 leaks / 0 bad frees), `mise run test:pdf-reader` (76/76 tests in debug and speed with `Metal API Validation Enabled`), and `mise run verify:packages` passed fresh with exit 0.

However, the change **cannot be approved** because all major required deliverables and verification gates from the prompt and approved design remain unimplemented: cache-pressure isolation protocol, Quint model + Rust-backend ITF replay + gated-worker stale-completion traces, real Metal GPU 1×/2× `MTL_DEBUG_LAYER=1` pixel verification, remaining Lean theorems, mirror/closure audits, and the regression/acceptance test matrix.

---

## Verified Evidence (Reported Separately by Class)

From `.raven/catalog-view-workflow.log` (`06:01:37`) and `.raven/catalog-view-run.lg5wq0z8/manifest.json` (`05:54:15`), executed fresh after Retry 18 edits:

| Evidence class | Observed result | Scope / Limits |
| --- | --- | --- |
| Toolchain & baseline | PASS (`check.py` stages 000–003): Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0`, pinned `.raven/raven` (`56ed2a03…`), reference SHA-256s verified, private scratch under hashed build root (`.../catalog-view-tree.IdeS6Pyj-24b62274e2e8/run.1lxxm_z9`). | Does not verify `quint` or Rust evaluator (no Quint stage in `check.py`). |
| Lean proof | PASS (stages 004–005): `.raven/raven lean prove` axiom audit ok (92 declarations, 61 theorems, only `propext`/`Classical.choice`/`Quot.sound`); `lean --root=tests/catalog-view/proofs -DwarningAsError=true` exit 0. | Covers `windowSlot`, `focusStep`, `row_bounds`/`row_lt_rowCount`, and partial `nearestAB` properties. Missing uniqueness/minimum-displacement proof, equivalence with max row overlap, and row-product bounds (`design.md` line 133). |
| Executable oracle | PASS (stages 006–008): 7,720 cases (`W: 1,999`, `F: 3,102`, `N: 2,619`, seed `12345`, `cases_sha256` `651d7bc8…`) matched across Lean, staged `oracle/main.odin` (`-vet -o:speed`), and Python reference, including directed `[7,12)` cases (`136`, `304`, `168`). | Pure `nav.odin` queries only; no snapshot integration check (`design.md` line 129). |
| Negative controls | PASS (stages 009–014): staged mirror baseline matched all 7,720 cases; `top` mutant differed on 758 predicted cases; `span` mutant differed on 203 predicted cases. | Only 2 `nav.odin` numeric mutants; no compiler dependency export/digest check on mirrors, no `view.odin`/replay/pixel/semantic controls, no post-control clean rerun (`design.md` line 182). |
| Native unit tests (headless) | PASS (stages 015–016): `odin test odin/catalog_view -vet -debug -o:{none,speed}` with `ODIN_TEST_TRACK_MEMORY=true` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: 38/38 tests (9 `nav_test.odin`, 10 `view_test.odin`, 19 `regress_test.odin`), 0 leaks / 0 bad frees. | Headless (`gpu = nil`, `device = nil`) only; synthetic PDF-tagged fixture only; Retry 13–16 fixes (`rd.prepare_pages` failure rollback on both branches, nil-table binding, `set_visible(true)` rollback, `wheel`/arrow completion preservation), `v.cap_origin` coordinate projection, and cancelled-`pointer_up` hover updates remain untested. |
| External consumer | PASS (stages 017–018): `tests/catalog-view/consumer` built with `-vet -collection:emaki=odin` and exited 0 (`activated=true page=0`, `cells=12 wanted=12 focus=0 scroll=116 leases=9`, `subs=1 inflight=0 live=0 reader_subscribed=true`, `consumer: ok`). | Headless only; no GPU encoding or image-book source. |
| Package closure | PASS (stage 019): `deps.py odin/catalog_view` exit 0 with `--forbid-tests-under odin` and forbidden dirs; closure is `odin/{catalog_view,heightmap,page,page_catalog,pdf_cache,pdf_reader,pdf_viewport}` and `vendor/gekko/{gpu,images,metal,paths,text}`. | Missing `otool -L`, compiler source-list audit, and symlink-resolution verification (`design.md` line 158). |
| Regression gates | PASS: `mise run test:pdf-reader` exit 0 (`parity:pdf-viewport` 8,192 cases ×2, 32 viewport tests debug/speed, `Reader.lean`, `reader.qnt` 13 named + 100 random + 1,000 Rust-backend samples, 76 `pdf_reader` tests debug & speed with `Metal API Validation Enabled`); `mise run verify:packages` exit 0 (`Files with remaining native GPU references: 0`). | `mise run test` (`design.md` line 175) was not run in `.raven/catalog-view-workflow.log`. |
| Quint model & ITF replay | **NOT EXECUTED / NOT WRITTEN.** | Blocking gap. |
| Real GPU (`gputest`, `MTL_DEBUG_LAYER=1`, 1×/2×) | **NOT EXECUTED / NOT WRITTEN.** `odin/pdf_reader/pages.odin` GPU draw path (`trunc_u32_f64`, `push_rects_f64`, `push_band`, `push_stroke_pts`, `build_desc`, `paths.validate_draws`) remains completely unexercised, even though Metal + validation layer works in this environment (`test:pdf-reader` log lines 2669, 2678). | Blocking gap. |

---

## Status of Retry 18 Changes

Verified in source and fresh `.raven/catalog-view-run.lg5wq0z8` / `.raven/catalog-view-workflow.log`:
- **Resolved (non-blocking nits):**
  - `set_card_size` (`odin/catalog_view/view.odin:738, 745`) now clamps finite values (including negative values) to `[grid.MIN_CARD, grid.MAX_CARD]` while still rejecting `NaN`/`Inf` as `.Bad_Input`.
  - `apply_outcome` (`odin/catalog_view/view.odin:1042-1049`) removed the duplicate `v.dirty = true` write.
  - `push_rects_f64` (`odin/pdf_reader/pages.odin:73-86`) now truncates page dimensions in `f64` via `trunc_u32_f64` instead of round-tripping through `f32` (code-reviewed only; unexecuted until GPU tests exist).
- **Weak assertion in new test:** `test_card_size_clamps_instead_of_rejecting_finite_values` (`odin/catalog_view/regress_test.odin:544-567`) checks only `len(s.cells)` (not actual clamped card dimensions/scroll bounds for `-50`, `0`, and `1e9`).

---

## Blocking Findings

### 1. Missing cache-pressure isolation protocol (direct requirement violation)
- **Location:** `odin/catalog_view/view.odin:690-777, 824, 965-999, 1411-1418, 1545-1554`; `odin/pdf_reader/{registry,reader}.odin`.
- **Finding:** `publish` still calls `pc.cache_request(v.cache, v.consumer, ...)` directly with the full visible+overscan window, `set_visible(false)` (`view.odin:824`) and inactive `prepare` (`view.odin:1545-1554`) still call `pc.cache_request(..., nil)`, and geometry setters (`set_viewport`, `set_card_size`, `set_range`, `wheel`) do not withdraw obsolete demand immediately (`design.md` line 62). None of the approved pressure-isolation protocol (`design.md` lines 85–97, `design-review.md` items 1–2) is implemented: no quiescence gate (`job_count == 0`, `deferred_count == 0`, no `Missing` active reader demand, reader uncertainty tracking), no single-key launch from a normally invisible consumer, no launch-time protection refreshes (`age <= g`) on the union of reader and catalog protection sets, no reader-side `publish_demand` / `reader_set_visible(true)` protection touches, no visibility-only withdrawal, no local refusal/failure suppression (two-entry/three-key livelock protection), no physical dispatch-credit accounting with per-source consumer release repayment across `reader_release`, rollback, close, and `replace`, and no `State.scheduled` vs `State.wanted` distinction (`design.md` line 51).
- **Impact:** Under a constrained cache (entry or byte limit), catalog thumbnail demand can evict a live reader's resident pages, violating *"A catalog must never evict, drain, unsubscribe, close or complete another live consumer's resources"*.

### 2. Missing Quint model, Rust-backend ITF replay, and gated-worker stale-completion traces
- **Location:** `tests/catalog-view/` (no `model.qnt`, no `replay/` driver, no Quint stages in `tests/catalog-view/check.py`).
- **Finding:** No Quint specification or external public replay exists. Required by prompt and `design.md` lines 137–148: named Rust-backend ITFs (seed 12345), 100 randomized traces via pinned `.raven/raven quint test` with `RAVEN_RUNNER` (seed 12346, vetted re-replay of all named and random traces), deterministic gated-worker stale-result trace keeping a peer consumer alive, same-key reissue before polling old results, last-consumer close barrier, stale mailbox delivery, late manual completion after slot reuse, and replay mutation controls.

### 3. Missing real Metal GPU verification (`gputest`, 1× and 2× captures, `MTL_DEBUG_LAYER=1`)
- **Location:** `odin/catalog_view/{view_test,regress_test}.odin` (all 38 tests headless with `gpu = nil`), `tests/catalog-view/consumer/main.odin`, `tests/catalog-view/check.py`, `odin/pdf_reader/pages.odin:73-223, 303-313`.
- **Finding:** No GPU test exists anywhere in the change. `trunc_u32_f64`, `push_rects_f64`, `push_band`, `push_stroke_pts`, `build_desc`, and `paths.validate_draws` in `odin/pdf_reader/pages.odin` have never been executed. Required by prompt and `design.md` lines 160–165: `MTL_DEBUG_LAYER=1`, Gekko `gputest` 1× and 2× captures of a fractional pane + inherited clip, placeholder gray paper + page number -> gated worker release -> real thumbnail, exterior clear/gutter/letterbox checks, simultaneous hover (`#199C91FF`) and focus (`#315FD4FF`) bands and removal, two overlapping translucent highlights in both orders, open lasso stroke above highlights with no closing edge, and pixel-level negative controls.

### 4. Remaining Lean proof, control/closure audit, and regression/acceptance-test gaps
- **Location:** `tests/catalog-view/proofs/Verified.lean:211-271`; `tests/catalog-view/check.py:369-467`; `odin/catalog_view/{view_test,regress_test}.odin`; `tests/catalog-view/consumer/main.odin`.
- **Finding:**
  1. **Lean proof omissions (`design.md` lines 129, 133):** `Verified.lean` does not prove that `nearestAB` uniquely minimizes `|x - s|` over all legal `x` with maximum row overlap, does not prove equivalence of maximum-overlap legal offsets with `[nlo, nhi]` (including `H >= R * d`), and does not define or prove row-product bounds (`A = r * d`, `B = (r + 1) * d`, `M = max(0, R * d - H)`). Oracle comparison also omits snapshot integration checks against `catalog_view` after public keys and layout changes.
  2. **Controls & production audits (`check.py`):** Mirror controls omit canonical compiler dependency-export/digest verification (`design.md` line 182), omit `view.odin`/replay/pixel/semantic controls, and do not rerun clean checks after controls. `stage_deps` omits `otool -L`, compiler source-list inspection, and symlink resolution (`design.md` line 158).
  3. **Regression-test coverage gaps (`regress_test.odin`):**
     - `test_rejected_prepare_publishes_no_demand` (`regress_test.odin:422-461`) only triggers pre-checks (`registry_frame_room`, `registry_frame_ids_exhausted`) and never injects a failure inside `rd.prepare_pages` (e.g., failing allocator on `reg.allocator` or `Gpu_Inject`) on either the `active` or `!active` branch to verify Retry 15–16's reorder and `rd.frame_abort` rollback.
     - `test_browse_press_is_retired_by_an_origin_move` (`regress_test.odin:464-489`) omits clip-only Browse retirement (clip change with unchanged pane origin).
     - `test_select_press_survives_a_pane_origin_move` (`regress_test.odin:492-519`) never checks `up.event.kind == .Lasso_Done` or `up.event.points` to prove press-time `v.cap_origin` (rather than the moved pane origin) projected the samples.
     - Neither `test_pointer_hover_follows_cancelled_release_and_clip_miss` (`regress_test.odin:253-272`) nor `test_cancelled_press_never_activates_on_release` (`regress_test.odin:522-542`) exercises the cancelled-outcome hover update inside `pointer_up` (`view.odin:1306-1318`, e.g., a live Browse capture cancelled by `Stale_Frame` on release).
     - `test_card_size_clamps_instead_of_rejecting_finite_values` (`regress_test.odin:544-567`) checks only `len(s.cells)` rather than actual clamped card dimensions/scroll bounds for `-50`, `0`, and `1e9`.
     - No tests exist for the Retry 13–14 fixes (`registry_source_compatible`/`registry_bind` nil `source.table` or nil `source_id`, `set_visible(true)` rollback on layout failure, `wheel`/arrow `key` completion preservation on layout failure).
  4. **Missing acceptance-matrix tests (`design.md` lines 151–158, 188–191):** Missing real `page_images.deck_source` image-book test; missing non-empty text/image-region `extract` parity test; missing empty document (`count == 0`), reversed/past-end range, explicit invalid-aspect `0.75` rect check (NaN/0/negative/absent), fractional bounds/clip/scroll/scale, partial-row hole hit test, `pointer_leave` during capture, Select across rows/outside release/overflow, `hit()`, `cancel()` hover/capture semantics, `set_highlights` ordering/duplicates/out-of-range/invalid-color/capacity, invalid enum casts; missing failing-allocator sweeps and `Gpu_Inject` partial-encode tests; missing two-catalog + reader same/distinct-source sharing and same-key generation-replacement encode tests; missing 100 / 1,000,000 / `max(u32)` work-measurement gate (`view_test.odin:411` checks only a loose `4 * len(s.cells) * 51` meta-read bound on 1M pages).

---

## Non-Blocking Notes

1. **Stale workflow docs:** `tests/catalog-view/implementation.md` (line 238) still reports Retry 18 as uncompiled/unexecuted, and `tests/catalog-view/tests.md` (lines 167–181) still reports Retry 17 as uncompiled/unexecuted, whereas `.raven/catalog-view-workflow.log` (`06:01:37`) and `.raven/catalog-view-run.lg5wq0z8/manifest.json` (`05:54:15`) executed fresh after Retry 18 with 38/38 native tests passing. Update both docs on the next pass.
2. **Duplicate target validation:** `odin/pdf_reader/pages.odin:49-69` (`validate_target`) duplicates `reader_prepare`'s validation (`odin/pdf_reader/frame.odin:641-663`); factor into one shared private helper.
3. **Minor API / guard nits:**
   - `set_viewport` (`view.odin:722-729`) double-increments `v.frame` when `commit_layout` already changed geometry alongside a clip/origin change, and unconditionally clears `v.has_hover` and sets `v.dirty = true` even on a no-op call.
   - `registry_subscribe_mailbox`, `registry_release_consumer`, and `registry_frames` (`registry.odin:241, 262`; `pages.odin:403`) lack `reg == nil || reg.self != reg` checks.
   - `mise run test` (`design.md` line 175) was not executed in `.raven/catalog-view-workflow.log`; include it on final verification alongside `test:pdf-reader` and `verify:packages`.
