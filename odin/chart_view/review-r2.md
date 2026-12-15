# Review, Round 2: `odin/chart_view` (`interaction`, `replay`, `tests/consumer`, `proofs`, `chart.qnt`)

- **Scope:** Round 2 work in `odin/chart_view/{interaction,replay,tests/consumer,proofs/Chart.lean,chart.qnt}` — resolving `B3`, `H1`–`H5`, `M1`–`M5`, and `L1`–`L4` from `review.md`, plus the transient single-failure dispatch allocation sweep while preserving persistent allocation coverage and concurrent Metal painter API compatibility. Out-of-scope (`B1`, `B2`, `B4`, root `*.odin`, `example/`, `tests/render_consumer/`, `metal_notes/`, `review.md`, `mise.toml`) were not modified (only checked read-only for API compatibility).
- **Verdict:** **REJECT (CHANGES REQUESTED)**
  - **Almost everything in Round 2 is verified green:** `interaction/` (8/8 tests, debug & `-o:speed`), `tests/consumer/` (67/67 tests, debug & `-o:speed`, including both transient single-failure dispatch sweeps and persistent exhaustion sweeps), `proofs/Chart.lean` (61 declarations, 50 theorems, clean axioms), `chart.qnt` (`quint check`, 10/10 named runs, `1000×60` sampled invariant), the `replay` binary (`-vet -vet-packages:main` build, 10/10 named ITF traces, `100×60` random `raven quint test` traces with 0 leaks / 0 bad frees, and real-ITF tamper detection at both row 0 and final row), package boundaries (`deps.py`), Rust palette parity (`2,008` keys × 2 themes), and concurrent Metal painter API compatibility (`odin check -vet` on `odin/chart_view`, `example/`, and `tests/render_consumer/`).
  - **Remaining blocker in `B3`:** `odin test odin/chart_view/replay` **fails `2/16` tests** in both debug and `-o:speed` (a runtime bounds-check panic in `replay_test.odin:19,90` and a parse-vs-decode harness mismatch in `replay_test.odin:518,663,680`). In addition, `replay/main.odin` has one observation-buffer bug (`compare` clears `s.bad` before reporting errors recorded in `apply_step`), one `-o:speed` stack-escape warning (`replay/main.odin:639`), and stale status text in `tests.md`.

---

## Independent verification results

All 24 commands were run sequentially in the foreground from the repository root with complete logs stored under `/Users/taco/gits/tacogips/emaki/.raven/chart-view-review-r2.iAu0kNCF` (index: `status.tsv`). No code, tests, proofs, `mise.toml`, `review.md`, or git state were modified.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| `interaction` deps | `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/interaction --require odin/charts --forbid vendor/gekko --forbid vendor/raven` | `0` | Only `odin/chart_view/interaction`, `odin/charts` (`.raven/chart-view-review-r2.iAu0kNCF/deps-interaction.log`) |
| `replay` deps | `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/replay --require odin/chart_view/interaction --require vendor/raven/quint-odin --forbid vendor/gekko` | `0` | Only `interaction`, `replay`, `odin/charts`, `vendor/raven/quint-odin` (`.raven/chart-view-review-r2.iAu0kNCF/deps-replay.log`) |
| `consumer` deps | `mise exec -- python -B .agents/skills/odin-package-design/scripts/deps.py odin/chart_view/tests/consumer --require odin/chart_view/interaction --forbid vendor/gekko` | `0` | Only `interaction`, `tests/consumer`, `odin/charts` (`.raven/chart-view-review-r2.iAu0kNCF/deps-consumer.log`) |
| Lean prove | `mise exec -- .raven/raven lean prove odin/chart_view/proofs/Chart.lean` | `0` | `61 declarations, 50 theorems`, standard axioms only (`.raven/chart-view-review-r2.iAu0kNCF/lean-prove.log`) |
| Lean audit | `mise exec -- .raven/raven lean audit odin/chart_view/proofs/Chart.lean` | `0` | `only propext/Classical.choice/Quot.sound` (`.raven/chart-view-review-r2.iAu0kNCF/lean-audit.log`) |
| Quint check | `mise exec -- .raven/raven quint check odin/chart_view/chart.qnt` | `0` | Clean (`.raven/chart-view-review-r2.iAu0kNCF/quint-check.log`) |
| Quint named runs | `mise exec -- quint test odin/chart_view/chart.qnt --main chart --match '_run$' --backend typescript --seed=12345 --out-itf .raven/chart-view-review-r2.iAu0kNCF/itf/{test}.itf.json` | `0` | **10/10 passed** (`refresh`, `pin`, `hover`, `click`, `edge`, `cancel`, `tooltip`, `whole`, `none`, `resize`); 10 nonempty `.itf.json` files (4.8–16 KiB) (`.raven/chart-view-review-r2.iAu0kNCF/quint-named.log`) |
| Quint sampled | `mise exec -- quint run odin/chart_view/chart.qnt --main chart --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | No violation across 1,000 traces × 60 steps (`.raven/chart-view-review-r2.iAu0kNCF/quint-sampled.log`) |
| `interaction` check | `mise exec -- odin check odin/chart_view/interaction -vet -no-entry-point` | `0` | Clean, 0 warnings (`.raven/chart-view-review-r2.iAu0kNCF/interaction-check.log`) |
| `interaction` test | `mise exec -- odin test odin/chart_view/interaction -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$BINDIR/interaction-test` | `0` | **8/8 passed**, 0 memory issues (`.raven/chart-view-review-r2.iAu0kNCF/interaction-test.log`) |
| `interaction` speed | `mise exec -- odin test odin/chart_view/interaction -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$BINDIR/interaction-speed` | `0` | **8/8 passed**, 0 memory issues (`.raven/chart-view-review-r2.iAu0kNCF/interaction-speed.log`) |
| `consumer` test | `mise exec -- odin test odin/chart_view/tests/consumer -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$BINDIR/consumer-test` | `0` | **67/67 passed**, 0 memory issues (`.raven/chart-view-review-r2.iAu0kNCF/consumer-test.log`) |
| `consumer` speed | `mise exec -- odin test odin/chart_view/tests/consumer -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$BINDIR/consumer-speed` | `0` | **67/67 passed**, 0 memory issues (`.raven/chart-view-review-r2.iAu0kNCF/consumer-speed.log`) |
| `replay` test | `mise exec -- odin test odin/chart_view/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$BINDIR/replay-test` | `1` | **14/16 passed, 2 failed** (Finding R2-H1) (`.raven/chart-view-review-r2.iAu0kNCF/replay-test.log`) |
| `replay` speed | `mise exec -- odin test odin/chart_view/replay -vet -vet-packages:main -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:$BINDIR/replay-speed` | `1` | **14/16 passed, 2 failed** + stack-escape warning at `main.odin:639` (Findings R2-H1, R2-L1) (`.raven/chart-view-review-r2.iAu0kNCF/replay-speed.log`) |
| `replay` build | `mise exec -- odin build odin/chart_view/replay -vet -vet-packages:main -out:$BINDIR/replay` | `0` | Clean, 0 warnings (`.raven/chart-view-review-r2.iAu0kNCF/replay-build.log`) |
| Named ITF replay | `$BINDIR/replay .raven/chart-view-review-r2.iAu0kNCF/itf/*_run.itf.json` | `0` | `Replayed 10 traces (chart) leaks=0 bad_frees=0` (`.raven/chart-view-review-r2.iAu0kNCF/replay-named.log`) |
| Random ITF replay | `RAVEN_RUNNER=odin/chart_view/replay mise exec -- .raven/raven quint test odin/chart_view/chart.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (chart) leaks=0 bad_frees=0` (`.raven/chart-view-review-r2.iAu0kNCF/replay-random.log`) |
| Real-ITF tamper (init) | `$BINDIR/replay .raven/chart-view-review-r2.iAu0kNCF/tamper-init.itf.json` (`pin_run` row 0 `st.off` 500→499) | `1` | Expected fail: `step 0 action init kind STATE_MISMATCH`, `field st.off: expected 499 actual 500` (`.raven/chart-view-review-r2.iAu0kNCF/tamper-init.log`) |
| Real-ITF tamper (last) | `$BINDIR/replay .raven/chart-view-review-r2.iAu0kNCF/tamper-last.itf.json` (`pin_run` row 7 `st.off` 0→1) | `1` | Expected fail: `step 7 action latest kind STATE_MISMATCH`, `field st.off: expected 1 actual 0` (`.raven/chart-view-review-r2.iAu0kNCF/tamper-last.log`) |
| Palette Rust oracle | `mise exec -- python -B tests/chart_palette_oracle/check.py` | `0` | `Matched Rust hashes, families and HSLA for 2008 keys` (dark & light) (`.raven/chart-view-review-r2.iAu0kNCF/palette-oracle.log`) |
| Painter API compat | `mise exec -- odin check odin/chart_view -vet -no-entry-point` | `0` | Clean, 0 warnings (`.raven/chart-view-review-r2.iAu0kNCF/painter-api-check.log`) |
| Example API compat | `mise exec -- odin check odin/chart_view/example -vet` | `0` | Clean, 0 warnings (`.raven/chart-view-review-r2.iAu0kNCF/example-api-check.log`) |
| Render test API compat | `mise exec -- odin check odin/chart_view/tests/render_consumer -vet -no-entry-point` | `0` | Clean, 0 warnings (`.raven/chart-view-review-r2.iAu0kNCF/render-consumer-api-check.log`) |

---

## Disposition of Round 1 findings (`review.md`)

| ID | Round 2 Status | Independent Verification Notes |
| --- | --- | --- |
| **B3** | **OPEN (2 failing unit tests)** | Binary build, `deps.py`, 10/10 named ITF traces, 100×60 random traces, and real-ITF init/last tamper checks all pass with 0 leaks/bad frees. Blocked by 2 failing unit tests in `replay_test.odin` and `s.bad` clearing in `replay/main.odin` (Findings R2-H1, R2-M1, R2-L1). |
| **H1** | **RESOLVED** | `Result.status` added (`types.odin:189`), non-geometry commands (`Leave`, `Cancel`, `Start`, `Latest`) bypass `chart_prepare`, and failed `Move`/`Down`/`Up` release capture and pending legend press (`input.odin:22-51`). Verified by `dispatch_failure_test.odin` including the separate transient single-failure sweep (`test_transient_allocation_failure_in_dispatch_every_point` over `Up`/`Move`/`Down`/`Wheel`) while persistent exhaustion sweeps remain active in `consumer_test.odin`. |
| **H2** | **RESOLVED** | `chart_config()` now fills `empty_label` and `total_label` (`chart.odin:551-559`) and `chart_set_config` stages before freeing, making read-modify-write and self-aliasing safe. Verified by `test_config_round_trip_keeps_labels` (including Japanese strings). |
| **H3** | **RESOLVED** | `layout_changed` updates `c.offset = compute_viewport(c).offset` immediately (`chart.odin:393`). Verified by `test_shrink_then_grow_without_prepare_keeps_the_clamped_offset` across data, bounds, and config changes, and confirmed by 100×60 Quint replay. |
| **H4** | **RESOLVED** | Japanese UTF-8 byte allocation (`len("なし")`), repin expectation (`off >= 899`), `chart_current_scene` non-preparing getter (`layout.odin:48-50`), `Fail_Nth.transient` flag, and `full_script` dispatch status checks are all in place; 67/67 consumer tests pass in debug and `-o:speed`. |
| **H5** | **RESOLVED** | `round_half_even` (`gauge.odin:114-122`), `donut_text` (`gauge.odin:165`), `quota_text` (`gauge.odin:229`), and `hsla_to_rgba` (`palette.odin:373`) guard non-finite and out-of-range fields. Verified by `test_gauge_text_survives_nonfinite_public_fields` and `test_hsla_to_rgba_survives_nonfinite_components`. |
| **M1** | **RESOLVED** | `chart_legend_press` exported (`chart.odin:770-772`), tested in `dispatch_failure_test.odin`, and verified across all 110 replayed Quint traces. |
| **M2** | **RESOLVED** | `styles_test.odin` thoroughly covers themes, thresholds, hex parsing, 5 pinned Rust hash/family/HSLA vectors, vendor inference, base hues, hue wrap, `Donut`, and `Quota`; `tests/chart_palette_oracle/check.py` matches 2,008 Rust keys in both themes. |
| **M3** | **RESOLVED** | `tooltip_test.odin` verifies real `RowsOnly` (`max_travel = 25`) and `WholePanel` (`max_travel = 65`) overflow scrolling, non-overflowing panels, fixtureless bridge corridor, >320B formatter heap retry + transient OOM sweep, and `.Too_Large` rejection/recovery. |
| **M4** | **RESOLVED** | `chart.qnt` adds `mode` (0/1/2), `modeOk`, `refreshVisOk`, same-width resize identity, and `whole_run`/`none_run`/`resize_run` (10/10 runs), and documents the intentional whole-point reduction in its header. |
| **M5** | **RESOLVED** | `proofs/Chart.lean` adds `half_odd_witness`, `half_odd_range` (instantiating `range_iff`), `repinScaled`, and `half_repin_witness`; `raven lean prove` and `audit` pass cleanly (`61 declarations, 50 theorems`). |
| **L1** | **RESOLVED** | `on_down` passes `raw.x` directly to `start_capture` (`input.odin:139,152`), preserving `f64` precision. |
| **L2** | **ACCEPTED FOR R2** | `Viewport` is `@(private)` (`chart.odin:434`). `Data` remains public intentionally (note: the concurrent Metal painter does not touch `Chart.data`; only `replay_test.odin:702` mutates `s.c.data.visible[0]` for corruption testing). Acceptable to keep for API stability. |
| **L3** | **RESOLVED** | Nil / `!c.ready` guards added to all setters and `chart_config`, and `bounds.height < 0` rejected (`chart.odin:551-690`). Verified by consumer tests. |
| **L4** | **RESOLVED** | `grow`/`ensure_len` return `Status` distinguishing `.Overflow` from `.Allocation_Failed` (`chart.odin:100-128`), and `chart_text` checks `s.len > len(c.arena) - s.off` (`chart.odin:797`). |

---

## Actionable findings (Round 2)

### High (blocks Round 2 approval)

1. **R2-H1 — Two failing unit tests in `odin/chart_view/replay/replay_test.odin` (`replay_test.odin:15-22, 90, 518, 663, 680`)**
   - **Failure 1 (`test_valid_inputs_accepts_and_rejects`):** Line 90 calls `labels_of(0, 1, 2, 3, 4)` to test an over-long label list, but `labels_of` (`replay_test.odin:15-22`) indexes `l.ids[i] = id` into `[MAX_LABELS]int` (length 4) without a bounds check, panicking with `Bounds check failed: 4 is out of range 0..<4`.
     - **Fix:** Construct `Labels{n = MAX_LABELS + 1}` directly at line 90 (keeping `labels_of` strict for valid inputs).
   - **Failure 2 (`test_malformed_rows_are_rejected_with_the_right_kind`):** Line 663 injects `"extra":1` into top-level state 0 while `"vars"` still lists only the 6 canonical variables. `q.parse_trace` itself rejects undeclared top-level fields (`Unexpected_Field: extra`), so `run_trace` fails at line 518 (`trace should parse`) and returns `f.kind == .None`, failing line 680 (`expected f.kind to be Decode, got None`).
     - **Fix:** Test `require_exact_fields` `.Decode` rejection on an extra nested field (e.g., `"hov":{"has":false,"idx":0}` → `"hov":{"has":false,"idx":0,"extra":1}`) or declare `"extra"` in `"vars"` as well as state 0; optionally assert separately that `q.parse_trace` returns an error for an undeclared top-level field.

### Medium

2. **R2-M1 — `compare` clears `s.bad` before checking it, losing `apply_step` observation errors, and uses cached `s.mode` for `pre.mode` (`odin/chart_view/replay/main.odin:529, 624, 681, 768-777`)**
   - **Detail:** `apply_step` clears `s.bad` (line 623) and then calls `snapshot(s)` (line 624) and `effects_of(s, effs)` (line 681), both of which record observation faults (non-whole floats, bad series labels, >`MAX_EFFS` effects) into `s.bad`. When `q.replay_trace` subsequently invokes `compare`, line 768 executes `clear(&s.bad)`, silently discarding any fault logged during `apply_step`. Similarly, line 777 overwrites `pre.mode = s.mode` (the replay's cached value) rather than recording `observed_mode(s)` inside `snapshot(s)` when `s.pre` is captured.
   - **Fix:** Read `observed_mode(s)` directly inside `snapshot(s)` (removing the redundant `s.mode` cache), and collect `compare`'s `snapshot` faults in a local/separate slice (or keep `step_bad` distinct from `compare`'s snapshot check) so `compare` remains idempotent in unit tests without discarding `apply_step` faults.

### Low

3. **R2-L1 — `-o:speed` stack-escape warning in `odin/chart_view/replay/main.odin:638-639`**
   - **Detail:** `odin test odin/chart_view/replay -vet -vet-packages:main -o:speed` warns: `'ci.chart_set_data(c, b.series[:b.n_ser], b.buckets)' may keep a reference to 'b.names' in the stack memory of the local variable 'b' after the procedure returns`. Although `chart_set_data` copies all label bytes, `b.series[i].label` points into `b.names` on the stack.
   - **Fix:** Replace `b.names: [MAX_LABELS][2]u8` with a static label table `SERIES_LABELS :: [10]string{"S0", "S1", "S2", "S3", "S4", "S5", "S6", "S7", "S8", "S9"}` (since `labels_valid` already restricts IDs to `0..=9`). That removes both the interior stack pointer and the `-o:speed` warning.

4. **R2-L2 — Update `odin/chart_view/tests.md` after fixing `replay` tests**
   - **Detail:** `tests.md:29, 42-45` still marks Round 2 as unrun, claims random Quint replay was not run, and states that the painter, `example/`, and `tests/render_consumer/` do not exist.
   - **Fix:** Once R2-H1/R2-M1/R2-L1 are fixed and re-verified, update `tests.md` to record the passing Round 2 scope (keeping out-of-scope Metal render notes accurate to the workspace).
