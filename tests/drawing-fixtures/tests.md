# Drawing fixture migration: tests

## Last recorded verification

`.raven/drawing-fixtures-check.log` (completed 2026-12-15 23:07:32, before the Retry 2 source edits) records
these gates, all `exit 0`, followed by `Remaining native references []`:

| Gate | Result |
|---|---|
| `mise run test:drawing-view` | roundtrip 1x/2x debug and speed, 57 `drawing_view` tests debug and speed with Metal validation and bad-memory checks, Lean, Quint, replay traces. |
| `mise run test:drawing-window` | 91 `drawing_window` tests default and `-o:speed` with Metal validation and bad-memory checks, Lean, Quint, replay traces. |
| `python -B tests/drawing_bench/check.py --mode verify --scale both --warmup 1 --pairs 2 --scroll-cycles 1` | 8 workloads x 2 scales = 16 `[BGRA=OK]` comparisons, `post(B/C)=0/0`. |
| `odin test odin/drawing_window -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 91 tests passed. |

These are correctness checks; the short warmup does not establish timing improvements.

## Retry 2 status: unverified by this worker

Retry 2 changed `interleave_test.odin` (invalid-tail pair now uses `render_observed`, with `expect_drawn` on
both observations and `expect_same_counts` across the pair; `render_bgra` and the unused `obs_abandon`
parameter removed) and `bench_interleave/main.odin` (`measure_memory` checks the prepare code; parity
teardown refusal sets `ok = false`). My shell refused all `odin` and `mise` commands, so no run exists for
these edits. The coordinator must rerun the verifier commands and regenerate the log:

```sh
mise run test:drawing-view
mise run test:drawing-window
odin build odin/drawing_view/bench_interleave -vet -o:speed -out:.raven/drawing-fixture-bench
.raven/drawing-fixture-bench --mode verify --warmup 1 --pairs 2 --scroll-cycles 1
```

(The last two need the staged frozen baseline that `tests/drawing_bench/check.py` creates.)

## Audit against HEAD (static)

| Check | Result |
|---|---|
| `@(test)` procedures in `interleave_test.odin` (9), `acceptance_test.odin` (13), `drawing_window/gpu_test.odin` (8) | Names identical to HEAD. |
| Native Metal in the six files (`MTL.`, `objc`, selectors, raw native casts) | None. |
| Remaining `vendor:darwin` use | Only lexical `NS.scoped_autoreleasepool()` around painter or encode work. |
| `#+test` guards | On all drawing view and window test files, including `harness_test.odin`. |

## Coverage map

| Area | Where | What it proves | Real GPU? |
|---|---|---|---|
| Independent oracle, A/B workloads, tolerances | `harness_test.odin` | Pixel and ink checks against the CPU oracle after a real encode and BGRA readback | Yes |
| Encoder order, overlaps | `acceptance_test` | Submission order visible in pixels | Yes |
| Negative cases | `acceptance_test` `encode_rejects_nil_encoder_and_bad_attachments…` | Nil encoder, RGBA, sample-only, real `.Array_2D`, serial, Ready slot, then a good re-encode | Yes |
| Ticket histories | `late_emit_error_returns_live_ticket…`, `interleave_omitted_only_work…`, `interleave_oom_unwind…` | A live ticket is returned and retired exactly once | Yes |
| Draw, instance and event counts | `interleave_*` via `gt.observe` | Real counts: coalescing pairs, invalid-tail before/after pair (draws positive, counts equal), empty and omitted-only, sprite-capacity prefix | Yes |
| Ceilings | `command_ceilings…`, `text_line_ceiling…`, `grid_candidate_ceiling…`, `retained_byte_ceiling…` | Inclusive limits and atomic failure | Yes |
| Window path | `drawing_window/gpu_test` | Toolbar and canvas readback at 1x and 2x, clipping, zero canvas, wrong attachments (observed, zero events), held-frame lifetime, saved-file reopen | Yes |
| Round trip | `tests/drawing_roundtrip/main.odin` | Same asserts and output line as HEAD | Yes |
| Benchmark | `bench_interleave/main.odin` | Both variants rendered, exact BGRA parity per camera, `gt.observe` counts per route, memory audit | Yes |
