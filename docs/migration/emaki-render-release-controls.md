# Render release regression controls

Pending independent Neon design approval. Source edits are deferred to
implementation; this document records the verified defects on the current
integrated candidate, the invariants they must satisfy, the minimal scoped
repairs, and the verification gate owned by the verification step.

## Scope and constraints

Only the following files are in scope for this repair:

- `docs/migration/emaki-render-release-controls.md`
- `odin/workspace_host/consumer/video.odin`
- `odin/pdf_reader/helpers_test.odin`
- `odin/pdf_reader/metal_test.odin`
- `odin/pdf_reader/metal_overlay_test.odin`
- `tests/workspace_host/video/check.py`

Constraints across all repairs:

- Preserve all unrelated production code, package boundaries, pinned submodules,
  vendored sources, task wiring (`mise.toml`), existing `@(test)` declarations,
  fixtures, negative controls, timeouts, retry bounds, and seeds unchanged.
- Never fix a failure by increasing timeouts, skipping checks, weakening
  invariants, or treating errors as passing.
- Keep all execution offline and windowless under `.raven` and private run
  directories per `AGENTS.md`, with clean ownership and zero leaks or invalid
  frees (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `MTL_DEBUG_LAYER=1`).
- Leave in-scope files untouched when no change is needed
  (`odin/pdf_reader/metal_overlay_test.odin`, `tests/workspace_host/video/check.py`).

## Current candidate inspection and root causes

Both defects observed on the previous integrated candidate were inspected on the
current integrated candidate (`emrender62`) and confirmed present in the exact
locations reported.

### 1. Workspace video offscreen initial readiness race (`odin/workspace_host/consumer/video.odin`)

- **Observed failure**:
  - `verify:workspace-video` passes all Lean proofs/vectors, unit tests, Quint
    directed/random/mutation replays, boundary checks, native probes, and
    `--focus Code` / mixed scans cases, then fails on
    `workspace --offscreen --video .../clip.mov --focus Reader` with
    `PDF Reader page=0 scale=1 bounds=Rect{x = 490, y = 48, w = 490, h = 282} ink=0 white=0 red=0 blue=0`.
- **Verified current root cause**:
  - `video_turn()` (`odin/workspace_host/consumer/video.odin:80-159`) encodes a
    frame, commits it, waits for GPU completion, reads back `out^` via
    `gt.take_bgra(&k)` (lines 151-155), and then unconditionally calls
    `host.book_service(d.ws)` at line 157 (and at line 103 on the gated path).
  - On the initial frame of `--focus Reader` (or `Catalog` / `Scans`), the page
    is not yet resident in the cache, so `book_prepare` enqueues an async render
    and encodes a placeholder frame (zero ink/white/red/blue).
  - While the GPU renders and reads back that placeholder frame, the PDF worker
    finishes page 0 and places the bitmap in the cache's done queue.
  - Line 157 calls `host.book_service(d.ws)` -> `rd.registry_poll`, which drains
    the done queue, uploads the texture, and clears `pc.cache_needs_poll`
    (`odin/pdf_cache/cache.odin:701-706`:
    `c.running || len(c.queue) > 0 || len(c.done) > 0`).
  - When `video_turn()` returns to `video_first()` (lines 250-271), line 259
    evaluates `pixels != nil && !host.book_busy(&ws.book) && !host.book_busy(&ws.scans)`
    as `true` and passes the placeholder `pixels` to `video_first_content()`,
    instead of draining and redrawing.
  - By contrast, `book_pixels.odin:36-47` and `scans.odin:61-70` use
    `offscreen.odin:capture()`, which does **not** call `host.book_service`, so
    `host.book_busy` stays `true` until the caller's own post-check drain loop
    polls the registry and damages the host for a redraw.
- **Invariant (a)**:
  A frame captured by `video_first()` is accepted for content validation only if
  neither `ws.book` nor `ws.scans` had queued, running, or unpolled render work
  when the frame was encoded. Because `pc.cache_needs_poll` remains `true` while
  `c.running || len(c.queue) > 0 || len(c.done) > 0` and only `host.book_service`
  drains `c.done`, deferring `host.book_service` until after `video_first()`'s
  `book_busy` check guarantees placeholder frames are never accepted.
- **Minimal repair**:
  - In `odin/workspace_host/consumer/video.odin`:
    - Add a default parameter `service_books := true` to
      `video_turn(d: ^Drive, out: ^[]u8 = nil, service_books := true) -> bool`.
    - Guard `host.book_service(d.ws)` at lines 103 and 157 with
      `if service_books { host.book_service(d.ws) }`.
    - In `video_first()`, call `video_turn(d, &pixels, false)` at line 257;
      `video_first()` already drains `host.book_service(ws)` in lines 262-266
      and marks damage via `sw.host_damage(h)` at line 267 before redrawing.
    - Keep `MILESTONE :: 5 * time.Second` and all other callers (`video_until`,
      `video_frame`) unchanged.
  - `tests/workspace_host/video/check.py` requires no edits: `video_focus_cases`
    already covers `Reader`, `Catalog`, `Scans`, mixed `--images` + `--video`,
    and negative controls in both `checked` (`-o:none -debug`) and `speed`
    (`-o:speed`) modes.

### 2. High-resolution PDF fixture render throughput (`odin/pdf_reader/helpers_test.odin`)

- **Observed failure**:
  - `test:pdf-reader` passes `deps.py`, Lean `Reader.lean`, Quint `reader.qnt`
    directed/mutation/random checks, and 75/79 debug tests (including all `_1x`
    Metal tests), while the four `_2x` Metal tests
    (`test_metal_clipped_pages_2x`, `test_metal_highlights_2x`,
    `test_metal_pixels_2x`, `test_metal_selection_overlay_2x`) time out at
    `odin/pdf_reader/helpers_test.odin:401`
    (`settle: timed out waiting for the render worker`) under 10 test threads
    with `MTL_DEBUG_LAYER=1`, then cleanly join workers with zero leaks.
- **Verified current root cause**:
  - `fixture_render()` (`odin/pdf_reader/helpers_test.odin:250-286`) executes a
    per-pixel nested loop (lines 278-284) over ~4.1M pixels per `_2x` test in
    unoptimized `-debug` mode, calling `fixture_pixel()` (re-initializing a
    `[4][4]u8` palette and executing 4 divisions) and `copy()` on every pixel,
    and never checks `cancel` inside the pixel loop. Under 10-thread CPU
    contention, a single `-debug` render exceeds the 10-second `settle()`
    timeout.
- **Invariant (b) — exact pixel equivalence and cancellation safety**:
  - Preserve `fixture_pixel(pg, width, height, x, y)` unchanged as the
    independent pixel oracle and keep `settle()`'s 10-second timeout unchanged.
  - For any `w = int(width_px) > 0`, `h = int(height_px) > 0`, and pixel
    `(x, y)` in `[0, w) x [0, h)`:
    - `qx = (x * 2) / w` equals `0` iff `2*x < w`, i.e., `x < (w + 1) / 2`, and
      `1` iff `x >= (w + 1) / 2`. Using `mid_x := (w + 1) / 2` matches
      `fixture_pixel` on both even widths (e.g. `w = 10` -> `mid_x = 5`) and
      odd widths (e.g. `w = 9` -> `mid_x = 5`, where `x = 4` has `8 / 9 == 0`).
    - Symmetrically, `qy = (y * 2) / h` equals `0` iff `y < mid_y` and `1` iff
      `y >= mid_y`, where `mid_y := (h + 1) / 2`.
    - The 5x5 center marker applies iff `width_px >= 9 && height_px >= 9`, at
      `cx := w / 2`, `cy := h / 2`, for `x in cx-2 ..= cx+2` and
      `y in cy-2 ..= cy+2`, with color `{u8(30 + width_px % 200), 128, 128, 255}`.
      Since `w >= 9` implies `2 <= cx - 2` and `cx + 2 <= w - 3`, the marker
      coordinates are always strictly in bounds.
  - Constructing the top-half template row directly in row `0` of `bm.pixels`
    and the bottom-half template row directly in row `mid_y` of `bm.pixels`
    (when `mid_y < h`), then `copy()`ing rows `1 ..< mid_y` from row `0` and
    `mid_y + 1 ..< h` from row `mid_y`, followed by stamping the 5x5 marker:
    1. Produces bit-for-bit identical RGBA output to `fixture_pixel` for all
       `pg`, odd/even sizes, and below/at/above the `9x9` marker cutoff.
    2. Performs zero extra heap allocations (preserving `Fail_Alloc` allocation
       counts and avoiding worker-thread temp-allocator traffic).
    3. Checks `cancel != nil && page.cancel_token_is_cancelled(cancel^)` per
       row, calling `page.bitmap_destroy(&bm, allocator)`, incrementing
       `f.cancelled`, and returning `.Cancelled` cleanly with zero leaks.
- **Minimal repair**:
  - In `odin/pdf_reader/helpers_test.odin`:
    - Keep `fixture_pixel()` and `settle()`'s 10-second timeout untouched.
    - Replace the per-pixel loop in `fixture_render()` (lines 278-284) with the
      in-place row-precomputation, per-row `cancel` check (with
      `page.bitmap_destroy(&bm, allocator)` on cancellation), row `copy()`, and
      5x5 center-marker stamp.
  - In `odin/pdf_reader/metal_test.odin`:
    - Retain all existing `@(test)` procedures unchanged.
    - Add a regression test (`test_fixture_render_matches_pixel_oracle`) that
      proves bit-for-bit equivalence between `fixture_render()` and the
      `fixture_pixel()` oracle across:
      - Exhaustive pixel checks on odd/even sizes spanning both sides of the
        `9x9` marker cutoff: `(1, 1)`, `(2, 2)`, `(8, 8)`, `(8, 9)`, `(9, 8)`,
        `(9, 9)`, `(10, 10)`, `(11, 12)`, `(12, 11)`, `(15, 17)`, `(16, 18)`.
      - Representative boundary-offset checks (`0`, `1`, `cx-3..cx+3`,
        `mid_x-2..mid_x+1`, `w-2`, `w-1` crossed with the corresponding `y`
        offsets) on larger even and odd sizes (`(600, 800)`, `(601, 801)`,
        `(1200, 1600)`).
      - Multiple page indices (`0, 1, 2, 3, 4`) covering all 4 palette
        rotations.
      - Cancellation cleanup with a pre-cancelled `page.Cancel_Token`,
        asserting `.Cancelled` and zero leaked allocations via
        `begin_track` / `end_track`.
  - `odin/pdf_reader/metal_overlay_test.odin` requires no edits.

## Verification plan (owned by verification step)

After independent Neon design approval and implementation of the scoped source
files:

1. **Hygiene, scope, and parity**:
   - `git diff --check HEAD`
   - Scoped inventory check confirming only allowed files changed, all prior
     `@(test)` declarations are preserved, `mise.toml` and pinned submodules are
     unchanged, and `scripts/check_odin_parity.py` passes.
2. **Release regression gates**:
   - `mise run --jobs 1 --continue-on-error verify:workspace-video ::: test:pdf-reader`
   - Confirm `verify:workspace-video` passes all proofs, vectors, Quint replays,
     mutations, boundaries, native probes, and `video_focus_cases` (`Reader`,
     `Catalog`, `Scans`, mixed `--images` + `--video`, negative controls) in
     both `checked` and `speed` modes.
   - Confirm `test:pdf-reader` passes `deps.py`, Lean `Reader.lean`, Quint
     `reader.qnt` checks, and all Odin tests (including all `_1x` and `_2x`
     Metal tests and `test_fixture_render_matches_pixel_oracle`) in both
     `-debug` and `-o:speed` with `MTL_DEBUG_LAYER=1` and
     `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.
3. **Independent Neon re-review**:
   - Review the implemented diff against the release failures, invariants
     (a)-(b), boundary equivalence coverage, absence of hardcoding, and
     readability.
