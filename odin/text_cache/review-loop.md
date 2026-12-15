# Review: `odin/text_cache` and `odin/rich_layout` integration

Verdict: **APPROVED** (`approved: true`)

Reviewed commit `797d0ba` (`odin/text_cache/{keys,cache,cache_test,check.py,implementation.md,tests.md,cache.qnt,proofs/Verified.lean,replay/main.odin}` and `odin/rich_layout/{preflight,cache,build,plan_types,native,cache_native_test,acceptance_test}.odin`) against:
- `odin/text_cache/design.md` and `odin/text_cache/design-review.md`
- Previous `odin/text_cache/review-loop.md` findings (commit `a45183b`)
- Reference Rust sources under `.raven/text-cache-reference/crates/emaki-gpui/src/kit/{text_cache.rs,layout.rs,text_element.rs,rich_editor/rich_text_element.rs}` (commit `6937479572a8e8fa83aecd514469fa73a44d409d`)
- `odin/rich_editor/layout.odin`, `odin/rich_paint/cache.odin`, `odin/decor/{decor,palette}.odin`, `odin/rich/rich.odin`
- `.raven/text-cache-check.log` and an independent foreground re-run of committed `odin/text_cache/check.py`

---

## Resolution of Prior Blocking Findings

1. **[Resolved] Live `Cache` and `Workspace` re-initialization guard:**
   - `odin/text_cache/cache.odin:261-265` rejects `c.ready` with `.Busy` before calling `next_owner(&owner_counter)`.
   - `odin/rich_layout/plan_types.odin:350-353` rejects `w.ready` with `.Invalid_Data` before clearing `w^`.
   - Verified by `reinitialising_a_live_cache_is_rejected_unchanged` (`cache_test.odin:891-912`), `reinitialising_a_live_workspace_is_rejected_without_leaking` (`acceptance_test.odin:122-146`), and negative controls `live-reinit` and `live-workspace-reinit`.
2. **[Resolved] Verification alignment, test-source boundary, and `rich_layout` negative controls:**
   - `odin/text_cache/check.py:99-104` passes `--forbid-tests-under odin` to all three `deps.py` checks.
   - `check.py:243-263, 305-324` enforces 10 isolated negative-control mutations (7 in `odin/text_cache`, 3 in `odin/rich_layout`: `lattice`, `live-workspace-reinit`, `cf-release`) and requires exit `1` plus an `[ERROR]` diagnostic from the exact named `EXPECTED_TEST` before the completed `Finished N tests ... failed.` summary.
   - `check.py:7-13` docstring accurately describes `<out>/commands.log` and `.raven/text-cache-check.log`, and `tests.md:18-21` withdraws the previously unlogged `rich_editor` test-count claim.
3. **[Resolved] Complete CoreFoundation ownership accounting and assertions:**
   - `odin/rich_layout/native.odin:102-144` tracks every package `Create`/`Copy` (`cf_made`), `CFRetain` (`cf_retain`), and `CFRelease` (`cf_release`) in a per-thread `Cf_Ledger`. Audited every `CF.*`/`CT.*`/`cf_*`/`ct_*` call across `odin/rich_layout/*.odin`: all 15 create/copy/retain/release sites are accounted.
   - `acceptance_test.odin:74-117` asserts `creates + retains == releases` across full-corpus lifecycle, constrained budgets (`0`, `4 KiB`, `24 KiB`, `96 KiB`), store allocation failure ordinals `1..=40`, and live-hold vs `workspace_destroy`. Negative control `cf-release` drops `cf_release(e.cf_text)` and is killed by `cf_creates_retains_and_releases_balance_on_every_lifecycle_path`.
4. **[Resolved] Checked byte-cost arithmetic:**
   - `odin/text_cache/keys.odin:290-308` computes `shape_key_bytes` with `mul_checked` and `add_checked`; `cache.odin:785-791` checks `key_ok` and returns `.Invalid` on overflow.
   - `odin/rich_layout/cache.odin:117-159, 300-364` computes `shape_entry_cost` and `layout_entry_cost` via checked `Byte_Sum`, returning `Cost{max(u64), max(u64)}` on overflow.
   - Covered by `key_byte_sums_are_checked` (`cache_test.odin:914-938`) and negative control `key-bytes-overflow`.
5. **[Resolved] Missing acceptance tests required by `design.md`:**
   - Added and verified: `eviction_that_keeps_the_table_small_admits_without_growing` (`cache_test.odin:941-970`), `planner_picks_a_newly_free_stale_parent_before_remaining_recent_layouts` (`cache_test.odin:983-1028`), `exact_fit_after_an_unpinned_clear_includes_the_index` (`cache_test.odin:1031-1062`), `reordered_segments_translate_cached_font_faces` (`acceptance_test.odin:175-202`), `hard_controls_are_replaced_identically_through_the_cache` (`acceptance_test.odin:152-172`), `non_finite_secondary_inputs_are_rejected_before_any_mutation` (`acceptance_test.odin:238-316`), `finite_extreme_sizes_and_nonpositive_line_heights_match_the_oracle` (`acceptance_test.odin:322-350`), `reversed_empty_and_mid_scalar_ranges_match_the_oracle` (`acceptance_test.odin:353-380`), `moving_marks_and_shifted_origins_do_not_reshape` (`acceptance_test.odin:386-445`), `caller_owned_family_runs_and_fragments_may_be_freed_after_publication` (`acceptance_test.odin:451-503`), and `total_fit_rejects_interior_grapheme_offsets` (`acceptance_test.odin:508-520`) / `lattice_gate_accepts_only_legal_progressing_covering_rows` (`cache_native_test.odin:396-415`).
   - Prior non-blocking notes 2 and 3 (`restore_layout_row` separating `.Native` from `.Out_Of_Memory`, and `tc.note_bypass` on Pass 2 capture OOM) were also fixed (`odin/rich_layout/cache.odin:740-748, 761-770`).

---

## Independent Verification Evidence

1. **Workflow verification log (`.raven/text-cache-check.log`):**
   - Terminal exit status: **`0`** (`ALL CHECKS PASSED`), covering the final `.odin` sources (all `.odin` files last modified at or before `17:05:06`; run began `17:05:31` / `08:05:31Z`): 3 `deps.py --forbid-tests-under odin` checks, `odin check -vet`, 20 `text_cache` + 93 `rich_layout` tests in `-o:none` and `-o:speed` with identical `MEASURE` lines, Quint 0.35.0 `--backend rust` `safe` invariant, 15 directed + 50 random ITF traces replayed (`leaks=0 bad_frees=0`), 18 tampered traces rejected, all 15 `no_*` witnesses reached, all 10 negative controls failing with exit `1` and their target test diagnostics, and Lean axiom audit (`26` source / `61` Lean theorems).
   - Note: `.raven/text-cache-check.log` started just before the `17:07:13` edit to `check.py` adding `EXPECTED_TEST` / `require_detection`, so its log lines read `mutation killed: <label>` without `by <test>`.
2. **Independent foreground re-run of committed `odin/text_cache/check.py` (commit `797d0ba`):**
   - Command: `mise exec -- python -B odin/text_cache/check.py`
   - Complete log: `.raven/text-cache-fudwmmoj/commands.log`
   - Terminal exit status: **`0`** (`ALL CHECKS PASSED`)
   - Verified:
     - **Dependency closure (`--forbid-tests-under odin`):**
       - `odin/text_cache` (`--forbid vendor/gekko --forbid vendor/raven --forbid odin/rich_paint`): exit `0`, `{odin/text_cache}`.
       - `odin/text_cache/replay` (`--require odin/text_cache --require vendor/raven/quint-odin --forbid vendor/gekko`): exit `0`, `{odin/text_cache, odin/text_cache/replay, vendor/raven/quint-odin}`.
       - `odin/rich_layout` (`--require odin/text_cache --forbid odin/rich_paint`): exit `0`, includes `odin/text_cache` and excludes `odin/rich_paint` and all test sources.
     - **Odin checks & tests (`-vet`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, single thread):**
       - `odin/text_cache`: `20` tests passed in `-o:none` and `-o:speed` (0 leaks, 0 bad frees).
       - `odin/rich_layout`: `93` tests passed in `-o:none` and `-o:speed` (0 leaks, 0 bad frees); `MEASURE` lines identical across modes (`cold A`: `line_init=1 typesetter=1 line_full=1 line_range=5 suggest=5 store_calls=41 build_calls=152`; 100× `warm A`: `line_init=0 typesetter=0 line_full=0 line_range=0 suggest=0 shape_hit=1 layout_hit=1 store_calls=0 build_calls=69 retained=35623`; `B`: `shape_hit=1 layout_miss=1 typesetter=0 line_range=15`; `A again`: `shape_hit=1 layout_hit=1 line_range=0 store_calls=0`; changing-width control: 100× `shape_hit=1 layout_miss=1 typesetter=0`; constrained budget: `evictions=2 retained=35623 <= budget=37543`).
     - **Quint 0.35.0 (`--backend rust`, seed `12345`):**
       - `quint typecheck`: exit `0`; `--invariant=safe` (`2000` samples × `40` steps): `[ok] No violation found`, exit `0`.
       - All `15` directed `*Test` traces and all `50` random traces replayed against production `odin/text_cache` (`leaks=0 bad_frees=0`), matching status, epoch, ids, visibility, edges, pins, slots, vault, index capacity, charges, counters, and independent live-byte ledger.
       - All `18` tampered traces rejected with exact `STATE_MISMATCH` / `ACTION_REJECTED`.
       - All `15` `no_*` reachability witnesses violated (`exit 1`).
     - **Negative controls (10/10 killed by named `EXPECTED_TEST`):**
       - `size-compare` -> `collision_matrix_distinguishes_every_field`
       - `double-charge` -> `exact_fit_after_an_unpinned_clear_includes_the_index`
       - `last-child` -> `retired_parent_is_kept_alive_by_a_retired_child_pin`
       - `age` -> `admission_and_clock_helpers_match_exact_arithmetic`
       - `delta-guard` -> `exact_fit_and_one_byte_short_include_the_index`
       - `live-reinit` -> `reinitialising_a_live_cache_is_rejected_unchanged`
       - `key-bytes-overflow` -> `key_byte_sums_are_checked`
       - `lattice` -> `total_fit_rejects_interior_grapheme_offsets`
       - `live-workspace-reinit` -> `reinitialising_a_live_workspace_is_rejected_without_leaking`
       - `cf-release` -> `cf_creates_retains_and_releases_balance_on_every_lifecycle_path`
     - **Lean proof & axiom audit:**
       - `.raven/raven lean prove odin/text_cache/proofs/Verified.lean`: exit `0`, `axiom audit ok` (`114 declarations, 61 theorems, only propext/Classical.choice/Quot.sound`, `26` source `theorem`s, zero `sorry`/admits).

---

## Proof Correspondence, Concurrency, Ownership, and Parity Audit

- **Proof correspondence:** Lean definitions `fits`, `addChecked`, `mulChecked`, `succChecked`, `isRecent`, `nextStop`, `edgesTo`/`removeOne`/`reclaimable`, and `freed_le_retained` match production `admission_fits`, `add_checked`, `mul_checked`, `succ_checked`, `is_recent`, `native_suggest_breaks`, `reclaim`, and victim accounting. Boundary arithmetic is empirically cross-checked against exact `u128` arithmetic in `admission_and_clock_helpers_match_exact_arithmetic` and `key_byte_sums_are_checked`.
- **Concurrency:** Store is single-owner-thread with zero mutable package globals except `owner_counter: u64` (updated exclusively via atomic load + strong CAS in `next_owner`). `Cf_Ledger` in `rich_layout/native.odin` is `@(private, thread_local)` so concurrent test threads cannot interfere.
- **Leaks & ownership:** Zero leaks and zero bad frees under Odin's tracking allocator (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) across all unit, native, OOM-sweep, and ITF replay suites; exact Odin live-byte ledger equality in `cache_test.odin`, `replay/main.odin`, and `cache_native_test.odin`; exact CoreFoundation `creates + retains == releases` balance in `acceptance_test.odin`. No `rich_paint` glyph/atlas/GPU ownership is shared.
- **Parity & editor integration:** `rich_editor/layout.odin` calls `rl.build_commands(&p.plan, &p.work, ...)` which uses `&w.cache`, while public `rl.build` remains uncached as the differential oracle. All cached frames are verified field-by-field (`views_equal`) against uncached `build`. Documented differences from Rust `text_cache.rs` (`background_color`/`wavy` absence, explicit font size, shape reuse on width miss, atomic budget admission without overdraft) match `design.md` and `implementation.md`.

---

## Non-Blocking Notes

1. **`odin/text_cache/tests.md` post-verify refresh:** `tests.md:7-25` still carries the honest pre-run disclaimer written before command execution and cites the prior revision's `15`/`81` test counts. When next touching docs, update `tests.md` to record the verified `20` `text_cache` / `93` `rich_layout` counts, the 10 named mutation kills, and the complete log path (`.raven/text-cache-fudwmmoj/commands.log` / `.raven/text-cache-check.log`, exit `0`).
2. **Encapsulation polish:** `Node` and `Slot` in `odin/text_cache/cache.odin:95-123` remain exported for `replay/main.odin` inspection, and `cache_native_test.odin:620` sets `rig2.cached.cache.epoch = rig2.cached.cache.limits.epoch` directly instead of exercising a `Limits` fixture helper. Neither affects correctness or public safety.
