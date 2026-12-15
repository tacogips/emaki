# odin/strip_layout Independent Review — Round 2

## Verdict: REQUEST CHANGES

Every automated verification check now passes cleanly on the current workspace (`exit=0`): dependency boundaries (`deps.py` on production, consumer, and Rust oracle), `odin check -vet` (0 warnings/errors), all **45/45** external consumer tests at both `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (0 leaks, 0 bad frees), all **6/6** replay unit/mutation tests, the independent Rust parity oracle (`parity:strip-layout`: 512 overview/tier/snap rows, 512 stacks, 3072 spring ticks, 1024 `frame` calls under `panic_allocator()` for both normal and temp allocators, and 3 mutation rejections), all **61** Lean theorems (standard axioms only), Quint typecheck, 8/8 named `*Test` runs + ITF replays, checked-in mutation trace rejection (`tests/altered-divider.itf.json`), 100 seeded Raven traces, and 1000-sample × 60-step Quint exploration. All coordinator fixes from `.raven/co-layout-verify2.log` (`replay_test.odin`, `equalDragOk` in `layout.qnt`, `tests/altered-divider.itf.json`, `mise.toml`) were preserved intact.

All Round 1 production safety, numeric, nil-guard, atomicity, and ownership defects (`camera_*`, `lerp_pos`, `wheel_axis`, `snap_key`, `overview_scroll`, `layout_forget`, `Layout.owner`, `.Free` allocator feature check, `max(0, P - 1)` divider sizing, `consumer.odin` OOM/status handling, and `replay/main.odin` range checks) are fixed and verified.

However, a few concrete issues remain before final sign-off:
1. **`tests.md` and `implementation.md` are stale and inaccurate** — both still state Round 2 is uncompiled/unrun ("Do not treat round 2 as verified") and contain false statements about `tests/altered-divider.itf.json` and `mise.toml`.
2. **Writable-slice aliasing is still unchecked in `tier_changes` and `drag_divider`'s fallback branch** — aliasing `out` with `prev`/`next` in `tier_changes` can silently corrupt unread input during the merge, and `drag_divider` skips overlap rejection when `n == 1` or `k >= n - 1`.
3. **Key Round 2 code paths and `design.md` acceptance-matrix rows remain untested in `consumer_test.odin`** — notably `layout_forget`'s active-transition removal loop (`layout.odin:668-675`), end-to-end close+reuse via `view_dispatch`, `layout_init` rejecting an allocator without `.Free`, `temp_allocator` tracking in `test_frames_drags_and_interruptions_do_not_allocate`, and the deferred matrix rows listed in `tests.md`.
4. **Three open `design.md` deviations still need explicit coordinator sign-off** (or implementation): ascending-only standalone `transition_set`/`tier_changes`, kernel-only Quint/replay scope, and the general `scan_first` / multi-pane unclamped-group floor lemmas in `proofs/Layout.lean`.

*(Note on workspace timing: an initial `consumer-none`/`consumer-speed` run at `00:47:14Z` logged `.raven/strip-layout-review-r2.gGtfK47e/` failing `consumer_test.odin:322` because it still expected `.Insufficient_Capacity` after `view_drag_divider` was changed to `.Invalid_Input`. That line was updated on disk at `09:47:50` local (`00:47:50Z`). All verification evidence below was re-run cleanly after that timestamp against the exact current files on disk.)*

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` through terminal exit, with complete stdout/stderr logs preserved under `.raven/strip-layout-review-r2.LfeA4NVO/`.

| Check | Command | Exit | Result | Complete Log Path |
| --- | --- | --- | --- | --- |
| Package boundary (prod) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_layout --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture` | `0` | Pass (`odin/strip`, `odin/strip_layout` only) | `.raven/strip-layout-review-r2.LfeA4NVO/deps-prod.log` |
| Package boundary (consumer) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/strip_layout/consumer --require odin/strip_layout --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture` | `0` | Pass (`odin/strip`, `odin/strip_layout`, `odin/strip_layout/consumer` only) | `.raven/strip-layout-review-r2.LfeA4NVO/deps-consumer.log` |
| Package boundary (oracle) | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py tests/strip_layout_oracle --require odin/strip_layout --require odin/strip --forbid vendor/gekko --forbid odin/strip_gesture` | `0` | Pass (`odin/strip`, `odin/strip_layout`, `tests/strip_layout_oracle` only) | `.raven/strip-layout-review-r2.LfeA4NVO/deps-oracle.log` |
| Static check (`-vet`) | `mise exec -- odin check odin/strip_layout -no-entry-point -vet` | `0` | Pass (0 warnings/errors) | `.raven/strip-layout-review-r2.LfeA4NVO/odin-check.log` |
| Consumer tests (`-o:none`) | `mise exec -- odin test odin/strip_layout/consumer -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-layout-review-r2.LfeA4NVO/consumer-none` | `0` | Pass (45/45 tests in 7.844ms, 0 leaks/bad frees) | `.raven/strip-layout-review-r2.LfeA4NVO/consumer-none.log` |
| Consumer tests (`-o:speed`) | `mise exec -- odin test odin/strip_layout/consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-layout-review-r2.LfeA4NVO/consumer-speed` | `0` | Pass (45/45 tests in 1.448ms, 0 leaks/bad frees) | `.raven/strip-layout-review-r2.LfeA4NVO/consumer-speed.log` |
| Replay unit & mutation tests | `mise exec -- odin test odin/strip_layout/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/strip-layout-review-r2.LfeA4NVO/replay-tests` | `0` | Pass (6/6 tests in 4.155ms, 0 leaks/bad frees) | `.raven/strip-layout-review-r2.LfeA4NVO/replay-tests.log` |
| Full task (`parity` + `verify` + `test`) | `mise run test:strip-layout` | `0` | Pass: Rust parity (512 views, 512 stacks, 3072 spring ticks, peak err `0.00010000` / `0.00008571` / `0.00046618` / `0.00616209`, 3 mutation rejections); Lean 61 theorems (standard axioms only); Quint 8/8 `*Test` + 8 ITF replays (`leaks=0 bad_frees=0`); `tests/altered-divider.itf.json` rejected; 100 Raven traces (`leaks=0 bad_frees=0`, `.raven/traces.3659502296`, seed 12345); 1000×60 Quint run; 45/45 consumer tests at `-o:none` & `-o:speed` | `.raven/strip-layout-review-r2.LfeA4NVO/test-strip-layout.log` |

---

## Round 1 Findings Recheck

| R1 Finding | Severity | Round 2 Status | Verification Notes |
| --- | --- | --- | --- |
| 1. `replay_test.odin` fails 6/6 (`trace_json` braces + `good_rows()[3]`) | Blocking | **Resolved** | Fixed by coordinator and preserved untouched; 6/6 tests pass with 0 leaks/bad frees. |
| 2. Missing `tests.md`, stale `implementation.md`, acceptance-matrix test gaps | Blocking | **Partial** | `tests.md` created and 10 regression tests added (including `test_exit_keeps_nonzero_fraction_when_not_clamped` and `test_frame_snap_choice`), but `tests.md`/`implementation.md` still claim Round 2 is unrun and contradict `tests/` & `mise.toml`; `temp_allocator` and multiple matrix rows remain uncovered (Findings 1 & 3 below). |
| 3. Production numeric/nil bugs (`camera_*` nil, `camera_step` `dt=0` & `POSITION_LIMIT`, `lerp_pos` overshoot/huge spans, `wheel_axis` invalid tag) | Major | **Resolved** | All 4 fixed in `camera.odin`, `layout.odin`, `tiers.odin` and covered by passing regression tests. Verified exactness of `lerp_pos` fallback (`i128` difference from nearer endpoint) and `camera_step` atomicity. |
| 4. Missing per-ID forget path in `Layout` for close-then-reuse | Major | **Resolved (test gap)** | `layout_forget(l, id)` added in `layout.odin:655-677` (non-allocating, preserves ascending order in both `hist` and `trans`) and wired to `.Pane_Removed` in `consumer.odin:190`. However, `bk.trans` removal and close+reuse through `view_dispatch` are untested (Finding 3). |
| 5. Unresolved `design.md` deviations (overlap checks, standalone sorted order, Quint/replay scope) | Major | **Partial** | `stack_heights` and active `drag_divider` now reject writable overlap, but `drag_divider`'s fallback branch and `tier_changes` remain unchecked (Finding 2). Standalone sorted order and Quint/replay scope remain open pending coordinator sign-off (Finding 4). |
| 6. Minor polish (`snap_key` `g>=1`, `overview_scroll` overflow, `consumer.odin` OOM & status, `Layout.owner`/`.Free`/divider sizing, `replay/main.odin` range checks, `Layout.lean`) | Minor | **Mostly Resolved** | All production/consumer/replay items resolved (`dividers` tightened to `max(0, P - 1)`, verified 1:1 between `storage_bytes` and `layout_init`). `Layout.lean` lemmas (Finding 4) and minor test polish (Finding 5) remain. |

---

## Actionable Findings

### 1. [Major] Stale and inaccurate verification status in `tests.md` and `implementation.md`

- **Locations:**
  - `odin/strip_layout/tests.md:8-10, 49-51`
  - `odin/strip_layout/implementation.md:13-16, 149-165, 194-197`
- **Issues:**
  - `tests.md:8-10` still reports Round 2 as **"Not compiled or run. ... Exit status: not executed. Do not treat round 2 as verified until the commands below exit 0."**
  - `implementation.md:13-16` still states **"The round 2 edits below have not been compiled or run. ... expect to fix compile errors in the new code before anything else."**
  - `implementation.md:149-151` falsely claims `tests/ has no checked-in trace` — `odin/strip_layout/tests/altered-divider.itf.json` is checked in and actively enforced by `verify:strip-layout` (`mise.toml:1109-1113`).
  - `implementation.md:164, 194-197` still says `A test:strip-layout task is needed` / `Suggested task for the coordinator (not added)` — `parity:strip-layout`, `verify:strip-layout`, and `test:strip-layout` are already integrated in `mise.toml:44, 1043-1116`.
  - `implementation.md:154-162` still describes test expectations as unrun and Lean proof steps as tentative ("likeliest to need adjustment"), even though all 61 theorems and 45 consumer tests pass.
- **Action:** Update `tests.md` and `implementation.md` to record actual Round 2 verification commands, exit codes, and complete `.raven/` log paths, remove the stale claims about `tests/`, `mise.toml`, unrun tests, and tentative Lean tactics, and keep only the true remaining gaps/deviations.

### 2. [Major] Remaining unchecked writable-slice overlap in `tier_changes` and `drag_divider`'s fallback branch

- **Locations:**
  - `odin/strip_layout/tiers.odin:39-65` (`tier_changes`)
  - `odin/strip_layout/stack.odin:199-243` (`drag_divider`)
- **Issues:**
  1. **`tier_changes` (`tiers.odin:39-65`):** `prev`, `next`, and `out` all share type `[]Id_Tier`. Because `tier_changes` writes `out[count] = n` while iterating `next` and advancing `i` over `prev`, aliasing `out` with `prev` or `next` (for example `out = next[1:]` or `out = prev`) silently overwrites unread elements and corrupts the output instead of returning `.Invalid_Input`.
  2. **`drag_divider` (`stack.odin:212-242`):** `writable_disjoint` is only checked inside `if n >= 2 && k < n - 1`. When `n == 1` or `k >= n - 1`, `drag_divider` skips the check and executes `copy(out[:n], weights)`, accepting overlapping `weights`/`out` (e.g., `drag_divider(ws[:2], 1, 10, 500, ws[1:], work)` mutates `ws` in place), inconsistent with `k == 0`, with `stack_heights`, and with `design.md:27` ("reject overlapping writable ranges").
- **Action:**
  - In `drag_divider`: check `slices_overlap(weights, out[:n])` before the `if n >= 2 && k < n - 1` branch (returning `.Invalid_Input` on overlap even for `n == 1` or `k >= n - 1`).
  - In `tier_changes`: reject `slices_overlap(prev, out)` or `slices_overlap(next, out)` with `.Invalid_Input` before any write (and similarly guard `out` vs `prev`/`next` in `transition_set` and `columns` vs `visible` in `overview_geometry` via `slices_overlap` for full consistency).
  - Add overlap regression tests for `tier_changes` and `drag_divider` (`k >= n - 1`) in `consumer_test.odin`.

### 3. [Major] Untested Round 2 code paths and remaining `design.md` acceptance-matrix gaps

- **Locations:**
  - `odin/strip_layout/consumer/consumer_test.odin:236-240, 1216-1250, 1280-1306, 1452-1480`
  - `odin/strip_layout/layout.odin:536-538, 668-675`
- **Issues:**
  - **`layout_forget` transition-removal loop (`layout.odin:668-675`) has zero test coverage:** `test_layout_forget_prevents_reuse_inheriting_history` (`consumer_test.odin:1452-1480`) calls `layout.layout_forget(&v.l, 101)` directly on a static layout with no active transitions and does not close + re-insert pane `101` via `view_dispatch` (so the `.Pane_Removed -> layout_forget` wiring in `consumer.odin:190` is never tested for ID reuse either).
  - **`.Free`-missing allocator rejection (`layout.odin:536-538`) has zero test coverage** in `consumer_test.odin`.
  - **`snap_key` `g >= 1` normalization (`tiers.odin:83-86`)** has no regression test with `0 < pos.frac < 2^-54`.
  - **`test_frames_drags_and_interruptions_do_not_allocate` (`consumer_test.odin:1216-1250`)** still tracks only `context.allocator`, not `context.temp_allocator`. (The Rust oracle harness checks `temp_allocator = panic_allocator()` for `frame` alone, not for `view_drag_divider` or interruption sequences.)
  - **Deferred acceptance-matrix rows from `design.md:83-94`** (also listed in `tests.md:57-67`):
    - `drag_divider` at `H = 164` (`T == 160` boundary) and with huge pair weights `{1e308, 1e308}`.
    - Multi-pane donor consume with `active_pane != 0` (verifying pane `0` is moved); expel and swap preserving weights by ID.
    - Mode switch mid-flight during a running transition; header and divider geometry during reorder and overview.
    - Odd `D` numerator, trailing `gap > 0`, and `V = MAX_COORD` in overview/exit.
    - Gap-only interval with `gap > 0` (current test at line 863 only tests empty `[5, 5)` with `gap = 0`) and collapsed/saturated spans at `MAX_COORD` in tiers.
    - `frame` display coordinates near `2^24`, `2^53`, and `MAX_COORD` with fractional cameras.
    - Released and shallow-copied `Strip` handles across `frame`, `overview_*`, `column_tiers`, and `snap_target`.
    - Large-scale linear-cost cases (all-visible, last-visible, deep skewed stack, huge radius).
- **Action:**
  - Extend `test_layout_forget_prevents_reuse_inheriting_history` to start a transition on pane `101`, close pane `101` via `view_dispatch`, re-insert ID `101` before the next frame, and assert neither stale history nor stale transition leaks through.
  - Track `context.temp_allocator` in `test_frames_drags_and_interruptions_do_not_allocate`.
  - Add targeted unit tests for `.Free`-missing allocator rejection, `snap_key` with `pos.frac = 1e-20`, and the missing `design.md` acceptance-matrix rows above.

### 4. [Coordinator Sign-Off Needed] Open `design.md` contract deviations

These three items were explicitly deferred by Round 2 (`implementation.md:64-68`, `tests.md:68-72`) pending coordinator sign-off:
1. **Standalone `transition_set` and `tier_changes` require strictly ascending IDs** (`stack.odin:275-291`, `tiers.odin:39-49`), whereas `design.md:37, 87` calls for arbitrary input order (`frame` itself does accept arbitrary order).
2. **`layout.qnt` and `replay/main.odin` remain stateless kernel-only tables** and do not model `frame` success paths, keyed `transition_set`, interruption continuity, or `tier_changes` (`design.md:100-103`).
3. **`proofs/Layout.lean`** still proves `scan_first` only when `(bi, bd)` is already the global minimum (lines 258-270) rather than when the first minimum occurs later in the list, and omits the multi-pane unclamped-group floor lemma (`∀ j < k, 80 ≤ R_k * w_j / S_k`).

- **Action:** Either implement these items or record explicit coordinator sign-off updating `design.md` (including updating `design.md:25`'s `P - C` divider bound to `max(0, P - 1)`, which is strictly more accurate).

### 5. [Minor] Small cleanup items

- `odin/strip_layout/stack.odin:97`: `writable_disjoint`'s `skip_height: bool` parameter is always passed `false`; either remove it or pass `true` from `stack_heights` if callers should be allowed to reuse `work.height` as `out` (since `stack_heights` never touches `work.height`).
- `odin/strip_layout/consumer/consumer_test.odin:1031, 1065, 1151, 1192-1202, 1301`: still accesses internal `Layout` fields (`v.l.active`, `v.l.banks`, `l.valid`) directly; line 1301 can use the public `layout.layout_live(&l)`.
- `odin/strip_layout/consumer/consumer_test.odin:724`: `test_exit_keeps_fraction_and_saturates` still has a misleading name now that `test_exit_keeps_nonzero_fraction_when_not_clamped` (line 1397) covers the kept-fraction case.

---

## Independent Audit Summary (Round 2 Delta)

- **Camera & spring (`camera.odin`):** Verified nil guards on all three mutating procs, `h > 0` guard preventing `OMEGA * b * 0` `NaN` at `dt <= 0` while still running the settlement check, and pre-mutation `abs(off) > POSITION_LIMIT` rejection preserving `camera_valid`.
- **Interpolation (`layout.odin:215-262`):** Verified `lerp_pos` returns exact `a`/`b` at `e <= 0` / `e >= 1` (eliminating `MAX_COORD` overshoot when `ease(t)` rounds to `1.0` for `t < 1`), retains the common path bit-for-bit when inside `[min(a,b), max(a,b)]`, and uses an exact `i128` nearer-endpoint step (`k <= 0.5`) for opposite-sign spans beyond `POSITION_LIMIT`.
- **Ownership & sizing (`layout.odin:437-717`):** Verified `storage_bytes` matches `layout_init` allocation-for-allocation with `dividers := max(0, c.panes - 1)` (correcting `design.md`'s unsound `P - C` bound when one column holds all `P` panes). Verified `Layout.owner` prevents shallow-copy double-frees and rejects non-`.Free` allocators, and `layout_init` OOM cleanup leaves `l` zeroed with zero leaks.
- **Tiers, snap, overview (`tiers.odin`, `overview.odin`):** Verified `wheel_axis` rejects unknown `Mode_Kind` tags; verified `snap_key` `g >= 1` normalization handles tiny positive `pos.frac` (and for `n < 0`, since `f = -2 * pos.frac` yields either `g == 0` or `g >= 2^-53`, `1 - g < 1` holds unconditionally); verified `overview_scroll` saturates overflowing finite deltas consistently with `wheel_scroll_normal`.
- **Single-pass `frame` (`frame.odin`):** Confirmed zero regressions — still performs one `strip.scan_columns` pass, zero `col_left`/`column_bounds`/`find_pane`/`strip_width` calls, atomic bank swap on success, and passes 1024 `frame` calls under `panic_allocator()` for both `allocator` and `temp_allocator` in `parity:strip-layout`.
- **Parity, proofs & replay:** Confirmed zero regressions against archived Rust (`stack.rs`, `spring.rs`, `tiers.rs`, `overview.rs`, `view.rs`), all 61 Lean theorems, Quint invariants, and Raven/ITF replays (`leaks=0 bad_frees=0`).
