# Document-surface lasso: Round 2 independent review

## Verdict

**APPROVE (no blocking defects; 3 minor non-blocking findings).**

All six follow-up items from `odin/lasso/review.md` are addressed within `odin/lasso/` only, public API compatibility for both the coordinator's Rust parity oracle and editor integration is preserved unchanged, and the full verification suite passes cleanly on the current workspace state. Specifically: `mise run test:lasso` exits `0` with 44/44 core tests, 12/12 layout adapter tests, 2/2 replay tests (both `-o:none` and `-o:speed`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`), Rust parity on 8,192 polygons and 4,520 UTF-8 ranges, Raven Lean axiom audit on 294 declarations / 138 theorems (47 user `theorem`s, zero `sorry`/`admit`, standard axioms only), 10 named + 100 generated ITF trace replays (`leaks=0 bad_frees=0`), and 1,000 Quint simulations. Package boundaries remain clean (`odin/lasso` and `odin/lasso/replay` exclude `rich_layout` and `vendor/gekko`; the linked replay binary links only `/usr/lib/libSystem.B.dylib`).

> Note on timeline: an initial verification run during this review observed a failure in `lasso_layout.tick_hard_errors_and_oom_keep_the_budget` (`expected total >= 2 to be true`, recorded in `.raven/lasso-review-r2/test-lasso.log`) because `c` had been initialized with `context.allocator` instead of the failing allocator. The coordinator updated `odin/lasso/layout/adapter_test.odin`, `odin/lasso/tests.md`, and `odin/lasso/implementation.md` in place; all verification checks below were re-run from scratch against the final on-disk state and passed.

---

## Verification evidence

All commands ran in the foreground from `/Users/taco/gits/tacogips/emaki` with generated binaries and logs under `.raven/lasso-review-r2/`.

| Check | Exit | Complete log | Key result |
| --- | --- | --- | --- |
| `mise run test:lasso` (current state) | `0` | `.raven/lasso-review-r2/test-lasso-current.log` | Rust oracle matched 8,192 polygons & 4,520 UTF-8 ranges (`-o:none` & `-o:speed`); `deps.py` clean for `odin/lasso`; Lean `Lasso.lean` axiom audit ok (294 decls, 138 theorems, `propext`/`Classical.choice`/`Quot.sound` only); replay tests 2/2; Quint `check` + 10/10 named `*_run` traces replayed (`leaks=0 bad_frees=0`); 100 generated traces replayed (`leaks=0 bad_frees=0`); 1,000 Quint simulations (`[ok] No violation found`, seed `12345`); `odin/lasso` 44/44 & `odin/lasso/layout` 12/12 in both `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` |
| `odin test odin/lasso -vet -strict-style` (`-o:none` & `-o:speed`) | `0` | `.raven/lasso-review-r2/extra-checks-current.log` | 44/44 core tests pass in both optimization modes with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` |
| `odin test odin/lasso/layout -vet` (`-o:none` & `-o:speed`) | `0` | `.raven/lasso-review-r2/extra-checks-current.log` | 12/12 adapter tests pass in both optimization modes with `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` |
| `odin test odin/lasso/replay -vet -strict-style -vet-packages:main` | `0` | `.raven/lasso-review-r2/extra-checks-current.log` | 2/2 replay tests pass (`test_correct_trace_replays_without_leaks`, `test_altered_selection_row_fails_comparison`) |
| `deps.py` (`odin/lasso`, `odin/lasso/replay`, `odin/lasso/layout`) | `0` | `.raven/lasso-review-r2/extra-checks-current.log` | `odin/lasso` → `{odin/lasso}`; `odin/lasso/replay` → `{odin/lasso, odin/lasso/replay, vendor/raven/quint-odin}`; `odin/lasso/layout` requires `odin/rich_layout` |
| `otool -L .raven/lasso-review-r2/replay-bin` | `0` | `.raven/lasso-review-r2/extra-checks-current.log` | Links only `/usr/lib/libSystem.B.dylib` (no Metal, AppKit, or CoreText) |
| Tamper check (`altered-selection.itf.json`) | `1` (expected) | `.raven/lasso-review-r2/extra-checks-current.log` | Fails at step 3 (`release`), `STATE_MISMATCH`, `field s.ev.sel: expected 2 actual 1` |
| Proof shortcut audit & passing trace check | `0` | `.raven/lasso-review-r2/audit-checks.log` | Zero `sorry`/`admit`/`axiom`/`native_decide`/`unsafe` outside comments; 47 user `theorem` declarations in `Lasso.lean`; `immediate.itf.json` replays with `leaks=0 bad_frees=0` |

---

## Round 2 follow-up audit (all 6 items from `review.md`)

1. **`lasso_layout.tick` and zero-allocation guards (`odin/lasso/layout/adapter_test.odin`) — Resolved.**
   - `tick_budget_through_the_adapter` covers tick 1 emit + emit-once, tick 2 emit after one crossed-revision tick, two unavailable ticks (absent frame, absent snapshot) producing one `Stale_Layout` cancellation then silence, and missing hit block spending the 2-tick budget.
   - `tick_hard_errors_and_oom_keep_the_budget` tracks both `lasso_layout.tick` (`convert`) and `lasso.Controller` (`extract`) through a shared `Fail_State` allocator, measures `total >= 2` allocations on the final tick, fails every allocation index `1..=total` verifying `Out_Of_Memory`, `Pending`, `ticks == 1`, and `probe.live == pending_live`, checks `Invalid_Utf8` as a hard error preserving the budget, and confirms the subsequent retry emits once with `probe.live == 0`.
   - `obsolete_and_duplicate_inputs_allocate_nothing` asserts zero allocations (`fail_at = 1`, `probe.count == 0`) for Idle `tick`/`publish`/`release`, Pending stale-token `tick` (`99`, `0`), and duplicate `release` (without appending an endpoint).

2. **Differential extraction verifies distinct ordered text IDs (`odin/lasso/differential_test.odin:224-255`) — Resolved.**
   - `extraction_matches_reference_hits` builds the reference first-hit distinct text block ID list (`ids[:nids]`) and verifies `len(sel.ranges) == nids` and `sel.ranges[k].id == ids[k]` across all 600 seeded target soups.

3. **Acceptance-matrix coverage gaps (`odin/lasso/sentence_test.odin`, `odin/lasso/controller_test.odin`) — Resolved (with minor test-harness note).**
   - `controller_test.odin:379-415` (`failed_replacement_of_pending_is_atomic`) verifies both OOM and token-exhaustion failures when replacing a `Pending` stroke: returns no `Stale_Layout` event, preserves `Pending` with `ticks == 1` and stored points, and allows the surviving stroke to emit once with `live == 0`.
   - `controller_test.odin:420-447` (`selection_outlives_controller_and_inputs`) destroys `Controller` first, overwrites and frees the source block buffer, inspects `ev.selection`, checks `fs.live > 0`, and verifies idempotent `selection_destroy` leaves `fs.live == 0`.
   - `sentence_test.odin:158-183` (`long_adversarial_scans_are_linear_and_terminate`) asserts zero allocations (`probe.count == 0`) for `expand_sentence` (valid and malformed UTF-8) and `overlaps`. See Finding 1 below for a latent test-harness bug in how `fail_allocator` is installed.

4. **Lean proof extensions and exact scope boundaries (`odin/lasso/proofs/Lasso.lean`) — Resolved.**
   - Added three genuine, shortcut-free theorems preserving the coordinator's `ite_eq_left`/`ite_eq_right` convention:
     - `rightScan_stops` (`Lasso.lean:398-448`): inductive proof on fuel `f` (`m - i ≤ f`) showing `rightScan` either reaches `m` with `[i, m)` terminator-free or stops at `j + 1` for the first terminator `j ∈ [i, m)` with `[i, j)` terminator-free. Matches `expandIdx`'s fuel `m - start`.
     - `esc` / `esc_once` (`Lasso.lean:653-659`): models `controller_escape` and proves a second escape is silent.
     - `startAt` / `start_cancels_only_pending` (`Lasso.lean:663-675`): models `controller_start` replacement and proves cancellation (`why = 3`, old token) occurs iff the prior phase was `pending`.
   - Closing section `### Exact scope of this file` (`Lasso.lean:677-691`) explicitly states both what is proved and what is not proved (`release` polygon-size check and rollback, allocation atomicity, UTF-8 validation, geometry edge enumeration, and mechanical refinement to Odin).
   - Raven verified 294 declarations and 138 audited theorems (up from 279 / 125) with standard axioms only (`propext`, `Classical.choice`, `Quot.sound`).

5. **Enum hardening and skipping unready surface conversion (`odin/lasso/extract.odin`, `odin/lasso/layout/adapter.odin`) — Resolved.**
   - `extract.odin:155-162` switches exhaustively on `Target_Kind` for hit targets, returning `{}, .Invalid_Data` (freeing `hit` via `defer`) on corrupt enum values before allocating output slices, ensuring `text_hits`/`media_hits` always match fill loops. Covered by `extract_test.odin:corrupt_kind_is_invalid_data_atomically`.
   - `layout/adapter.odin:49-58` switches exhaustively on `rl.Segment_Kind`, freeing `buf` and returning `{}, .Invalid_Data` on corrupt values. Covered by `adapter_test.odin:corrupt_target_kind_is_invalid_data`.
   - `layout/adapter.odin:77-89, 102-116` skips `convert` in `surface_for` whenever `src` is absent, `snap` is absent, or `s.revision != sn.revision`, and short-circuits `release` on non-`Drawing` phase or `< 3` samples. Because `controller.attempt` treats any absent frame identically to an absent snapshot or mismatched revision, all controller state transitions are preserved while avoiding wasted allocations on retry storms; coherent pairs continue to undergo full conversion and validation. Covered by `adapter_test.odin:unready_sources_are_not_converted`.

6. **Documentation accuracy (`odin/lasso/tests.md`, `odin/lasso/implementation.md`) — Resolved (one stale phrase remains).**
   - Both files now report the verified Round-2 counts (44 core, 12 layout, 2 replay, 138 audited Raven theorem declarations, 10 fixed runs, 100 generated replays, 1,000 simulations, 8,192 polygons, 4,520 UTF-8 ranges) and the correct `odin/lasso/layout` test invocation without `-strict-style`. See Finding 3 for one leftover clause in `implementation.md`.

---

## Functional parity, ownership, and API usability check

- **Parity & semantics:** Unchanged core geometry (`geometry.odin`), sentence expansion (`sentence.odin`), input rounding (`input.odin`), and controller transitions (`controller.odin`) continue to match `.raven/reference/lasso/{lasso,lasso_overlay,lasso_surface}.rs` and the intentional improvements in `design.md` (full `i32` widened to `i128`, no whitespace trimming, reversed-span collapse at start before merging, private completion gated on `frame.revision == snapshot.revision`, monotonic non-wrapping tokens).
- **Public API & editor integration:** Fixed oracle exports (`Point`, `Box`, `overlaps`, `expand_sentence`), `extract`/`Selection`/`Error`, `Controller` lifecycle/accessors, and `lasso_layout` (`Frame_Source`, `Converted`, `convert`, `converted_destroy`, `release`, `publish`, `tick`) are unchanged and source-compatible for editor integration.
- **Ownership & boundaries:** Checked explicit allocators only; zero leaks and zero bad frees across all native and replay suites; `odin/lasso` and `odin/lasso/replay` remain completely free of `rich_layout`, `vendor/gekko`, Metal, and AppKit.

---

## Actionable findings (all minor / non-blocking)

1. **Self-referential `fail_allocator` cycle and unrestored context allocators (`odin/lasso/sentence_test.odin:168-172`)**
   - `long_adversarial_scans_are_linear_and_terminate` calls `fail_allocator(&probe)` twice against the same `probe`:
     ```odin
     context.allocator = fail_allocator(&probe)
     context.temp_allocator = fail_allocator(&probe)
     ```
     Because `fail_allocator` assigns `s.backing = context.allocator` (`helpers_test.odin:41-44`), the second call overwrites `probe.backing` with `{fail_proc, &probe}` (a self-referential cycle). In addition, `context.allocator` and `context.temp_allocator` are never restored before `testing.expect_value` (lines 172, 176, 182). The test passes today only because `expand_sentence` and `overlaps` perform zero allocations and the assertions succeed; if a future regression caused >1 allocation or an assertion failure formatted a diagnostic via `context.allocator`/`temp_allocator`, `fail_proc` would infinitely recurse (stack overflow).
   - **Action:** Save `orig_alloc := context.allocator` and `orig_temp := context.temp_allocator`, build `fa := fail_allocator(&probe)` once, install `fa` only around the `expand_sentence`/`overlaps` calls, and restore both context allocators before calling `testing.expect_value`.

2. **Minor defensive arithmetic/indexing polish (`odin/lasso/layout/adapter.odin:107`, `odin/lasso/differential_test.odin:256`)**
   - `adapter.odin:107` writes `if c.count + extra < 3` (unchecked `uint` addition, unlike `add_checked` in `controller.odin:228`). It is benign today because `controller_release` itself runs `add_checked` before checking `< 3` and `c.count` cannot approach `max(uint)`, but `if c.count < 3 - extra` avoids any unchecked addition.
   - `differential_test.odin:256` iterates `for i in 0 ..< mn` without `min(mn, len(sel.media))` (unlike line 253 for `sel.ranges`), so a hypothetical media-length regression would panic on bounds check rather than incrementing `bad`.
   - **Action:** Replace `c.count + extra < 3` with `c.count < 3 - extra` and `0 ..< mn` with `0 ..< min(mn, len(sel.media))`.

3. **Minor stale documentation/comments (`odin/lasso/implementation.md:37-38`, `odin/lasso/proofs/Lasso.lean:23`, `odin/lasso/extract.odin:15`)**
   - `implementation.md:37-38` still states "the new proofs follow the existing `ite_eq_left/right` style but have not been checked by Lean", contradicting `implementation.md:13` ("Raven audited 138 theorem declarations").
   - `Lasso.lean:23` header summary still describes §5 as "publish/tick" instead of noting `start`/`startAt`/`esc` (already documented in lines 677-691).
   - `extract.odin:15` comment on `.Invalid_Data` mentions only duplicate block IDs; it now also covers corrupt `Target_Kind` / `rl.Segment_Kind` values.
   - **Action:** Remove the stale "not been checked by Lean" clause in `implementation.md` and update the two comments.
