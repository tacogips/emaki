# Diagram Geometry Port Review (`odin/diagram`) — R2

## Verdict: **APPROVED**

All blocking R1 defects are resolved and independently verified in the foreground against the current files:

- **48/48** Odin tests (`diagram_test.odin`: 32, `oracle_test.odin`: 8, `alloc_test.odin`: 6, `standalone_test.odin`: 2) compile cleanly with `-vet` and pass with zero leaks and zero bad frees across default, `-o:speed`, and `-disable-assert` builds.
- `mise run test:diagram` passes with exit `0` (48/48 tests + Lean proof & axiom audit).
- `.raven/raven lean prove odin/diagram/proofs/Geometry.lean` passes with exit `0` (`113 declarations, 95 theorems`, standard axioms `propext`/`Classical.choice`/`Quot.sound` only; zero `sorry`, zero new axioms, zero deprecated `if_pos`/`if_neg`).
- Standalone `Spatial_Index`-driven `hit_test_point` and `marquee_select` (`hit_test.odin:317-452`) match `.raven/emaki-baseline/crates/emaki-diagram-core/src/hit_test.rs:95-175` and `design.md:49-50`, keeping the caller-supplied index authoritative while preserving `Prepared_Scene` as the zero-allocation hot path.
- R1's 1,667/1,667 byte-for-byte Rust-vs-Odin differential check (`.raven/review-rust-diff.log`) remains valid: `fixed.odin`, `camera.odin`, `port.odin`, `model.odin`, `shape.odin`, `eval.odin`, and `routing.odin` were unchanged in R2, and `spatial.odin` changed only invalid reversed-rectangle and `i32` bucket-overflow guards.

Only minor non-blocking follow-ups remain (updating the R2 verification status notes in `tests.md`/`implementation.md` after this shell-verified run, plus optional extra coverage items listed below).

No source, test, proof, doc, or build files were modified during this review (only `odin/diagram/review.md` and `.raven/review-r2-*.log` were written).

---

## R2 Verification Evidence

All checks were run in the foreground to terminal exit from the repository root, with complete logs saved under `.raven/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Mise diagram task | `mise run test:diagram` | `0` | 48/48 tests (`462.271ms`) + Lean axiom audit passed (`10.23s`) | `.raven/review-r2-mise-test-diagram.log` |
| Static check / vet | `mise exec -- odin check odin/diagram -no-entry-point -vet` | `0` | Clean (0 errors, 0 warnings) | `.raven/review-r2-odin-check.log` |
| Odin tests (default, `-vet`) | `mise exec -- odin test odin/diagram -vet -out:.raven/diagram-test` | `0` | 48/48 passed (`341.39ms`), 0 leaks, 0 bad frees | `.raven/review-r2-odin-test.log` |
| Odin tests (`-o:speed`, `-vet`) | `mise exec -- odin test odin/diagram -vet -out:.raven/diagram-test-speed -o:speed` | `0` | 48/48 passed (`130.414ms`), 0 leaks, 0 bad frees | `.raven/review-r2-odin-test-speed.log` |
| Odin tests (`-disable-assert`, `-vet`) | `mise exec -- odin test odin/diagram -vet -out:.raven/diagram-test-noassert -disable-assert` | `0` | 48/48 passed (`420.613ms`), 0 leaks, 0 bad frees | `.raven/review-r2-odin-test-noassert.log` |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/diagram/proofs/Geometry.lean` | `0` | `axiom audit ok: odin/diagram/proofs/Geometry.lean (113 declarations, 95 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/review-r2-lean-prove.log` |

Carry-forward R1 evidence (unchanged modules):
- Independent compiled Rust-vs-Odin differential check: `1,667 / 1,667` rows identical (`0` diffs across 300 camera rows, 300 port rows, 966 formula rows, and 101 seed-7 spatial queries; `.raven/review-rust-diff.log`).

---

## Evaluation of R1 Findings

### 1. [Medium → **RESOLVED**] Standalone `Spatial_Index`-driven `hit_test_point` and `marquee_select`

- **Files audited**: `odin/diagram/hit_test.odin:317-452`, `odin/diagram/standalone_test.odin:1-67`, vs `.raven/emaki-baseline/crates/emaki-diagram-core/src/hit_test.rs:94-175`.
- **Parity**:
  - `marquee_select` (`hit_test.odin:436-452`) is `proc "contextless"` (zero allocations), queries the caller's `Spatial_Index` in ascending `(z, id)` order, filters for visible elements in `scene_id` via `find_scene_element`, returns borrowed document IDs, and follows the caller-buffer `(count, .Insufficient_Space)` protocol.
  - `hit_test_point` (`hit_test.odin:373-431`) queries the caller's `Spatial_Index` with `HIT_SLOP_PX / rmax(zoom, 0.000001)`, walks candidates in descending `(z, id)` order, tests the first visible matching scene element (`evaluate_shape` / `fallback_shape` in `.Local_Only` mode, matching Rust `find`), then falls through to the first matching scene connector with that ID (lazily building visible scene obstacles and routing on demand with `rmax(slop, stroke_width / 2.0)` tolerance).
- **Ownership & memory safety**:
  - `Hit_Scratch` (`hit_scratch_init` / `hit_scratch_destroy`) records its allocator and reuses `es`, `obstacles`, and `route` buffers.
  - Each candidate's transient `Evaluated_Shape` is destroyed before returning or advancing (`hit_test.odin:405`), and OOM inside `evaluate_shape` / `fallback_shape` already unwinds `&ev`. OOM inside `hs.obstacles` / `hs.route` leaves `hs` valid for `hit_scratch_destroy` without leaks.
- **Verification**: `hit_standalone_index_is_authoritative` (`standalone_test.odin:8-67`) passes under `-vet` and Odin's tracking allocator, proving authoritative custom index bounds, scene isolation, hidden exclusion, `.Insufficient_Space`, and on-demand connector routing.

### 2. [Medium → **PARTIALLY RESOLVED; REMAINDER NON-BLOCKING (Low)**] Docs and test coverage

- **Resolved in R2**:
  - Removed the false `mise.toml` exclusion claim and the stale *"Geometry.lean has not been checked"* claim from `tests.md` and `implementation.md`.
  - Added `spatial_rebuild_and_reversed_cells` (`standalone_test.odin:70-96`) covering `index_rebuild` and reversed-rectangle `cells_for`.
  - All 48 tests and Lean proof audit have now been executed and verified in R2 (see Verification Evidence table above).
- **Remaining non-blocking items (downgraded to Low)**:
  - See Low Findings 1 and 2 below.

### 3. [Low → **MOSTLY RESOLVED**] Minor defensive edge cases

- `cells_for` (`spatial.odin:94`): now guards `if rg.x1 < rg.x0 || rg.y1 < rg.y0 {return {}, false}`, eliminating the `w = 0` underflow/invalid-range edge case, tested in `standalone_test.odin:94-95`. (Tiny nit: a same-cell reversed rect such as `min_x = 10, max_x = 5` still yields `x0 = x1 = 0` if `cells_for` is called directly without `rect_valid`; internal callers guard `rect_valid` first.)
- `cells_stage` (`spatial.odin:372`) & `index_upsert` (`spatial.odin:452`): now guards `len(idx.buckets) + len(cells) >= int(max(i32)) - 2` returning `.Overflow` and propagates `cst` instead of mapping to `.Out_Of_Memory`.
- `scene_build` (`hit_test.odin:155`), `hit_selection_handles` (`hit_test.odin:518`), and `snap_port` (`hit_test.odin:559`): preconditions are now explicitly documented.
- `rem_euclid_f64` (`fixed.odin:110-114`): intentionally deferred (`x - m * math.trunc(x / m)` vs `math.mod(x, m)` only differs for `|x/m| > 2^52`).

### 4. [Low → **RESOLVED**] `Geometry.lean` `truncDiv` docstring

- `odin/diagram/proofs/Geometry.lean:384-385` now explicitly documents the positive-divisor precondition (`0 < d`, matching clamped positive `zoom`) and notes that it is not `Int.tdiv` for `d <= 0`.
- Re-verified with `.raven/raven lean prove odin/diagram/proofs/Geometry.lean` (exit `0`, `113 declarations, 95 theorems`, standard axioms only).

---

## Non-Blocking Follow-Ups (Low)

1. **Refresh R2 status notes in `tests.md` and `implementation.md`** (`odin/diagram/tests.md:3-14`, `odin/diagram/implementation.md:89-90, 115-119`):
   - Both files were written before shell execution was available in R2, so `tests.md` still says `46 native tests`, `94 theorems`, and `standalone_test.odin (R2, not yet compiled or run)`, and `implementation.md` marks R2 changes as unverified.
   - Update them to reflect the verified R2 run: **48/48** native tests (`-vet`), **95 theorems** (`113 declarations`), exit `0`, referencing `.raven/review-r2-mise-test-diagram.log` (or a fresh `mise run test:diagram` log).
2. **Optional additional test coverage** (`alloc_test.odin`, `diagram_test.odin`, `oracle_test.odin`):
   - Code inspection confirms clean parity and leak-free OOM unwind across all four paths, but direct tests remain nice-to-have for:
     - `index_rebuild` and `hit_test_point` OOM injection under `Fail_Alloc`.
     - `.Full`-mode `evaluate_shape`/`fallback_shape`, `drag_adjust_handle`, and `scratch_ensure` OOM injection.
     - Multi-contour filled-path holes (even-odd parity cancellation) and curved-path (`Quad_To`/`Cubic_To`/`Arc_To`) hit testing in `hit_test_element`.
     - Including the 966-row `diagram_formula` generator from `tests/lean_oracle_math.rs` inside `oracle_test.odin` (already independently verified `966/966` vs compiled Rust in R1).
3. **Minor nits** (`fixed.odin:110-114`, `spatial.odin:83-96`):
   - `rem_euclid_f64` could switch to `math.mod(x, m)` for exact `fmod` behavior above `|x/m| > 2^52`.
   - `cells_for` could check `!rect_valid(r)` up front if callers should also reject same-cell reversed rectangles (`min_x > max_x` within one 256-unit cell), and fix the missing space in `w :=u128(...)` at `spatial.odin:95`.
