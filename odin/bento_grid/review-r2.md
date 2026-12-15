# Independent Bento Grid Review — Round 2

**Verdict: APPROVE**

All three Round 1 findings (`F1`–`F3` from `odin/bento_grid/review.md`) are cleanly resolved in production code, covered by deterministic regression tests, and verified live against the full `mise run verify:bento-grid` coordinator gate (`exit=0`) plus an independent F1–F3 reproducer (`exit=0`). Original `review.md` and coordinator results are preserved intact.

---

## Resolution of Round 1 findings (`F1`–`F3`)

| Finding | Fix audited in source | Regression test & live verification | Status |
| --- | --- | --- | --- |
| **F1 (Medium)** — Non-atomic `build_preview` on `.Invalid_Geometry` | `interact.odin:231-243`: `build_preview` now stages into `&g.frame_stage` and swaps `g.preview, g.frame_stage = g.frame_stage, g.preview` only on success. All three `Frame` banks (`frame`, `frame_stage`, `preview`) are identically sized in `grid_init` and freed once in `grid_destroy`; `frame_stage` is strictly scratch between calls, so swapping preserves disjointness and zero-allocation warm moves. Both `grid_move_keyboard` (`interact.odin:295-299`) and `grid_move_pointer` (`interact.odin:256-265`) return `.Invalid_Geometry` before mutating `g.session.has_target`, `g.session.target`, or `g.session.point`. | `test_f1_failed_preview_keeps_prior_preview` (`grid_test.odin:1294-1331`) passes in both `-o:none` and `-o:speed` (checks `has_target`, `target`, `height`, `len(cells)`, and every `Cell` including `.placeholder` and `.rect`). Independent live check (`.raven/bento-review-r2-live.eZQbOHWu/repro.log`) verified both keyboard rollback (`F1a`) and pointer rollback including preserved ghost `Rect` (`F1b`). | **Resolved** |
| **F2 (Low)** — `grid_init` left `g.frame.narrow = false` despite narrow `DEFAULT_METRICS` | `grid.odin:261-262`: `grid_init` sets `g.frame.narrow = is_narrow(g.metrics)` (`true` for `DEFAULT_METRICS`). `grid_view(&g).narrow` and `grid_committed(&g)` now agree with `DEFAULT_METRICS` immediately after init and across no-op reloads/metric calls. | `test_f2_init_reports_default_narrow` (`grid_test.odin:1333-1340`) passes in both modes. Independent live check verified `grid_view`, `grid_committed`, no-op `grid_load(nil, {}, nil)`, no-op `grid_set_metrics(..., DEFAULT_METRICS)`, and wide↔default roundtrip (`F2`). | **Resolved** |
| **F3 (Low)** — `emit_visual` allowed `+Inf` for a wide pair's right edge (`x2 + cw`) | `frame.odin:68`: wide-pair guard now requires `!finite(m.x + cw)` and `!finite(x2 + cw)` alongside the monotonicity checks. Audited every other `f32` edge/offset comparison in `frame.odin` (`metrics_valid:16,19`, `emit_visual:45,68`, `build_frame:133,152`); all computed bounds are finite-guarded. | `test_f3_wide_pair_right_edge_must_be_finite` (`grid_test.odin:1342-1357`) verifies `width = max(f32), min_column_width = 1, column_gap = transmute(f32)u32(0x72ffffff)` returns `Outcome{.Invalid_Geometry, false}` with an unchanged `snap(&g)`. Confirmed live (`F3`). | **Resolved** |

---

## Independent verification evidence

Executed live in the foreground from `the repository root` (`ODIN_BUILD_ROOT="$PWD/.raven/odin-build"`, `MISE_OFFLINE=1`, isolated `TMPDIR` via `scripts/odin_paths.py`).

- **Reviewed file checksums (SHA-256):**
  - `odin/bento_grid/grid.odin`: `2b0fa034c971478b07da4c48edd964576dcfcb0ccc5fd0961bfdc4c90cc3c2d2`
  - `odin/bento_grid/frame.odin`: `51220daacd56bc6077888c016a0ccdf90464e336d472ef1c597398201b13dc71`
  - `odin/bento_grid/interact.odin`: `70e55efeb951785efcc9a36ab96c03730c75a0d0678deb28bce33f0e03f12755`
  - `odin/bento_grid/grid_test.odin`: `0cb9f797cac77431250cad8196df4fec997c3f492c10263e710190126daaca5d`
  - `odin/bento_grid/review.md` (untouched): `03735f07d1cb799f5481e23ba74f1718bcf822aaba92574660be63e2f770e7be`
- **Complete coordinator gate log:** `.raven/bento-review-r2-live.eZQbOHWu/verify.log` (`exit=0`, 151.52s)
- **Independent F1–F3 live verifier log:** `.raven/bento-review-r2-live.eZQbOHWu/repro.log` (`exit=0`)

| Check | Command | Exit | Result |
| --- | --- | --- | --- |
| Toolchain | `mise exec -- odin version` | 0 | `odin version dev-2026-12-nightly:709b1cf` |
| Static check + vet | `odin check odin/bento_grid -no-entry-point -vet` | 0 | Clean, no warnings |
| Package boundary (`bento_grid`) | `python .agents/skills/odin-package-design/scripts/deps.py odin/bento_grid --forbid vendor/gekko --forbid vendor/raven` | 0 | Closure: `odin/bento_grid` only |
| Package boundary (`replay`) | `python .agents/skills/odin-package-design/scripts/deps.py odin/bento_grid/replay --require odin/bento_grid --forbid vendor/gekko` | 0 | Closure: `odin/bento_grid`, `odin/bento_grid/replay`, `vendor/raven/quint-odin` |
| Odin tests (`-o:none`) | `odin test odin/bento_grid -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 0 | 35/35 passed (`801.805ms`), 0 leaks / bad frees |
| Odin tests (`-o:speed`) | `odin test odin/bento_grid -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 0 | 35/35 passed (`35.743ms`), 0 leaks / bad frees |
| Lean proof + axiom audit | `.raven/raven lean prove odin/bento_grid/proofs/Grid.lean` | 0 | `axiom audit ok` (169 declarations, 77 theorems, only `propext`/`Classical.choice`/`Quot.sound`) |
| Quint typecheck | `.raven/raven quint check odin/bento_grid/grid.qnt` | 0 | Typecheck clean |
| Quint directed runs | `quint test odin/bento_grid/grid.qnt --match 'Test$' --backend rust --seed=12345 --out-itf "$d/{test}.itf.json"` | 0 | 8/8 passed (`1390ms`); all 8 `.itf.json` non-empty |
| Replay driver self-tests | `odin test odin/bento_grid/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 0 | 5/5 passed (`73.588ms`), 0 leaks / bad frees |
| Replay build + linkage | `odin build odin/bento_grid/replay -vet -vet-packages:main && otool -L` | 0 | Links only `/usr/lib/libSystem.B.dylib` |
| Directed ITF replay | `"$d/replay" "$d"/*Test.itf.json` | 0 | `Replayed 8 traces (emaki_bento_grid) leaks=0 bad_frees=0` |
| Random ITF replay (100×60) | `RAVEN_RUNNER=odin/bento_grid/replay .raven/raven quint test odin/bento_grid/grid.qnt safe 100 60 12345` | 0 | 100/100 traces generated (`6682ms`) and replayed (`leaks=0 bad_frees=0`) |
| Invariant simulation (1000×60) | `quint run odin/bento_grid/grid.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust --verbosity=1` | 0 | `[ok] No violation found` (`25123ms` at 40 traces/second) |
| Live F1–F3 verifier | `odin run .raven/bento-review-r2-live.eZQbOHWu/live_repro -vet` | 0 | `F1a` keyboard rollback, `F1b` pointer+ghost rollback, `F2` init/no-op/roundtrip, `F3` right-edge `+Inf` rejection all `OK` |

*(Audit note: An earlier run against the pre-patch `grid_test.odin` logged in `.raven/bento-review-r2.0RHBUdeV/verify.log` hit a missing `}` at line 1289 and narrow-before-wide load ordering in `test_f1_failed_preview_keeps_prior_preview`. Both were corrected in `grid_test.odin` prior to the final passing run above.)*

---

## Non-blocking informational notes

- **R2-N1 (Info) — Pointer path in `test_f1_failed_preview_keeps_prior_preview`:** `grid_test.odin:1294-1331` exercises `.Invalid_Geometry` preview rollback on `grid_move_keyboard` only. Both paths share `build_preview`, and `grid_move_pointer` (`interact.odin:256-265`) preserves `g.session.point` (ghost position) as well as `g.preview` on failure (verified live in `repro.log` `F1b`), so this is non-blocking; adding a pointer sub-case later would lock down the ghost-point ordering too.
- **R2-N2 (Info) — Stale "not run" notes in docs:** `implementation.md:12-13` and `tests.md:83-85` still reflect the pre-execution test turn (including the deleted-brace note that was subsequently superseded in `grid_test.odin`). Refreshing those paragraphs when closing out the task is optional and non-blocking.
- **Round 1 informational notes (`N1`–`N4` in `review.md`):** Remain non-blocking informational observations.
