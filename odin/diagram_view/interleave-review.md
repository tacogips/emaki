# Diagram view sprite batching — independent review and verification

## Verdict

- **Confirmed: Do not adopt — retain the scalar production path in `odin/diagram_view/view.odin`.**
- **Summary**: Independent audit, defect fixes, formal proof checks, Metal API validation (`MTL_DEBUG_LAYER=1`), and two fresh AB/BA benchmark remeasurements (`-vet -o:speed`, `MTL_DEBUG_LAYER=0`, 30 warmups + 120 measured pairs per case×scale = 1,920 new pairs; 5,760 pairs combined with optimization Runs 1–4) confirm that:
  1. **Correctness, formal proofs, ABI, memory, and upload-reduction invariants all pass**: byte-exact BGRA parity (`0` differing bytes across `1×`, `2×`, and fractional `1.37×`), single-pass encoding (`passes=1/1`), identical draw counts and constant byte totals (`8,320 B` on sprite cases), sprite upload reductions (`dense-labels`: `260 → 3`, `mixed-spans`: `260 → 8`, `singleton-spans`: `260 → 260`), zero encode heap allocations/peak bytes/bad frees (`0/0/0`, `peak=0B`, `bad=0`), unchanged `device->currentAllocatedSize()`, `0` Metal validation diagnostics, and core-axiom-only Lean 4 proofs (`Paint.lean` and `Interleave.lean`).
  2. **Performance adoption gates fail**: **0 of 2** independent verification runs (and **0 of 6** runs overall) cleared all predeclared performance gates in `interleave-design.md` across both `1×` and `2×` scales. GPU median time remained flat (`−0.16%` to `+0.36%`), while sustained host CPU contention (`uptime` load averages `29.03–32.23` on the 10-core Apple M4) caused large preemption jitter (including `−6.44%` on `singleton-spans 2×` where both routes emit identical 260 uploads, and up to `+24.97%` CPU p95 / `+16.35%` GPU p95 on the no-op `geometry-only` control). Per the predeclared rule (*"If evidence is incomplete, noisy enough to reverse the decision, or any gate fails, keep the scalar production path. Upload counts alone cannot justify adoption."*), retaining the scalar production path in `odin/diagram_view/view.odin` is the right decision.

## Environment and scope verification

- **Host / Toolchain**: Apple M4 (10 cores), macOS `26.5.2` (`25F84`), Odin `dev-2026-12-nightly:709b1cf`, Lean `4.36.0` via `.raven/raven`, Gekko pinned at `4d090b4`.
- **Scope check**: Verified `git diff` is empty for `odin/diagram_view/view.odin`, `frame.odin`, `labels.odin`, `types.odin`, `Paint.lean`, `design.md`, `implementation.md`, `review.md`, `tests.md`, `interleave-design.md`, `interleave-results.md`, `vendor/`, and `mise.toml`. No git writes, network access, or GUI launches were performed. Generated binaries, logs, and raw CSVs live strictly under `.raven/`.

## Audit findings and defects fixed

Independent code review of the optimization artifacts identified four test/benchmark defects, all fixed in scope and re-verified on actual Metal:

1. **Masked nil-submission check on preflight failures (`odin/diagram_view/interleave_test.odin`)**:
   - *Defect*: `interleave_preflight_rejection_and_error_invariants` routed cases 1–5, 7, and 8 through `render_raw` (`harness_test.odin`), which unconditionally calls `view_submission_done(&r.view, sub)` and does not return `sub`. That meant `sub.frame == nil` was never directly asserted on rejected encodes, and an erroneous `in_flight += 1` paired with a non-nil `sub` would have been masked back to `0`.
   - *Fix*: Added `render_expect_rejected` inside `interleave_test.odin` to assert `err == want_err`, `sub.frame == nil`, `in_flight == 0`, and unchanged `stats.encodes` *before* any completion call, while still reading back the target to verify zero modified pixels.
2. **Split-span path budget hazard not exercised (`odin/diagram_view/interleave_test.odin`)**:
   - *Defect*: Case 7 tested `rig.pp.limits.draws = 0` on a single path span, which did not directly exercise the `interleave-design.md` invariant *"Validate the entire path array once before emitting any work so split spans cannot reset its budget."*
   - *Fix*: Updated Case 7 to construct two split path spans separated by the 130-sprite span (`[Paths, Sprites, Paths]`) with `rig.pp.limits.draws = len(f.draws) - 1`, verifying whole-frame preflight rejects with `.Limit`, returns nil submission, and leaves the render target untouched.
3. **Unchecked negative-origin / half-pixel-tie visibility and partial chunk-boundary overrides (`odin/diagram_view/interleave_gpu_test.odin`)**:
   - *Defect*: `interleave_gpu_bgra_parity_all_scales_and_edge_cases` wrapped the crafted half-pixel-tie / negative-origin sprites in `if vis` without asserting all 3 were actually visible or that negative pixel origins (`ox < 0`, `oy < 0`) were emitted, and only applied 1px scissor overrides at indices `0, 127, 254`.
   - *Fix*: Used a negative half-pixel tie baseline (`-2.5 / tscale.x, -0.5 / tscale.y`) guaranteed to overlap `[0, w) × [0, h)` with negative `origin.x` and `origin.y` at all tested scales (`1.0`, `2.0`, `1.37`), explicitly asserted `vis == true`, `added_tail == 3`, and `saw_neg_ox && saw_neg_oy`, and extended 1px prepared scissor overrides across both sides of the 127/254 chunk boundaries (`0, 127, 128, 254, 255`).
4. **Stale route comment and unreported allocation peak/bad-free checks (`odin/diagram_view/bench_interleave/main.odin`)**:
   - *Defect*: Line 599 still carried the pre-revert comment labeling production `dv.view_encode` as `(B)` instead of `(A)`, and `measure_encode_allocs` computed `peak_bytes` without asserting or printing it (or checking `bad_free_array`).
   - *Fix*: Corrected the comment, added `bad_frees` tracking and `peak_bytes == 0 && bad_frees == 0` assertions, and logged `allocs(A=0/0/0 peak=0B bad=0 B=0/0/0 peak=0B bad=0)` on every case.

## Proof, ABI, and codegen audit

- **Lean 4 proofs**:
  - `odin/diagram_view/Paint.lean`: `243 declarations, 95 theorems`, core axioms only (`propext`, `Classical.choice`, `Quot.sound`).
  - `odin/diagram_view/Interleave.lean`: `282 declarations, 148 theorems`, core axioms only. Covers termination, empty input, singleton equivalence, chunk bounds (`1 ≤ k ≤ 127`, `32k ≤ 4064 < 4096`), exact flattening (`flat_chunk127`, `expandIdx_chunk127Idx`), ceiling upload counts and boundaries (`0, 1, 126, 127, 128, 254, 255`), byte conservation (`32n`), vertex-ID/corner arithmetic (`(4j+c)/4 = j`, `(4j+c)%4 = c`, `≤ 507`), preflight bounds, tagged-span lifting, upload monotonicity, and full-scissor restoration across `narrow sprite → invisible path → quad`.
- **ABI & disassembly verification (`otool -tv` on `.raven/diagram-interleave-verify-bench`)**:
  - Compile-time `#assert` checks verify `size_of(text.Sprite_Constants) == 32`, `align_of == 16`, offsets `0/16/24`, and `127 * 32 == 4064 < 4096`.
  - Release (`-o:speed`) prologues confirm symmetric call overhead and stack isolation:
    - `_emaki_diagram_view::view_encode` (A): `sub sp, sp, #0x120` (`288 B`)
    - `_main::view_encode_batched_candidate` (B): `sub sp, sp, #0x110` (`272 B`)
    - `_main::emit_sprite_span_batched_candidate` (`#force_no_inline`): out-of-line `4,240 B` frame holding `[127]text.Sprite_Constants` (`4,064 B`), never allocated on singleton or geometry-only paths.
    - `_main::run_timed_sample`: calls both routes via direct `bl`.

## Independent Metal remeasurement (`-vet -o:speed`, `MTL_DEBUG_LAYER=0`)

Both remeasurement runs executed 30 warmup pairs + 120 measured alternating AB/BA pairs per case and scale (`1,920` measured pairs total), with `0` failures, `0` invalid GPU timestamps, `100%` `[BGRA=OK]` (`0` differing bytes), `passes=1/1`, `allocs=0/0/0 peak=0B bad=0`, `retired=0`, and strictly unchanged `device->currentAllocatedSize()`.

### Independent Verify Run 1 (`.raven/diagram-interleave-verify-timing-run1.log`, load `29.03 → 32.23`)

| Scale | Case | Uploads (`A → B`) | CPU A med/p95 (ms) | CPU B med/p95 (ms) | CPU Paired Δ med (AB / BA) | CPU p95 Δ | GPU Paired Δ med | GPU p95 Δ | Gate |
|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| 1× | `dense-labels` | `260 → 3` | `0.3333 / 0.5225` | `0.3211 / 0.4326` | **`−2.03%`** (`−0.81%` / `−4.24%`) | `−17.22%` | `−0.10%` | `−42.42%` | **FAIL (CPU med)** |
| 1× | `singleton-spans` | `260 → 260` | `0.9961 / 3.0867` | `0.9571 / 3.1992` | `−2.56%` (`−4.23%` / `−1.40%`) | `+3.65%` | `−0.01%` | `−0.16%` | PASS |
| 1× | `mixed-spans` | `260 → 8` | `0.3086 / 0.4161` | `0.2887 / 0.3974` | `−3.93%` (`−3.61%` / `−5.21%`) | `−4.50%` | `+0.03%` | `−0.14%` | PASS |
| 1× | `geometry-only` | `0 → 0` | `0.3279 / 1.7867` | `0.3169 / 0.7462` | `−2.39%` (`−3.08%` / `−1.65%`) | `−58.24%` | `+0.08%` | `−42.76%` | PASS |
| 2× | `dense-labels` | `260 → 3` | `0.3523 / 0.8337` | `0.3422 / 0.9379` | **`−4.33%`** (`−4.00%` / `−5.69%`) | **`+12.49%`** | `+0.01%` | `−14.59%` | **FAIL (CPU med, p95)** |
| 2× | `singleton-spans` | `260 → 260` | `1.0203 / 3.5540` | `1.0840 / 2.8940` | `−1.87%` (`−6.84%` / `+2.74%`) | `−18.57%` | `+0.04%` | `+0.17%` | PASS |
| 2× | `mixed-spans` | `260 → 8` | `0.3644 / 0.5832` | `0.3479 / 0.8791` | `−2.50%` (`−3.00%` / `−1.06%`) | **`+50.74%`** | `−0.02%` | `−18.33%` | **FAIL (CPU p95)** |
| 2× | `geometry-only` | `0 → 0` | `0.4075 / 1.4854` | `0.4195 / 1.8564` | `+0.81%` (`−2.56%` / `+2.05%`) | **`+24.97%`** | `+0.06%` | **`+16.35%`** | **FAIL (CPU/GPU p95)** |

### Independent Verify Run 2 (`.raven/diagram-interleave-verify-timing-run2.log`, load `32.13 → 31.63`)

| Scale | Case | Uploads (`A → B`) | CPU A med/p95 (ms) | CPU B med/p95 (ms) | CPU Paired Δ med (AB / BA) | CPU p95 Δ | GPU Paired Δ med | GPU p95 Δ | Gate |
|---|---|---:|---:|---:|---:|---:|---:|---:|---|
| 1× | `dense-labels` | `260 → 3` | `0.3544 / 1.6689` | `0.3202 / 1.4690` | `−7.67%` (`−5.07%` / `−11.14%`) | `−11.98%` | `+0.12%` | **`+90.99%`** | **FAIL (GPU p95)** |
| 1× | `singleton-spans` | `260 → 260` | `1.1350 / 2.6356` | `1.0868 / 3.6450` | `−2.54%` (`+0.03%` / `−6.05%`) | **`+38.30%`** | `+0.02%` | `−0.06%` | **FAIL (CPU p95)** |
| 1× | `mixed-spans` | `260 → 8` | `0.3887 / 9.1782` | `0.4059 / 5.4815` | **`+4.03%`** (`+11.66%` / `−1.02%`) | `−40.28%` | `+0.26%` | `+0.27%` | **FAIL (CPU med)** |
| 1× | `geometry-only` | `0 → 0` | `0.3599 / 3.5358` | `0.3452 / 2.0825` | `−1.41%` (`−4.59%` / `−0.38%`) | `−41.10%` | `−0.16%` | `+0.15%` | PASS |
| 2× | `dense-labels` | `260 → 3` | `0.3781 / 1.6694` | `0.3634 / 2.6760` | **`−3.43%`** (`−1.41%` / `−4.93%`) | **`+60.30%`** | `−0.05%` | `−0.65%` | **FAIL (CPU med, p95)** |
| 2× | `singleton-spans` | `260 → 260` | `1.2802 / 2.0686` | `1.1998 / 1.7510` | `−6.44%` (`−6.44%` / `−7.13%`) | `−15.35%` | `−0.04%` | `+0.00%` | PASS |
| 2× | `mixed-spans` | `260 → 8` | `0.4316 / 0.5927` | `0.4132 / 0.6270` | `−4.17%` (`−1.12%` / `−7.09%`) | `+5.79%` | `−0.03%` | **`+20.85%`** | **FAIL (GPU p95)** |
| 2× | `geometry-only` | `0 → 0` | `0.3475 / 1.1640` | `0.3630 / 0.9224` | `+2.93%` (`+4.66%` / `+0.87%`) | `−20.75%` | `+0.36%` | `+1.68%` | PASS |

*Raw pair CSVs saved in `.raven/raw-verify-run1/` and `.raven/raw-verify-run2/`. Bold values violate predeclared thresholds (`dense-labels` CPU med `≤ −5%`, controls CPU med `≤ +3%`, any CPU/GPU p95 `≤ +10%`).*

## Limitations and conditions for reconsideration

1. **Persistent host CPU contention**: Across all 6 measured runs (4 optimization runs + 2 independent verification runs), concurrent workloads on the 10-core Apple M4 kept `uptime` load averages between `23.99` and `34.26`. Under this contention, OS preemption spikes inflate `~0.1 ms` CPU encode loops into `0.3–9+ ms`, making both medians (e.g., `−6.44%` on `singleton-spans 2×` where both routes execute identical singleton uploads) and p95s too noisy to support an adoption claim.
2. **Narrow headroom in single-pass encoding**: Because `diagram_view` already encodes all quads, paths, and sprites in a single Metal render pass (`passes=1/1`) and this design intentionally isolates `setVertexBytes` batching while retaining per-draw `setFragmentTexture` and `setScissorRect` calls, GPU median time is invariant (`±0.4%`) and the CPU saving on a 260-sprite dense span is small (`~10–30 µs` on unpreempted samples).
3. **Reconsideration path**: Re-evaluate only on an idle host (load average `< 2`) using `odin/diagram_view/bench_interleave` (`--warmup 30 --pairs 120`) across at least two clean independent runs, or design a separate pass that also eliminates redundant per-draw `setFragmentTexture` / `setScissorRect` setters within sprite spans (similar to `vendor/gekko/text/painter.odin`'s `flush_sprite_batch`).

## Foreground verification evidence

| Step | Command | Mode / Flags | Exit | Result | Complete Log |
|---|---|---|---:|---|---|
| Baseline `Paint.lean` proof | `mise exec -- .raven/raven lean prove odin/diagram_view/Paint.lean` | Lean 4.36.0 via Raven | 0 | 243 decls, 95 theorems, core axioms only | `.raven/diagram-interleave-verify-paint-proof.log` |
| Baseline `Interleave.lean` proof | `mise exec -- .raven/raven lean prove odin/diagram_view/Interleave.lean` | Lean 4.36.0 via Raven | 0 | 282 decls, 148 theorems, core axioms only | `.raven/diagram-interleave-verify-interleave-proof.log` |
| Pre-fix Metal tests | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/diagram_view -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/diagram-view-verify-pre-tests` | `-vet`, `MTL_DEBUG_LAYER=1`, bad-memory fail | 0 | 62/62 passed, 0 leaks | `.raven/diagram-interleave-verify-pre-tests.log` |
| Post-fix Metal tests | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/diagram_view -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/diagram-view-verify-tests` | `-vet`, `MTL_DEBUG_LAYER=1`, bad-memory fail | 0 | 62/62 passed, 0 leaks, 0 BGRA diffs | `.raven/diagram-interleave-verify-tests.log` |
| Benchmark build | `mise exec -- odin build odin/diagram_view/bench_interleave -vet -o:speed -out:.raven/diagram-interleave-verify-bench` | `-vet -o:speed` | 0 | Clean release build; verified stack frames via `otool -tv` | `.raven/diagram-interleave-verify-bench-build.log` |
| Benchmark Metal validation | `env MTL_DEBUG_LAYER=1 .raven/diagram-interleave-verify-bench --warmup 2 --pairs 6` | `MTL_DEBUG_LAYER=1` | 0 | 8/8 `[BGRA=OK]`, `0/0/0 peak=0B bad=0`, 0 diagnostics | `.raven/diagram-interleave-verify-bench-validate.log` |
| Independent AB/BA Run 1 | `env MTL_DEBUG_LAYER=0 .raven/diagram-interleave-verify-bench --warmup 30 --pairs 120 --raw-dir .raven/raw-verify-run1` | `MTL_DEBUG_LAYER=0` | 0 | 8/8 `[BGRA=OK]`, 960 pairs, 4/8 gates failed | `.raven/diagram-interleave-verify-timing-run1.log` |
| Independent AB/BA Run 2 | `env MTL_DEBUG_LAYER=0 .raven/diagram-interleave-verify-bench --warmup 30 --pairs 120 --raw-dir .raven/raw-verify-run2` | `MTL_DEBUG_LAYER=0` | 0 | 8/8 `[BGRA=OK]`, 960 pairs, 5/8 gates failed | `.raven/diagram-interleave-verify-timing-run2.log` |
| Final `mise run test:diagram-view` | `mise run test:diagram-view` | `-vet`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` + both Lean proofs | 0 | 62/62 tests + `Paint.lean` (243/95) + `Interleave.lean` (282/148) | `.raven/diagram-interleave-verify-mise-test.log` |
| Final `Interleave.lean` proof | `mise exec -- .raven/raven lean prove odin/diagram_view/Interleave.lean` | Lean 4.36.0 via Raven | 0 | 282 decls, 148 theorems, core axioms only | `.raven/diagram-interleave-verify-final-interleave-proof.log` |
| Final Metal validation tests | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/diagram_view -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/diagram-view-verify-final-tests` | `-vet`, `MTL_DEBUG_LAYER=1`, bad-memory fail | 0 | 62/62 passed, 0 leaks, 0 BGRA diffs | `.raven/diagram-interleave-verify-final-tests.log` |
