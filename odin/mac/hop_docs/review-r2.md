# Hop in the Native macOS Editor: Independent Review (Round 2)

- **Reviewed against:**
  - Round 1 review: `odin/mac/hop_docs/review.md` (untouched)
  - Integration contract & docs: `odin/mac/hop_docs/{design,implementation,tests}.md`
  - Approved library contracts: `odin/hop/{design.md,review-r2.md,controller.odin,overlay.odin}`
  - Host & Vim contracts: `odin/mac/vim_docs/{design.md,review.md}`, `odin/mac/{commands,frames,host,main,native,vim_native,vim_smoke}.odin`
  - Coordinator permanent negative regression trace: `tests/regression/mac-hop-caret-mutant.itf.json`
- **Audited Round 2 changes (all strictly under `odin/mac`):**
  - Implementation: `odin/mac/{frames.odin,host.odin,hop_host.odin,native.odin,hop_smoke.odin,vim_smoke.odin}`, `odin/mac/hop_route/route.odin`
  - Formal & replay: `odin/mac/proofs/Hop.lean`, `odin/mac/hop_route.qnt`, `odin/mac/hop_replay/main.odin`
  - Tests & docs: `odin/mac/hop_route/route_test.odin`, `odin/mac/hop_native_test.odin`, `odin/mac/hop_cli_test.odin`, `odin/mac/hop_docs/{implementation,tests}.md`
- **Scope & package boundaries:** Confirmed clean. `deps.py` verifies `odin/mac/hop_route` depends on `odin/hop` without `vendor/gekko/window` or `vendor/gekko/ime`, `odin/mac/hop_replay` imports `odin/mac/hop_route` and `odin/hop` without importing the host executable, and `odin/mac` composes `hop_route` and `hop.Controller` inside the single existing Metal frame. No duplicated scanner, scene, or render loop.

## Verdict: APPROVE

All **6 blocking (Medium) findings** and all **7 non-blocking (Low) findings** from Round 1 (`review.md`) are resolved cleanly in source, proof, model, replay, and tests. The coordinator's caret-exclusion fix and permanent negative replay regression (`tests/regression/mac-hop-caret-mutant.itf.json`) are intact and verified.

Because the Round 2 test step was blocked by shell approval, this review independently executed and logged the complete headless verification suite in the foreground: Odin `-vet` checks, `-o:none` and `-o:speed` test runs with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `MTL_DEBUG_LAYER=1` (**12/12** `hop_route` tests, **42/42** `odin/mac` tests, **0 leaks / 0 bad frees**), Lean 4 proof & axiom audit (**255 declarations, 103 theorems**, standard axioms only), Quint typecheck, **13/13** named runs, **1000×60** invariant simulation, **10/10** `never_*` reachability witnesses violated, **13 named + 100×60 random** real-engine/Metal ITF replays (**0 leaks / 0 bad frees**), expected rejection of the permanent caret-mutant negative trace, package boundary checks (`deps.py`), and existing `vim_route`/`sync`/`odin/hop` test suites.

Zero blocking findings remain. Ready for coordinator window-smoke checks (`--smoke`, `--smoke-vim`, `--smoke-hop`) and `mise.toml` / `mise run test` integration.

---

## Independent Verification Evidence

All headless checks ran in the foreground from `/Users/taco/gits/tacogips/emaki` (offline, no code edits, no `mise.toml` edits, no git writes, no GUI launches). Complete stdout/stderr logs and generated binaries/traces are preserved under `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/`.

| Check | Command | Exit | Observed Result | Complete Log |
| --- | --- | --- | --- | --- |
| `odin/mac` vet check | `mise exec -- odin check odin/mac -vet` | `0` | Clean, 0 warnings/errors | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/01-odin-check-mac.log` |
| `odin/mac/hop_route` vet check | `mise exec -- odin check odin/mac/hop_route -vet -no-entry-point` | `0` | Clean, 0 warnings/errors | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/02-odin-check-hop-route.log` |
| `odin/mac/hop_route` tests (`-o:none`) | `mise exec -- odin test odin/mac/hop_route -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/mac-hop-r2-review/route-tests` | `0` | **12/12 passed** (115.3ms), 0 leaks/bad frees (includes 1×/2× narrowed-suffix & reverse-selection pixel readback, scale-churn retirement, `2^13 × 5` exhaustive decision table) | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/03-odin-test-hop-route.log` |
| `odin/mac` tests (`-o:none`, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/mac -vet -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/mac-hop-r2-review/mac-tests` | `0` | **42/42 passed** (3.57s), `Metal API Validation Enabled`, 0 leaks/bad frees | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/04-odin-test-mac.log` |
| `odin/mac/hop_route` & `odin/mac` tests (`-o:speed`, `MTL_DEBUG_LAYER=1`) | `odin test odin/mac/hop_route -vet -o:speed ...` and `MTL_DEBUG_LAYER=1 odin test odin/mac -vet -o:speed ...` | `0` | **12/12** (77.1ms) and **42/42** (3.30s) passed, 0 leaks/bad frees | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/14-odin-tests-speed.log` |
| Lean 4 proof & axiom audit | `mise exec -- .raven/raven lean prove odin/mac/proofs/Hop.lean` | `0` | `axiom audit ok: odin/mac/proofs/Hop.lean (255 declarations, 103 theorems, only propext/Classical.choice/Quot.sound)` | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/05-lean-prove.log` |
| Quint check | `mise exec -- .raven/raven quint check odin/mac/hop_route.qnt` | `0` | Clean | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/06-quint-check.log` |
| Quint 13 named runs + ITF export | `mise exec -- quint test odin/mac/hop_route.qnt --backend typescript --seed=12345 --out-itf '.raven/mac-hop-r2-review/route-{test}.itf.json'` | `0` | **13/13 passing** (95ms), including `unavailableOwnTest`; 13 fresh ITF traces written | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/07-quint-test.log` |
| Replay build (`-vet-packages:main`) | `mise exec -- odin build odin/mac/hop_replay -vet -vet-packages:main -out:.raven/mac-hop-r2-review/replay` | `0` | Clean build | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/08-build-replay.log` |
| Native app build | `mise exec -- odin build odin/mac -vet -out:.raven/mac-hop-r2-review/emaki` | `0` | Clean build (standard duplicate `-lobjc` linker warning only) | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/09-build-mac.log` |
| Replay of 13 named ITFs | `.raven/mac-hop-r2-review/replay .raven/mac-hop-r2-review/route-*.itf.json` | `0` | `Replayed 13 traces (hop_route) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/10-replay-named.log` |
| Permanent negative caret-mutant replay | `.raven/mac-hop-r2-review/replay tests/regression/mac-hop-caret-mutant.itf.json` | `1` | Expected rejection at step 1 (`key:cmd-j/rep=0/nest=0`): `STATE_MISMATCH` on `st.live: expected 3 actual 2`, `st.rk: expected [0, 2, 4] actual [2, 4]` | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/11-replay-caret-mutant.log` |
| Random 100×60 Quint + real replay | `RAVEN_RUNNER=odin/mac/hop_replay mise exec -- .raven/raven quint test odin/mac/hop_route.qnt safe 100 60 12345` | `0` | `[ok] No violation found`, `Replayed 100 traces (hop_route) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/12-raven-quint-test.log` |
| Quint invariant simulation (1000×60) | `mise exec -- quint run odin/mac/hop_route.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across 1000 traces × 61 states | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/13-quint-run-1000.log` |
| Quint reachability witnesses (`never_*`) | `quint run odin/mac/hop_route.qnt --invariant=<w>` (`200×40` for 8 witnesses; `2000×60` for `never_row_empty`, `never_stale_feed`) | `1` per witness | **10/10 witnesses violated** (`ALL_VIOLATED=1`) | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/17-quint-witnesses.log` |
| Package dependency check (`deps.py`) | `deps.py` on `odin/mac/hop_route`, `odin/mac/hop_replay`, `odin/mac` | `0` | Clean boundaries confirmed | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/15-deps.log` |
| Existing subpackages (`hop_replay` check, `vim_route`, `sync`, `odin/hop`) | `odin check odin/mac/hop_replay -vet -vet-packages:main`; `odin test` on `vim_route`, `sync`, `odin/hop` | `0` | `vim_route` **19/19**, `sync` **24/24**, `odin/hop` **52/52** passed, 0 leaks/bad frees | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-r2-review/16-existing-subpackages.log` |

**Not executed (excluded by GUI / coordinator policy):**
- Window smoke binaries: `.raven/mac-hop-r2-review/emaki --smoke`, `--smoke-vim`, `--smoke-hop`.
- Aggregate `mise run test` and `mise.toml` task registration (coordinator-owned).

---

## Resolution Audit of Round 1 Findings

### Medium (Blocking) Findings — All 6 Resolved

1. **Fail-atomic slot publication before completion-block creation (`odin/mac/frames.odin:306-361`) — RESOLVED.**
   - Extracted `register_frame` with injectable `block_factory` (default `real_block`). `blk := block_factory(slot)` runs before any counter, sequence, or slot mutation; on `blk == nil`, it calls `token_complete(h, tok, false)` once, calls `fail`, and returns `false` with `frames_encoded`, `pending_frames`, `last_seq`, `slot.meta`, `slot.block`, and `slot.state` completely untouched. Verified by `test_native_hop_frame_ledger_pressure_abandon_failure_and_pinning` (`hop_native_test.odin:646-659`).
2. **Bounded Metal retirement under scale/font/size churn (`odin/mac/hop_route/route.odin:257-265`, `odin/mac/hop_host.odin:53-55`, `odin/mac/frames.odin:260-263`) — RESOLVED.**
   - `hop_route.retirement_blocked` checks `c.outstanding > 0`, `phase == .Choosing`, `len(c.glyphs) > 0`, and either `len(c.glyphs) >= hop.MAX_GLYPHS` or a raster-key mismatch (`cache_scale`, `cache_font`, `cache_size`). `host_draw` defers with `retain_damage(h) && window.defer_frame(w)` before `controller_encode` and counts `hop_stats.retire_defers`.
   - Verified against `odin/hop/overlay.odin:369-384`: because `controller_encode` increments `c.outstanding` before `overlay_build`, a rebuild starting at `outstanding == 0` moves at most one generation into `c.retired`, and `retirement_blocked` prevents any subsequent rebuild until `outstanding` returns to `0` and `free_retired_if_idle` frees `c.retired`. Because production `hop_host.odin` always binds `hop.DEFAULT_KEYS` (26 keys) with `MAX_TARGETS == 4096`, total distinct suffixes across depths 1–3 are capped at `4096 + 676 + 26 = 4798 < 8192 = MAX_GLYPHS`, so scale/font/size churn is the sole retirement trigger in production and retirement storage stays strictly bounded to one generation. Verified by `test_route_retirement_is_bounded_under_scale_churn` (`route_test.odin:613-671`).
3. **Timeout pinning in `host_close` (`odin/mac/host.odin:464-484`) — RESOLVED.**
   - `host_close` now delegates to `release_render(h)`, which calls `hop_destroy(h)` and returns immediately when `h.leaked` is true — pinning `h.hop`, `h.view`, and `h.scene` alongside `main.odin:138-141,231-234` without manufacturing completions or freeing callback storage. Verified by `test_native_hop_frame_ledger_pressure_abandon_failure_and_pinning` (`hop_native_test.odin:661-684`).
4. **Ownership guard mutation ordering (`odin/mac/hop_route/route.odin:221-248`, `odin/mac/hop_host.odin:257-293`, `odin/mac/proofs/Hop.lean:283-336`, `odin/mac/hop_route.qnt:173-179,400-402,637-647`, `odin/mac/hop_replay/main.odin:548-568`) — RESOLVED.**
   - `own_begin` was removed and replaced by read-only `owned_repeat_of`, shared `available(f)`, and post-decision `own_end`, which is a strict no-op on unavailable deliveries and passing equivalent probes.
   - Verified exact branch-for-branch correspondence between `hop_route.own_end` and Lean `Emaki.Mac.Hop.ownEnd` (6 new ownership theorems proved with standard axioms only; total Lean suite grew from 79 to 103 theorems with zero proof weakening).
   - Verified `hop_route.qnt` `inv_unavailable` now asserts `st.own == pre.own`, new 13th named run `unavailableOwnTest` passes Quint and real-implementation replay, and `hop_replay/main.odin` invokes `owned_repeat_of`/`decide`/`own_end` directly.
   - Verified by `test_own_guard_mutates_only_when_available` (`route_test.odin:266-322`) and `test_native_hop_unavailable_delivery_keeps_the_consumed_key_guard` (`hop_native_test.odin:535-577`).
5. **Checked conversion failure fail-closed (`odin/mac/hop_host.odin:216-242,276-281`, `odin/mac/native.odin:242-248`) — RESOLVED.**
   - `hop_read_event` now propagates `chars_err`; when `chars_err && ev.command && d != .Consume && hr.available(f)`, `hop_route_event` fails closed to `.Cancel` (consuming the event, cancelling any active session, recording `hop_own`, counting `conv_failures`, and never falling through to Gekko, Vim, or `shortcut_request`).
   - `shortcut_request` now uses checked explicit-length `ime.ns_to_utf8` with `defer delete`, removing the last unchecked `odinString()` shortcut decode.
   - Verified in both Vim-off and Vim-on modes by `test_native_hop_conversion_failure_fails_closed` (`hop_native_test.odin:473-530`).
6. **Acceptance-matrix coverage & unmasked exhaustive repeat bit (`odin/mac/hop_route/route_test.odin`, `odin/mac/hop_native_test.odin`) — RESOLVED.**
   - `test_decide_exhaustive_ownership` (`route_test.odin:184-261`) now exercises all `2^13 × 5 = 40,960` combinations with distinct `owned_repeat` (bit 11) and `repeat` (bit 12) bits against an independently written flat first-match reference table and asserts every `Decision` is reachable.
   - `test_route_narrowed_suffix_and_reverse_selection_at_1x_and_2x` (`route_test.odin:705-806`) tests >26 targets (depth 2) at both 1× and 2× on real Metal: verifies narrowed suffix pixels (`0 < nfill < full_fill`), reverse selection preservation with pixel-identical restore on cancel, and jump collapse pixel-identical to a directly placed caret.
   - `hop_native_test.odin` added 6 new native integration tests (+503 lines) covering conversion failure, unavailable-delivery guard preservation, real Metal frame ledger (held completions, ordering, abandonment, GPU error, block-creation failure, timeout pinning), reverse-selection native UTF-16 `selectedRange` projection, idle insertion, Command shortcuts & Shift-arrow, all 7 responder actions, held Command-S suppression, unsolicited IME callbacks (`setMarkedText:`, `unmarkText`, `doCommandBySelector:`), invalid inputs in `.Choosing`, mid-session key & draw permission loss, true recursive `keyDown:` from `interpretKeyEvents:`, and two-host isolation.

### Low (Non-Blocking) Findings from Round 1 — All 7 Resolved

- **Low 1:** Model (`performKeyEquivalent:` semantics) vs direct `keyDown:` swallowing of unknown Command keys is explicitly documented in `hop_route.qnt:28-32` and `implementation.md:103` and covered natively.
- **Low 2:** `h.hop_in = d != .Consume` (`hop_host.odin:297`) now covers `.Cancel_Command` while `hop_cancel` runs and clears before `run_command`.
- **Low 3:** `eerr == .Suspended` (`frames.odin:267-269`) returns `window.defer_frame(w)` without starting the service timer.
- **Low 4:** Detach clears `h.hop_own = {}` (`host.odin:451`).
- **Low 5:** `hop_read_event` allocates and frees conversion buffers with `h.allocator` (`hop_host.odin:228,236,254-255`).
- **Low 6:** Shared `smoke_key_event` (`vim_smoke.odin:90-125`) separates event dispatch from per-smoke counters (`hop_smoke.odin:89-95`).
- **Low 7:** `implementation.md` and `tests.md` were updated with Round 2 changes and the `--max-samples=2000 --max-steps=60` requirement for `never_row_empty` and `never_stale_feed`.

---

## Remaining Non-Blocking Notes (Low)

1. **Service-timer wakeups while retirement-blocked (`odin/mac/host.odin:658-661`):** `host_tick` checks `h.deferred_damage && h.pending_frames < pending_limit(h)` without checking `!hop_retirement_blocked(h)`. If an in-flight frame takes longer than one 20ms tick during a scale/font churn, `host_tick` will request a display that `host_draw` defers again until `pending_frames` reaches 0. Bounded by the 20ms timer and terminates cleanly once the GPU drains; adding `&& !hop_retirement_blocked(h)` in a future cleanup would avoid extra deferred draw callbacks.
2. **Future-proofing `retirement_blocked` for non-default alphabets (`odin/mac/hop_route/route.odin:257-265`):** `retirement_blocked` checks `len(c.glyphs) >= hop.MAX_GLYPHS` rather than `len(c.retired) > 0`. Safe today because `hop.DEFAULT_KEYS` + `MAX_TARGETS == 4096` can never fill `MAX_GLYPHS` (8192), so only raster-key changes retire glyphs; also returning `true` when `c.outstanding > 0 && len(c.retired) > 0` would harden the guard if custom alphabets are ever exposed.
3. **Minor test-harness tightening (`odin/mac/hop_native_test.odin:124,649`):** `fixture_make` sets `h.up = Ups{.View}` without `.Scene`, so the timeout-pinning test asserts `.View in h.up` and `h.hop.ready` while `.Scene` pinning relies on the shared early `if h.leaked { return }` at `host.odin:473`; similarly, the `no_block` test passes a zero `Frame_Token{}` rather than a live token with `serial > 0`.
4. **Remaining open low-priority test matrix items (`odin/mac/hop_docs/tests.md:43-47`):** Honestly catalogued in `tests.md` (native `Ctrl-[`, emoji mark commit/rollback, native Vim counts/`g`/`Visual_Line`/`Replace`/prompts, read-only editor, detached host, `flush_pending` blocking, and allocator-failure injection for `hop_init`/scan/overlay/`after_engine_change`). Core logic for these paths is already covered by `hop_route` unit tests, Lean proofs, Quint/replay, and existing `odin/mac` tests.
5. **`tests.md` author-run note (`odin/mac/hop_docs/tests.md:24`):** Still notes that the Round 2 test step could not run `odin`/`lean`/`quint`; this review's verification table above supplies full headless execution evidence, and the coordinator can refresh `tests.md` after running window smoke and `mise run test`.

---

## Coordinator Gates (Ready to Proceed)

1. Run GUI window smoke checks with authorization using `.raven/mac-hop-r2-review/emaki` (or freshly built binary):
   - `.raven/mac-hop-r2-review/emaki --smoke`
   - `.raven/mac-hop-r2-review/emaki --smoke-vim`
   - `.raven/mac-hop-r2-review/emaki --smoke-hop`
2. Integrate Hop verification tasks into `mise.toml` (if not yet registered) and run `mise run test`.
