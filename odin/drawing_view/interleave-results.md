# Drawing View Metal Interleave Optimization Results (`odin/drawing_view`)

## Verdict: **RETAIN CANDIDATES A + B** (Reject Candidate C)

The combined optimization — **Candidate A** (offscreen `d.Rect` fill culling before quad retention) plus **Candidate B** (post-raster off-ink `d.Text` sprite upload skip) — passes every correctness, parity, formal proof, lifecycle, and performance retention gate defined in [interleave-design.md](interleave-design.md) on real macOS Metal (`Apple M4`, `Metal 4`, Darwin arm64 `25.5.0`, `odin dev-2026-12-nightly:709b1cf`, Gekko pinned at `4d090b43ff21464c8ff892d182c49d59803980af`).

- **Primary gate (`dense-misses`, `PREP+ENC`, 3 balanced independent AB/BA runs, `n=90`)**:
  - **1× (960×640)**: **`-9.40%`** paired median (`95% CI [-11.04%, -6.69%]`, excludes zero; per-run `-10.31% / -7.12% / -6.43%`).
  - **2× (1920×1280)**: **`-15.44%`** paired median (`95% CI [-16.06%, -14.15%]`, excludes zero; per-run `-16.11% / -16.29% / -14.26%`).
  - Both exceed the pre-fixed **≥ 5%** reduction threshold with identical direction across all runs.
- **Encode, teardown, scroll, and memory wins**:
  - `dense-misses` `ENCODE`: **`-43.60%`** (1×) and **`-45.60%`** (2×); `ready-reencode-dense` `ENCODE`: **`-47.46%`** (1×) and **`-49.46%`** (2×).
  - `dense-misses` `TEARDOWN`: **`-25.75%`** (1×) and **`-64.93%`** (2×).
  - `scroll` (32 fractional pans × 30 cycles = 960 pairs, cycle-clustered 95% CI): `PREP+ENC` **`-2.50%`** (`[-3.15%, -2.25%]`, 1×) and **`-3.75%`** (`[-4.13%, -3.35%]`, 2×); `ENCODE` **`-10.82%`** (1×) and **`-11.65%`** (2×).
  - Peak Odin heap memory: **`-81.0%`** (1×) and **`-80.8%`** (2×) on `dense-misses`; **`-41.1%`** (1×) and **`-39.7%`** (2×) on `scroll`.
  - Metal `currentAllocatedSize()` delta: **`-61.5%`** (1×) and **`-70.3%`** (2×, saving `8.39 MiB/frame`) on `dense-misses`.
- **No regressions on controls or GPU**:
  - `visible-control` `PREP+ENC`: `+0.29% [-0.69%, +0.87%]` (1×), `+0.41% [-1.32%, +1.49%]` (2×) — well within the ±3% ceiling.
  - `visible-rects` `PREP+ENC`: `-0.08% [-0.67%, +0.28%]` (1×), `-0.17% [-0.47%, +0.36%]` (2×).
  - GPU time across all workloads: `-0.57%` to `+0.28%`, `1` render pass unchanged, `0` extra uploads.
- **Zero visual or contract drift**:
  - Bit-for-bit BGRA8Unorm parity (`0` differing active bytes across 1× and 2× on all 8 workloads and all 32 scroll positions) under `MTL_DEBUG_LAYER=1` with `0` validation diagnostics and `0` leaks.
  - Strictly preserves the 9 frozen public symbols, error precedence, cumulative byte/sprite budgets, ticket issuance for omitted-only frames, full-scissor handoff, `Paint.lean`, `Interleave.lean`, `frame.qnt` + replay, all 48 existing tests + 8 new `interleave_test.odin` tests (56/56), `odin/drawing_window` (91/91), and `tests/drawing_roundtrip`.

---

## Implemented Changes

Scope is strictly `odin/drawing_view/` with zero edits to `vendor/`, `mise.toml`, existing docs, or other packages:

1. **[types.odin](types.odin)**: Added private `Payload.has_omitted: bool` (cleared by `payload_release`, immutable across re-encode). Exported surface remains the exact 9 frozen symbols.
2. **[build.odin](build.odin)**:
   - Added private `Builder.omitted_bytes: u64`, `charge_limit`, and `charge_omitted`, keeping `Payload.bytes` as exact retained accounting while enforcing `Payload.bytes + omitted_bytes <= limit` via checked `add_ok` at every original charge site.
   - **Candidate A (`rect_fill_disjoint`, `push_rect_fill`)**: Restricted to `case d.Rect` in `build_kind` (grid generation and `push_quad` unchanged). Compares the exact stored `bounds` and reconstructed `clip := box_rect(b.g.eff)` against `target.logical`, mirroring `metal.quad_pixel_box`'s early half-open rejection; returns `false` on any invalid rect/clip/color so validation failures are never treated as clipping. Skips quad append and `.Quads` range insertion after charging `omitted_bytes` and setting `has_omitted = true`. Still executes path construction, command/width checks, padded stroke culling, and selection.
   - **Candidate B (`clip_pixel_box_exact`, `bitmap_draw_invisible`)**: In `build_line`, after `text.line_init`, `text.rasterize`, empty check, and texel overflow check, tests exact device-pixel invisibility matching `gekko/text.plan_draw_with_clip` (`floor(baseline * scale + 0.5) + bm.left/top` intersected with `clip ∩ target` via `metal.edge_to_pixel`). On a guaranteed miss, checks `charge_omitted`, `text.bitmap_validate`, discrete-GPU aligned pitch ceiling, increments `b.sprites`, checks `phys_ok(&b.g, {pen_x, baseline})`, sets `has_omitted = true`, and skips `new(text.Sprite)`, `text.upload`, `p.sprites`/`p.text_draws` appends, and `.Sprites` range insertion. Falls back to the original path on any uncertainty.
   - **Candidate C (custom cross-kind encoder binding cache)**: Not implemented. Natural `push_range` coalescing from A + B already removes all redundant pipeline binds caused by omitted spans without bypassing Gekko's validated emitters.
3. **[frame.odin](frame.odin)**: Computes reducer emptiness as `len(s.payload.ranges) == 0 && !s.payload.has_omitted`, preserving exact ticket issuance, serial-exhaustion `.Limit`, and full-scissor handoff for frames whose only formerly retained work was culled.
4. **[Interleave.lean](Interleave.lean)**: Proves (`224 declarations, 111 theorems`, zero `sorry`, standard Lean axioms only) that filtered range coalescing (`buildFiltered_correct`, `buildFiltered_empty_iff`, `buildFiltered_counts_pos`) preserves exact stable filtered order, positive range counts, exact per-kind cursor tiling, and reducer emptiness equivalence, plus bounded capacity chunking (`chunk_flatten`, `chunk_bounds`, `chunk_empty`, `chunk_le_cap`, `chunk_cap_plus_one`).
5. **[interleave_test.odin](interleave_test.odin)**: 8 independent native tests covering differential soundness of `rect_fill_disjoint` vs `metal.quad_pixel_box` and `bitmap_draw_invisible` vs real uploaded `text.Sprite` + `text.plan_draw`, fractional/anisotropic clips, missed fill with visible thick stroke and selection, preview/selection z-order + BGRA parity, sprite batch capacity boundaries (`126`, `127`, `128`) across omitted fills, CRLF/blank/embedded-NUL/oversized invisible text limits, omitted work preceding visible work under `max_bytes`/`max_sprites`, invalid hidden tails, omitted-only ticket/serial-exhaustion/zero-encode-alloc lifecycle, OOM sweep unwind, and reverse slot completion.
6. **[bench_interleave/main.odin](bench_interleave/main.odin)**: Headless paired AB/BA benchmark driver comparing the coordinator-index baseline (reconstructed verbatim from `git show :odin/drawing_view/...` under `.raven/drawing-interleave-79/stage/`) against production `odin/drawing_view` via the frozen public API only.

---

## Hardware, Environment & Protocol

- **Host**: Apple M4 (10-core GPU, Metal 4, unified memory), Darwin `25.5.0` arm64, `odin version dev-2026-12-nightly:709b1cf`.
- **Pinned baseline blobs**: `build.odin` `310b7f3b`, `frame.odin` `545de83f`, `types.odin` `f28e9bed`, `geometry.odin` `ddd7f472`, `vendor/gekko` `4d090b43`.
- **Build flags**: `odin build ... -vet -o:speed` on identical staged imports, device, queue, fonts, allocator, and seed-79 inputs (`960 × 640` logical at `960 × 640` 1× and `1920 × 1280` 2×).
- **Parity**: Pre-timing BGRA8Unorm readback comparison row-by-row excluding 256-byte padding on independent targets under `MTL_DEBUG_LAYER=1` (`validate_pass_descriptor`, `status == .Completed`, identical ticket presence).
- **Timing**: `MTL_DEBUG_LAYER=0`, 12 warmup frames per static case and 1 full 32-position warmup cycle for scroll; 30 AB/BA pairs per static case and 10 scroll cycles (320 pairs) per run across 3 balanced independent runs (`run2=BA`, `run3=AB`, `run4=BA`, yielding `n=90` static pairs and `n=960` scroll pairs = 30 pairs per scroll position). Bootstrapped 95% CIs (`2,000` resamples, seed `79`, clustered by `(run, cycle)` for `scroll`). Zero failed commands and zero missing/nonfinite/unordered GPU timestamps across all runs.

### Scene Hashes (Seed 79)

| Workload | Shapes | Cameras | FNV-1a 64-bit Hash |
| --- | ---: | ---: | --- |
| `visible-control` | 384 | 1 | `6045f0f61bf1bf46` |
| `visible-rects` | 256 | 1 | `99a7bd342c36cd8a` |
| `dense-misses` | 9,344 | 1 | `205f44d7b1ee1658` |
| `dense-fills-only` | 8,576 | 1 | `62faf5a5fa0d15e8` |
| `dense-labels-only` | 1,152 | 1 | `96969b9a1e64441f` |
| `scroll` | 3,072 | 32 | `7f1b368ffa4b1ada` |
| `ready-reencode-dense` | 9,344 | 1 | `dd2faa7e812c825b` |
| `ready-reencode-visible` | 384 | 1 | `c98ec67ee76754f9` |

---

## Structural Counters & Memory Accounting (Baseline vs A+B)

Collected outside timed runs (`diag_base.log`, `diag_ab.log`, `parity_verify.log`). All workloads use **1** host render pass and **0** blit/upload passes (unified memory synchronous `replaceRegion`). Path buffer bytes and visible GPU draws/constant uploads are **100% identical** between Baseline and A+B on every workload.

| Scale | Workload | Variant | Spans (Q/P/S) | Retained (Q/P/S) | Pipe Setters | Scissor Setters | Texture Uploads (cnt / B) | Retained `Payload.bytes` | Odin Peak (B) | Metal Delta (B) | Post-Destroy Leak |
| --- | --- | --- | --- | --- | ---: | ---: | --- | ---: | ---: | ---: | ---: |
| 1× | `visible-control` | Base / A+B | 385 (128/129/128) / 385 | 1208/258/128 / identical | 385 / 385 | 515 / 515 | 128 / 203,072 (both) | 503,024 / 503,024 | 282,060 / 282,060 | 655,360 / 655,360 | 0 / 0 |
| 1× | `visible-rects` | Base / A+B | 512 (256/256/0) / 512 | 1336/256/0 / identical | 512 / 512 | 258 / 258 | 0 / 0 | 306,016 / 306,016 | 247,444 / 247,444 | 131,072 / 131,072 | 0 / 0 |
| 1× | `dense-misses` | Base → **A+B** | **641** (256/129/256) → **385** (128/129/128) | **9400**/258/**384** → **1208**/258/**128** | **513 → 385** | 515 → 515 | **384 (650,560 B) → 128 (203,072 B)** | **1,638,560 → 502,944** | **1,484,236 → 282,060 (-81.0%)** | **1,703,936 → 655,360 (-61.5%)** | 0 / 0 |
| 1× | `dense-fills-only` | Base → **A+B** | 386 (129/129/128) → 385 | **9400**/258/128 → **1208**/258/128 | 386 → 385 | 515 → 515 | 128 / 203,072 (both) | 1,158,752 → 503,392 | 1,428,940 → 282,060 (-80.3%) | 655,360 / 655,360 | 0 / 0 |
| 1× | `dense-labels-only` | Base → **A+B** | 385 → 385 | 1208/258/**384** → 1208/258/**128** | 385 → 385 | 515 → 515 | **384 (650,560 B) → 128 (203,072 B)** | 983,584 → 503,328 | 325,068 → 282,060 (-13.2%) | 1,703,936 → 655,360 (-61.5%) | 0 / 0 |
| 1× | `scroll` (pos 0) | Base → **A+B** | **234** (81/81/72) → **217** (72/78/67) | **2064**/155/**72** → **1112**/155/**67** | **228 → 216** | **283 → 280** | **72 (149,796 B) → 67 (140,828 B)** | 439,156 → 353,388 | 399,512 → 235,312 (-41.1%) | 393,216 → 262,144 (-33.3%) | 0 / 0 |
| 2× | `dense-misses` | Base → **A+B** | **641 → 385** | **9400**/258/**384** → **1208**/258/**128** | **513 → 385** | 515 → 515 | **384 (2,308,608 B) → 128 (723,456 B)** | **3,396,216 → 1,122,936** | **1,487,845 → 285,669 (-80.8%)** | **11,927,552 → 3,538,944 (-70.3%)** | 0 / 0 |
| 2× | `scroll` (pos 0) | Base → **A+B** | **234 → 217** | **2064**/155/**72** → **1112**/155/**67** | **228 → 216** | **283 → 280** | **72 (540,000 B) → 67 (508,032 B)** | 895,384 → 786,616 | 400,672 → 241,790 (-39.7%) | 2,555,904 → 2,392,064 (-6.4%) | 0 / 0 |

Note on rasterization vs texture uploads: on `dense-misses`, CoreText rasterization still runs for all `384` intersecting text lines (128 visible + 256 wide-box off-ink) per [interleave-design.md](interleave-design.md); Candidate B eliminates the `256` Metal texture allocations and `replaceRegion` uploads (`447,488 B` at 1×, `1,585,152 B` at 2×) plus `256` `MTL.Texture->release()` calls. Budget accounting continues to charge the full `1,638,560 B` (1×) / `3,396,216 B` (2×) against `MAX_RETAINED_BYTES` via `Payload.bytes + omitted_bytes`.

---

## Paired Benchmark Results: A+B vs Coordinator Baseline

Summary across the **3 balanced independent runs** (`run2=BA`, `run3=AB`, `run4=BA`; `.raven/drawing-interleave-79/stats_summary.txt`). All times in milliseconds.

### Scale 1× (960 × 640)

| Workload | `n` | `PREP+ENC` Base med (p95) | `PREP+ENC` Cand med (p95) | `PREP+ENC` Paired Δ [95% CI] | Per-Run `PREP+ENC` | `ENCODE` Paired Δ [95% CI] | `TD` Paired Δ | `GPU` Paired Δ |
| --- | ---: | ---: | ---: | --- | --- | --- | ---: | ---: |
| `visible-control` | 90 | 6.432 (8.805) | 6.341 (9.368) | `+0.29% [-0.69%, +0.87%]` | `+1.92 / +0.20 / -0.83` | `+0.08% [-0.73%, +1.30%]` | `+0.14%` | `-0.57%` |
| `visible-rects` | 90 | 1.470 (1.974) | 1.483 (2.274) | `-0.08% [-0.67%, +0.28%]` | `+0.25 / -0.48 / -0.95` | `-0.69% [-1.25%, +0.13%]` | `+0.30%` | `-0.09%` |
| **`dense-misses`** | 90 | 20.077 (36.076) | 18.609 (30.540) | **`-9.40% [-11.04%, -6.69%]`** | `-10.31 / -7.12 / -6.43` | **`-43.60% [-46.91%, -41.76%]`** | **`-25.75%`** | `-0.42%` |
| `dense-fills-only` | 90 | 8.806 (14.120) | 8.442 (13.085) | `-3.28% [-5.61%, -2.44%]` | `-3.88 / -2.27 / -3.95` | `-39.40% [-41.21%, -37.05%]` | `+0.08%` | `+0.05%` |
| `dense-labels-only` | 90 | 22.052 (49.649) | 20.688 (53.887) | `-4.66% [-7.21%, -0.32%]` | `-5.26 / -7.38 / +0.83` | `-10.07% [-12.30%, -8.62%]` | `-23.20%` | `+0.28%` |
| `scroll` (32 pos) | 960 | 5.698 (12.120) | 5.566 (10.825) | **`-2.50% [-3.15%, -2.25%]`** | `-3.50 / -1.97 / -2.77` | **`-10.82% [-11.55%, -10.39%]`** | `-2.85%` | `-0.05%` |
| `ready-reencode-dense` | 90 | 0.488 (0.869) | 0.284 (0.548) | **`-47.46% [-51.25%, -33.51%]`** | `-41.54 / -38.96 / -50.74` | **`-47.46% [-51.25%, -33.51%]`** | — | `+0.12%` |
| `ready-reencode-visible` | 90 | 0.215 (0.367) | 0.216 (0.352) | `-1.74% [-10.06%, +9.05%]` | `+0.41 / -1.67 / +2.15` | `-1.74% [-10.06%, +9.05%]` | — | `+0.22%` |

### Scale 2× (1920 × 1280)

| Workload | `n` | `PREP+ENC` Base med (p95) | `PREP+ENC` Cand med (p95) | `PREP+ENC` Paired Δ [95% CI] | Per-Run `PREP+ENC` | `ENCODE` Paired Δ [95% CI] | `TD` Paired Δ | `GPU` Paired Δ |
| --- | ---: | ---: | ---: | --- | --- | --- | ---: | ---: |
| `visible-control` | 90 | 8.121 (15.457) | 8.318 (16.043) | `+0.41% [-1.32%, +1.49%]` | `+0.65 / -1.40 / +0.66` | `-0.04% [-1.24%, +1.15%]` | `+1.89%` | `+0.01%` |
| `visible-rects` | 90 | 1.814 (3.811) | 1.851 (4.426) | `-0.17% [-0.47%, +0.36%]` | `+1.46 / -0.06 / -0.31` | `+0.11% [-0.38%, +0.34%]` | `-0.54%` | `-0.03%` |
| **`dense-misses`** | 90 | 19.183 (27.464) | 16.356 (22.703) | **`-15.44% [-16.06%, -14.15%]`** | `-16.11 / -16.29 / -14.26` | **`-45.60% [-47.01%, -44.72%]`** | **`-64.93%`** | `-0.60%` |
| `dense-fills-only` | 90 | 7.654 (12.139) | 7.516 (11.850) | `-2.55% [-3.00%, -1.62%]` | `-2.60 / -2.93 / -2.39` | `-40.74% [-41.93%, -39.54%]` | `-0.71%` | `+0.16%` |
| `dense-labels-only` | 90 | 20.280 (51.667) | 17.100 (26.464) | **`-15.36% [-16.61%, -12.24%]`** | `-15.87 / -14.45 / -14.49` | `-12.39% [-14.32%, -11.00%]` | `-67.49%` | `+0.11%` |
| `scroll` (32 pos) | 960 | 6.155 (12.333) | 5.810 (11.197) | **`-3.75% [-4.13%, -3.35%]`** | `-4.32 / -3.42 / -3.74` | **`-11.65% [-12.04%, -11.28%]`** | `-19.35%` | `+0.01%` |
| `ready-reencode-dense` | 90 | 0.397 (0.562) | 0.231 (0.336) | **`-49.46% [-52.94%, -45.34%]`** | `-41.57 / -47.40 / -44.24` | **`-49.46% [-52.94%, -45.34%]`** | — | `-0.07%` |
| `ready-reencode-visible` | 90 | 0.190 (0.910) | 0.198 (1.050) | `+2.68% [-2.49%, +10.21%]` | `+6.91 / +3.82 / +0.63` | `+2.68% [-2.49%, +10.21%]` | — | `-0.10%` |

Host pass setup/end (`pass_ms`) is `~0.01–0.03 ms` across all cases and unchanged between baseline and candidate.

### Component Ablation (A-only vs B-only vs A+B)

Each component was built and measured separately against the exact same coordinator baseline (`.raven/drawing-interleave-79/ablation_a_r2.csv`, `ablation_b_r2.csv`):

| Component | `dense-misses` 1× `PREP+ENC` / `ENC` | `dense-misses` 2× `PREP+ENC` / `ENC` | `dense-misses` Odin Peak / Metal 2× | `scroll` 2× `PREP+ENC` / `ENC` | Role |
| --- | --- | --- | --- | --- | --- |
| **A only** (Rect fill cull) | `-1.09%` / **`-36.29%`** | `-2.64%` / **`-35.99%`** | **`-78.1%`** / `0%` | `+0.38%` / **`-10.13%`** | Eliminates 8,192 quads, 128 quad pipeline binds, 256 split ranges, and 1.16 MiB Odin heap |
| **B only** (Text upload skip) | **`-6.17%`** / `-8.41%` | **`-13.08%`** / `-6.42%` | `-3.7%` / **`-70.3%`** | **`-3.01%`** / `-1.58%` | Eliminates 256 Metal texture allocations/uploads/releases and 8.39 MiB VRAM at 2× |
| **A + B combined** | **`-9.40%`** / **`-43.60%`** | **`-15.44%`** / **`-45.60%`** | **`-80.8%`** / **`-70.3%`** | **`-3.75%`** / **`-11.65%`** | Strictly dominates both components on CPU, encode, teardown, Odin heap, and Metal VRAM |

---

## Verification Evidence

All checks were run in the foreground to terminal exit from the repository root:

| Check | Exit | Result | Complete Log |
| --- | ---: | --- | --- |
| `odin check odin/drawing_view -vet -no-entry-point` | `0` | Clean | `.raven/drawing-interleave-79/verify/odin-check-dv.log` |
| `odin check odin/drawing_view/lifecycle -vet -no-entry-point` | `0` | Clean | `.raven/drawing-interleave-79/verify/odin-check-lc.log` |
| `odin check odin/drawing_window -vet -no-entry-point` | `0` | Clean | `.raven/drawing-interleave-79/verify/odin-check-dw.log` |
| `MTL_DEBUG_LAYER=1 odin test odin/drawing_view -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | 56/56 passed (`699ms`), 0 leaks, 0 Metal diagnostics | `.raven/drawing-interleave-79/verify/dv-test-debug.log` |
| `MTL_DEBUG_LAYER=1 odin test odin/drawing_view -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | 56/56 passed (`277ms`), 0 leaks, 0 Metal diagnostics | `.raven/drawing-interleave-79/verify/dv-test-speed.log` |
| `MTL_DEBUG_LAYER=1 odin test odin/drawing_window -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | 91/91 passed (`241ms`), 0 leaks | `.raven/drawing-interleave-79/verify/dw-test-speed.log` |
| `tests/drawing_roundtrip` (`-o:speed -vet`, `MTL_DEBUG_LAYER=1`) | `0` | 1× (`131,072` B) & 2× (`524,288` B) BGRA matched | `.raven/drawing-interleave-79/verify/roundtrip-run.log` |
| `.raven/raven lean prove odin/drawing_view/Paint.lean` | `0` | `axiom audit ok` (`63 declarations, 53 theorems`) | `.raven/drawing-interleave-79/verify/lean-paint.log` |
| `.raven/raven lean prove odin/drawing_view/Interleave.lean` | `0` | `axiom audit ok` (`224 declarations, 111 theorems`) | `.raven/drawing-interleave-79/verify/lean-interleave.log` |
| `.raven/raven quint check odin/drawing_view/frame.qnt` | `0` | Clean | `.raven/drawing-interleave-79/verify/quint-check.log` |
| Quint `_run$` traces + replay (`-debug` & `-o:speed`) | `0` / `0` | 3/3 passed; `Replayed 3 traces (drawing_view) leaks=0 bad_frees=0` | `.raven/drawing-interleave-79/verify/replay-runs-{debug,speed}.log` |
| `RAVEN_RUNNER=odin/drawing_view/replay .raven/raven quint test odin/drawing_view/frame.qnt safe 100 60 12345` | `0` | `[ok] No violation found`, `Replayed 100 traces leaks=0 bad_frees=0` | `.raven/drawing-interleave-79/verify/raven-quint-test.log` |
| Public API symbol audit & `git diff --name-only` | `0` | Strictly 9 frozen symbols; only `odin/drawing_view/{build,frame,types}.odin` modified | `.raven/drawing-interleave-79/verify/api-audit.log`, `git-diff-names.log` |
| `MTL_DEBUG_LAYER=1 bench_ab --mode verify --scale both` | `0` | All 8 workloads × 1×/2× (including all 32 scroll positions) `[BGRA=OK]`, `post(B/C)=0/0` | `.raven/drawing-interleave-79/parity_verify.log` |
| Timed production benchmarks (Runs 1–4 A+B, Ablations A & B, diagnostics, bootstrap analysis) | `0` | Complete CSVs and logs archived | `.raven/drawing-interleave-79/{run1..4_ab,ablation_a*,ablation_b*,diag_*,stats_summary}.*` |

---

## Limitations & Transparency Notes

1. **Host CPU contention during initial run (`run1_ab`)**: The first timed run (`run1_ab.log`, `run1_ab.csv`) executed during a host load spike (`load averages: 13.5–15.1` on a 10-core host), producing 100–420 ms OS preemption outliers in 1× `PREP` (`dense-misses` 1× `+27.80%` while 2× was `-14.97%` and `ENCODE` was `-43.83%`). Following the design protocol ("Repeat noisy cases before deciding"), three clean balanced runs (`run2_ab`, `run3_ab`, `run4_ab`) were executed. Even when pooling the noisy Run 1 into all 4 runs (`n=120`), `dense-misses` `PREP+ENC` still beats the 5% gate at both scales (`-6.81% [-9.40%, -4.44%]` at 1× and `-14.70% [-15.45%, -13.65%]` at 2×, both excluding zero).
2. **CoreText shaping/rasterization cost remains for intersecting wide text boxes**: Per [interleave-design.md](interleave-design.md), `gekko/text`'s `raster_geometry` is private and we cannot edit `vendor/gekko`. Candidate B therefore retains `text.line_init` and `text.rasterize` to preserve overhang/fallback/combining-mark accuracy and `.Too_Large` error parity, eliminating only Metal texture allocation, upload, retention, validation, and release.
3. **Repository-wide `mise run test`**: Not run because `mise run test` triggers `build:cli` outside `odin/drawing_view/` and writes outside `.raven/`; all `drawing_view`, `drawing_window`, `drawing_roundtrip`, Lean, and Quint checks were run directly with outputs under `.raven/drawing-interleave-79/`.
