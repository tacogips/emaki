# Diagram view sprite batching results

- **Decision**: **Do not adopt — keep the scalar production path in `odin/diagram_view/view.odin`.**
- **Reason**: Under the predeclared gates in `interleave-design.md`, **0 of 4 independent AB/BA runs** cleared all performance gates across both `1x` and `2x` scales. Although correctness, zero-allocation, memory, and upload-reduction checks all passed with byte-exact BGRA parity (`0` differing bytes), host CPU oversubscription during measurement (`load averages: 23.99–34.26` on a 10-core Apple M4) caused large preemption spikes and noisy p95s (including `-6.56%` to `+4.99%` median and `+131.28%` p95 swings on the no-op `geometry-only` control), and GPU time remained flat (`±0.2%` median) because `diagram_view` already encodes into a single Metal render pass (`1 → 1`). Per the predeclared rule (*"If evidence is incomplete, noisy enough to reverse the decision, or any gate fails, keep the scalar production path. Upload counts alone cannot justify adoption."*), `odin/diagram_view/view.odin` was reverted to its exact baseline scalar loop and `interleave.odin` was removed.
- **Environment**: Apple M4, macOS `26.5.2` (`25F84`), Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0` (via `mise` / `.raven/raven`), Gekko pinned at `4d090b4`.
- **Scope**: `odin/diagram_view/` only (`Interleave.lean`, `interleave_test.odin`, `interleave_gpu_test.odin`, `bench_interleave/main.odin`, `interleave-results.md`). Zero production files modified (`git diff -- odin/diagram_view` is empty); no changes to `vendor`, `mise.toml`, or existing docs.

## Candidate evaluated and engineering finding

The candidate followed `interleave-design.md` verbatim:

1. Keep the pipeline bind once per `.Sprites` span and full-scissor restore after every `.Sprites` span.
2. Emit singleton spans (`sp.count == 1`) directly from `&op.consts` at vertex 0 with zero stack packing.
3. Emit multi-sprite spans (`sp.count >= 2`) via a 127-sprite chunking helper (`[127]text.Sprite_Constants`, `4,064 < 4,096` bytes, compile-time asserted stride `32`, alignment `16`, offsets `0/16/24`), one `setVertexBytes` per chunk, and per-draw `setFragmentTexture`, `setScissorRect`, and `drawPrimitives(.TriangleStrip, 4*j, 4)`.
4. **Stack-frame finding (`#force_no_inline`)**: Initial `-o:speed` disassembly (`otool -tv`) showed LLVM inlining the multi-sprite helper into `view_encode`, inflating `view_encode`'s stack frame from `288` bytes (`sub sp, sp, #0x120`) to `4,448` bytes (`sub sp, sp, #0x1, lsl #12; sub sp, sp, #0x100`) on every call — including singleton and geometry-only frames. Adding `#force_no_inline` on the multi-sprite helper restored `view_encode`'s stack frame to `304` bytes (`0x130`), isolating the `4,064`-byte stack scratch strictly to multi-sprite spans (`0 B` for singletons and geometry-only). All 4 recorded benchmark runs used this `#force_no_inline` build.

## Proof and test artifacts

1. **`odin/diagram_view/Interleave.lean`**: Models the 127-sprite take/drop recursion (`chunk127`, `chunk127Idx`) and proves termination, empty input, singleton direct equivalence, positive bounded chunks (`1 <= k <= 127`, `32*k <= 4064 < 4096`), exact flattening with original indices and payloads, exact ceiling upload count `ceil(n / 127)` and concrete boundaries (`0, 1, 126, 127, 128, 254, 255`), constant byte conservation (`32 * n`), vertex-ID/corner decoding (`(4*j+c)/4 = j`, `(4*j+c)%4 = c`, `<= 507`), preflight offset bounds, lifting over tagged `Quads`/`Paths`/`Sprites` spans, frame-level upload monotonicity, and full-scissor restoration across spans (including narrow sprite → invisible path → quad). Verified via `.raven/raven lean prove odin/diagram_view/Interleave.lean`: `282 declarations, 148 theorems`, core axioms only, `EXIT=0`. Existing `Paint.lean` is unchanged and passes (`243 declarations, 95 theorems`, `EXIT=0`).
2. **`odin/diagram_view/interleave_test.odin`**: Verifies chunking lengths `0, 1, 2, 126, 127, 128, 254, 255`, nonzero starts (`0, 1, 13`), repeated/changing textures and scissors across 127/254 boundaries, alternating spans (`Quads`, `Paths`, `Sprites`) against an independent scalar oracle, preflight rejection on late corrupted records/scissors/dimensions/span ranges (`130`-sprite span), stale target, nil encoder, path budget failure, empty frame, zero encode heap allocations (`View.allocator`, `context.allocator`, `context.temp_allocator`), and multiple outstanding submissions with replacement, cache eviction, reverse completion, and leak-free teardown.
3. **`odin/diagram_view/interleave_gpu_test.odin`**: Real offscreen Metal BGRA readback with `MTL_DEBUG_LAYER=1` comparing scalar production `view_encode` (A) against the 127-sprite batched candidate (B) on `1x`, `2x`, and unequal fractional `1.37x` (`493×466` over `360×340` logical) with overlapping translucent paths, >255-line Unicode labels, 1-pixel prepared scissor overrides, negative origins, positive/negative half-pixel ties, a sentinel quad after a narrow sprite + invisible path, and exact boundary lengths `1, 2, 126, 127, 128, 254, 255` at `1x` and `2x`. Zero differing BGRA bytes across all cases and scales.
4. **`odin/diagram_view/bench_interleave/main.odin`**: Standalone `-vet -o:speed` AB/BA benchmark driver (`800×600` logical, `1x` = `800×600` px, `2x` = `1600×1200` px) comparing scalar (A) and 127-sprite batched (B) on identical prepared `View` generations. Updated after reverting `view.odin` so route A calls scalar production `dv.view_encode` directly and route B runs the benchmark-local batched candidate, keeping future re-evaluation on an idle host reproducible.

## Scene histograms, issue-site counts, and memory

All 4 deterministic scenes passed intended distribution checks, exact BGRA parity (`[BGRA=OK]`, `0` differing bytes), single-pass encoding (`passes=1/1`), identical draw counts and constant byte totals, `0` encode heap allocations (`0/0/0` across `View.allocator`, `context.allocator`, and `context.temp_allocator`), and unchanged `device->currentAllocatedSize()` before, after, and after draining (`in_flight=0`).

| Scale | Case | Spans (`q/p/s`) | Draws (`q/p/s`) | Sprite Span Histogram (`1` / `2..127` / `>127`, min–max) | Prep Tex Uploads | Sprite Uploads (`A → B`) | Sprite Bytes (`A / B`) | `frame_bytes` | `cache_bytes` | `dev_alloc` (before/after/drained) |
|---|---|---|---:|---|---:|---:|---:|---:|---:|---:|
| 1× | `dense-labels` | `1/1/1` | `1200/4/260` | `0 / 0 / 1` (260–260) | 260 | `260 → 3` (−98.8%) | `8,320 / 8,320` | 126,960 | 152,360 | 5,701,632 (unchanged) |
| 1× | `singleton-spans` | `1/260/260` | `1200/520/260` | `260 / 0 / 0` (1–1) | 64 | `260 → 260` (0%) | `8,320 / 8,320` | 438,320 | 60,944 | 6,225,920 (unchanged) |
| 1× | `mixed-spans` | `1/7/7` | `1200/14/260` | `2 / 4 / 1` (1–160) | 260 | `260 → 8` (−96.9%) | `8,320 / 8,320` | 133,592 | 228,960 | 6,094,848 (unchanged) |
| 1× | `geometry-only` | `1/1/0` | `1200/160/0` | `0 / 0 / 0` (0–0) | 0 | `0 → 0` | `0 / 0` | 204,272 | 0 | 5,963,776 (unchanged) |
| 2× | `dense-labels` | `1/1/1` | `1200/4/260` | `0 / 0 / 1` (260–260) | 260 | `260 → 3` (−98.8%) | `8,320 / 8,320` | 130,464 | 255,808 | 17,465,344 (unchanged) |
| 2× | `singleton-spans` | `1/260/260` | `1200/520/260` | `260 / 0 / 0` (1–1) | 64 | `260 → 260` (0%) | `8,320 / 8,320` | 625,200 | 160,084 | 18,251,776 (unchanged) |
| 2× | `mixed-spans` | `1/7/7` | `1200/14/260` | `2 / 4 / 1` (1–160) | 260 | `260 → 8` (−96.9%) | `8,320 / 8,320` | 141,216 | 549,264 | 18,415,616 (unchanged) |
| 2× | `geometry-only` | `1/1/0` | `1200/160/0` | `0 / 0 / 0` (0–0) | 0 | `0 → 0` | `0 / 0` | 270,704 | 0 | 17,596,416 (unchanged) |

- Stack scratch payload: `0 B` for singleton and geometry-only calls; `4,064 B` (`127 × 32 B`) in `#force_no_inline emit_sprite_span_batched` for multi-sprite spans only.
- Retired frames after each case: `0`. No new persistent Metal resources or retained buffers were created.

## Benchmark results (`-vet -o:speed`, `MTL_DEBUG_LAYER=0`, 30 warmups + 120 AB/BA pairs)

Four independent runs were executed against the production candidate (`3,840` measured pairs total, `0` command failures, `0` invalid GPU timestamps, `100%` `[BGRA=OK]`). Raw pair CSVs are stored in `.raven/raw-run1/` through `.raven/raw-run4/`, and complete stdout/stderr logs in `.raven/diagram-interleave-timing-run{1,2,3,4}.log`.

### Run 1 detail (`.raven/diagram-interleave-timing-run1.log`)

| Scale | Case | CPU A med/p95 (ms) | CPU B med/p95 (ms) | CPU Paired Δ med (AB / BA) | CPU p95 Δ | GPU A med/p95 (ms) | GPU B med/p95 (ms) | GPU Paired Δ med | GPU p95 Δ | Gate Result |
|---|---|---:|---:|---:|---:|---:|---:|---:|---:|---|
| 1× | `dense-labels` | `0.1126 / 0.3243` | `0.0996 / 0.2549` | `−9.70%` (`−6.65%` / `−11.85%`) | `−21.42%` | `1.1380 / 1.1588` | `1.1389 / 1.1611` | `+0.11%` | `+0.20%` | PASS |
| 1× | `singleton-spans` | `0.3432 / 0.5275` | `0.3410 / 0.3806` | `−0.35%` (`−0.69%` / `+0.15%`) | `−27.86%` | `1.4244 / 1.4434` | `1.4212 / 1.4329` | `−0.23%` | `−0.73%` | PASS |
| 1× | `mixed-spans` | `0.1157 / 0.2791` | `0.1053 / 0.2683` | `−9.78%` (`−10.52%` / `−8.58%`) | `−3.88%` | `1.1313 / 1.1435` | `1.1323 / 1.1429` | `+0.04%` | `−0.05%` | PASS |
| 1× | `geometry-only` | `0.1312 / 0.3706` | `0.1271 / 0.3213` | `−2.88%` (`−1.76%` / `−3.28%`) | `−13.30%` | `1.0797 / 1.6295` | `1.0806 / 1.1370` | `+0.36%` | `−30.22%` | PASS |
| 2× | `dense-labels` | `0.3799 / 0.8922` | `0.3515 / 0.5136` | `−9.12%` (`−6.56%` / `−9.73%`) | `−42.43%` | `4.2028 / 4.2191` | `4.2029 / 4.2203` | `+0.04%` | `+0.03%` | PASS |
| 2× | `singleton-spans` | `0.8884 / 1.7962` | `0.9003 / 1.5487` | `−1.85%` (`−3.65%` / `−0.43%`) | `−13.78%` | `4.1435 / 5.0739` | `4.1399 / 5.2385` | `+0.03%` | `+3.24%` | PASS |
| 2× | `mixed-spans` | `0.2699 / 0.5084` | `0.2603 / 0.4491` | `−8.26%` (`−7.92%` / `−9.15%`) | `−11.65%` | `4.0837 / 4.1085` | `4.0866 / 4.1067` | `−0.04%` | `−0.04%` | PASS |
| 2× | `geometry-only` | `0.3041 / 2.2394` | `0.2533 / 5.1793` | `−1.61%` (`−2.07%` / `−0.67%`) | **`+131.28%`** | `3.4776 / 4.2763` | `3.4767 / 4.3068` | `+0.03%` | `+0.72%` | **FAIL (CPU p95)** |

### Summary across all 4 independent runs (paired median `%` and route p95 `%`)

| Scale | Case | Run 1 CPU med / p95 | Run 2 CPU med / p95 | Run 3 CPU med / p95 | Run 4 CPU med / p95 | Run 1–4 GPU med range | Run 1–4 GPU p95 range |
|---|---|---:|---:|---:|---:|---:|---:|
| 1× | `dense-labels` | `−9.70%` / `−21.42%` | `−13.93%` / `−26.35%` | **`−4.27%`** / **`+56.48%`** | `−9.81%` / **`+11.60%`** | `−0.52%` to `+0.11%` | `−1.10%` to **`+28.05%`** |
| 1× | `singleton-spans` | `−0.35%` / `−27.86%` | **`+3.89%`** / `+1.41%` | **`+8.31%`** / `−31.37%` | `−4.11%` / **`+33.62%`** | `−0.23%` to `+0.07%` | `−0.73%` to **`+51.33%`** |
| 1× | `mixed-spans` | `−9.78%` / `−3.88%` | `−3.42%` / **`+69.43%`** | `−4.90%` / `−34.07%` | `−3.24%` / `−19.13%` | `−0.08%` to `+2.18%` | `−20.82%` to `+7.91%` |
| 1× | `geometry-only` | `−2.88%` / `−13.30%` | `+1.52%` / **`+22.50%`** | `−6.56%` / `+5.33%` | `−2.22%` / **`+57.25%`** | `−1.56%` to `+0.36%` | `−30.22%` to **`+13.27%`** |
| 2× | `dense-labels` | `−9.12%` / `−42.43%` | `−7.06%`* / **`+76.11%`** | **`−1.95%`** / **`+21.10%`** | `−6.01%` / **`+40.26%`** | `−0.03%` to `+0.17%` | `−4.06%` to `+9.33%` |
| 2× | `singleton-spans` | `−1.85%` / `−13.78%` | `−1.10%` / `−33.21%` | `−2.20%` / **`+21.53%`** | `−3.76%` / **`+28.91%`** | `−0.45%` to `+0.34%` | `−20.36%` to `+3.24%` |
| 2× | `mixed-spans` | `−8.26%` / `−11.65%` | **`+4.27%`** / **`+31.23%`** | `−1.49%` / **`+48.87%`** | `−0.32%` / `−24.20%` | `−0.34%` to `+0.08%` | `−0.20%` to `+1.21%` |
| 2× | `geometry-only` | `−1.61%` / **`+131.28%`** | **`+4.99%`** / **`+46.61%`** | `−5.48%` / `−14.10%` | `−1.67%` / `−48.15%` | `+0.03%` to `+0.40%` | `−11.37%` to `+8.60%` |

*\*Run 2 `dense-labels 2×` also failed the order-strata gate (`AB=+11.20%`, `BA=−14.96%`). Bold values violate predeclared gates (`dense-labels` CPU med `<= −5%`, control CPU med `<= +3%`, any CPU/GPU p95 `<= +10%`).*

## Improvements, regressions, and limitations

- **Observed improvements**:
  - Actual sprite `setVertexBytes` uploads dropped from `260 → 3` (`−98.8%`) on `dense-labels` and `260 → 8` (`−96.9%`) on `mixed-spans`, with identical constant bytes (`8,320 B`), identical draw counts, and byte-exact BGRA output.
  - On the least-contended run (Run 1), median CPU encode time improved on `dense-labels` (`−9.70%` at `1×`, `−9.12%` at `2×`, negative in both AB and BA strata) and `mixed-spans` (`−9.78%` at `1×`, `−8.26%` at `2×`), while `singleton-spans` remained neutral (`−0.35%` at `1×`, `−1.85%` at `2×`).
- **Observed regressions / gate failures**:
  - **0 of 4 runs** passed all predeclared gates across both scales: Run 1 failed `geometry-only 2×` CPU p95 (`+131.28%`); Run 2 failed 6 CPU gates across `dense-labels 2×`, `singleton-spans 1×`, `mixed-spans 1×/2×`, and `geometry-only 1×/2×`; Run 3 failed 5 CPU gates including `dense-labels 1×` (`−4.27%`) and `2×` (`−1.95%`); Run 4 failed 4 CPU p95 gates and 3 GPU p95 gates.
  - GPU median time showed no meaningful benefit (`−1.56%` to `+2.18%`, typically within `±0.2%`).
- **Limitations**:
  1. **Severe host contention during benchmarking**: Concurrent host workloads (`odin`, `lean`, `quint_evaluator`, `rustc`, `fseventsd`) drove `uptime` load averages to `23.99–34.26` on the 10-core Apple M4 across all 4 runs. Raw CSVs (e.g., `.raven/raw-run1/geometry-only-2x.csv` pairs 85–119) show `12–27 ms` OS preemption spikes on a `~0.14 ms` encode loop, making p95 and even the no-op `geometry-only` control noisy enough to fail gates and reverse decisions.
  2. **Small absolute saving in single-pass encoding**: Unlike split-pass-to-shared-pass migration in `vendor/gekko/text` (which eliminated 32–64 render passes), `diagram_view` already uses 1 pass. Isolating `setVertexBytes` batching while keeping per-draw `setFragmentTexture` and `setScissorRect` removes only `~6–28 µs` CPU on a 260-sprite dense span and `0 ms` GPU. Re-testing on an idle host (and/or evaluating texture/scissor deduplication as a separate design) would be required before reconsidering adoption.

## Foreground verification evidence

| Step | Command | Mode / Flags | Exit | Result | Complete Log |
|---|---|---|---:|---|---|
| Baseline `diagram_view` tests | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/diagram_view -vet -out:.raven/diagram-view-baseline-tests` | `-vet`, `MTL_DEBUG_LAYER=1` | 0 | 56/56 tests passed | `.raven/diagram-interleave-baseline-test.log` |
| Baseline `Paint.lean` proof | `mise exec -- .raven/raven lean prove odin/diagram_view/Paint.lean` | Lean 4.36.0 via Raven | 0 | 243 decls, 95 theorems, core axioms only | `.raven/diagram-interleave-paint-proof.log` |
| Candidate `Interleave.lean` proof | `mise exec -- .raven/raven lean prove odin/diagram_view/Interleave.lean` | Lean 4.36.0 via Raven | 0 | 282 decls, 148 theorems, core axioms only | `.raven/diagram-interleave-proof.log` |
| Candidate `diagram_view` tests | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/diagram_view -vet -out:.raven/diagram-view-interleave-tests` | `-vet`, `MTL_DEBUG_LAYER=1` | 0 | 62/62 tests passed, 0 BGRA diffs, 0 leaks | `.raven/diagram-interleave-tests.log` |
| Candidate benchmark build | `mise exec -- odin build odin/diagram_view/bench_interleave -vet -o:speed -out:.raven/diagram-interleave-bench` | `-vet -o:speed` | 0 | Clean release build; `view_encode` stack `0x130` B | `.raven/diagram-interleave-bench-build.log` |
| Candidate benchmark validation | `env MTL_DEBUG_LAYER=1 .raven/diagram-interleave-bench --warmup 2 --pairs 6` | `MTL_DEBUG_LAYER=1` | 0 | 8/8 `[BGRA=OK]`, 0 allocs, 0 validation errors | `.raven/diagram-interleave-bench-validate.log` |
| Timed AB/BA Run 1 | `env MTL_DEBUG_LAYER=0 .raven/diagram-interleave-bench --warmup 30 --pairs 120 --raw-dir .raven/raw-run1` | `MTL_DEBUG_LAYER=0` | 0 | 8/8 `[BGRA=OK]`, 960 pairs, 7/8 pass, 1 p95 fail | `.raven/diagram-interleave-timing-run1.log` |
| Timed AB/BA Run 2 | `env MTL_DEBUG_LAYER=0 .raven/diagram-interleave-bench --warmup 30 --pairs 120 --raw-dir .raven/raw-run2` | `MTL_DEBUG_LAYER=0` | 0 | 8/8 `[BGRA=OK]`, 960 pairs, multiple CPU gate fails | `.raven/diagram-interleave-timing-run2.log` |
| Timed AB/BA Run 3 | `env MTL_DEBUG_LAYER=0 .raven/diagram-interleave-bench --warmup 30 --pairs 120 --raw-dir .raven/raw-run3` | `MTL_DEBUG_LAYER=0` | 0 | 8/8 `[BGRA=OK]`, 960 pairs, multiple CPU gate fails | `.raven/diagram-interleave-timing-run3.log` |
| Timed AB/BA Run 4 | `env MTL_DEBUG_LAYER=0 .raven/diagram-interleave-bench --warmup 30 --pairs 120 --raw-dir .raven/raw-run4` | `MTL_DEBUG_LAYER=0` | 0 | 8/8 `[BGRA=OK]`, 960 pairs, multiple p95 fails | `.raven/diagram-interleave-timing-run4.log` |
| Final tests (scalar retained) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/diagram_view -vet -out:.raven/diagram-view-final-tests` | `-vet`, `MTL_DEBUG_LAYER=1` | 0 | 62/62 tests passed, 0 BGRA diffs, 0 leaks | `.raven/diagram-interleave-final-tests.log` |
| Final `mise run test:diagram-view` | `mise run test:diagram-view` | `-vet`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | 0 | 62/62 tests + `Paint.lean` (243 decls, 95 thms) | `.raven/diagram-interleave-final-mise-test.log` |
| Final `Interleave.lean` proof | `mise exec -- .raven/raven lean prove odin/diagram_view/Interleave.lean` | Lean 4.36.0 via Raven | 0 | 282 decls, 148 theorems, core axioms only | `.raven/diagram-interleave-final-proof.log` |
| Final benchmark build & validation | `mise exec -- odin build odin/diagram_view/bench_interleave -vet -o:speed -out:.raven/diagram-interleave-bench-final && env MTL_DEBUG_LAYER=1 .raven/diagram-interleave-bench-final --warmup 2 --pairs 4` | `-vet -o:speed`, `MTL_DEBUG_LAYER=1` | 0 | 8/8 `[BGRA=OK]`, 0 allocs, 0 validation errors | `.raven/diagram-interleave-final-bench-build.log`, `.raven/diagram-interleave-final-bench-validate.log` |
