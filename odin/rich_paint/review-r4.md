# Independent Review (Round 4): `odin/rich_paint`

## Verdict: **Changes Requested**

Round 4 made real, solid progress on the Round 3 findings — the core implementation fixes for **R3-1** (submitted-frame write exclusion in `ledger.odin`, `atlas.odin`, `paint.qnt`, `replay/main.odin`), **R3-2** (system UI bold/italic/bold-italic face resolution in `raster.odin`), and **R3-3** (shared panel clip scissor in `plan.odin`) all compile cleanly with `-vet`, pass 66/67 Odin/Metal tests (including real two-in-flight-frames upload + readback under `MTL_DEBUG_LAYER=1` and all 4 system UI font variants at 1×/2×), pass Quint checking, 4/4 witness runs, 9/9 mutation rejections, 1000×60 invariant simulation, and 100×60 ITF replay on production `ledger.odin` with zero leaks/bad frees, and preserve downstream `odin/rich_editor` compatibility.

However, because the Round 4 implementer/tester turns had shell builds blocked, **two concrete blocking gate failures** remain in the tree, plus **one FFI-policy violation**, **the five still-open R3-4 acceptance-matrix test gaps**, and **remaining R3-5 proof/doc cleanup items**:

1. **Blocking (High) — Lean proof gate fails (`Paint.lean:603`):** `reset_implies_writable` uses `by_contra` (a Mathlib tactic unavailable in Raven's core Lean 4.36 environment), so `.raven/raven lean prove odin/rich_paint/proofs/Paint.lean` and `mise run test:rich-paint` fail with exit code 1.
2. **Blocking (High) — New Round 4 test fails across debug, `-o:speed`, and `MTL_DEBUG_LAYER=1` (`round4_test.odin:278`):** `whitespace_only_text_is_inkless_not_a_native_failure` fails with `expected ink_in(...) to be 0, got 40` (1×) and `got 160` (2×) because `default_params` leaves `cursor` opaque black and `rl.build` places a 2×20 default caret on the row.
3. **Medium — Redundant local CoreText `foreign` declaration (`raster.odin:17-26`):** `CTFontCreateCopyWithSymbolicTraits` is declared locally with `rawptr`/`u32` even though Odin's core binding already provides `CT.FontCreateCopyWithSymbolicTraits` (`core:sys/darwin/CoreText/CoreText.odin:485-486`).
4. **Medium — Five R3-4 acceptance-matrix test categories remain uncovered** (explicitly deferred in `implementation.md:228-230`).
5. **Low — Remaining R3-5 cleanup** (`atlas_write` upper-bound check, Lean lifting lemmas, `scissor_sets` telemetry in the warm/cold fixture log, stale Round 3 wording in `implementation.md`/`tests.md`).

---

## Independent Verification Evidence (Foreground Runs)

All checks were executed in the foreground from the repository root with complete stdout/stderr logs saved under `.raven/`. Toolchain observed: `odin version dev-2026-12-nightly:709b1cf`, `raven-cli 1`, `quint 0.35.0`.

| Check | Command | Exit | Log | Summary |
| --- | --- | --- | --- | --- |
| Package check (`-vet`) | `odin check odin/rich_paint -vet -no-entry-point` | `0` | `.raven/rich-paint-r4-check.log` | Clean (no warnings/errors) |
| Downstream API check | `odin check odin/rich_editor -no-entry-point` | `0` | `.raven/rich-paint-r4-rich-editor-check.log` | Clean against concurrent `rich_editor` integration |
| Lean proofs | `.raven/raven lean prove odin/rich_paint/proofs/Paint.lean` | **`1`** | `.raven/rich-paint-r4-lean.log` | **FAIL:** `Paint.lean:603:5: error: unknown tactic` (`by_contra`) |
| Quint typecheck | `.raven/raven quint check odin/rich_paint/paint.qnt` | `0` | `.raven/rich-paint-r4-quint-check.log` | Clean |
| Quint witness runs | `quint test odin/rich_paint/paint.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/rich-paint-r4-traces/{test}.itf.json'` | `0` | `.raven/rich-paint-r4-quint-runs.log` | 4/4 passing (`lifecycle_run`, `reset_run`, `write_run`, `poison_run`) |
| Replay build (scoped `-vet`) | `odin build odin/rich_paint/replay -vet -vet-packages:main,rich_paint -out:.raven/rich-paint-r4-replay` | `0` | `.raven/rich-paint-r4-replay-build.log` | Clean for `main` and `rich_paint` |
| Witness ITF replay | `.raven/rich-paint-r4-replay .raven/rich-paint-r4-traces/*_run.itf.json` | `0` | `.raven/rich-paint-r4-witness-replay.log` | Replayed 4 traces (`rich_paint`), `leaks=0`, `bad_frees=0` |
| Mutation tests | `python -B tests/rich_layout_oracle/paint_mutations.py .raven/rich-paint-r4-traces` | `0` | `.raven/rich-paint-r4-mutations.log` | Rejected all 9 altered paint states at expected transitions |
| Quint invariant run | `quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `.raven/rich-paint-r4-quint-run.log` | 1000 traces × 60 steps, no violation |
| Quint ITF replay | `RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345` | `0` | `.raven/rich-paint-r4-quint-replay.log` | Replayed 100 traces (`rich_paint`), `leaks=0`, `bad_frees=0` |
| Odin tests (`-debug`, tracked) | `odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r4-debug` | **`1`** | `.raven/rich-paint-r4-test-debug.log` | **FAIL:** 66/67 passed; `whitespace_only_text_is_inkless_not_a_native_failure` got 40 (1×) and 160 (2×) ink px; 0 leaks, 0 bad frees |
| Odin tests (`-o:speed`, tracked) | `odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r4-speed` | **`1`** | `.raven/rich-paint-r4-test-speed.log` | **FAIL:** 66/67 passed; same single failure; 0 leaks, 0 bad frees |
| Odin tests (`MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r4-mtl-debug` | **`1`** | `.raven/rich-paint-r4-test-mtl-debug.log` | **FAIL:** 66/67 passed with Metal API Validation Enabled; same single failure; 0 leaks, 0 bad frees |
| Mise gate | `mise run test:rich-paint` | **`1`** | `.raven/rich-paint-r4-mise.log` | `test:rich-layout` passed (85.41s); **`test:rich-paint` failed** on step 1 (`Paint.lean:603`) |

Measured metrics logged during the Metal test runs:
- Warm/cold Neon baseline fixture (`atlas_test.odin:694`, unchanged pixel hashes):
  - `1×`: `draws=45 flushes=1 regions=42 upload_bytes=31564 cold_allocs=154 warm2_allocs=0 hash=3fd7576d52feea7c`
  - `2×`: `draws=45 flushes=1 regions=43 upload_bytes=84240 cold_allocs=97 warm2_allocs=0 hash=8b6015912e390e39`
- CoreText direct-draw delta (`gpu_test.odin:383`):
  - `1× origin=[0, 0]`: `mean=8.560 ink_pixels=1777`
  - `1× origin=[3.4, 2.7]`: `mean=19.472 ink_pixels=1842`
  - `2× origin=[0, 0]`: `mean=13.380 ink_pixels=5592`
  - `2× origin=[3.4, 2.7]`: `mean=17.091 ink_pixels=5666`

---

## Round 3 Finding Resolution Audit (`review-r3.md` R3-1 – R3-5)

| # | Severity | Status | Verified Worktree Evidence |
| --- | --- | --- | --- |
| R3-1 | High | **Partially Resolved (Blocked by Lean)** | Odin write exclusion (`ledger.odin:55,373-379,396-398,431-436,469-478`; `atlas.odin:301,359-362`), Quint model (`paint.qnt:206-218,363-376,475-494`), production replay (`replay/main.odin:340-358`), and all 3 new Round 4 tests (`round4_test.odin:19,59,134`) pass cleanly under `MTL_DEBUG_LAYER=1` with 0 leaks. **Open:** `proofs/Paint.lean:603` fails Lean compilation (Finding R4-1). |
| R3-2 | Medium | **Partially Resolved (Test Failure + FFI)** | `raster.odin:89-184` (`font_is`, `ui_variant_for`, `font_resolve`) resolves regular/bold/italic/bold-italic system UI faces and script fallbacks accurately; `round4_test.odin:228` passes at 1×/2×. **Open:** `round4_test.odin:265-281` (`whitespace_only_text_is_inkless_not_a_native_failure`) fails due to the default caret (Finding R4-2), and `raster.odin:17-26` adds a redundant local `foreign` block for `CTFontCreateCopyWithSymbolicTraits` (Finding R4-3). |
| R3-3 | Medium | **Resolved** | `plan.odin:124-137` stores `rect_pixel_box(mask, ...)` in `Sprite_Draw.scissor`; `round4_test.odin:284-326` passes at 1×/2× confirming `scissor_sets == sprite_spans` (1 per run). Minor telemetry note: `atlas_test.odin:694` does not yet log `scissor_sets` in the Neon baseline line. |
| R3-4 | Medium | **Partially Resolved** | CoreText delta is now measured and logged (`gpu_test.odin:383`). Five acceptance-matrix areas remain uncovered (Finding R4-4). |
| R3-5 | Low | **Partially Resolved** | `CT.FontCreateForString` now uses the core binding; non-UTF-8 `cluster` is safely skipped (`raster.odin:109`); `gpu_test.odin:385-387` comment updated; `atlas_write` rejects `r.w <= 0 || r.h <= 0` (`atlas.odin:356`, `round4_test.odin:332`). **Open:** redundant `CTFontCreateCopyWithSymbolicTraits` `foreign` block (Finding R4-3), Lean lifting corollaries, `atlas_write` upper-bounds guard, and stale Round 3 statements in `implementation.md`/`tests.md` (Finding R4-5). |

---

## Actionable Findings (Round 4)

### High Severity (Blocking)

#### R4-1. `proofs/Paint.lean:603` fails `.raven/raven lean prove` (`unknown tactic: by_contra`)
- **Where:** `odin/rich_paint/proofs/Paint.lean:600-606`
- **Observed error (`.raven/rich-paint-r4-lean.log`, exit 1):**
  ```text
  odin/rich_paint/proofs/Paint.lean:603:5: error: unknown tactic
  odin/rich_paint/proofs/Paint.lean:602:24: error: unsolved goals
  pins sub epoch : Nat
  hle : sub ≤ pins
  h : resetPage pins epoch ≠ none
  ⊢ pins = 0
  odin/rich_paint/proofs/Paint.lean:601:64: error: unsolved goals
  pins sub epoch : Nat
  hle : sub ≤ pins
  h : resetPage pins epoch ≠ none
  hp : pins = 0
  ⊢ writeGate sub = true
  ```
- **Cause:** `by_contra` comes from Mathlib; Raven's standalone Lean 4.36 check runs on core Lean only.
- **Fix:** Prove `hp : pins = 0` with core Lean tactics, e.g.:
  ```lean
  theorem reset_implies_writable (pins sub epoch : Nat) (hle : sub ≤ pins)
      (h : resetPage pins epoch ≠ none) : writeGate sub = true := by
    have hp : pins = 0 := by
      cases pins with
      | zero => rfl
      | succ n => exact absurd (reset_refused_when_pinned _ _ (Nat.succ_ne_zero n)) h
    have hs : sub = 0 := by omega
    simp [writeGate, hs]
  ```

#### R4-2. `whitespace_only_text_is_inkless_not_a_native_failure` fails at 1× and 2× (`got 40` / `got 160` ink pixels)
- **Where:** `odin/rich_paint/round4_test.odin:265-281`
- **Observed failure (`.raven/rich-paint-r4-test-debug.log`, `.raven/rich-paint-r4-test-speed.log`, `.raven/rich-paint-r4-test-mtl-debug.log`, exit 1):**
  ```text
  [round4_test.odin:278:whitespace_only_text_is_inkless_not_a_native_failure()] expected ink_in(img, metal.Pixel_Box{0, 0, img.w, img.h}) to be 0, got 40
  [round4_test.odin:278:whitespace_only_text_is_inkless_not_a_native_failure()] expected ink_in(img, metal.Pixel_Box{0, 0, img.w, img.h}) to be 0, got 160
  ```
- **Cause:** `layout_build` produces a row with a default caret (`row.caret.present == true`, logical `2 × 20` at byte 0), and `default_params(view, logical)` sets `params.cursor = Color{0, 0, 0, 1}`. `build_overlays` (`plan.odin:514-518`) therefore paints a solid black caret quad (`2 × 20 = 40` px at 1×; `4 × 40 = 160` px at 2×) even though `sprite_draws == 0` (the space glyphs themselves are inkless).
- **Fix:** Clear the caret color in the test (`params := default_params(view, logical); params.cursor = {}`) so `ink_in` measures glyph ink only, assert `painter_stats(&rig.painter).glyph_misses > 0` (confirming space glyphs actually hit `raster_glyph` rather than being skipped before rasterization), and keep `sprite_draws == 0`. Optionally add a direct `raster_glyph` unit assertion verifying `CG.RectIsNull` returns an empty bitmap with `.None`.

---

### Medium Severity

#### R4-3. Redundant local `foreign rp_coretext` block for `CTFontCreateCopyWithSymbolicTraits`
- **Where:** `odin/rich_paint/raster.odin:17-30,112-126`
- **Reference:** Core Odin binding `core:sys/darwin/CoreText/CoreText.odin:485-486,1145-1166`; project requirement ("no conflicting FFI definitions"); Round 3 finding R3-5.
- **Problem:** While `ct_font_for_string` was properly replaced with `CT.FontCreateForString`, Round 4 introduced a new local `foreign rp_coretext` declaration (`ct_font_copy_traits` taking `rawptr` and `u32` traits) for `CTFontCreateCopyWithSymbolicTraits`. Odin's `core:sys/darwin/CoreText` already declares it cleanly with typed Darwin bindings:
  ```odin
  FontCreateCopyWithSymbolicTraits :: proc(font: FontRef, size: CG.Float, _matrix: ^CG.AffineTransform, symTraitValue: FontSymbolicTraits, symTraitMask: FontSymbolicTraits) -> FontRef ---
  ```
  where `CT.FontSymbolicTraits :: bit_set[CT.FontSymbolicTrait; cffi.uint]` includes `.Italic` and `.Bold`.
- **Fix:** Delete the `foreign import rp_coretext` / `foreign rp_coretext` block and manual `TRAIT_ITALIC`/`TRAIT_BOLD` constants in `raster.odin`, and call `CT.FontCreateCopyWithSymbolicTraits(variant, CG.Float(size), nil, traits, {.Bold, .Italic})` with `variants := [4]CT.FontSymbolicTraits{{}, {.Bold}, {.Italic}, {.Bold, .Italic}}`. This leaves zero local `foreign` blocks in `odin/rich_paint`.

#### R4-4. Remaining R3-4 acceptance-matrix test gaps (`design.md:67-77`)
- **Where:** `odin/rich_paint/round4_test.odin`, `odin/rich_paint/extra_test.odin`, `odin/rich_paint/gpu_test.odin`
- **Problem:** Round 4 logged the measured CoreText delta (`gpu_test.odin:383`) and added the whitespace test (R4-2), but the remaining five acceptance-matrix items from R3-4 are still uncovered (also noted in `implementation.md:228-230`):
  1. **Real `rich_layout` shaped readbacks** for justified/centered/right-aligned rows, mixed point sizes via `Rich_Span.font_size` (current `extra_test.odin:109` is synthetic), overlapping normal vs. sized rows, leading block + gutter via `rl.build` + Metal readback, and wide gutter line numbers (`10000` clamping `x` to `0`).
  2. **Caret variants & z-order readback:** Block and Underline caret shapes, marker-edge carets (start and end), and caret-over-ink overlap (current `extra_test.odin:200` tests a bar caret on an invisible-glyph row).
  3. **Cropped patterned media & state handoff:** Non-solid patterned media cropped at `raw.y < 0` (proving source crop/scale is preserved without squashing into the visible clip), plus verifying pipeline/scissor handoff after a media callback into a subsequent panel on the same encoder.
  4. **`begin_frame` descriptor validation matrix:** Wrong target pixel format, sample count != 1, missing `.RenderTarget` usage, and `clear_pass` mismatch with load action (current `extra_test.odin:14` checks nil pointers and zero logical width only).
  5. **Allocation-failure injection into `prepare_panel`:** A failing `runtime.Allocator` verifying atomic slab/panel rollback, no leaked entries/pins, and usable frame afterwards.

---

### Low Severity / Notes

#### R4-5. Remaining R3-5 cleanup items (bounds check, Lean lifting, fixture telemetry, stale docs)
- **`atlas_write` page bounds (`atlas.odin:356`):** `atlas_write` now rejects `r.w <= 0 || r.h <= 0`, but does not defensively check `r.x < 0 || r.y < 0 || int(r.x) + int(r.w) > int(p.dim) || int(r.y) + int(r.h) > int(p.dim)` or `bm.stride < bm.width * 4 || len(bm.pixels) < bm.stride * bm.height` (safe when called from `cache_store`, defensive against direct calls).
- **Lean proof lifting (`proofs/Paint.lean:325,530-551`):** `appendOp_ok` still has no `foldl` corollary (`build_ok`), and `inshelf_sound`/`newshelf_sound` still lack the short preservation lemma showing advancing `s.x` / appending `newShelf` preserves the shelf-containment invariant `hA`.
- **Warm/cold fixture telemetry (`atlas_test.odin:694-706`):** Add `scissor_sets` to the `rich_paint fixture` log line (and assert `scissor_sets == 0` for that full-target clip fixture, complementing `round4_test.odin:284`'s clipped `scissor_sets == 1`) so Neon has complete baseline counters.
- **Stale Round 3 text in docs (`implementation.md`, `tests.md`):**
  - `implementation.md:3-8,157-160,166-175` still state Round 3 is uncompiled, claim pinned pages still accept `replaceRegion` writes (contradicting the Round 4 section at line 201), and reference the removed local proc `undo`.
  - `tests.md:113,194-205` still list an un-scoped `-vet` replay build command and claim concurrent writes into pinned pages happen.
  - Refresh both docs once R4-1 – R4-4 pass cleanly in foreground runs.

---

## Scope & Preservation Check

- `review.md`, `review-r2.md`, `review-r3.md`, `independent_test.odin`, `mise.toml`, and `vendor/**` have zero diff against the index.
- No sibling packages were modified by `rich_paint` (concurrent `odin/rich_editor` changes compile cleanly against Round 4 `odin/rich_paint`).
- All generated verification logs and test binaries were written strictly under `.raven/`.
