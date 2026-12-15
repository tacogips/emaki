> Historical measurements before extraction into Gekko. See [the current benchmark instructions](../../ODIN-PACKAGES.md) for the staged atlas comparison.

# `odin/rich_paint` Metal Optimization Results

## Verdict: **Retained**

Bounded Metal instancing in [atlas.metal](../../vendor/gekko/atlas/atlas.metal) and [encode.odin](encode.odin) passes every acceptance gate in [optimization.md](optimization.md) at both **1×** and **2×** Retina scales, with **0 pixel mismatches across 54 offscreen Metal BGRA images under `MTL_DEBUG_LAYER=1`**, **0 leaks / 0 bad frees across 83/83 tests** (in `-debug`, `-o:speed`, and `MTL_DEBUG_LAYER=1 -debug`), **0 warm painter allocations**, and unchanged Lean 4 proofs, Quint model/replay, protocol, and package boundaries.

Key measured warm improvements (12 paired AB/BA interleaved blocks × 200 serial frames, 10,000-resample 95% percentile bootstrap CI, seed `12345`):

- **Primary dense ASCII (2,560 sprites, 1024×768)**:
  - `1×`: CPU encode **75.83 µs → 10.77 µs** (`B/A = 0.1259`, 95% CI `[0.1102, 0.1428]`, **−87.4%** / **7.9× faster**), GPU **350.88 µs → 156.17 µs** (`B/A = 0.4454`, **−55.5%**), end-to-end frame **819.48 µs → 557.15 µs** (`B/A = 0.6542`, **−34.6%**).
  - `2×`: CPU encode **76.75 µs → 10.50 µs** (`B/A = 0.1282`, 95% CI `[0.1133, 0.1384]`, **−87.2%** / **7.8× faster**), GPU **555.88 µs → 368.92 µs** (`B/A = 0.6635`, **−33.7%**), end-to-end frame **1038.79 µs → 771.19 µs** (`B/A = 0.7187`, **−28.1%**).
- **Realistic large Japanese (1,688 sprites, 34 rows, gutter, selection, composition mark, underlines, highlights, caret)**:
  - `1×`: CPU encode **67.19 µs → 14.79 µs** (`B/A = 0.2109`, 95% CI `[0.1638, 0.2668]`, **−78.9%**), GPU **380.12 µs → 172.88 µs** (`B/A = 0.4551`, **−54.5%**), frame **880.35 µs → 584.31 µs** (`B/A = 0.6997`, **−30.0%**).
  - `2×`: CPU encode **68.50 µs → 14.88 µs** (`B/A = 0.2302`, 95% CI `[0.1764, 0.2862]`, **−77.0%**), GPU **571.29 µs → 364.12 µs** (`B/A = 0.6374`, **−36.3%**), frame **1077.96 µs → 797.46 µs** (`B/A = 0.7566`, **−24.3%**).
- **Realistic large styled ASCII (2,373 sprites, 36 rows, multi-color syntax spans, bold/italic, underline/strike, gutter, selection, caret)**:
  - `1×`: CPU encode **95.40 µs → 15.62 µs** (`B/A = 0.1640`, 95% CI `[0.1281, 0.2427]`, **−83.6%**), GPU **401.38 µs → 166.75 µs** (`B/A = 0.4156`, **−58.4%**), frame **1057.38 µs → 693.96 µs** (`B/A = 0.6496`, **−35.0%**).
  - `2×`: CPU encode **96.33 µs → 14.88 µs** (`B/A = 0.1709`, 95% CI `[0.1367, 0.1921]`, **−82.9%**), GPU **591.75 µs → 357.00 µs** (`B/A = 0.6027`, **−39.7%**), frame **1276.50 µs → 882.54 µs** (`B/A = 0.7134`, **−28.7%**).
- **Mixed-scissor fallback (`mixed_fallback`, gutter + text in one sprite span)**:
  - `1×`: CPU encode **4.33 µs → 1.67 µs** (`B/A = 0.3724`, 95% CI `[0.3270, 0.5118]`, **−62.8%**), draw calls **96 → 3**.
  - `2×`: CPU encode **4.50 µs → 1.62 µs** (`B/A = 0.3498`, 95% CI `[0.2918, 0.4533]`, **−65.0%**), draw calls **96 → 3**.
- **Visible-row cost invariance (`vis_rows_32` vs `vis_rows_32k`)**:
  - Increasing backing document lines 1,000× (32 → 32,000) with a fixed 32-row published view yields identical draw/flush/allocation counts (`2560` sprites, `31` flushes, `0` warm allocs) and statistically indistinguishable encode and GPU timings (`10.79 µs` vs `10.54 µs` at `1×`; `10.50 µs` vs `11.21 µs` at `2×`; GPU `156.12 µs` vs `156.17 µs` at `1×`; `368.88 µs` vs `369.00 µs` at `2×`).

No cross-language claims versus Rust are made.

---

## Environment, Staging & Source Provenance

- **Host OS**: macOS 26.5.2 (Build `25F84`), Darwin 25.5.0 `arm64`
- **GPU**: Apple M4 (10-core GPU, Metal 4, `hasUnifiedMemory = true`)
- **Toolchain**: `odin version dev-2026-12-nightly:709b1cf` (offline via `MISE_OFFLINE=1 mise exec`), `raven-cli`, `quint`
- **Timer resolution**: Minimum non-zero `time.tick_diff` step = `41 ns` (`mach_absolute_time` 24 MHz counter)
- **GPU timestamps**: `MTLCommandBuffer.GPUEndTime - GPUStartTime` (non-zero on all completed offscreen frames)
- **Default painter limits**: `max_frames=4`, `max_panels=16`, `max_cache_entries=32768`, `max_cache_bytes=134217728`, `atlas_page_dim=1024`, `max_atlas_pages=16`
- **Fonts**: `Helvetica` (base) + macOS system CoreText fallbacks (`HiraginoSans-W3`/`W6`, Arabic/Hebrew/Emoji system fonts)
- **Matched staging harness**: [bench/rich_paint/main.odin](../../bench/rich_paint/main.odin) and [bench/rich_paint/run_ab.py](../../bench/rich_paint/run_ab.py). Variant **A** is staged into `.raven/stage-a` from the untouched read-only `.raven/co-paint-base/rich_paint`; variant **B** is staged into `.raven/stage-b` from `odin/rich_paint`. Both copy `bench/rich_paint`, symlink sibling `odin/*` packages and `vendor` identically, build with `MISE_OFFLINE=1 mise exec -- odin build bench/rich_paint -o:speed -out:.raven/paint-bench -export-dependencies:json -export-dependencies-file:.raven/deps.json`, and verify that every compiled `rich_paint` source file resolves strictly inside its own staging root.
- **Timing validation flags**: `MTL_DEBUG_LAYER=0` and `METAL_DEVICE_WRAPPER_TYPE=0` during timed runs; `MTL_DEBUG_LAYER=1` enabled separately for exact pixel verification and the debug validation test suite.
- **Source SHA-256 hashes (diff against read-only baseline `.raven/co-paint-base/rich_paint`)**:
  - `atlas.metal`:
    - A: `d7bae31f7004e0f1614015b0fa60f1be343a81b115c5b483fefd3e7ab9456fbc`
    - B: `0762a445f3bb7435ac5d9bd0b04105bf2e73753b68b0a0173c2179e6a8d00419`
  - `encode.odin`:
    - A: `3dd89c9d6251af511c397bd25e58a1bd588142875de6c07465bb5c58928df01b`
    - B: `3b75a60bafd870b2a4ba07fe1dc7f0c9fd586c857cd8cdd0f0f467e8c3f8c684`
  - `instancing_test.odin` (new test file; no existing test file modified):
    - A: absent
    - B: `5f927d4ca694fc36f2a2aca9a1abeaf635db1a607e69ebdf24bb95cac0a6ae5b`
  - Every other `.odin`, `.metal`, `.lean`, and `.qnt` file in `odin/rich_paint` is byte-for-byte identical to `.raven/co-paint-base/rich_paint`.

---

## Baseline Profiling & Bottleneck Verification

Command:
```sh
mise exec -- python bench/rich_paint/prepare.py
MISE_OFFLINE=1 mise exec -- python3 bench/rich_paint/run_ab.py baseline 2>&1 | tee .raven/run-baseline.log
```
Exit `0`, complete logs: `.raven/run-baseline.log`, `.raven/baseline-info.log`, `.raven/baseline-time.log`, `.raven/baseline-time.tsv`.

Observed host load during initial baseline run: heavy concurrent Odin/Swift test builds were active on the host (load average ~34), inflating absolute CPU microseconds while preserving clear stage ratios and GPU timestamps:

| Workload | Scale | Warm Prep med (µs) | Warm Enc med (µs) | Enc % of CPU | Warm Frame med (µs) | Warm GPU med (µs) | Sprite Draws | Flushes | Scissors | Warm Allocs | Cold Uploads / Bytes |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: | --- |
| `dense_ascii` | 1× | 335.35 | 210.65 | 38.6% | 1719.50 | 352.88 | 2560 | 31 | 0 | 0 | 1 / 840 B |
| `dense_ascii` | 2× | 353.15 | 209.56 | 37.2% | 2014.31 | 557.88 | 2560 | 31 | 0 | 0 | 1 / 2300 B |
| `dense_ascii_frac_clip` | 1× | 406.62 | 208.04 | 33.8% | 1949.37 | 352.77 | 2560 | 31 | 1 | 0 | 1 / 840 B |
| `dense_ascii_frac_clip` | 2× | 387.88 | 197.29 | 33.7% | 1591.33 | 554.33 | 2560 | 31 | 1 | 0 | 1 / 2300 B |
| `large_japanese` | 1× | 387.90 | 161.73 | 29.4% | 1556.25 | 381.75 | 1688 | 35 | 19 | 0 | 527 / 501,900 B |
| `large_japanese` | 2× | 357.19 | 159.04 | 30.8% | 1895.48 | 573.00 | 1688 | 35 | 19 | 0 | 519 / 1,424,156 B |
| `styled_ascii` | 1× | 561.42 | 197.44 | 26.0% | 1658.48 | 402.71 | 2373 | 33 | 14 | 0 | 1111 / 666,108 B |
| `styled_ascii` | 2× | 601.94 | 209.23 | 25.8% | 1975.46 | 594.23 | 2373 | 33 | 14 | 0 | 1135 / 1,706,524 B |
| `r6_fixture` | 1× | 14.15 | 12.98 | 47.8% | 473.29 | 18.88 | 45 | 1 | 0 | 0 | 42 / 31,564 B |
| `r6_fixture` | 2× | 14.27 | 13.58 | 48.8% | 492.12 | 34.25 | 45 | 1 | 0 | 0 | 43 / 84,240 B |
| `mixed_fallback` | 1× | 19.67 | 14.62 | 42.6% | 509.06 | 84.62 | 96 | 2 | 2 | 0 | 34 / 32,340 B |
| `mixed_fallback` | 2× | 21.38 | 16.58 | 43.7% | 715.44 | 259.38 | 96 | 2 | 2 | 0 | 34 / 104,740 B |
| `vis_rows_32` | 1× | 341.92 | 209.23 | 38.0% | 1785.50 | 352.56 | 2560 | 31 | 0 | 0 | 1 / 840 B |
| `vis_rows_32k` | 1× | 329.81 | 199.81 | 37.7% | 1342.94 | 351.67 | 2560 | 31 | 0 | 0 | 1 / 840 B |

**Bottleneck confirmed**: `encode_panel` spent 26–49% of total CPU time (and drove ~350–594 µs of GPU render pass time) issuing 1,688–2,560 separate Objective-C `drawPrimitives` calls per frame even when consecutive sprites shared the exact same atlas page, constant upload, and hardware scissor.

---

## Implementation & Iterative Measurement

### Iteration 1 (Uniform-batch instancing + per-sprite mixed fallback)
- Added `uint iid [[instance_id]]` to `atlas_vertex` (`records[(vid >> 2) + iid]`) and branched in `flush_atlas_batch` between 1 instanced draw (`uniform_scissor == true`) and per-sprite scalar draws (`uniform_scissor == false`).
- **Measured result** (`.raven/run-ab.log`, exit `0`, heavy host load `34.60 → 39.34`):
  - Large uniform workloads gained **−66% to −82%** on encode (`dense_ascii`: `B/A = 0.1781` at 1×, `0.1937` at 2×; `large_japanese`: `0.3190` / `0.3429`; `styled_ascii`: `0.2608` / `0.2794`).
  - **Caught regression on `mixed_fallback`**: `B/A = 1.1872` (95% CI `[1.0318, 1.4680]`) at 1× and `1.2758` (`[1.1066, 1.3245]`) at 2×; all 24/24 block minimums were slower in B by `+0.25 µs` to `+9.96 µs`.
  - **Root cause**: `mixed_fallback` puts 32 gutter labels (`gutter_mask`) and 53 text glyphs (`text_mask`) into batch 0. Under Iteration 1, batch 0 fell back to 85 individual scalar `drawPrimitives` calls on an `[[instance_id]]`-reading vertex pipeline, incurring per-draw instanced-metadata overhead on Apple Metal's encoder.

### Iteration 2 (Retained: Uniform-batch instancing + contiguous same-scissor run instancing via `baseInstance`)
- Kept `atlas_vertex` (`records[(vid >> 2) + iid]`, `corners[vid & 3]`) and all constant-upload / page-switch / capacity-split boundaries unchanged (still 85 records max, 4080 bytes max, zero allocations).
- In `flush_atlas_batch` ([encode.odin:53-77](encode.odin#L53-L77)):
  - Uniform batches issue one `drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(n))` (`vertexStart = 0`, `baseInstance = 0`).
  - Mixed batches scan contiguous same-scissor runs `[i, i+run)` within the already-uploaded `scissors[:n]` stack array, setting scissor once when `sc != bound_scissor^`, issuing `drawPrimitives(.TriangleStrip, 0, 4, NS.UInteger(run), NS.UInteger(i))` (`vertexStart = 0`, `baseInstance = i`) for `run > 1` and `drawPrimitives(.TriangleStrip, NS.UInteger(i * 4), 4)` (`vertexStart = 4*i`, `instanceCount = 1`, `iid = 0`) for `run == 1`. In MSL, `[[instance_id]]` includes `baseInstance`, and a nonzero `vertexStart` is never combined with multiple instances.
- Added [instancing_test.odin](instancing_test.odin) verifying exact pixel equivalence against an unbatched single-draw reference for counts `0, 1, 84, 85, 86, 170, 171, 200` over transparent and semi-transparent clears, negative origins, uniform/mixed/uniform transitions, alternating scissors, contiguous multi-scissor runs (`baseInstance > 0` with `instanceCount > 1`), translucent A/B/A multi-page overdraw, and OOM rollback on a second `prepare_panel` preserving the first panel's standalone image.

---

## Diagnostic Call-Site Measurements (Separate Diagnostic Build)

Command:
```sh
MISE_OFFLINE=1 mise exec -- python3 bench/rich_paint/run_ab.py diag 2>&1 | tee .raven/run-diag-v2.log
```
Exit `0`, complete logs: `.raven/run-diag-v2.log`, `.raven/diag-calls.json`.

| Workload | Scale | Logical `sprite_draws` | `batch_flushes` | A `drawPrimitives` | B `drawPrimitives` | A / B `setVertexBytes` (B) | A / B `setFragmentTexture` | A / B `setScissorRect` |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| `r6_fixture` | 1×, 2× | 45 | 1 | 45 | **1** | 2,160 / 2,160 | 1 / 1 | 0 / 0 |
| `dense_ascii` | 1×, 2× | 2560 | 31 | 2560 | **31** | 122,880 / 122,880 | 1 / 1 | 0 / 0 |
| `dense_ascii_frac_clip` | 1×, 2× | 2560 | 31 | 2560 | **31** | 122,880 / 122,880 | 1 / 1 | 1 / 1 |
| `vis_rows_32` | 1×, 2× | 2560 | 31 | 2560 | **31** | 122,880 / 122,880 | 1 / 1 | 0 / 0 |
| `vis_rows_32k` | 1×, 2× | 2560 | 31 | 2560 | **31** | 122,880 / 122,880 | 1 / 1 | 0 / 0 |
| `large_japanese` | 1×, 2× | 1688 | 35 | 1688 | **35** | 81,024 / 81,024 | 19 / 19 | 19 / 19 |
| `styled_ascii` | 1×, 2× | 2373 | 33 | 2373 | **33** | 113,904 / 113,904 | 14 / 14 | 14 / 14 |
| `mixed_fallback` | 1×, 2× | 96 | 2 | 96 | **3** | 4,608 / 4,608 | 1 / 1 | 2 / 2 |

Constant bytes, texture binds, scissor sets, logical `sprite_draws`, and `batch_flushes` are **100% identical** between A and B.

---

## Matched Interleaved A/B Timing Results (Retained v2)

Command:
```sh
uptime; MISE_OFFLINE=1 mise exec -- python3 bench/rich_paint/run_ab.py ab --reuse --blocks=12 --warmup=30 --samples=200 2>&1 | tee .raven/run-ab-v2.log; rc=${pipestatus[1]}; uptime; exit $rc
```
Exit `0`, complete logs: `.raven/run-ab-v2.log`, `.raven/ab-summary.json`, raw 24 TSV files in `.raven/ab-raw/block_{00..11}_{A,B}.tsv`.
Host load during this run: `17.36 26.30 27.45` at start → `9.17 21.63 25.56` at end (total duration `74.6 s` for all 12 blocks).

### Warm CPU Encode & End-to-End / GPU Timings (12 paired AB/BA blocks × 200 serial warm frames; µs)

| Workload | Scale | Enc A med | Enc B med | **Enc B/A (95% CI)** | Enc A p95 | Enc B p95 | Prep B/A | **Frame B/A (95% CI)** | GPU A med | GPU B med | **GPU B/A (95% CI)** | Cold B/A | Warm Allocs B |
| --- | --- | ---: | ---: | --- | ---: | ---: | ---: | --- | ---: | ---: | --- | ---: | ---: |
| `dense_ascii` | 1× | 75.83 | 10.77 | **0.1259** `[0.1102, 0.1428]` | 206.05 | 20.88 | 0.9622 | **0.6542** `[0.4982, 0.7230]` | 350.88 | 156.17 | **0.4454** `[0.4452, 0.4460]` | 0.8398 | 0 |
| `dense_ascii` | 2× | 76.75 | 10.50 | **0.1282** `[0.1133, 0.1384]` | 199.34 | 16.08 | 0.9899 | **0.7187** `[0.5487, 0.7518]` | 555.88 | 368.92 | **0.6635** `[0.6632, 0.6641]` | 0.8216 | 0 |
| `dense_ascii_frac_clip` | 1× | 83.62 | 10.25 | **0.1239** `[0.1024, 0.1287]` | 214.56 | 17.92 | 0.9789 | **0.6553** `[0.5307, 0.7273]` | 350.00 | 155.38 | **0.4439** `[0.4433, 0.4446]` | 0.4527 | 0 |
| `dense_ascii_frac_clip` | 2× | 97.54 | 11.00 | **0.1120** `[0.0877, 0.1494]` | 207.97 | 18.09 | 0.8794 | **0.6900** `[0.5475, 0.7856]` | 553.88 | 366.75 | **0.6624** `[0.6617, 0.6627]` | 0.8062 | 0 |
| `large_japanese` | 1× | 67.19 | 14.79 | **0.2109** `[0.1638, 0.2668]` | 167.43 | 21.54 | 0.9445 | **0.6997** `[0.5004, 0.7690]` | 380.12 | 172.88 | **0.4551** `[0.4542, 0.4559]` | 0.8538 | 0 |
| `large_japanese` | 2× | 68.50 | 14.88 | **0.2302** `[0.1764, 0.2862]` | 161.22 | 28.73 | 0.9868 | **0.7566** `[0.6483, 0.8367]` | 571.29 | 364.12 | **0.6374** `[0.6363, 0.6395]` | 0.9616 | 0 |
| `styled_ascii` | 1× | 95.40 | 15.62 | **0.1640** `[0.1281, 0.2427]` | 188.02 | 24.09 | 0.8714 | **0.6496** `[0.5798, 0.7773]` | 401.38 | 166.75 | **0.4156** `[0.4148, 0.4159]` | 1.0008 | 0 |
| `styled_ascii` | 2× | 96.33 | 14.88 | **0.1709** `[0.1367, 0.1921]` | 184.75 | 31.21 | 0.9255 | **0.7134** `[0.6199, 0.7778]` | 591.75 | 357.00 | **0.6027** `[0.5598, 0.6046]` | 0.9450 | 0 |
| `mixed_fallback` | 1× | 4.33 | 1.67 | **0.3724** `[0.3270, 0.5118]` | 7.04 | 4.83 | 1.0124 | 0.9571 `[0.7827, 1.0183]` | 84.54 | 77.25 | **0.9141** `[0.6024, 0.9155]` | 1.2359† | 0 |
| `mixed_fallback` | 2× | 4.50 | 1.62 | **0.3498** `[0.2918, 0.4533]` | 15.43 | 5.25 | 0.9207 | 0.9062 `[0.7666, 1.0612]` | 259.29 | 252.46 | **0.9735** `[0.7526, 0.9742]` | 0.9382 | 0 |
| `r6_fixture` | 1× | 2.38 | 1.25 | **0.4959** `[0.4378, 0.5395]` | 13.42 | 4.92 | 1.0307 | 0.9415 `[0.9069, 1.0194]` | 31.04 | 25.42 | **0.8196** `[0.8161, 0.8274]` | 0.7728 | 0 |
| `r6_fixture` | 2× | 2.38 | 1.21 | **0.4826** `[0.4320, 0.5110]` | 10.14 | 7.34 | 0.9810 | 0.9702 `[0.8898, 1.0078]` | 33.96 | 28.25 | **0.8371** `[0.8348, 0.9612]` | 0.6446 | 0 |
| `vis_rows_32` | 1× | 96.69 | 10.79 | **0.1090** `[0.0869, 0.1476]` | 207.13 | 18.09 | 0.8633 | **0.6005** `[0.4471, 0.6895]` | 350.92 | 156.12 | **0.4452** `[0.4443, 0.4454]` | 0.5846 | 0 |
| `vis_rows_32` | 2× | 96.75 | 10.50 | **0.1141** `[0.0884, 0.1242]` | 199.59 | 21.84 | 0.8428 | **0.6712** `[0.5498, 0.7349]` | 555.96 | 368.88 | **0.6635** `[0.6625, 0.6639]` | 0.8269 | 0 |
| `vis_rows_32k` | 1× | 96.00 | 10.54 | **0.1039** `[0.0911, 0.1222]` | 196.15 | 17.21 | 0.8254 | **0.6340** `[0.5207, 0.6638]` | 350.88 | 156.17 | **0.4450** `[0.4444, 0.4454]` | 0.6550 | 0 |
| `vis_rows_32k` | 2× | 90.65 | 11.21 | **0.1281** `[0.0923, 0.1583]` | 207.50 | 30.50 | 1.0058 | **0.7574** `[0.5644, 0.8712]` | 555.88 | 369.00 | **0.6639** `[0.6630, 0.6644]` | 0.8532 | 0 |

†Single-frame cold time for `mixed_fallback` 1× has wide 95% CI `[0.5011, 1.4526]` (CoreText rasterization jitter over 12 cold frames; 2× cold ratio is `0.9382` CI `[0.6671, 1.4088]`). Every warm frame in B performed **0 allocations**, **0 glyph misses**, **0 region uploads**, and used identical retained atlas storage (`1 page`, `4,194,304 B`).

---

## Exact Pixel Verification (`MTL_DEBUG_LAYER=1`)

Command:
```sh
MISE_OFFLINE=1 mise exec -- python3 bench/rich_paint/run_ab.py pixels 2>&1 | tee .raven/run-pixels-v2.log
```
Exit `0`, complete logs: `.raven/run-pixels-v2.log`, `.raven/pixels-a-mtl-debug.log`, `.raven/pixels-b-mtl-debug.log`.

- Confirmed `Metal API Validation Enabled` active for both A and B with **0 validation errors/warnings**.
- Verified **54/54** offscreen Metal BGRA images (27 fixtures × 2 scales: all 8 timing workloads + 16 batch-boundary counts `0, 1, 84, 85, 86, 170, 171, 200` over transparent and semi-transparent clears with overlapping premultiplied colors + negative origin & fractional clip + mixed scripts/Arabic/Hebrew/emoji/decorations/selection/gutter + adjacent panels with cropped patterned media callback):
  - **Cold == Warm**: exact byte-for-byte BGRA match on all 54 images.
  - **A == B**: **0 byte mismatches** across all BGRA channels, alpha, and untouched margins on all 54 images.
  - Positive non-clear ink verified on every non-empty fixture; zero ink verified on empty count-0 fixtures.
  - Logical `sprite_draws`, `quad_draws`, `batch_flushes`, `page_switches`, `scissor_sets`, and warm misses (`0`) matched identically.

---

## Complete Foreground Verification Gates

| Check | Exact Command | Exit | Complete Log | Result |
| --- | --- | ---: | --- | --- |
| Package check (`-vet`) | `MISE_OFFLINE=1 mise exec -- odin check odin/rich_paint -vet -no-entry-point` | `0` | `.raven/opt-check-rich-paint.log` | PASS |
| Downstream API check | `MISE_OFFLINE=1 mise exec -- odin check odin/rich_editor -no-entry-point` | `0` | `.raven/opt-check-rich-editor.log` | PASS |
| Replay build (scoped `-vet`) | `MISE_OFFLINE=1 mise exec -- odin build odin/rich_paint/replay -vet -vet-packages:main,rich_paint -out:.raven/rich-paint-opt-replay` | `0` | `.raven/opt-replay-build.log` | PASS |
| Lean 4 proof audit | `MISE_OFFLINE=1 mise exec -- .raven/raven lean prove odin/rich_paint/proofs/Paint.lean` | `0` | `.raven/opt-lean.log` | PASS (`330 declarations, 164 theorems`, standard axioms only) |
| Quint typecheck | `MISE_OFFLINE=1 mise exec -- .raven/raven quint check odin/rich_paint/paint.qnt` | `0` | `.raven/opt-quint-check.log` | PASS |
| Quint witness runs | `MISE_OFFLINE=1 mise exec -- quint test odin/rich_paint/paint.qnt --match "_run$" --backend typescript --seed=12345 --out-itf ".raven/rich-paint-opt-traces/{test}.itf.json"` | `0` | `.raven/opt-quint-runs.log` | PASS (4/4 witnesses) |
| Witness ITF replay | `.raven/rich-paint-opt-traces/replay .raven/rich-paint-opt-traces/*_run.itf.json` | `0` | `.raven/opt-witness-replay.log` | PASS (`Replayed 4 traces (rich_paint) leaks=0 bad_frees=0`) |
| Replay mutation checks | `python3 -B tests/rich_layout_oracle/paint_mutations.py .raven/rich-paint-opt-traces` | `0` | `.raven/opt-mutations.log` | PASS (`Rejected all nine altered paint states at the expected transition`) |
| Quint 100×60 ITF replay | `MISE_OFFLINE=1 mise exec -- sh -c 'RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345'` | `0` | `.raven/opt-quint-replay.log` | PASS (`[ok] No violation found`, `Replayed 100 traces (rich_paint) leaks=0 bad_frees=0`) |
| Quint 1000×60 simulation | `MISE_OFFLINE=1 mise exec -- quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `.raven/opt-quint-sim.log` | PASS (`[ok] No violation found`, `max=61, min=61, average=61.00`) |
| Odin tests (`-debug`, tracked) | `MISE_OFFLINE=1 mise exec -- odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-opt-debug` | `0` | `.raven/opt-test-debug.log` | PASS (`Finished 83 tests in 4.643694s`, 0 leaks, 0 bad frees, full OOM sweep + 4 new instancing/OOM tests) |
| Odin tests (`-o:speed`, tracked) | `MISE_OFFLINE=1 mise exec -- odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-opt-speed` | `0` | `.raven/opt-test-speed.log` | PASS (`Finished 83 tests in 1.227044s`, 0 leaks, 0 bad frees; `r6_fixture` hashes unchanged: `3fd7576d52feea7c` / `8b6015912e390e39`) |
| Odin tests (`MTL_DEBUG_LAYER=1`, tracked) | `MISE_OFFLINE=1 mise exec -- sh -c 'MTL_DEBUG_LAYER=1 odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-opt-mtl-debug'` | `0` | `.raven/opt-test-mtl-debug.log` | PASS (`Finished 83 tests in 2.635976s`, `Metal API Validation Enabled`, 0 validation errors, 0 leaks, 0 bad frees) |
| Package boundary checks | `deps.py` on `odin/rich_paint`, `odin/document`, `odin/rich_commands`, `odin/rich_editor` | `0` | `.raven/opt-deps-*.log` | PASS (all 4 boundary rules preserved) |

---

## Limits, Noise & Remaining Observations

- **Host load & noise**: Concurrent Odin and Swift test builds ran on the shared Apple M4 host during the initial baseline and Iteration 1 runs (1-minute load average `33.9–39.3`). Iteration 2 ran under quieter load (`17.36 → 9.17`). Even under heavy contention, paired AB/BA interleaving yielded non-overlapping 95% bootstrap CIs wholly below `0.35` on dense/large workloads; under quieter load, absolute CPU encode medians dropped cleanly (`~76 µs → ~10.5 µs` on 2,560 sprites).
- **Cold-frame variance**: First-frame cold latency is dominated by macOS CoreText glyph rasterization (1–10 ms vs 10–15 µs encode), so cold-frame ratios show wide single-sample CIs straddling 1.0 as expected.
- **Strictly alternating length-1 scissor runs**: In synthetic pathological inputs where every consecutive sprite changes scissor (`run == 1` for every sprite), `flush_atlas_batch` falls back to scalar `drawPrimitives(.TriangleStrip, 4*i, 4)` calls; on real `prepare_panel` output, all glyphs under `text_mask` or `gutter_mask` share a uniform scissor across contiguous runs, so `run == 1` only occurs for a single isolated glyph before a scissor switch.
- **Remaining CPU hot path**: After reducing `encode_panel` by 77–89%, warm CPU time on large panels is now dominated by `prepare_panel` (`~135–256 µs` on 1,688–2,560 glyphs) rather than Metal encoding (`~10.5–15.6 µs`). Optimizing `prepare_panel` was outside the bounded scope of `optimization.md` and left untouched.
