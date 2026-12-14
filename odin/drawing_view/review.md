# Drawing Canvas Metal Painter Review (`odin/drawing_view`)

## Verdict: **CHANGES REQUIRED**

Every existing check, proof, model replay, and real-Metal test passes cleanly on native macOS (`Apple M4`, `Metal 4`, `odin dev-2026-12-nightly:709b1cf`), with 34/34 Odin tests passing in both `-debug` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, 0 leaks, 0 bad frees, axiom-clean Lean proofs (`63 declarations, 53 theorems`), and 100+3 Quint ITF traces replaying cleanly against the production lifecycle reducer.

However, independent source review against `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/draw_canvas.rs`, [design.md](design.md), and the pinned Gekko contracts found **two High** finite-domain defects and **two Medium** contract/coverage gaps that must be fixed before approval.

No code, test, proof, model, `mise.toml`, or git state was modified during this review. Only this file ([review.md](review.md)) and verification logs/artifacts under `.raven/` were written.

---

## Independent Verification Evidence

All commands were executed in the foreground from the repository root on `Apple M4` (`Metal 4`) with `odin version dev-2026-12-nightly:709b1cf` (`.raven/drawing-view-review/env.log`). Every command ran to terminal exit `0`:

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Static check (`drawing_view`) | `odin check odin/drawing_view -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/drawing-view-review/odin-check.log` |
| Static check (`lifecycle`) | `odin check odin/drawing_view/lifecycle -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/drawing-view-review/odin-check-lifecycle.log` |
| Native tests (`-debug`, `-vet`, bad-memory fail) | `odin test odin/drawing_view -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-debug` | `0` | 34/34 passed (`1.145s`), 0 leaks, 0 bad frees, seed `209304519903335` | `.raven/drawing-view-review/odin-test-debug.log` |
| Native tests (`-o:speed`, `-vet`, bad-memory fail) | `odin test odin/drawing_view -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-speed` | `0` | 34/34 passed (`144.487ms`), 0 leaks, 0 bad frees, seed `209343984628432` | `.raven/drawing-view-review/odin-test-speed.log` |
| Lean 4 proof & axiom audit | `.raven/raven lean prove odin/drawing_view/Paint.lean` | `0` | `axiom audit ok` (`63 declarations, 53 theorems`, only `propext`/`Classical.choice`/`Quot.sound`) | `.raven/drawing-view-review/lean-prove.log` |
| Quint type/syntax check | `.raven/raven quint check odin/drawing_view/frame.qnt` | `0` | Clean | `.raven/drawing-view-review/quint-check.log` |
| Replay build (`-debug`) | `odin build odin/drawing_view/replay -debug -vet -vet-packages:main -out:.raven/drawing-view-replay-debug` | `0` | Clean | `.raven/drawing-view-review/replay-build-debug.log` |
| Replay build (`-o:speed`) | `odin build odin/drawing_view/replay -o:speed -vet -vet-packages:main -out:.raven/drawing-view-replay-speed` | `0` | Clean | `.raven/drawing-view-review/replay-build-speed.log` |
| Quint deterministic `_run$` traces | `quint test odin/drawing_view/frame.qnt --match '_run$' --backend typescript --seed=12345 --out-itf ".raven/drawing-view-traces/{test}.itf.json"` | `0` | 3/3 passed (`lifecycle_run`, `failure_run`, `overlap_run`) | `.raven/drawing-view-review/quint-runs.log` |
| Deterministic replay (`-debug` & `-o:speed`) | `.raven/drawing-view-replay-{debug,speed} .raven/drawing-view-traces/*_run.itf.json` | `0` / `0` | `Replayed 3 traces (drawing_view) leaks=0 bad_frees=0` (both builds) | `.raven/drawing-view-review/replay-runs-debug.log`, `.raven/drawing-view-review/replay-runs-speed.log` |
| Raven Quint invariant + replay | `RAVEN_RUNNER=odin/drawing_view/replay .raven/raven quint test odin/drawing_view/frame.qnt safe 100 60 12345` | `0` | `[ok] No violation found`, `Replayed 100 traces (drawing_view) leaks=0 bad_frees=0`, seed `12345` | `.raven/drawing-view-review/raven-quint-test.log` |

---

## Blocking Findings

### 1. [High] Missing 65536 physical-pixel bound on text placement (`build.odin:432-513`)

- **Requirement ([design.md](design.md#L166-L170))**:
  > "Bound projected path points, **text placement** and effective stroke width to 65536 physical pixels in magnitude per axis before Gekko preparation. ... Reject unsupported crossing geometry intact."
- **What happens now**:
  - `build_text` ([build.odin](build.odin#L432-L472)) and `build_line` ([build.odin](build.odin#L475-L513)) never call `phys_ok` on the projected pen origin `o`, line `top`, or `baseline`, nor `derived_ok` on `lh`, `top`, or `baseline`.
  - **Violation 1 (exceeds 65536 physical pixels)**: A crossing label such as `d.Text{origin = {-100000, 10}, w = 100050, h = 20, label = "Hello"}` at `zoom = 1`, `scale = 1` passes `validate_scene`, has non-empty intersection with `g.eff`, and enters `build_line` with `pen_x = -99996`, exceeding `MAX_PHYSICAL_COORD` (`65536`) without returning `.Limit`.
  - **Violation 2 (accepted `frame_prepare` fails at `frame_encode`)**: With `d.Text{origin = {-2000000, 0}, w = 2000010, h = 10, label = "A"}` at `zoom = 100` (`size = 1400 <= text.MAX_FONT_SIZE`), `scale = 8` (`target.logical = {100, 70}`, `target.pixels = {800, 560}`), all geometry and scene validations pass (`origin.x = -2e6`, `origin.x + w = 10`, both within `2^24`). `build_line` shapes, rasterizes, uploads a Metal texture, and publishes `text.Draw{baseline = {-199999996, ...}}`, so **`frame_prepare` returns `.None`**. On `frame_encode`, `text.validate_draws` -> `plan_draw_with_clip` ([vendor/gekko/text/painter.odin](../../vendor/gekko/text/painter.odin#L418-L421)) computes `abs(px) ≈ 1.6e9 >= 1.0e9` and returns `.Bad_Input`, causing **`frame_encode` to fail with `Error.Text`** on a `.Ready` frame.
- **Actionable fix**:
  - In `build_text` / `build_line`, validate `derived_ok(lh)`, `derived_ok(top)`, and `phys_ok(g, {o.x, top})` before calling `text.line_init` / `text.rasterize`, and validate `derived_ok(baseline)` and `phys_ok(g, {pen_x, baseline})` before `text.upload` / appending `text.Draw`, returning `.Limit` on any violation.
  - Add native tests covering crossing `d.Text` labels whose projected pen/baseline exceeds `65536` physical pixels (including a `> 1e9` physical-pixel case at high zoom/scale), asserting `frame_prepare` returns `.Limit` and preserves the prior slot untouched.

### 2. [High] `viewport`, `clip`, and `d.Text` width/height components are not bounded by `2^24` (`geometry.odin:139-148`, `build.odin:93-98`)

- **Requirement ([design.md](design.md#L164-L166))**:
  > "Bound absolute viewport and clip components and far edges, pan, world components and text far edges by 2^24 before projection."
- **What happens now**:
  - `validate_rect` ([geometry.odin](geometry.odin#L139-L148)) checks `check_coord_f64` on `r.x`, `r.y`, `r.x + r.width`, and `r.y + r.height`, but only calls `check_f64` (not `check_coord_f64`) on `r.width` and `r.height`. A rectangle `{x = -16777216, y = 0, width = 33554432, height = 10}` has `width = 2^25 > 2^24` yet passes with `Error.None` because `x + width = +2^24`.
  - `validate_kind` for `d.Text` ([build.odin](build.odin#L93-L98)) has the identical gap: `k.w` and `k.h` are only checked with `check_f32`, not `check_coord_f32`, so `d.Text{origin = {-16777216, 0}, w = 33554432, h = 10, label = "x"}` (and `origin = {16777216, 0}, w = -33554432`) bypasses the `2^24` component ceiling.
  - Related precedence mismatch in `validate_geometry` ([geometry.odin](geometry.odin#L178-L181)): the comment states `"Application ceilings after every input is known to be a valid scalar"`, but `validate_rect(in_.viewport)` enforces `MAX_ABS_COORD` (`Limit`) before `in_.clip` is checked for `NaN`/subnormal/negative extent (`Bad_Input`).
- **Actionable fix**:
  - Check `abs(r.width) <= MAX_ABS_COORD` and `abs(r.height) <= MAX_ABS_COORD` in `validate_rect`, and check `check_coord_f32(k.w)` and `check_coord_f32(k.h)` in `validate_kind(d.Text)`.
  - Separate scalar/sign checks (`Bad_Input`) from `MAX_ABS_COORD` checks (`Limit`) in `validate_rect` / `validate_geometry` so all `Bad_Input` checks run before any `Limit` return.
  - Add boundary unit tests for `x = -2^24, width = 2^25` on `viewport`, `clip`, and `d.Text`, plus mixed `Limit` + `Bad_Input` precedence.

### 3. [Medium] Frozen public API leak: `Storage` is exported instead of `@(private)` (`types.odin:108-111`)

- **Requirement ([design.md](design.md#L27,L77))**:
  > "No other exported surface or foreign ABI."
  > "`Storage` is package-private. Callers zero-initialize each slot, never inspect or copy its internals and treat submissions as opaque."
- **What happens now**:
  - `Storage` ([types.odin](types.odin#L108-L111)) is declared without `@(private)`, exporting `Storage` (and its fields `slot: lc.Slot` and `payload: Payload`) as part of the package's public surface.
  - Note that Odin allows a public struct to hold a field of a `@(private)` type (see `odin/drawing/drawing.odin:136-157`, where `@(private) Store` is the field type of `Canvas_Doc.store`).
- **Actionable fix**:
  - Add `@(private)` to `Storage` in [types.odin](types.odin#L108). Verify all four frozen procedures (`frame_prepare`, `frame_encode`, `frame_done`, `frame_destroy`) and five frozen types (`Error`, `Painters`, `Prepare_Input`, `Frame`, `Submission`) remain the sole exported symbols.

### 4. [Medium] Gaps against the Native Acceptance Matrix (`design.md:273-282`)

The existing 34 tests are well-structured and catch real GPU bugs, but several explicitly required matrix cases have no test yet:

1. **Order — text interleaved between paths ([design.md](design.md#L277))**: No GPU test overlaps `path -> text -> path` on the same pixels to verify text paints over an earlier path and a later path paints over text (exercising `.Paths -> .Sprites -> .Paths` z-order). `narrow_box_clips_all_sides_and_scissor_is_restored` ([native_test.odin](native_test.odin#L215-L218)) only draws a non-overlapping distant rect after text. Similarly, preview overlap over both a shape and a selection outline is untested.
2. **Labels — left/top clipping and baseline-outside-clip ([design.md](design.md#L136,L279))**: `narrow_box_clips_all_sides_and_scissor_is_restored` places text at the top-left of its box, so only right and bottom overflow are clipped; no test slices the clip across the left or top edge of glyphs or places a line's baseline outside `text.Draw.clip` while visible ink stays inside.
3. **Lifetime — real `drawing_input.Controller` destruction with `Freehand` preview ([design.md](design.md#L280))**: `payload_survives_document_and_preview_mutation` ([native_test.odin](native_test.odin#L275-L303)) passes a value-only `d.Line` preview rather than a live `drawing_input.Controller` producing a `Pen`/`Freehand` preview (whose `points` slice borrows controller-owned storage), leaving controller teardown after `frame_prepare` untested.
4. **Failure — attachment/encoder preflight negatives, OOM error-code check, and late-error retirement ([design.md](design.md#L281))**:
   - `preflight_failures_leave_ready_slot_and_encoder_untouched` ([native_test.odin](native_test.odin#L471-L532)) omits nil `enc`, wrong pixel format (e.g. `.RGBA8Unorm`), missing `.RenderTarget` usage, and non-2D texture checks.
   - `allocator_failure_at_every_stage_preserves_prior_frame` ([native_test.odin](native_test.odin#L448-L457)) verifies slot preservation on failure but never asserts `e == .Allocation`.
   - Late-error retirement (`frame.odin:113-117`, where `emit` fails after `lc.step` enters `.Held`, restores full scissor, returns a nonzero `Submission` alongside the error, and requires `frame_done`) is covered in `frame.qnt` but has no native test.
5. **Numeric & ceilings — fractional/rounded scale on GPU and remaining caps ([design.md](design.md#L282))**:
   - All GPU pixel tests run only at integer scales `{1, 2}`; none exercises a rounded/anisotropic backing size (e.g. `logical = {100.4, 70.2}`, `pixels = {201, 141}`) across quads, paths, and text together.
   - Exact cap / cap+1 tests are missing for `MAX_COMMANDS` (1048576), `MAX_COMMANDS_PER_PATH` (65536), `MAX_TEXT_LINES` (4096), `MAX_GRID_CANDIDATES` (262144 through `frame_prepare`), and `MAX_RETAINED_BYTES` (256 MiB via a hook).
   - `grid_matches_independent_loop` ([gpu_test.odin](gpu_test.odin#L79-L85)) has no case where a grid dot lands strictly on `x == viewport.width` (or `y == viewport.height`) while `clip` extends past the viewport.

- **Actionable fix**: Add targeted native/CPU tests covering each item above at 1x and 2x (plus one fractional-scale GPU case).

---

## Functional Parity, Invariants, Proof & Ownership Audit

### Verified Against Sources (Passing)

- **Canvas parity with `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/draw_canvas.rs` (lines 254-423)**:
  - Grid spacing `max(24z, 8)`, Euclidean phase `rem_euclid(-pan * z, step)`, x-outermost/y-innermost emission, `1.5 × 1.5` quad size, straight RGBA `(0.22, 0.27, 0.36, 0.45)`, no background clear: **matches**.
  - Single pass over `d.shapes(doc)` in z-order (after validation pass), no whole-document copy, no sort by ID/color/pipeline, source-over straight RGBA, `paths.stroke_style(max(1, width * z))` (butt caps, miter joins limit 4): **matches**.
  - Shape geometry: `Freehand` open polyline (skipped below 2 points), `Rect` normalized corners with optional fill quad before closed outline, `Ellipse` stroke-only (fill ignored) with midpoint, half-axes floored at `1.0`, 28 equal segments open path, `Line` single segment, `Arrow` three subpaths in one stroke with `head_len = 10`, spread `±0.45`, zero-delta angle `0`: **matches**.
  - Selection outline immediately after exact `u64` `doc.selected_id` match, `d.bbox` padded by `4` world units, width `1.5` logical points (not zoomed), `(235, 203, 139, 255) / 255`; preview painted last with supplied stroke/width and no fill/selection; cancellation drops preview on next prepare: **matches**.
  - Persisted `Text`: explicit intersection with `eff`, fill ignored, stroke RGBA, system UI font (`""`), `14z` point size, `18z` line height, left-aligned at `o.x`, hard-break splitting consuming CRLF once, blank lines advancing, embedded NUL preserved, whole-line `text.line_init` + `text.baseline_y` + `text.rasterize` + `text.upload`, explicit `text.Draw.clip`: **matches** (subject to Findings 1 & 2).
- **Ownership, Metal lifetime, and borrowed encoder**:
  - `allocator` is threaded through every dynamic array, `b.cmds`, `paths.Prepared`, `paths.prepare`, `text.line_init`, `text.rasterize`, and `text.Sprite`; `payload_release` unwinds partial candidates on every error path (verified by the 600-step OOM sweep in `native_test.odin` with `fa.live == 0`).
  - `frame_encode` makes zero application allocations (verified with `fail_at = 1`), validates painters/target/device/attachment/ranges/quads/`paths.validate_draws`/`text.validate_draws` before any encoder setter, establishes full scissor before quads, restores full scissor on normal and error exits, and never opens/ends/commits/waits/reads back.
  - `frame_prepare`, `frame_encode`, `frame_done`, and `frame_destroy` signatures match the frozen declarations in [design.md](design.md#L41-L74) exactly.
- **Proof & model correspondence**:
  - **Formally proved in [Paint.lean](Paint.lean)** (exact `Int`/`Nat` arithmetic, 0 `sorry`, standard axioms only): 3-way and 4-way nested half-open intersection (`inter3_mem`, `nested_text_mem`, `inter_disjoint`, `inter_empty_input`, `inter_nonempty`), clamped ceiling pixel-center mapping (`pixEdge_range`, `pixEdge_le_iff`, `span_exact`, `span_ordered`), Euclidean phase (`phase_range`, `phase_congruent`), grid index interval/count/padding/recheck (`grid_index_iff`, `grid_count_le`, `pad_superset`, `pad_count`, `recheck_sound`), checked integer guards (`addOk_iff`, `mulOk_iff`), and exactness/fit bounds (`projection_exact`, `physical_fits`). Floating-point rounding and native rendering are explicitly outside Lean scope and verified separately by `cpu_test.odin`, `differential_test.odin` (4000 exact-tick oracle cases), and Metal readback tests.
  - **Model-checked & replayed in [frame.qnt](frame.qnt) + [lifecycle/lifecycle.odin](lifecycle/lifecycle.odin) + [replay/main.odin](replay/main.odin)**: independent invariants (`inv_slots`, `inv_other`, `inv_serial`, `inv_atomic`, `inv_ticket`, `inv_held`, `inv_done`, `inv_prepare`, `inv_destroy`), 2-slot model, bounded ceiling `CEIL = 3`, typed replay driving `lc.step` solely from decoded inputs and checking all observables and `slot_consistent`. Note that `frame.odin` invokes `lc.step` before `emit` (passing `late = .None`) and returns `(sub, e)` directly on an `emit` error while already `.Held`, preserving the same post-state and return contract as the model's `late` parameter. Actual GPU command-buffer completion stays outside replay scope and is verified by `native_test.odin`.

---

## Non-Blocking Observations (Low)

1. **Symmetric painter readiness check ([build.odin](build.odin#L520-L528))**: `painters_ready` checks `r.pipeline == nil` and `tp.pipeline == nil`, but omits `pp.pipeline == nil`. Currently caught later as `.Not_Ready` inside `paths.prepare` / `paths.validate_draws`; adding `|| pp.pipeline == nil` makes `painters_ready` consistent across all three painters.
2. **Unused test hook field ([types.odin](types.odin#L181))**: `Test_Hooks.fail_stage` is never referenced anywhere in the package (`native_test.odin` uses `Fail_Alloc` instead). Remove it if unused.
3. **Dead guard & uncapped off-canvas rect quads ([build.odin](build.odin#L318-L320,L456))**:
   - In `build_text:456`, `if o.x - size >= box.x1 {return .None}` is dead code because `box` is the non-empty intersection of `[o.x, far.x)` with `g.eff`, so `o.x <= box.x0 < box.x1` and `size > 0` always hold.
   - In `build_kind(d.Rect):318-320`, `push_quad` emits a quad even when `[p0, p1)` is wholly disjoint from `b.g.eff` (unlike `path_stroke` and `build_text`). While `metal.quad_pixel_box` skips it at encode time, culling off-canvas fills in `push_quad` avoids pointless `.Quads` ranges that split adjacent `.Paths`/`.Sprites` ranges and mark otherwise empty frames non-empty.
4. **Refresh stale documentation ([implementation.md](implementation.md#L9-L17), [tests.md](tests.md#L3-L10))**: Both files still report that nothing was compiled or run during the earlier blocked turns. Update them once the blocking findings above are addressed and re-verified.

---

# Round 2 Review (`odin/drawing_view`)

## Round 2 Verdict: **CHANGES REQUIRED**

Both Round 1 **High** blockers (Findings 1 and 2) are resolved and verified on native macOS (`Apple M4`, `Metal 4`, `MTL_DEBUG_LAYER=1`, `odin dev-2026-12-nightly:709b1cf`), and both `mise run test:drawing-view` (including `tests/drawing_roundtrip`, 35/35 debug and speed Odin tests with bad-memory fail, `Paint.lean`, and 100+3 Quint ITF replays) and `mise run test:drawing-window` (47/47 debug and speed tests plus `Window.lean` and app build) pass with exit `0` and 0 leaks.

However, **two Medium blockers** prevent approval:
1. Splitting `validate_rect` in Round 2 introduced a **new frozen public API leak** (`validate_rect_scalars` in [geometry.odin](geometry.odin#L138) is missing `@(private)`).
2. **Round 1 Blocker 4 (Native Acceptance Matrix test gaps)** remains wholly open because the implement/test workers could not run `odin`/`mise` to add and verify the missing GPU and ceiling tests.

No code, test, proof, model, `mise.toml`, or git state was modified during this review. Only this file ([review.md](review.md)) and verification logs under `.raven/drawing-view-review-r2/` were written.

---

## Round 2 Independent Verification Evidence

All commands ran in the foreground from the repository root on `Apple M4` (`Metal 4`) with `odin version dev-2026-12-nightly:709b1cf` (`.raven/drawing-view-review-r2/env.log`). Every command exited `0`:

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Static check (`drawing_view`) | `odin check odin/drawing_view -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/drawing-view-review-r2/odin-check.log` |
| Static check (`lifecycle`) | `odin check odin/drawing_view/lifecycle -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/drawing-view-review-r2/odin-check-lifecycle.log` |
| Full `drawing_view` suite (`MTL_DEBUG_LAYER=1`) | `mise run test:drawing-view` | `0` | `drawing-roundtrip` debug+speed pass (1x `131072` B, 2x `524288` B); `drawing_view` debug 35/35 (`473.21ms`, seed `209949358921028`, 0 leaks) & speed 35/35 (`222.234ms`, seed `209960913127247`, 0 leaks); `Paint.lean` axiom audit ok (`63 declarations, 53 theorems`); `frame.qnt` check clean; 3 deterministic + 100 Raven Quint replays (`seed 12345`, `leaks=0 bad_frees=0`) | `.raven/drawing-view-review-r2/test-drawing-view.log` |
| Consumer verification (`drawing_window`) | `mise run test:drawing-window` | `0` | `build:drawing-window` clean; `Window.lean` axiom audit ok (`330 declarations, 205 theorems`); `drawing_window` debug 47/47 (`46.92ms`, seed `210332790499951`, 0 leaks) & speed 47/47 (`46.836ms`, seed `210379083344005`, 0 leaks) | `.raven/drawing-view-review-r2/test-drawing-window.log` |

---

## Round 1 Blocker Disposition

| Round 1 Finding | Status | Verification Notes |
| --- | --- | --- |
| **1. [High] Missing 65536 physical-pixel bound on text placement** | **RESOLVED** | [build.odin](build.odin#L456-L511) now enforces `derived_ok(lh)`, `phys_ok(g, o)`, `derived_ok(top)`, `phys_ok(g, {o.x, top})`, `phys_ok(g, {o.x, top + lh})`, and `phys_ok(&b.g, {pen_x, baseline})`, ensuring no `frame_prepare`-accepted `text.Draw` can trip `plan_draw_with_clip`'s `1e9` guard at `frame_encode`. Verified by `text_placement_is_bounded_at_scale_8_and_prepare_never_defers_to_encode` ([native_test.odin](native_test.odin#L595-L618)) and 4 new label rows in `numeric_boundaries_through_prepare` ([native_test.odin](native_test.odin#L654-L658)). |
| **2. [High] `viewport`, `clip`, and `d.Text` `w`/`h` unbounded by `2^24` & precedence** | **RESOLVED** | [geometry.odin](geometry.odin#L138-L157,L187-L190) separates scalar/sign (`Bad_Input`) checks from `2^24` (`Limit`) checks on all rect components and far edges; [build.odin](build.odin#L95-L96) bounds `d.Text` `w` and `h` with `check_coord_f32`. Verified by new assertions in [cpu_test.odin](cpu_test.odin#L119-L132,L230-L232). |
| **3. [Medium] Frozen public API leak (`Storage`)** | **PARTIALLY RESOLVED / REGRESSED** | `Storage` is now `@(private)` in [types.odin](types.odin#L108) and `odin/drawing_window` builds and passes cleanly against it, **but** Round 2 accidentally exported `validate_rect_scalars` in [geometry.odin](geometry.odin#L138). See Blocking Finding 1 below. |
| **4. [Medium] Native Acceptance Matrix test gaps** | **STILL OPEN** | No Round 1 matrix gap was added in Round 2 (acknowledged in [implementation.md](implementation.md#L25-L31)). See Blocking Finding 2 below. |

---

## Round 2 Blocking Findings

### 1. [Medium] Frozen public API leak: `validate_rect_scalars` is exported without `@(private)` (`geometry.odin:138`)

- **Requirement ([design.md](design.md#L27,L41-L74))**:
  > "No other exported surface or foreign ABI."
- **What happens now**:
  - Auditing all top-level declarations across non-test files (`types.odin`, `geometry.odin`, `build.odin`, `frame.odin`) shows 10 exported symbols instead of the 9 frozen ones: `validate_rect_scalars` at [geometry.odin](geometry.odin#L138-L145) is missing `@(private)`.
- **Actionable fix**:
  - Add `@(private)` above `validate_rect_scalars` in [geometry.odin](geometry.odin#L138) so the package exports strictly `{Error, Painters, Prepare_Input, Frame, Submission, frame_prepare, frame_encode, frame_done, frame_destroy}`.

### 2. [Medium] Native Acceptance Matrix test gaps remain open (`design.md:273-282`)

Every sub-item from Round 1 Blocker 4 still lacks test coverage:

1. **Order ([design.md](design.md#L277))**:
   - No GPU pixel test overlaps `path -> text -> path` on shared pixels to verify `.Paths -> .Sprites -> .Paths` z-order.
   - No GPU pixel test verifies a last preview overlapping both a shape and a selection outline.
2. **Labels ([design.md](design.md#L136,L279))**:
   - No GPU test clips across the left or top edge of glyphs, or places a line's baseline outside `text.Draw.clip` while visible glyph ink stays inside.
3. **Lifetime ([design.md](design.md#L280))**:
   - `payload_survives_document_and_preview_mutation` ([native_test.odin](native_test.odin#L275-L303)) still uses a value-only `d.Line` preview rather than a live `drawing_input.Controller` generating a `Pen`/`Freehand` preview (borrowing controller-owned `points` memory) whose controller is destroyed after `frame_prepare` and before `frame_encode`.
4. **Failure ([design.md](design.md#L281))**:
   - `preflight_failures_leave_ready_slot_and_encoder_untouched` ([native_test.odin](native_test.odin#L471-L532)) still omits nil `enc`, wrong pixel format (e.g. `.RGBA8Unorm`), missing `.RenderTarget` usage, and non-2D texture checks.
   - `allocator_failure_at_every_stage_preserves_prior_frame` ([native_test.odin](native_test.odin#L448-L457)) still does not assert `e == .Allocation` on injected failures.
   - Late-error retirement ([frame.odin](frame.odin#L113-L117): `emit` error after entering `.Held`, restoring full scissor, returning nonzero `Submission` alongside the error, requiring `frame_done`) still has no native test.
5. **Numeric & ceilings ([design.md](design.md#L282))**:
   - No GPU pixel test exercises a fractional/rounded anisotropic backing size (e.g. `logical = {100.4, 70.2}`, `pixels = {201, 141}`) across quads, paths, and text together.
   - Exact cap / cap+1 tests are still missing for `MAX_COMMANDS` (1048576), `MAX_COMMANDS_PER_PATH` (65536), `MAX_TEXT_LINES` (4096), `MAX_GRID_CANDIDATES` (262144 through `frame_prepare`), and `MAX_RETAINED_BYTES` (256 MiB via a private test hook).
   - `grid_matches_independent_loop` ([gpu_test.odin](gpu_test.odin#L79-L85)) still has no case where a grid dot lands strictly on `x == viewport.width` (or `y == viewport.height`) while `clip` extends past the viewport.

- **Actionable fix**: Add targeted CPU and 1x/2x (plus fractional-scale) GPU tests covering every item above, re-run `mise run test:drawing-view` and `mise run test:drawing-window`, and update [tests.md](tests.md) and [implementation.md](implementation.md) with the actual measured run results.

---

## Round 2 Non-Blocking Observations (Low)

1. **Avoid wasted sprite upload before `baseline` bound check ([build.odin](build.odin#L487-L511))**: `build_line` checks `phys_ok(&b.g, {pen_x, baseline})` after `text.rasterize` and `text.upload`. Computing and validating `baseline` immediately after `m := text.line_metrics(&line)` avoids unnecessary rasterization and GPU upload on `.Limit` (no leak today because `payload_release` unwinds it).
2. **Cull-vs-limit order on off-screen lower text lines ([build.odin](build.odin#L468-L469))**: `phys_ok(g, {o.x, top + lh})` runs before `if top + lh + size <= box.y0 || top - size >= box.y1 {continue}`, so an off-canvas lower line of an intersecting tall multi-line text box can trigger `.Limit` even though it would not be rasterized. Conservative and safe, worth confirming if intended.
3. **Carry-over Low items**:
   - Off-canvas `d.Rect` fill quad culling in `push_quad` ([build.odin](build.odin#L318-L320)).
   - Stale `NOT RUN` status in [tests.md](tests.md#L3-L10) and [implementation.md](implementation.md#L11-L12,L36-L41); also remove `Storage` from the "Frozen public declarations" row of [implementation.md](implementation.md#L47).

---

# Round 3 Review (`odin/drawing_view`)

## Round 3 Verdict: **APPROVED**

Both Round 2 **Medium** blockers are resolved and independently verified on native macOS (`Apple M4`, `Metal 4`, `MTL_DEBUG_LAYER=1`, `odin dev-2026-12-nightly:709b1cf`).

- **Frozen public API**: [geometry.odin](geometry.odin#L138-L139) marks `validate_rect_scalars` `@(private)`. Auditing every non-test file ([types.odin](types.odin), [geometry.odin](geometry.odin), [build.odin](build.odin), [frame.odin](frame.odin)) confirms strictly the 9 frozen exported declarations remain: `{Error, Painters, Prepare_Input, Frame, Submission, frame_prepare, frame_encode, frame_done, frame_destroy}`.
- **Native Acceptance Matrix**: All 13 new real-Metal GPU and ceiling tests in [acceptance_test.odin](acceptance_test.odin) and the strengthened `.Allocation` assertion in [native_test.odin](native_test.odin#L454) cover every open sub-item from Round 2 Blocking Finding 2 without deleting or weakening any of the 35 existing tests or loosening tolerances.
- **Full `drawing_view` gate green**: `mise run test:drawing-view` exits `0` with **48/48** Odin tests passing in both `-debug` (`473.842ms`) and `-o:speed` (`156.971ms`) under `Metal API Validation Enabled` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (0 leaks, 0 bad frees), `tests/drawing_roundtrip` passing at 1x and 2x (debug + speed), `Paint.lean` axiom-clean (`63 declarations, 53 theorems`), and 3 deterministic + 100 Raven Quint ITF traces replaying cleanly (`leaks=0 bad_frees=0`).
- **Consumer (`odin/drawing_window`) status**: `build:drawing-window` (`odin/drawing_window/app`), `Window.lean`, `odin test odin/drawing_window` debug (56/56, 0 leaks), and `odin test odin/drawing_window` speed (56/56, 0 leaks) all pass against `odin/drawing_view`. The full `mise run test:drawing-window` task exits `1` solely in an unrelated `odin/drawing_window/replay/replay_test.odin` step (which does not import `drawing_view`).

No code, test, proof, model, `mise.toml`, or git state was modified during this review. Only this file ([review.md](review.md)) and verification logs/artifacts under `.raven/drawing-view-review-r3/` were written.

---

## Round 3 Independent Verification Evidence

All commands were executed in the foreground from the repository root on `Apple M4` (`Metal 4`, macOS `26.5.2`) with `odin version dev-2026-12-nightly:709b1cf` (`.raven/drawing-view-review-r3/env.log`):

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Static check (`drawing_view`) | `odin check odin/drawing_view -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/drawing-view-review-r3/odin-check.log` |
| Static check (`lifecycle`) | `odin check odin/drawing_view/lifecycle -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/drawing-view-review-r3/odin-check-lifecycle.log` |
| Full `drawing_view` suite (`MTL_DEBUG_LAYER=1`) | `mise run test:drawing-view` | `0` | `drawing-roundtrip` debug+speed pass (1x `131072` B, 2x `524288` B); `drawing_view` debug 48/48 (`473.842ms`, seed `210994273098914`, 0 leaks) & speed 48/48 (`156.971ms`, seed `211001785480884`, 0 leaks); `Paint.lean` axiom audit ok (`63 declarations, 53 theorems`); `frame.qnt` check clean; 3 deterministic + 100 Raven Quint replays (`seed 12345`, `leaks=0 bad_frees=0`) | `.raven/drawing-view-review-r3/test-drawing-view.log` |
| Verbose test execution (`-debug`, `-vet`, bad-memory fail) | `odin test odin/drawing_view -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_LOG_LEVEL=debug -out:.raven/drawing-view-review-r3/drawing-view-verbose` | `0` | 48/48 passed (`1.666859s`, seed `211047822498207`, 0 leaks, 0 bad frees) | `.raven/drawing-view-review-r3/odin-test-verbose.log` |
| Consumer verification (`drawing_window`) | `mise run test:drawing-window` | `1` | `build:drawing-window` clean; `Window.lean` axiom audit ok (`330 declarations, 205 theorems`); `drawing_window` debug 56/56 (`37.159ms`, seed `211110348236875`, 0 leaks) & speed 56/56 (`38.212ms`, seed `211118554849712`, 0 leaks); `window.qnt` check clean; **failed only in unrelated** `odin/drawing_window/replay/replay_test.odin` (`test_slot_publication_and_reverse_completion`, `test_stroke_commit_undo_redo_counts` — package does not import `drawing_view`) | `.raven/drawing-view-review-r3/test-drawing-window.log` |

---

## Round 2 Blocker Disposition

| Round 2 Finding | Status | Verification Notes |
| --- | --- | --- |
| **1. [Medium] Frozen public API leak (`validate_rect_scalars`)** | **RESOLVED** | `@(private)` added at [geometry.odin](geometry.odin#L138-L139). Verified strictly 9 exported symbols across all non-test files. Production additions in Round 3 are limited to two zero-default fields on private `Test_Hooks` (`max_bytes` in [types.odin](types.odin#L185) / [build.odin](build.odin#L163) and `late_error` in [types.odin](types.odin#L186) / [frame.odin](frame.odin#L128-L131)). |
| **2.1. [Medium] Order: `path -> text -> path` & preview over shape + selection** | **RESOLVED** | Verified at 1x and 2x on real Metal by `path_text_path_overlap_keeps_submission_order` ([acceptance_test.odin](acceptance_test.odin#L66-L107), asserting `.Quads -> .Paths -> .Sprites -> .Paths` and `.Quads -> .Sprites -> .Paths` plus interior pixel readback) and `preview_overlaps_shape_and_selection_outline_last` ([acceptance_test.odin](acceptance_test.odin#L114-L143), asserting preview wins over both selection outline and fill while leaving distant outline/fill unchanged). |
| **2.2. [Medium] Labels: left/top clipping & baseline-outside-clip** | **RESOLVED** | Verified at 1x and 2x on real Metal by `glyph_ink_is_clipped_on_left_top_and_below_the_baseline` ([acceptance_test.odin](acceptance_test.odin#L183-L195)), checking zero ink outside clip, exact interior pixel equality with unclipped render, nonzero glyph ink, and actual cut across left/top/bottom edges (Japanese `"あいうえおかきくけこ"`), baseline below clip (`"HgあWy"`), and top-edge slice (`"HgあWy"`). |
| **2.3. [Medium] Lifetime: live `drawing_input.Controller` `Pen`/`Freehand` preview destroyed before encode** | **RESOLVED** | Verified at 1x and 2x on real Metal by `payload_survives_pen_controller_mutation_and_destruction` ([acceptance_test.odin](acceptance_test.odin#L202-L255)): drives a real `i.Controller` `.Pen` gesture producing a `d.Freehand` preview, cancels and overwrites controller buffer, destroys controller and document, zeroes preview, and verifies two subsequent encodes match identically with 0 leaks / 0 bad frees. |
| **2.4. [Medium] Failure: preflight negatives, OOM `.Allocation` check, late-error retirement** | **RESOLVED** | Verified by `encode_rejects_nil_encoder_and_bad_attachments_before_any_setter` ([acceptance_test.odin](acceptance_test.odin#L273-L326): nil `enc`, `.RGBA8Unorm`, missing `.RenderTarget`, `._2DArray`), `e == .Allocation` assertion in `allocator_failure_at_every_stage_preserves_prior_frame` ([native_test.odin](native_test.odin#L454)), and `late_emit_error_returns_live_ticket_that_frame_done_retires` ([acceptance_test.odin](acceptance_test.odin#L333-L370): `.Metal` + live nonzero `Submission`, `.Held`/`.Busy` enforcement, recorded partial work, `.Stale` wrong/duplicate serial, `.None` retirement, clean subsequent render). |
| **2.5. [Medium] Numeric & ceilings: fractional anisotropic GPU, exact caps, far-edge grid dot** | **RESOLVED** | Verified by `fractional_anisotropic_target_quads_match_the_oracle` & `fractional_anisotropic_target_paints_quads_paths_and_text_together` ([acceptance_test.odin](acceptance_test.odin#L385-L467): `100.4×70.2` on `201×141` covering quads, path coverage, and clipped `"Tx日本"` text), `grid_dot_on_far_viewport_edge_is_excluded` ([acceptance_test.odin](acceptance_test.odin#L474-L514): x/y/both edges and fractional phase 3.5 with wider clip at 1x/2x), `command_ceilings_are_inclusive` (`MAX_COMMANDS_PER_PATH`, `MAX_COMMANDS` isolating command cap from `MAX_INPUT_POINTS`), `text_line_ceiling_is_inclusive` (`MAX_TEXT_LINES` single & split), `grid_candidate_ceiling_is_inclusive_through_prepare` (`512×512 = 262144` vs `513×512`), and `retained_byte_ceiling_is_inclusive_and_failure_is_atomic` (`need - 1` atomic `.Limit` vs `need` `.None`). |

---

## Round 3 Non-Blocking Notes (Low)

1. **Refresh worker status docs**: [tests.md](tests.md) and [implementation.md](implementation.md) still contain `NOT RUN` notes from the approval-gated worker steps (and `implementation.md:47` still lists `Storage` in the public-declarations row); update them with the measured Round 3 run evidence when convenient.
2. **Unrelated `drawing_window/replay` failure**: When the coordinator runs both mise gates independently, note that `odin/drawing_window` itself builds and passes 56/56 debug and speed tests against `drawing_view`, while `odin/drawing_window/replay/replay_test.odin` currently fails 2 unrelated window-model replay tests (`test_slot_publication_and_reverse_completion`, `test_stroke_commit_undo_redo_counts`).
3. **Carry-over Round 2 Low observations** remain non-blocking (moving `baseline` check before `text.rasterize`/`text.upload` in `build_line`, off-canvas `d.Rect` fill quad culling in `push_quad`, and separate performance tuning pass).
