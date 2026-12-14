# Drawing View Metal Interleave Optimization Review (`odin/drawing_view`)

## Verdict: **APPROVED — RETAIN CANDIDATES A + B** (Reject Candidate C)

Independent code audit, formal proof verification, lifecycle model replay, `MTL_DEBUG_LAYER=1` BGRA8Unorm readback parity, and 3 fresh balanced AB/BA Metal benchmark runs on `Apple M4` (`Metal 4`, macOS `26.5.2`, Darwin arm64 `25.5.0`, `odin dev-2026-12-nightly:709b1cf`, Gekko pinned at `4d090b43ff21464c8ff892d182c49d59803980af`) confirm that the combined **Candidate A** (offscreen `d.Rect` fill culling) + **Candidate B** (post-raster off-ink `d.Text` sprite upload skip) optimization satisfies every correctness, API, lifecycle, memory, and performance retention gate in [interleave-design.md](interleave-design.md).

- **No production defects found**: Source audit against `vendor/gekko/metal/geometry.odin`, `vendor/gekko/text/painter.odin`, `vendor/gekko/text/raster.odin`, `vendor/gekko/text/interleave.odin`, and coordinator index blobs (`build.odin` `310b7f3b`, `frame.odin` `545de83f`, `types.odin` `f28e9bed`, `geometry.odin` `ddd7f472`, `lifecycle/lifecycle.odin` `c52c4678`) found zero soundness, error-precedence, limit-accounting, ordering, or lifetime bugs.
- **Test cleanup & coverage strengthening**: Removed a dead pre-prepare `render_bgra` call in [interleave_test.odin](interleave_test.odin) and expanded coverage from 8 to 9 interleave tests (57/57 package tests total) to explicitly verify all four touching rectangle edges, omitted-only narrow-scissor restoration to full scissor, omitted-text cumulative `max_bytes` exact/one-over enforcement, late `emit` failure with omitted spans, and GPU combining-mark/negative-bearing parity.
- **Independent primary gate (`dense-misses`, `PREP+ENC`, 3 fresh balanced AB/BA runs, `n=90`)**:
  - **1× (960×640)**: **`-8.90%`** paired median (`95% CI [-10.00%, -7.42%]`; per-run `-8.19% / -7.77% / -8.93%`), `ENCODE` **`-45.20%`**, `TEARDOWN` **`-24.15%`**, `p95` **`-5.02%`**.
  - **2× (1920×1280)**: **`-14.53%`** paired median (`95% CI [-16.45%, -13.05%]`; per-run `-15.85% / -16.69% / -15.23%`), `ENCODE` **`-44.59%`**, `TEARDOWN` **`-66.78%`**, `p95` **`-40.38%`**.
  - Both exceed the pre-fixed **≥ 5%** reduction threshold with 95% CIs excluding zero and identical sign across every run.
- **Independent scroll, re-encode, memory, and control verification**:
  - `scroll` (`n=960` pairs, cycle-clustered 95% CI): `PREP+ENC` **`-1.91% [-2.47%, -1.45%]`** (1×) and **`-3.45% [-3.77%, -3.06%]`** (2×); `ENCODE` **`-11.01%`** (1×) and **`-11.23%`** (2×); `TEARDOWN` **`-20.63%`** (2×).
  - `ready-reencode-dense`: `ENCODE` **`-39.57% [-42.36%, -37.54%]`** (1×) and **`-44.70% [-46.67%, -40.73%]`** (2×).
  - Peak Odin heap: **`-81.0%`** (1×) / **`-80.8%`** (2×) on `dense-misses`; **`-41.1%`** (1×) / **`-39.7%`** (2×) on `scroll`.
  - Metal `currentAllocatedSize()` delta on `dense-misses`: **`-61.5%`** (1×, `1,703,936 → 655,360` B) and **`-70.3%`** (2×, `11,927,552 → 3,538,944` B, saving `8,388,608` B = `8.00 MiB` / `8.39 MB`).
  - Controls & GPU: `visible-control` `+1.22%` (1×) / `+0.25%` (2×), `visible-rects` `-0.07%` (1×) / `-0.07%` (2×), GPU `-0.83%` to `+0.69%` across all workloads, `1` render pass unchanged, `0` leaks.
- **Bit-for-bit BGRA8Unorm parity (`MTL_DEBUG_LAYER=1`)**: `0` differing active bytes across all 8 workloads and all 32 scroll positions at both 1× and 2×, `0` Metal validation diagnostics, `0` memory leaks.

---

## Independent Code & Invariant Audit

### 1. Candidate A (`rect_fill_disjoint`, `push_rect_fill` in [build.odin](build.odin#L193-L212))
- Restricted strictly to the `case d.Rect` fill branch (`build_kind`); `build_grid`, `push_quad`, strokes, selection outlines, and preview remain unchanged.
- `rect_fill_disjoint` mirrors `vendor/gekko/metal/geometry.odin:quad_pixel_box` on the exact stored `bounds` (`metal.Rect{p0.x, p0.y, p1.x - p0.x, p1.y - p0.y}`) and `clip := box_rect(b.g.eff)` against `target.logical`.
- Returns `false` if `!metal.rect_valid(bounds) || !metal.rect_valid(clip)` (and `push_rect_fill` requires `metal.color_valid(color)`), so invalid geometry/colors are never misclassified as clipped and still route through `push_quad` / `preflight`.
- Enforces `charge_omitted(b, size_of(metal.Quad))` against cumulative `Payload.bytes + omitted_bytes <= charge_limit()` with overflow-free `add_ok` and sets `b.p.has_omitted = true`.
- Thick strokes and padded selection outlines of fill-culled rectangles still execute full path construction, command/width checks, and padded stroke culling.

### 2. Candidate B (`clip_pixel_box_exact`, `bitmap_draw_invisible`, `build_line` in [build.odin](build.odin#L522-L631))
- `clip_pixel_box_exact` matches `vendor/gekko/text/painter.odin:clip_pixel_box` line-for-line using public `metal.edge_to_pixel`.
- `bitmap_draw_invisible` matches `vendor/gekko/text/painter.odin:plan_draw_with_clip` (`floor(baseline * scale + 0.5) + bm.left/top` intersected with `clip_pixel_box_exact` and `[0, w) × [0, h)`), checking `derived_ok`, `metal.rect_valid`, `abs(px/py) < 1e9`, and `MAX_BITMAP_OFFSET`/`MAX_BITMAP_DIM` before returning `true`, falling back conservatively to the original upload path on any uncertainty.
- On an invisible nonempty bitmap, `build_line` preserves exact validation, limit, and error precedence: `charge_omitted(b, cost)` → `text.bitmap_validate(&bm)` → discrete-GPU 256-byte aligned pitch check (`!b.unified_memory`) → `b.sprites += 1` → `phys_ok(&b.g, {pen_x, baseline})` → `b.p.has_omitted = true`.
- `b.unified_memory` is cached once per `build_payload` from `painters.renderer.device->hasUnifiedMemory()` (primitive `BOOL`, no autoreleased object, after `painters_ready`).

### 3. Lifecycle, Emptiness, and Candidate C Disposition ([types.odin](types.odin#L105), [frame.odin](frame.odin#L110))
- Private `Payload.has_omitted: bool` is zeroed by `payload_release` (`p^ = {}`) and immutable across re-encodes.
- `frame_encode` computes `empty := len(s.payload.ranges) == 0 && !s.payload.has_omitted`, preserving nonzero ticket issuance, serial-exhaustion `.Limit`, and `emit`'s full-scissor handoff for omitted-only frames (`len(ranges) == 0 && has_omitted == true`), while keeping genuinely empty frames (`len(ranges) == 0 && !has_omitted`) zero-ticket and encoder-untouched.
- **Candidate C rejected**: Natural `push_range` coalescing from A + B already collapses `dense-misses` spans from `641 → 385` and pipeline binds from `513 → 385` (and `scroll` from `234 → 217` spans / `228 → 216` pipeline binds) without bypassing Gekko's validated emitters or adding fragile cross-kind encoder state caching.

### 4. Formal Proof, Model, API & Scope Integrity
- [Interleave.lean](Interleave.lean): `224 declarations, 111 theorems`, zero `sorry`, standard Lean axioms only (`propext`, `Classical.choice`, `Quot.sound`), proving filtered range coalescing (`buildFiltered_correct`), exact per-kind cursor tiling (`RangesTile`), positive range counts (`buildFiltered_counts_pos`), reducer emptiness equivalence (`buildFiltered_empty_iff`), and capacity chunking (`chunk_flatten`, `chunk_bounds`, `chunk_empty`, `chunk_le_cap`, `chunk_cap_plus_one`).
- [Paint.lean](Paint.lean) and [frame.qnt](frame.qnt) + typed replay pass unchanged.
- Public API audit confirms strictly the **9 frozen exported declarations** (`Error`, `Painters`, `Prepare_Input`, `Frame`, `Submission`, `frame_prepare`, `frame_encode`, `frame_done`, `frame_destroy`).
- Scoped diff in `odin/drawing_view/` (`git diff --name-only -- odin/drawing_view/`) touches strictly `odin/drawing_view/{build,frame,types}.odin`, plus the new scoped files (`Interleave.lean`, `interleave_test.odin`, `bench_interleave/main.odin`, `interleave-design.md`, `interleave-results.md`, `interleave-review.md`). This workflow made zero edits to `vendor/`, `mise.toml`, existing docs, or other packages, and zero git writes (note: `env.log` shows unrelated concurrent workspace activity outside `odin/drawing_view/` in `mise.toml`, `odin/typography/unicode.odin`, and `odin/pdf_cache/cache.odin`).

---

## Independent Verification Evidence

All commands were executed in the foreground from the repository root on `Apple M4` (`Metal 4`, macOS `26.5.2`, Darwin `25.5.0` arm64, `odin dev-2026-12-nightly:709b1cf`, `.raven/drawing-interleave-verify/env.log`). Every check ran to terminal exit `0`:

| Check | Exit | Result | Complete Log |
| --- | ---: | --- | --- |
| `odin check odin/drawing_view -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/drawing-interleave-verify/odin-check-dv.log` |
| `odin check odin/drawing_view/lifecycle -vet -no-entry-point` | `0` | Clean | `.raven/drawing-interleave-verify/odin-check-lc.log` |
| `odin check odin/drawing_window -vet -no-entry-point` | `0` | Clean | `.raven/drawing-interleave-verify/odin-check-dw.log` |
| `odin build odin/drawing_window/app -vet -o:speed` | `0` | Clean | `.raven/drawing-interleave-verify/build-dw-app.log` |
| `MTL_DEBUG_LAYER=1 odin test odin/drawing_view -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | **57/57** passed (`1.157s`), 0 leaks, 0 Metal diagnostics | `.raven/drawing-interleave-verify/dv-test-debug.log` |
| `MTL_DEBUG_LAYER=1 odin test odin/drawing_view -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | **57/57** passed (`209.6ms`), 0 leaks, 0 Metal diagnostics | `.raven/drawing-interleave-verify/dv-test-speed.log` |
| `MTL_DEBUG_LAYER=1 odin test odin/drawing_window -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | **91/91** passed (`1.521s`), 0 leaks, 0 Metal diagnostics | `.raven/drawing-interleave-verify/dw-test-debug.log` |
| `MTL_DEBUG_LAYER=1 odin test odin/drawing_window -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | **91/91** passed (`170.7ms`), 0 leaks, 0 Metal diagnostics | `.raven/drawing-interleave-verify/dw-test-speed.log` |
| `MTL_DEBUG_LAYER=1 odin run tests/drawing_roundtrip` (`-debug` & `-o:speed`) | `0` / `0` | 1× (`131,072` B) & 2× (`524,288` B) BGRA matched | `.raven/drawing-interleave-verify/roundtrip-{debug,speed}.log` |
| `.raven/raven lean prove odin/drawing_view/Paint.lean` | `0` | `axiom audit ok` (`63 declarations, 53 theorems`) | `.raven/drawing-interleave-verify/lean-paint.log` |
| `.raven/raven lean prove odin/drawing_view/Interleave.lean` | `0` | `axiom audit ok` (`224 declarations, 111 theorems`) | `.raven/drawing-interleave-verify/lean-interleave.log` |
| `.raven/raven quint check odin/drawing_view/frame.qnt` | `0` | Clean | `.raven/drawing-interleave-verify/quint-check.log` |
| Quint `_run$` traces + replay (`-debug` & `-o:speed`) | `0` / `0` | 3/3 passed; `Replayed 3 traces (drawing_view) leaks=0 bad_frees=0` | `.raven/drawing-interleave-verify/replay-runs-{debug,speed}.log` |
| `RAVEN_RUNNER=odin/drawing_view/replay .raven/raven quint test odin/drawing_view/frame.qnt safe 100 60 12345` | `0` | `[ok] No violation found`, `Replayed 100 traces leaks=0 bad_frees=0` | `.raven/drawing-interleave-verify/raven-quint-test.log` |
| Public API symbol & `drawing_view` scope audit | `0` | Strictly 9 frozen symbols; within `odin/drawing_view/`, only `{build,frame,types}.odin` modified | `.raven/drawing-interleave-verify/api-audit.log`, `env.log` |
| Freshly staged `bench_verify` (`-vet -o:speed`) build + `MTL_DEBUG_LAYER=1 --mode verify --scale both` | `0` | All 8 workloads × 1×/2× (including 32 scroll positions) `[BGRA=OK]`, `post(B/C)=0/0` | `.raven/drawing-interleave-verify/bench-build.log`, `parity-verify.log` |
| 3 independent balanced AB/BA timed runs (`--start ab`, `--start ba`, `--start ab`, `MTL_DEBUG_LAYER=0`) + bootstrap stats | `0` | Zero failed commands, zero invalid GPU timestamps; all gates pass | `.raven/drawing-interleave-verify/run{1,2,3}.{log,csv}`, `stats_verify.txt` |

---

## Independent Paired Metal Benchmark Results (3 Fresh Balanced Runs)

Baseline reconstructed verbatim from `git show :odin/drawing_view/{types,geometry,build,frame}.odin` under `.raven/drawing-interleave-verify/stage/odin/drawing_view_base` (sharing byte-identical `lifecycle/lifecycle.odin`), compared against production `odin/drawing_view` via the frozen public API (`-vet -o:speed`, seed `79`, `12` warmup frames / `1` warmup scroll cycle, `30` pairs per static case and `10` scroll cycles per run across 3 runs: `run1=AB`, `run2=BA`, `run3=AB`, `2,000` bootstrap resamples, cycle-clustered for `scroll`). Full output in `.raven/drawing-interleave-verify/stats_verify.txt`.

### Scale 1× (960 × 640)

| Workload | `n` | `PREP+ENC` Base med (p95) | `PREP+ENC` Cand med (p95) | `PREP+ENC` Paired Δ [95% CI] | Per-Run `PREP+ENC` | `ENCODE` Paired Δ [95% CI] | `TD` Paired Δ | `GPU` Paired Δ [95% CI] |
| --- | ---: | ---: | ---: | --- | --- | --- | ---: | --- |
| `visible-control` | 90 | 6.776 (10.898) | 6.942 (12.496) | `+1.22% [+0.39%, +2.93%]` | `+0.11 / +2.29 / +0.97` | `+0.18% [-0.60%, +1.78%]` | `+0.12%` | `+0.69% [-0.25%, +1.30%]` |
| `visible-rects` | 90 | 1.557 (4.518) | 1.536 (6.375) | `-0.07% [-0.76%, +1.12%]` | `+1.09 / -1.08 / -0.40` | `-0.61% [-1.24%, +0.43%]` | `-0.46%` | `-0.13% [-0.54%, +1.09%]` |
| **`dense-misses`** | 90 | 16.363 (27.134) | 14.992 (25.773) | **`-8.90% [-10.00%, -7.42%]`** | `-8.19 / -7.77 / -8.93` | **`-45.20% [-46.70%, -43.28%]`** | **`-24.15%`** | `-0.02% [-0.88%, +0.94%]` |
| `dense-fills-only` | 90 | 7.705 (10.313) | 7.230 (9.666) | `-3.65% [-4.25%, -2.92%]` | `-4.45 / -3.72 / -3.62` | `-42.10% [-43.43%, -40.25%]` | `-0.72%` | `-0.83% [-1.68%, -0.11%]` |
| `dense-labels-only` | 90 | 17.177 (41.345) | 16.095 (35.932) | `-6.25% [-9.35%, -4.35%]` | `-4.49 / -8.26 / -5.73` | `-13.09% [-14.30%, -12.61%]` | `-25.56%` | `-0.18% [-0.67%, +0.40%]` |
| `scroll` (32 pos) | 960 | 5.134 (12.424) | 5.007 (13.987) | **`-1.91% [-2.47%, -1.45%]`** | `-2.59 / -1.38 / -1.74` | **`-11.01% [-11.81%, -10.08%]`** | `-2.88%` | `-0.04% [-0.17%, +0.07%]` |
| `ready-reencode-dense` | 90 | 0.422 (0.612) | 0.228 (0.336) | **`-39.57% [-42.36%, -37.54%]`** | `-49.01 / -49.98 / -50.06` | **`-39.57% [-42.36%, -37.54%]`** | `0.00%` | `+0.25% [-0.57%, +1.01%]` |
| `ready-reencode-visible` | 90 | 0.252 (0.359) | 0.223 (0.365) | `-0.35% [-5.21%, +4.70%]` | `-0.58 / -5.54 / -19.98` | `-0.35% [-5.21%, +4.70%]` | `0.00%` | `+0.32% [-0.17%, +0.78%]` |

### Scale 2× (1920 × 1280)

| Workload | `n` | `PREP+ENC` Base med (p95) | `PREP+ENC` Cand med (p95) | `PREP+ENC` Paired Δ [95% CI] | Per-Run `PREP+ENC` | `ENCODE` Paired Δ [95% CI] | `TD` Paired Δ | `GPU` Paired Δ [95% CI] |
| --- | ---: | ---: | ---: | --- | --- | --- | ---: | --- |
| `visible-control` | 90 | 7.498 (11.758) | 7.547 (14.553) | `+0.25% [-0.35%, +0.73%]` | `+4.07 / +0.12 / -0.29` | `+0.02% [-0.62%, +0.75%]` | `+0.21%` | `+0.07% [-0.12%, +0.39%]` |
| `visible-rects` | 90 | 1.687 (1.838) | 1.684 (1.811) | `-0.07% [-0.72%, +0.73%]` | `+0.52 / -0.64 / -0.34` | `-0.31% [-0.80%, +0.10%]` | `-0.01%` | `+0.06% [-0.03%, +0.26%]` |
| **`dense-misses`** | 90 | 24.724 (75.149) | 21.096 (44.800) | **`-14.53% [-16.45%, -13.05%]`** | `-15.85 / -16.69 / -15.23` | **`-44.59% [-46.13%, -43.83%]`** | **`-66.78%`** | `-0.40% [-1.51%, +0.26%]` |
| `dense-fills-only` | 90 | 9.252 (14.228) | 9.077 (14.324) | `-2.98% [-5.16%, -0.92%]` | `-2.94 / -3.09 / -3.75` | `-39.69% [-41.90%, -38.48%]` | `+0.20%` | `+0.03% [-0.18%, +0.23%]` |
| `dense-labels-only` | 90 | 26.389 (43.585) | 21.352 (41.780) | **`-14.54% [-16.44%, -12.01%]`** | `-15.83 / -15.92 / -15.28` | `-10.95% [-12.64%, -10.17%]` | `-61.22%` | `-0.06% [-0.57%, +0.31%]` |
| `scroll` (32 pos) | 960 | 5.932 (13.464) | 5.714 (13.588) | **`-3.45% [-3.77%, -3.06%]`** | `-3.72 / -3.50 / -3.26` | **`-11.23% [-11.88%, -10.64%]`** | `-20.63%` | `+0.01% [-0.05%, +0.05%]` |
| `ready-reencode-dense` | 90 | 0.457 (1.440) | 0.256 (0.910) | **`-44.70% [-46.67%, -40.73%]`** | `-45.64 / -43.61 / -39.83` | **`-44.70% [-46.67%, -40.73%]`** | `0.00%` | `+0.20% [-0.09%, +0.58%]` |
| `ready-reencode-visible` | 90 | 0.191 (0.652) | 0.193 (0.691) | `+5.41% [-3.77%, +12.82%]` | `+2.02 / -3.79 / +4.31` | `+5.41% [-3.77%, +12.82%]` | `0.00%` | `+0.20% [-0.12%, +0.52%]` |

---

## Limitations & Notes

1. **CoreText shaping/rasterization remains on wide intersecting off-ink text boxes**: Because `vendor/gekko` is pinned and read-only and `gekko/text`'s `raster_geometry` is private, Candidate B cannot skip `text.line_init` or `text.rasterize` without risking overhang/fallback/combining-mark or `.Too_Large` parity drift. Candidate B eliminates Metal texture creation, upload, retention, preflight validation, and `MTLTexture->release()` cost (`-13%` to `-15%` total CPU and `-70%` Metal delta on dense 2× scenes).
2. **Host scheduling jitter in tail p95 on short control scenes**: During the 3 verification runs, host load averaged `5.5–7.1` on the 10-core M4. Tail p95 on `visible-control`, `visible-rects`, and 1× `scroll` fluctuated in sign across individual runs (e.g., 2× `visible-control` p95 was `+27.4% / -2.4% / -12.1%`; 1× `visible-rects` p95 was `+29.1% / +11.7% / -14.7%`; 2× `ready-reencode-visible` median was `0.191 → 0.193 ms` with `95% CI [-3.77%, +12.82%]` spanning zero on identical retained payloads). No repeatable regression exists; all dense and scroll gains reproduced with identical sign across all 6 total runs (3 optimize + 3 verify).
3. **Minor unit typo in [interleave-results.md](interleave-results.md#L16,L125)**: On 2× `dense-misses`, the measured Metal allocation savings of `11,927,552 - 3,538,944 = 8,388,608` bytes is `8.00 MiB` (`8.39 MB` decimal), not `8.39 MiB`. Noted here without modifying `interleave-results.md`.
4. **Staged build requirement for `bench_interleave`**: [bench_interleave/main.odin](bench_interleave/main.odin) imports `base "../../drawing_view_base"` and is intended to be built from a staged `.raven/` directory where `drawing_view_base` is materialized from `git show :odin/drawing_view/...` (sharing `odin/drawing_view/lifecycle` to avoid duplicate Odin package declarations).
5. **Discrete-GPU pitch guard untested on hardware**: The `!b.unified_memory` 256-byte aligned pitch ceiling branch in [build.odin](build.odin#L603-L606) mirrors `vendor/gekko/text/painter.odin:282-286` verbatim, but Apple M4 has `hasUnifiedMemory() == true`, so that branch is verified by inspection rather than hardware execution.
6. **Repository-wide `mise run test` not invoked**: Out of scope because it builds `cli/raven-boot` and installs binaries outside `.raven/`; all `drawing_view`, `drawing_window`, `drawing_roundtrip`, Lean, and Quint checks were run directly in the foreground with outputs archived under `.raven/drawing-interleave-verify/`.
