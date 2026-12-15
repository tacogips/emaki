> Historical measurements before extraction into Gekko. See [the current benchmark instructions](../../ODIN-PACKAGES.md) for the staged atlas comparison.

# Independent Optimization Verification Review: `odin/rich_paint`

## Verdict: **Approved (Retained — Zero Blocking Findings)**

Independent verification of [optimization.md](optimization.md) and [optimization-results.md](optimization-results.md) on macOS Metal (Apple M4, Odin `dev-2026-12-nightly:709b1cf` via `MISE_OFFLINE=1 mise exec`) confirms **both correctness and performance** across every gate at **1×** and **2×** Retina scales. No optimization-specific regressions were found, and no code modifications were required.

- **Correctness verdict: PASS** — Byte-for-byte BGRA pixel identity across all **54/54** offscreen Metal images (`MTL_DEBUG_LAYER=1`, 0 validation errors, cold == warm, A == B), **83/83** tracked Odin/Metal tests passing in `-debug`, `-o:speed`, and `MTL_DEBUG_LAYER=1 -debug` (0 leaks, 0 bad frees, full OOM allocation-failure sweep + instancing/OOM rollback tests), exact draw-call / vertex-byte / texture-bind / scissor-set / expanded-record-ID equivalence, unchanged `r6_fixture` pixel hashes (`3fd7576d52feea7c` / `8b6015912e390e39`) and CoreText deltas, unchanged Lean 4 proofs (`330 declarations, 164 theorems`, standard axioms only), unchanged Quint model / 4 witnesses / 9 mutation rejections / 100×60 production ITF replay (`leaks=0 bad_frees=0`) / 1000×60 simulation (`safe`), and unchanged package boundaries (`deps.py`).
- **Performance verdict: PASS** — Independent 12-block AB/BA interleaved timing (`warmup=30`, `samples=200`, `MTL_DEBUG_LAYER=0`, host load `8.46 → 6.43`) reproduces every gate from `optimization.md` with large margins:
  - Primary `dense_ascii` warm CPU encode: **−87.7%** at `1×` (`69.50 → 8.81 µs`, paired `B/A = 0.1228`, 95% CI `[0.1115, 0.1329]`, **8.1× faster**) and **−87.4%** at `2×` (`72.54 → 8.88 µs`, `B/A = 0.1261`, CI `[0.1045, 0.1349]`, **7.9× faster**) — well beyond the `>= 10%` (`B/A <= 0.90`, CI upper `< 1.0`) gate.
  - All other workloads (`dense_ascii_frac_clip`, `large_japanese`, `styled_ascii`, `mixed_fallback`, `r6_fixture`, `vis_rows_32`, `vis_rows_32k`) show large, statistically clear warm CPU encode reductions (**−50% to −89%**) and warm encode p95 reductions (**−49% to −92%**), with **0 warm painter allocations**, **0 warm glyph misses/uploads**, unchanged atlas storage, and **zero repeatable regressions > 5%** in prepare, warm frame, warm encode p95, mixed fallback, cold frame, or fixed-visible-row controls.
- **No cross-language claims**: No comparisons against Rust are made or inferred.

---

## 1. Scope, Source Integrity & Design Correspondence

Verified via `diff -rq .raven/co-paint-base/rich_paint odin/rich_paint` and `shasum -a 256`:

- The saved read-only baseline `.raven/co-paint-base/rich_paint` is untouched.
- Exactly two existing files under `odin/rich_paint/` differ from the baseline:
  - [atlas.metal](../../vendor/gekko/atlas/atlas.metal): baseline `d7bae31f7004e0f1614015b0fa60f1be343a81b115c5b483fefd3e7ab9456fbc` → candidate `0762a445f3bb7435ac5d9bd0b04105bf2e73753b68b0a0173c2179e6a8d00419`
  - [encode.odin](encode.odin): baseline `3dd89c9d6251af511c397bd25e58a1bd588142875de6c07465bb5c58928df01b` → candidate `3b75a60bafd870b2a4ba07fe1dc7f0c9fd586c857cd8cdd0f0f467e8c3f8c684`
- One new test file was added: [instancing_test.odin](instancing_test.odin) (`5f927d4ca694fc36f2a2aca9a1abeaf635db1a607e69ebdf24bb95cac0a6ae5b`). **Zero existing test files** were modified.
- All other `.odin`, `.metal`, `.lean`, and `.qnt` files (including `cache.odin`, `plan.odin`, `ledger.odin`, `painter.odin`, `atlas.odin`, `geometry.odin`, `raster.odin`, `shelf.odin`, `types.odin`, `proofs/Paint.lean`, `paint.qnt`, `replay/main.odin`) are byte-for-byte identical to `.raven/co-paint-base/rich_paint`.
- Matched staging closure verified from `.raven/deps-stage-a.json` (19 `rich_paint` source files strictly under `.raven/stage-a/odin/rich_paint/`) and `.raven/deps-stage-b.json` (20 `rich_paint` source files strictly under `.raven/stage-b/odin/rich_paint/`), with zero leakage to the live repository tree.
- [bench/rich_paint/main.odin](../../bench/rich_paint/main.odin) passes `odin check bench/rich_paint -vet` cleanly (`.raven/verify-check-bench.log`, exit `0`).

### Audit of Deviation from Initial `optimization.md` Proposal

`optimization.md` (lines 16–17, 34) originally proposed keeping `baseInstance = 0` with per-sprite scalar draws for mixed-scissor batches (`n` calls per mixed batch). As documented in `optimization-results.md`, Iteration 1 implemented that proposal and measured a repeatable `+19%` to `+28%` regression on `mixed_fallback`, which would have violated `optimization.md`'s `< 5%` regression gate on mixed fallback. Iteration 2 refined `flush_atlas_batch` ([encode.odin:61-81](encode.odin#L61-L81)) to scan maximal contiguous same-scissor runs `[i, i+run)` within the already-uploaded stack buffer and issue:

- `run > 1`: `enc->drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(run), NS.UInteger(i))` (`vertexStart = 0`, `vertexCount = 4`, `instanceCount = run`, `baseInstance = i`)
- `run == 1`: `enc->drawPrimitives(.TriangleStrip, NS.UInteger(i * 4), 4)` (`vertexStart = 4*i`, `vertexCount = 4`, `instanceCount = 1`, `baseInstance = 0`)

Audit of shader & hardware semantics ([atlas.metal:30-46](atlas.metal#L30-L46)):
1. In MSL, `[[instance_id]]` includes `baseInstance`, so `(vid >> 2) + iid` selects `records[iid]` for uniform batches (`0..n-1`), `records[i+k]` for `run > 1` (`k ∈ 0..run-1`), and `records[i]` for `run == 1`. Nonzero `vertexStart` is never combined with `instanceCount > 1`, and every index is strictly within `[0, n) ⊆ [0, 85)`.
2. `uniform` in `emit_sprites` ([encode.odin:113-117](encode.odin#L113-L117)) resets to `true` at `n == 0` for every new batch and clears on any scissor differing from `scissors[0]`.
3. `bound_tex` and `bound_scissor` state transitions, `setVertexBytes` payload size (`48 * n <= 4080` bytes), page-switch splits (including A/B/A), capacity splits (`ATLAS_BATCH_CAP = 85`), full-target scissor restoration on exit, whole-panel preflight before encoder mutation, and zero heap allocation during encoding are all strictly preserved.
4. `drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:` is supported across all macOS Metal GPU families (Apple3+ / Mac1+ since macOS 10.11).

---

## 2. Correctness Verification (Separated from Performance)

### 2.1 Static, Formal (Lean 4 / Quint), Replay & Boundary Gates

All commands ran in the foreground from the repository root with complete combined stdout/stderr logs under `.raven/`.

| Check | Exact Command | Exit | Complete Log | Result |
| --- | --- | ---: | --- | --- |
| Toolchain version | `MISE_OFFLINE=1 mise exec -- odin version` | `0` | `.raven/verify-odin-version.log` | `odin version dev-2026-12-nightly:709b1cf` |
| Package check (`-vet`) | `MISE_OFFLINE=1 mise exec -- odin check odin/rich_paint -vet -no-entry-point` | `0` | `.raven/verify-check-rich-paint.log` | PASS (clean) |
| Downstream API check | `MISE_OFFLINE=1 mise exec -- odin check odin/rich_editor -no-entry-point` | `0` | `.raven/verify-check-rich-editor.log` | PASS (clean) |
| Benchmark check (`-vet`) | `MISE_OFFLINE=1 mise exec -- odin check bench/rich_paint -vet` | `0` | `.raven/verify-check-bench.log` | PASS (clean) |
| Replay build (scoped `-vet`) | `MISE_OFFLINE=1 mise exec -- odin build odin/rich_paint/replay -vet -vet-packages:main,rich_paint -out:.raven/verify-rich-paint-replay` | `0` | `.raven/verify-replay-build.log` | PASS (clean) |
| Boundary (`rich_paint`) | `MISE_OFFLINE=1 mise exec -- python3 .agents/skills/odin-package-design/scripts/deps.py odin/rich_paint` | `0` | `.raven/verify-deps-rich-paint.log` | PASS (no window/IME deps) |
| Boundary (`document`) | `MISE_OFFLINE=1 mise exec -- python3 .agents/skills/odin-package-design/scripts/deps.py odin/document --forbid vendor/gekko` | `0` | `.raven/verify-deps-document.log` | PASS |
| Boundary (`rich_commands`) | `MISE_OFFLINE=1 mise exec -- python3 .agents/skills/odin-package-design/scripts/deps.py odin/rich_commands --forbid vendor/gekko` | `0` | `.raven/verify-deps-rich-commands.log` | PASS |
| Boundary (`rich_editor`) | `MISE_OFFLINE=1 mise exec -- python3 .agents/skills/odin-package-design/scripts/deps.py odin/rich_editor --require vendor/gekko/metal` | `0` | `.raven/verify-deps-rich-editor.log` | PASS |
| Lean 4 proof audit | `MISE_OFFLINE=1 mise exec -- .raven/raven lean prove odin/rich_paint/proofs/Paint.lean` | `0` | `.raven/verify-lean.log` | PASS (`330 declarations, 164 theorems`, only `propext`/`Classical.choice`/`Quot.sound`) |
| Quint typecheck | `MISE_OFFLINE=1 mise exec -- .raven/raven quint check odin/rich_paint/paint.qnt` | `0` | `.raven/verify-quint-check.log` | PASS |
| Quint witness traces | `MISE_OFFLINE=1 mise exec -- quint test odin/rich_paint/paint.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/verify-traces/{test}.itf.json'` | `0` | `.raven/verify-quint-runs.log` | PASS (`4/4`: `lifecycle_run`, `reset_run`, `write_run`, `poison_run`) |
| Witness ITF replay | `.raven/verify-traces/replay .raven/verify-traces/*_run.itf.json` | `0` | `.raven/verify-witness-replay.log` | PASS (`Replayed 4 traces (rich_paint) leaks=0 bad_frees=0`) |
| Replay mutation checks | `python3 -B tests/rich_layout_oracle/paint_mutations.py .raven/verify-traces` | `0` | `.raven/verify-mutations.log` | PASS (`Rejected all nine altered paint states at the expected transition`) |
| Quint 100×60 ITF replay | `MISE_OFFLINE=1 mise exec -- sh -c 'RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345'` | `0` | `.raven/verify-quint-replay.log` | PASS (`[ok] No violation found`, `Replayed 100 traces (rich_paint) leaks=0 bad_frees=0`) |
| Quint 1000×60 simulation | `MISE_OFFLINE=1 mise exec -- quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `.raven/verify-quint-sim.log` | PASS (`[ok] No violation found`, `max=61, min=61, average=61.00`) |

### 2.2 Native Odin/Metal Test Suites (Ownership, OOM Rollback, Alpha/Clip/Order, Differential)

| Mode | Exact Command | Exit | Complete Log | Result |
| --- | --- | ---: | --- | --- |
| `-debug` tracked | `MISE_OFFLINE=1 mise exec -- odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/verify-rich-paint-debug` | `0` | `.raven/verify-test-debug.log` | PASS (`Finished 83 tests in 3.415364s`, 0 leaks, 0 bad frees) |
| `-o:speed` tracked | `MISE_OFFLINE=1 mise exec -- odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/verify-rich-paint-speed` | `0` | `.raven/verify-test-speed.log` | PASS (`Finished 83 tests in 579.697ms`, 0 leaks, 0 bad frees) |
| `MTL_DEBUG_LAYER=1` tracked | `MISE_OFFLINE=1 mise exec -- sh -c 'MTL_DEBUG_LAYER=1 odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/verify-rich-paint-mtl-debug'` | `0` | `.raven/verify-test-mtl-debug.log` | PASS (`Finished 83 tests in 3.177869s`, `Metal API Validation Enabled`, 0 validation errors, 0 leaks, 0 bad frees) |

Verified invariants across all three modes:
- Unchanged `r6_fixture` telemetry and pixel hashes vs `review-r6.md`:
  - `1×`: `draws=45 flushes=1 scissor_sets=0 page_switches=0 regions=42 upload_bytes=31564 cold_allocs=154 hash=3fd7576d52feea7c`
  - `2×`: `draws=45 flushes=1 scissor_sets=0 page_switches=0 regions=43 upload_bytes=84240 cold_allocs=97 hash=8b6015912e390e39`
- Unchanged CoreText direct-draw deltas vs `review-r6.md`:
  - `1× [0,0]`: `mean=8.560 ink_pixels=1777`; `1× [3.4,2.7]`: `mean=19.472 ink_pixels=1842`
  - `2× [0,0]`: `mean=13.380 ink_pixels=5592`; `2× [3.4,2.7]`: `mean=17.091 ink_pixels=5666`
- Full `round5b_test.odin` OOM sweep at 1× and 2×, `instancing_test.odin` white-box differential tests (`0, 1, 84, 85, 86, 170, 171, 200` over transparent & semi-transparent clears, negative origins, uniform/mixed/uniform, alternating scissors, contiguous multi-run `baseInstance > 0` with `instanceCount > 1`, translucent A/B/A overdraw, and panel-2 OOM rollback preserving panel 1's standalone image), page create/upload faults, layout destruction after prepare, pinned write refusal, reverse completion order, callback poison, and stale token rejection all executed and passed.

### 2.3 Fresh Matched Offscreen BGRA Pixel Comparison (`MTL_DEBUG_LAYER=1`)

Command (re-staged and rebuilt both A and B from scratch without `--reuse`):
```sh
MISE_OFFLINE=1 mise exec -- python3 bench/rich_paint/run_ab.py pixels 2>&1 | tee .raven/verify-pixels.log
```
- **Exit `0`**, complete logs: `.raven/verify-pixels.log`, `.raven/pixels-a-mtl-debug.log`, `.raven/pixels-b-mtl-debug.log`, `.raven/build-A.log`, `.raven/build-B.log`.
- **Metal API Validation**: Confirmed `Metal API Validation Enabled` on both A and B with **0 validation errors or warnings**.
- **54/54 EXACT BGRA matches** (27 fixtures × 2 scales):
  - All 8 timing workloads (`dense_ascii`, `dense_ascii_frac_clip`, `large_japanese`, `styled_ascii`, `mixed_fallback`, `r6_fixture`, `vis_rows_32`, `vis_rows_32k`)
  - All 16 batch-boundary differential fixtures (`diff_count_{0,1,84,85,86,170,171,200}_{trans,semi}`)
  - `diff_neg_origin_frac`, `diff_mixed_scripts_emoji` (Latin/Japanese/Arabic/Hebrew/combining marks/emoji/mixed sizes/underline/strike/selection/mark/gutter), and `diff_adjacent_panels_media` (adjacent panels + cropped patterned media callback)
- Cold == warm BGRA byte-for-byte on all 54 images; A == B with **0 byte mismatches** across B, G, R, A channels and untouched margins; positive ink on all 50 non-empty images and 0 ink on all 4 count-0 images; `dense_ascii`, `vis_rows_32`, and `vis_rows_32k` all produced identical FNV64 hashes (`72d73490f9393f25` at `1×`, `5a5eebc0ad8a1b25` at `2×`).

### 2.4 Fresh Diagnostic API Call-Site Counts & Expanded Record-ID Check

Command:
```sh
MISE_OFFLINE=1 mise exec -- python3 bench/rich_paint/run_ab.py diag 2>&1 | tee .raven/verify-diag.log
```
- **Exit `0`**, complete logs: `.raven/verify-diag.log`, `.raven/diag-calls.json`, `.raven/build-stage-a-diag.log`, `.raven/build-stage-b-diag.log`.
- Exact per-frame counts reproduced identically at both `1×` and `2×`:
  - `r6_fixture`: `45 → 1` draw calls (`flushes=1`, `vbytes=2160`, `tex=1`, `scis=0`)
  - `dense_ascii` / `vis_rows_32` / `vis_rows_32k`: `2560 → 31` draw calls (`flushes=31`, `vbytes=122880`, `tex=1`, `scis=0`)
  - `dense_ascii_frac_clip`: `2560 → 31` draw calls (`flushes=31`, `vbytes=122880`, `tex=1`, `scis=1`)
  - `large_japanese`: `1688 → 35` draw calls (`flushes=35`, `vbytes=81024`, `tex=19`, `scis=19`)
  - `styled_ascii`: `2373 → 33` draw calls (`flushes=33`, `vbytes=113904`, `tex=14`, `scis=14`)
  - `mixed_fallback`: `96 → 3` draw calls (`flushes=2`, `vbytes=4608`, `tex=1`, `scis=2`)
- Constant bytes, texture binds, scissor sets, logical `sprite_draws`, and `batch_flushes` are 100% identical between A and B.
- Separate expansion model audit (`.raven/verify-ab-audit.log`, section 6) confirmed exact `(record_id, scissor)` sequence identity between A and B across empty, single, full-85 uniform, `mixed_fallback` (32+53), alternating length-1, and multi-run (`20+30+1+34`) batches.

---

## 3. Performance Verification (Independent 12-Block Matched AB/BA Run)

Command:
```sh
uptime | tee .raven/verify-ab-load-before.log
MISE_OFFLINE=1 mise exec -- python3 bench/rich_paint/run_ab.py ab --reuse --blocks=12 --warmup=30 --samples=200 2>&1 | tee .raven/verify-ab.log
cp .raven/ab-summary.json .raven/verify-ab-summary.json
uptime | tee .raven/verify-ab-load-after.log
```
- **Exit `0`**, complete logs: `.raven/verify-ab.log`, `.raven/verify-ab-summary.json`, `.raven/verify-ab-audit.log`, `.raven/verify-ab-load-before.log`, `.raven/verify-ab-load-after.log`, raw 24 TSV files in `.raven/ab-raw/block_{00..11}_{A,B}.tsv`.
- **Host load during run**: `8.46 12.39 18.82` at start → `6.43 10.94 17.76` at end (total elapsed `70.2 s`, quieter than the `17.36 → 9.17` run in `optimization-results.md`).
- **All-block allocation & counter invariant**: Audited all **12 blocks × 16 (workload, scale) = 192 paired runs** in `.raven/ab-raw/*.tsv` (`.raven/verify-ab-audit.log`, section 2): **0 warm painter allocations**, **0 warm allocation bytes**, **0 warm glyph misses**, **0 warm uploads**, **0 page creates/resets**, and 100% identical `sprite_draws`, `quad_draws`, `batch_flushes`, `page_switches`, `scissor_sets`, `glyph_hits`, `atlas_pages`, `atlas_bytes`, and `atlas_regions` in every single block.

### Independent Paired Interleaved Results (12 AB/BA blocks × 200 warm frames; 10,000-resample 95% CI, seed `12345`; µs)

| Workload | Scale | Enc A med | Enc B med | **Enc B/A [95% CI]** | **Enc p95 B/A [95% CI]** | Prep B/A [95% CI] | Frame B/A [95% CI] | GPU B/A [95% CI] | Cold Frame B/A [95% CI] |
| --- | --- | ---: | ---: | --- | --- | --- | --- | --- | --- |
| `dense_ascii` | 1× | 69.50 | 8.81 | **0.1228** `[0.1115, 0.1329]` | **0.1208** `[0.0729, 0.1404]` | 1.0009 `[0.8523, 1.0413]` | 0.6380 `[0.5737, 1.0276]` | 0.4453 `[0.4449, 1.0271]` | 1.1962 `[0.7074, 1.5105]` |
| `dense_ascii` | 2× | 72.54 | 8.88 | **0.1261** `[0.1045, 0.1349]` | **0.1390** `[0.0671, 0.1595]` | 0.9888 `[0.8034, 1.0361]` | 0.7392 `[0.5440, 0.9041]` | 0.6639 `[0.4307, 0.6645]` | 0.8883 `[0.6453, 1.8079]` |
| `dense_ascii_frac_clip` | 1× | 76.67 | 8.83 | **0.1256** `[0.1064, 0.1339]` | **0.1204** `[0.0752, 0.1802]` | 0.9896 `[0.8376, 1.0482]` | 0.6716 `[0.6276, 0.6907]` | 0.4438 `[0.4435, 0.4440]` | 1.0223 `[0.6757, 1.3600]` |
| `dense_ascii_frac_clip` | 2× | 88.79 | 9.17 | **0.1101** `[0.0934, 0.1272]` | **0.1216** `[0.0875, 0.1621]` | 0.7952 `[0.7187, 1.0031]` | 0.7115 `[0.6590, 0.7466]` | 0.6625 `[0.6622, 0.6628]` | 0.8045 `[0.6812, 1.2114]` |
| `large_japanese` | 1× | 73.71 | 12.21 | **0.2081** `[0.1365, 0.2278]` | **0.1463** `[0.1192, 0.2711]` | 0.9062 `[0.6081, 1.0015]` | 0.6604 `[0.5198, 0.6827]` | 0.4549 `[0.4540, 0.4551]` | 0.8388 `[0.6669, 1.1577]` |
| `large_japanese` | 2× | 61.96 | 12.38 | **0.2193** `[0.1689, 0.2309]` | **0.1858** `[0.1419, 0.2388]` | 0.9686 `[0.7386, 1.0053]` | 0.7212 `[0.6773, 0.7547]` | 0.6374 `[0.6361, 0.6378]` | 0.8642 `[0.6328, 1.3610]` |
| `styled_ascii` | 1× | 82.54 | 12.79 | **0.1794** `[0.1342, 0.1960]` | **0.1565** `[0.0971, 0.1890]` | 0.9847 `[0.7318, 1.0806]` | 0.6728 `[0.5881, 0.7749]` | 0.4153 `[0.4150, 0.4159]` | 0.8553 `[0.6965, 1.1056]` |
| `styled_ascii` | 2× | 86.31 | 13.42 | **0.1782** `[0.1245, 0.2063]` | **0.1878** `[0.1044, 0.2560]` | 0.9678 `[0.6849, 1.0788]` | 0.7641 `[0.6371, 0.9500]` | 0.6036 `[0.6031, 1.1054]` | 0.8908 `[0.6433, 1.0322]` |
| `mixed_fallback` | 1× | 4.38 | 1.46 | **0.3460** `[0.2665, 0.3970]` | **0.3980** `[0.2463, 0.4910]` | 0.9132 `[0.6656, 1.0512]` | 0.9904 `[0.8736, 1.2413]` | 0.9144 `[0.9114, 1.9751]` | 0.9344 `[0.5500, 1.3657]` |
| `mixed_fallback` | 2× | 4.50 | 1.58 | **0.3993** `[0.2814, 0.4435]` | **0.4857** `[0.0915, 1.0149]` | 0.9884 `[0.6945, 1.1832]` | 0.9603 `[0.8672, 1.3152]` | 0.9734 `[0.9699, 1.8167]` | 0.8202 `[0.4227, 1.5452]` |
| `r6_fixture` | 1× | 2.29 | 1.12 | **0.5027** `[0.4395, 0.5410]` | **0.4881** `[0.4346, 0.6172]` | 1.0209 `[0.8769, 1.0594]` | 0.9548 `[0.9234, 1.0151]` | 0.8199 `[0.8164, 1.2854]` | 1.2977 `[0.8008, 2.8606]` |
| `r6_fixture` | 2× | 2.29 | 1.08 | **0.4629** `[0.4208, 0.4964]` | **0.5074** `[0.2839, 0.8170]` | 0.9576 `[0.8636, 1.1408]` | 0.9526 `[0.8789, 1.1233]` | 0.8384 `[0.6566, 1.9676]` | 1.1269 `[0.9097, 1.5855]` |
| `vis_rows_32` | 1× | 87.54 | 9.08 | **0.1251** `[0.0885, 0.1367]` | **0.1420** `[0.0911, 0.1807]` | 0.9883 `[0.7011, 1.0678]` | 0.6523 `[0.5736, 0.6957]` | 0.4452 `[0.4450, 0.4454]` | 0.7755 `[0.4584, 0.9065]` |
| `vis_rows_32` | 2× | 106.65 | 9.50 | **0.1093** `[0.0794, 0.1406]` | **0.0929** `[0.0599, 0.2495]` | 0.8056 `[0.6210, 1.0916]` | 0.6558 `[0.5792, 0.7565]` | 0.6636 `[0.6633, 0.6639]` | 0.9321 `[0.5799, 1.1064]` |
| `vis_rows_32k` | 1× | 106.60 | 9.29 | **0.1154** `[0.0815, 0.1388]` | **0.0806** `[0.0606, 0.2337]` | 0.8916 `[0.6349, 1.0851]` | 0.6045 `[0.5641, 0.8709]` | 0.4450 `[0.4449, 0.4462]` | 0.8474 `[0.6476, 2.0616]` |
| `vis_rows_32k` | 2× | 107.33 | 10.02 | **0.1111** `[0.0766, 0.1646]` | **0.1933** `[0.0676, 0.2458]` | 0.9103 `[0.6147, 1.2433]` | 0.6798 `[0.5846, 0.9270]` | 0.6638 `[0.6634, 0.6642]` | 0.9862 `[0.7551, 1.4057]` |

### Visible-Row Cost Invariance (`vis_rows_32` vs `vis_rows_32k`)

- `1×`: candidate B encode `9.08 µs` vs `9.29 µs`, prepare `121.40 µs` vs `123.17 µs`, GPU `156.17 µs` vs `156.21 µs`, `2560` sprites, `31` flushes, `0` warm allocs.
- `2×`: candidate B encode `9.50 µs` vs `10.02 µs`, prepare `122.79 µs` vs `128.92 µs`, GPU `368.92 µs` vs `368.96 µs`, `2560` sprites, `31` flushes, `0` warm allocs.

---

## 4. Actual Limits, Noise & Non-Blocking Observations

No blocking limitations remain. The following measured limits, noise characteristics, and minor hygiene items are recorded for transparency:

1. **GPU DVFS P-state switching in paired GPU CIs**: Inspecting per-block medians in `.raven/ab-raw/` explains why `dense_ascii 1×` (`GPU B/A = 0.4453`, CI `[0.4449, 1.0271]`), `mixed_fallback 1×/2×`, and `r6_fixture 1×/2×` show wide GPU bootstrap upper bounds despite stable medians. On Apple M4, the GPU switches cleanly between a low idle P-state (`dense_ascii 1×`: A `~350.8 µs`, B `~156.2 µs`, ratio `0.445`) and a boosted P-state (`dense_ascii 1×`: A `~81.4 µs`, B `~36.8 µs`, ratio `0.452`). Across 12 blocks, 3 blocks caught A at the boosted clock and B at the idle clock (and 2 blocks caught the reverse), inflating the GPU CI upper bound while leaving the true P-state-matched speedup at **~55%** in both states. Outliers were retained rather than trimmed.
2. **Single-frame cold latency variance**: Cold frames are dominated by first-frame CoreText font/glyph rasterization and Metal page creation (`1–27 ms` total vs `~41–69 µs` cold encode on `dense_ascii 1×`). Consequently, cold-frame ratios straddle `1.0` across independent runs (e.g., `mixed_fallback 1×` cold B/A moved from `1.2359` in `optimization-results.md` to `0.9344` here, while `r6_fixture 1×` moved from `0.7728` to `1.2977` CI `[0.8008, 2.8606]`). On `dense_ascii 1×`, `cold_encode` itself was faster in B on **12/12 blocks** (`41.7–152.5 µs` vs `108.7–1943.7 µs`).
3. **Pathological strictly alternating length-1 scissor batches (`run == 1`)**: `flush_atlas_batch` falls back to scalar `drawPrimitives(.TriangleStrip, 4*i, 4)` calls for length-1 scissor runs. Because `plan.odin` emits sprites under only two masks (`gutter_mask` then `text_mask`), real `prepare_panel` output contains at most one scissor transition per sprite span (all contiguous runs have length equal to the gutter label count or text glyph count). Only synthetic inputs alternating scissors every single sprite hit `run == 1` repeatedly.
4. **Minor non-blocking comment nit (`encode.odin:88-90`)**: The comment above `emit_sprites` still reads `"mixed-scissor batches fall back to ordered per-sprite strips without splitting constant uploads"` from Iteration 1, whereas the code now instances contiguous same-scissor runs via `baseInstance` (`run > 1`) and uses per-sprite strips only for `run == 1`. Left unmodified so candidate SHA-256 hashes remain identical to `optimization-results.md`; safe to refresh during coordinator integration.
5. **Tracking allocator overhead in benchmark harness**: `bench/rich_paint/main.odin` wraps the painter's allocator with `mem.Tracking_Allocator` during both cold and warm runs to enforce the 0-allocation invariant. This is symmetric across A and B and adds zero warm-frame overhead because warm frames perform 0 allocations.
