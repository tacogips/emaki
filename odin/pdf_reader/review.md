# Embeddable PDF Reader Port Review (`odin/pdf_reader`)

## Verdict: **CHANGES REQUESTED**

The package compiles cleanly under `-vet` (`odin check`, `odin test`, and `replay`), passes all **52/52** Odin tests in `-debug`, `-o:speed`, and `-disable-assert` builds (including `MTL_DEBUG_LAYER=1` real GPU readback with **0** memory leaks and **0** bad frees), passes Lean axiom auditing (`proofs/Reader.lean`), passes Quint typecheck / 1,000-sample `safe` exploration / 100-trace + 7-trace replay, and rejects mutated ITF traces. Core geometry (`geometry.odin`), subscription fan-out (`registry.odin`), cache/prefetch integration, and submitted GPU lease lifetime (`frame.odin`, `image.metal`) are well-structured and match the pinned Rust sources (`6937479572a8e8fa83aecd514469fa73a44d409d`) on the paths currently exercised.

However, independent verification against the pinned Rust sources and `design.md` identified **2 High** defects (an unchecked allocation in `push_stroke` that silently drops strokes on OOM, and completely unexecuted GPU overlay/clipping/thumbnail/scissor-restoration gates), **4 Medium** defects (out-of-range `cur` on zero/sub-ULP height wheel scroll, missing required Quint model coverage and 6/8 required fixed `*_run` traces, missing Lean geometry theorems from `design.md`, and missing validation guards in `geometry.odin`/`frame.odin`), and **1 Low** group of minor test and documentation gaps. No code was edited during this review.

---

## Independent Verification Evidence

Toolchain verified (log: `.raven/pdf-reader-review.vO0GsWz5/toolchain.log`):
- Odin: `dev-2026-12-nightly:709b1cf`
- Quint: `0.35.0`
- Lean: invoked via `.raven/raven lean prove`
- Pinned Rust baseline inspected via `git show 6937479572a8e8fa83aecd514469fa73a44d409d`: `crates/emaki-pdf-gpui/src/reader_view.rs` (552 lines), `crates/emaki-pdf-gpui/src/overlay.rs` (59 lines)

All commands ran in the foreground to terminal exit from the repository root; generated binaries, traces, and complete logs live under `.raven/pdf-reader-review.vO0GsWz5/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Static check (`-vet`) | `odin check odin/pdf_reader -no-entry-point -vet` | `0` | Clean (0 errors, 0 warnings) | `.raven/pdf-reader-review.vO0GsWz5/odin-check-vet.log` |
| Odin tests (`-debug`) | `odin test odin/pdf_reader -vet -debug -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-reader-review.vO0GsWz5/debug` | `0` | 52/52 passed (1.491s), 0 leaks, 0 bad frees | `.raven/pdf-reader-review.vO0GsWz5/test-debug.log` |
| Odin tests (`-o:speed`) | `odin test odin/pdf_reader -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-reader-review.vO0GsWz5/speed` | `0` | 52/52 passed (169.737ms), 0 leaks, 0 bad frees | `.raven/pdf-reader-review.vO0GsWz5/test-speed.log` |
| Odin tests (`-debug`, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/pdf_reader -vet -debug -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-reader-review.vO0GsWz5/debug-mtl` | `0` | 52/52 passed (2.697s), Metal API Validation Enabled, 0 leaks | `.raven/pdf-reader-review.vO0GsWz5/test-debug-mtl.log` |
| Odin tests (`-o:speed`, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/pdf_reader -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-reader-review.vO0GsWz5/speed-mtl` | `0` | 52/52 passed (167.158ms), Metal API Validation Enabled, 0 leaks | `.raven/pdf-reader-review.vO0GsWz5/test-speed-mtl.log` |
| Odin tests (`-disable-assert`, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/pdf_reader -vet -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/pdf-reader-review.vO0GsWz5/noassert-mtl` | `0` | 52/52 passed (319.877ms), Metal API Validation Enabled, 0 leaks | `.raven/pdf-reader-review.vO0GsWz5/test-noassert-mtl.log` |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/pdf_reader/proofs/Reader.lean` | `0` | `axiom audit ok` (57 declarations, 49 theorems, standard axioms only) | `.raven/pdf-reader-review.vO0GsWz5/lean-prove.log` |
| Quint typecheck | `.raven/raven quint check odin/pdf_reader/reader.qnt` | `0` | Clean | `.raven/pdf-reader-review.vO0GsWz5/quint-check.log` |
| Quint fixed `*_run` scenarios | `quint test odin/pdf_reader/reader.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/pdf-reader-review.vO0GsWz5/{test}.itf.json'` | `0` | 7/7 passed (`init`, `drag`, `lasso`, `frame`, `release`, `unsubscribe`, `hide`); **6/8 `design.md` required names missing** | `.raven/pdf-reader-review.vO0GsWz5/quint-fixed.log` |
| Replay build + fixed trace replay (normal & speed) | `odin build odin/pdf_reader/replay -vet -vet-packages:main [-o:speed]` + replay 7 traces | `0` | `Replayed 7 traces (pdf_reader) leaks=0 bad_frees=0` (both modes) | `.raven/pdf-reader-review.vO0GsWz5/replay-fixed.log`, `.raven/pdf-reader-review.vO0GsWz5/replay-fixed-speed.log` |
| Raven Quint random replay | `RAVEN_RUNNER=odin/pdf_reader/replay .raven/raven quint test odin/pdf_reader/reader.qnt safe 100 60 12345` | `0` | `No violation found`, `Replayed 100 traces (pdf_reader) leaks=0 bad_frees=0` (traces: `.raven/traces.1998009201`) | `.raven/pdf-reader-review.vO0GsWz5/raven-quint-test.log` |
| Quint invariant exploration | `quint run odin/pdf_reader/reader.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `No violation found` (1,000 samples × 60 steps, seed `12345`) | `.raven/pdf-reader-review.vO0GsWz5/quint-run-1000.log` |
| `design.md` required trace presence & ITF mutation controls | Check 8 required `*_run` files + replay tampered `mut_event.itf.json` and `mut_release.itf.json` | `0` (script; `1` per mutant) | **6/8 required traces missing** (`boundary`, `single`, `zoom`, `text`, `hide_show`, `release_inflight`); both ITF mutations rejected with `STATE_MISMATCH` (`exit=1`) | `.raven/pdf-reader-review.vO0GsWz5/replay-mutations.log` |

Test inventory verified via `grep -c '^@(test)' odin/pdf_reader/*_test.odin`: `geometry_test.odin` (7), `reader_test.odin` (11), `cache_test.odin` (9), `rollback_test.odin` (7), `metal_test.odin` (4), `differential_test.odin` (14), `helpers_test.odin` (0) = **52** tests total.

---

## Actionable Findings

### [High] 1. Unchecked allocation in `push_stroke` silently drops the selection stroke on OOM

- **Location:** `odin/pdf_reader/frame.odin:615-629`
- **Issue:** `push_stroke` builds `cmds` without checking the allocation error from `make` or `append`:
  ```odin
  cmds := make([dynamic]paths.Command, 0, len(poly), a)
  defer delete(cmds)
  ...
  append(&cmds, paths.Command{verb = verb, p = {pt, {}, {}}})
  ...
  if len(cmds) < 2 {
      return .None
  }
  ```
- **Impact:** If the allocator refuses `make([dynamic]paths.Command, 0, len(poly), a)`, `cmds` stays empty, every `append` fails silently, and `len(cmds) < 2` causes `push_stroke` to return `.None`. `reader_prepare` then succeeds with a partial frame missing the lasso/TextDrag stroke instead of returning `.Allocation` and discarding the unpublished ticket (violating `design.md:131-136`).
- **Why tests missed it:** `rollback_test.odin` only exercises `reader_prepare` with `gpu = nil`, and `metal_test.odin` never exercises drags or highlights.
- **Required fix:**
  1. Check `cmds, cerr := make([dynamic]paths.Command, 0, len(poly), a)` and return `.Allocation` if `cerr != .None` (and check any `append` error).
  2. Add a GPU-backed `reader_prepare` allocation-failure sweep in `rollback_test.odin` with highlights, active drag (sentence preview + stroke), and placeholder label active, asserting `.Allocation` rollback and zero leaked leases/sprites/prepared paths/tickets.

### [High] 2. Metal overlay rendering, clipping, thumbnail-alone frame, and scissor restoration are unexecuted (acceptance gates unmet)

- **Location:** `odin/pdf_reader/metal_test.odin:262-319, 394-472` (cf. `odin/pdf_reader/design.md:234-236`)
- **Issue:** No test in the entire package ever calls `reader_prepare` with a non-nil `Gpu` while highlights or a drag are present. As a result, `push_rects` (`frame.odin:582-601`), `push_stroke` (`frame.odin:606-644`), the highlight and drag preview/stroke blocks in `build_page` (`frame.odin:677-700`), and non-empty `paths.validate_draws` / `paths.emit_paths` (`frame.odin:751, 877, 893-896`) are **never executed**.
- **Unmet `design.md` Metal gates:**
  1. **Offscreen Metal at 1× and 2× (`design.md:234`):** `run_pixels` (`metal_test.odin:289-307`) only checks `!near(got, QUADRANT_COLORS[0], 8)` on the placeholder and margin (which even clear color passes for placeholder, and never calls the unused `clear_bytes()` helper). It never checks `0.9` gray paper color, `0.3` gray `"1"` label ink near `(+8, +8)`, a gated **thumbnail-alone** frame (confirming thumbnail pixels and no label drawn over a thumbnail), **unshifted clipped UVs** on a partially clipped/scrolled page, or actual cache uploads / painted keys / drops counters on the Metal path.
  2. **Overlay pixels at both scales (`design.md:235`):** Completely absent. Nothing tests nonzero embed origin, partial top/side/parent clips, two visible pages + 16-pt gap, thin 1×1 highlight projection, overlapping translucent highlights, live sentence preview, open stroke (confirming no closing edge on TextDrag/Lasso), unchanged exterior clear sentinel, or a following host draw proving scissor restoration after `ticket_encode`.
  3. **Lifetime (`design.md:236`):** Missing tests for two submitted GPU tickets completing independently, partial encode failure (`partial == true`, i.e., `fail_encode_at >= 2`; `metal_test.odin:408` only sets `fail_encode_at = 1` where `partial == false`), and terminal GPU error cleanup.
- **Required fix:** Add 1× and 2× offscreen Metal integration tests in `metal_test.odin` exercising every item in the `Offscreen Metal`, `Overlay pixels`, and `Lifetime` gates above, with tight channel checks (tolerance ≤ 2 on interiors, exact sentinel checks outside clips, and host-draw scissor-restoration check).

### [Medium] 3. `reader_scroll` can move `r.cur` outside `[lo, hi)` (and advance Single layout) when viewport height is zero or sub-ULP

- **Location:** `odin/pdf_reader/reader.odin:552-574` (cf. `odin/pdf_reader/design.md:31-35, 65-67, 208`)
- **Issue:** When `r.has_bounds == false` (`h = 0`), `r.bounds.height == 0`, or `h` is smaller than 1 ULP of `slot_start(end)`, `vp.scroll_limits(&r.hmap, start, end, h)` returns `high = slot_start(end)`. Scrolling down clamps `ns` to `slot_start(end)`, and `hm.line_at_height(&r.hmap, ns)` returns `line = end`.
- **Impact:** Whenever `end < r.count`, `top := u32(line)` becomes `end`:
  - In `Single` layout on page 0 of a 3-page document with `has_bounds == false` (or `height == 0`), wheel-down mutates `r.cur` to `1` and emits `Page_Changed(1)` even though `Single` wheel scrolling is restricted to `[cur, cur + 1)`.
  - With a sub-range `[0, 1)` (in either `Single` or `Continuous`), wheel-down sets `r.cur = 1 == r.hi`, violating `lo <= cur < hi` (`design.md:31-35, 208`) and causing `Single` layout to stop rendering, scrolling, and handling keys until a setter resets `r.cur`.
- **Note on Rust parity:** `reader_view.rs:335-341` exhibits the same behavior on `h == 0`, because GPUI only delivers scroll events after layout produces positive bounds. In an embeddable API where `reader_scroll` can be called with `has_bounds == false` or zero-area bounds, clamping `top` to `end - 1` (since `ok` guarantees `start < end`) preserves Rust parity for all ordinary positive heights while upholding `lo <= cur < hi` and Single-page stability universally.
- **Required fix:**
  1. Clamp `top := min(u32(line), end - 1)` in `reader_scroll` (`reader.odin:567`).
  2. Add regression tests in `reader_test.odin` exercising `reader_scroll` with `has_bounds == false`, `height == 0`, and sub-range `[0, 1)` in both `Continuous` and `Single` layouts.

### [Medium] 4. `reader.qnt` and `replay/main.odin` omit required transitions, invariants, and 6 of 8 required `*_run` traces

- **Location:** `odin/pdf_reader/reader.qnt:24-416`, `odin/pdf_reader/replay/main.odin:279, 446-448` (cf. `odin/pdf_reader/design.md:202-225, 253-259`)
- **Issues:**
  1. **Missing required fixed `*_run` traces:** `design.md:214-215, 254-257` requires `boundary_run`, `single_run`, `zoom_run`, `text_run`, `lasso_run`, `hide_show_run`, `unsubscribe_run`, and `release_inflight_run`. `reader.qnt` defines `init_run`, `drag_run`, `lasso_run`, `frame_run`, `release_run`, `unsubscribe_run`, and `hide_run` — failing the planned foreground check (`design.md:254-257`) on 6 of 8 names.
  2. **Omitted transitions and observables:** `bounds` (absent/zero/resized), `zoom` (clamping `[25, 400]` + anchor scroll), `wheel` (`reader_scroll`), `scroll_y`, published `demand` (and the required `safe` clause *"no hidden active demand"*), and degenerate `mouse_up` (blocked by `can_up(s)` at `reader.qnt:178`) are neither modeled nor replayed.
  3. **Tautological notification invariant:** `reader.qnt:300` defines:
     ```quint
     val notify_ok: bool = s.notif >= 0 and s.stale >= 0 and (s.released implies s.notif >= 0)
     ```
     `(s.released implies s.notif >= 0)` is a tautology and never enforces *"no notification after unsubscribe/release"*.
  4. **Masked initial state and skipped sentinel comparison:** `reader_init` initializes `r.dirty = true` (`reader.odin:207`), but `reader.qnt:41` sets `INIT.dirty = false` and `replay/main.odin:279` silently calls `rd.reader_take_dirty(&s.reader)` inside `apply_init` to hide the discrepancy. In addition, `replay/main.odin:446-448` skips checking `cur` when `e.s.hi <= e.s.lo`, omitting verification of the empty-range sentinel `lo`.
- **Required fix:**
  1. Set `INIT.dirty = true` in `reader.qnt`, remove `reader_take_dirty` from `apply_init`, and compare `cur` unconditionally (including on empty ranges).
  2. Replace `notify_ok` with a non-tautological check verifying `deliver` never increments `notif` when `not(s.subscribed)` or `s.released`.
  3. Model `bounds`, `zoom`, `wheel`/`scroll_y`, published `demand` (with `not(s.vis) implies s.demand == []` in `safe`), and degenerate `mouse_up`, comparing all of them plus event payloads in `replay/main.odin`.
  4. Provide all 8 required `*_run` scenarios named in `design.md:214-215, 254-257`.

### [Medium] 5. `proofs/Reader.lean` omits most geometry theorems specified in `design.md`

- **Location:** `odin/pdf_reader/proofs/Reader.lean:1-191` (cf. `odin/pdf_reader/design.md:190-200`)
- **Issue:** While `Reader.lean` compiles cleanly and passes axiom auditing (`propext`/`Classical.choice`/`Quot.sound`), it proves only `normalize_range`, `in_range`, prefetch clipping, half-open `inSpan` tiling, an abstract `endLine` clamp, a `low = 0` `clampScroll`, and trivial arithmetic identities (`(sp + off) - sp = off`, `live - 1 + 1 = live`, `(inits - releases) + releases = inits`).
- **Missing required theorems from `design.md:190-198`:**
  1. Strictly increasing slot-start model `S : Nat → Nat` and the visible-window membership theorem `i ∈ [first, end) ↔ S(i) < t ∧ y < S(i + 1)` for `h > 0, y < total`, plus intersection with `[lo, hi)`.
  2. Past-end special case (`y ≥ total` → `[N - 1, N)`).
  3. Checked successor/predecessor safety.
  4. Ordered scroll limits (`low ≤ high`) and clamp containment for general `[start, end)` (not hardcoded `low = 0`).
  5. Centered page bounds (`page_rect`).
  6. Drag extrema independence of endpoint order (`drag_rect_polygon(a, b) = drag_rect_polygon(b, a)`).
  7. Floor/ceiling projection containment and minimum-1-unit guarantee for a positive normalized span on a positive integer extent (`norm_rect_to_px`).
  8. Clipping containment (`rect_intersect`).
- **Required fix:** Formalize and prove the missing theorems in `proofs/Reader.lean` with no `sorry`, `admit`, or new axioms, and re-run `.raven/raven lean prove odin/pdf_reader/proofs/Reader.lean`.

### [Medium] 6. Missing validation guards in `build_map`, `gpu_init`, `reader_prepare`, `ticket_encode`, and `ticket_submit`

- **Locations & issues:**
  1. **`geometry.odin:157-160` (`build_map`):** Checks `finite(raw)` per page, but never checks `finite(hm.total_height(&m))` after `hm.try_init_heights`. Multiple finite large slot heights (e.g., `1e38`) overflow the prefix sum to `+inf` and get published, violating `design.md:38` (*"Reject nonfinite derived geometry before publication"*). Destroy `m` and return `.Bad_Geometry` if `!finite(hm.total_height(&m))`.
  2. **`frame.odin:104` (`gpu_init`):** Checks `pp == nil || tp == nil`, but does not check `pp.ready`, `tp.ready`, or that `pp.renderer.device == renderer.device` and `tp.renderer.device == renderer.device` (`design.md:142-145`).
  3. **`frame.odin:712-720` (`reader_prepare`):** Validates finiteness of `p.clip` fields, but does not reject negative `p.clip.width`/`p.clip.height` or non-finite far edges `p.clip.x + p.clip.width` / `p.clip.y + p.clip.height`, and does not check `r.cache.device == gpu.renderer.device` when `gpu != nil` (a headless cache paired with a real `Gpu` currently succeeds on placeholder frames instead of failing `.Metal` up front).
  4. **`frame.odin:856` (`ticket_encode`):** Checks `t.state != .Prepared` but not `t.encoded`. Calling `ticket_encode` twice on a prepared ticket silently re-encodes, re-marks keys painted, and re-flushes. Reject `t.encoded` with `.Bad_Input`.
  5. **`frame.odin:379-393` (`ticket_submit`):** Does not verify `cmd->device() == t.gpu.renderer.device` when `t.gpu != nil`.
- **Required fix:** Add each guard and unit tests confirming rejection without state corruption or leaks.

### [Low] 7. Minor test-coverage gaps, defensive init guard, and stale status docs

1. **Selection parity test gaps (`reader_test.odin`):** `design.md:232` specifies both lasso windings (CW and CCW), repeated points in a lasso, and UTF-8 text extraction. `helpers_test.odin:125` defines UTF-8 text on page 1 (`"Ünï cödé. Ωmega ßeta."`), but no test selects page 1, and `test_lasso_cancellation_rules` only tests a single winding without repeated points.
2. **Error fan-out and source/upload error tests (`cache_test.odin`, `rollback_test.odin`):** No test triggers `cache.fail_upload_at` to verify `registry_poll` still notifies subscribers when `processed > 0` alongside a returned error (`design.md:95-96`), nor injects `text_layer`/`image_regions` resource errors (`design.md:237`).
3. **Live double-init guard (`reader.odin:177`):** `reader_init` zeroes `r^ = {}` without trapping if `r.self == r && !r.released` (which would leak resources and leave a dangling `^Reader` in `reg.subs`).
4. **Stale documentation (`implementation.md`, `tests.md`):** Both still state *"NOTHING HAS BEEN COMPILED OR RUN"*, and `tests.md:48-49` incorrectly claims heightmap allocation is fail-fast and non-injectable (`geometry.odin:157` calls `hm.try_init_heights`, already verified by `rollback_test.odin:191`).

---

## Parity, Invariants, Proof, Ownership, Metal, and Test Audit

| Component | Audit Result |
| --- | --- |
| **Pure geometry (`geometry.odin`)** | **Mostly verified; 1 guard needed (Finding 6.1).** `normalize_range`, `in_range`, `raw_slot_height`, `visible_pages` (including Rust NaN/negative/past-end semantics), `page_rect` (via `vp.page_bounds_for` with `scroll_x = 0`), `rect_contains`, `lod_pixels` (portrait multiply-before-divide cap + 1-px floor), `drag_rect_polygon`, the HSLA selection colors (now converted by `color.hsla_to_rgba`), `quantize_color`, and `color_valid` match `reader_view.rs` and `overlay.rs`. Add `!finite(hm.total_height(&m))` check in `build_map`. |
| **State & input (`reader.odin`)** | **Mostly verified; 1 edge-case bug (Finding 3).** Lifecycle defaults, silent setters, zoom clamping/anchor preservation, deep-copied atomic highlight replacement, Single/Continuous scroll blocking & line conversion (40 pt/line), lowercase `pageup`/`pagedown` propagation, Browse focus, TextDrag/Lasso capture/clamping/cancellation (tool change, hide, range exclusion, release), and owned `Selection_Extracted` event extraction with `defer`-released source leases match `reader_view.rs` and `design.md`. Fix `reader_scroll` `top` clamping for `h == 0` / sub-ULP `h`. |
| **Subscription registry (`registry.odin`)** | **Verified.** Monotonic never-reused `Token` IDs with overflow check, pre-reserved `subs`/`snapshot` buffers, single `cache_poll` fan-out via token snapshot, idempotent unsubscribe independent of consumer release, stale-delivery rejection, reentrancy guard, and conservation counters all satisfy `design.md:90-113`. Add a poll-with-error fan-out test (Finding 7.2). |
| **Metal frame & tickets (`frame.odin`, `image.metal`)** | **Changes requested (Findings 1, 2, 6).** Verified sound: `image.metal` top-left RGBA8Unorm linear-clamp unclipped UV mapping with scissor clipping, `Image_Constants` layout assertions, span-ordered batching across Quads/Images/Sprites/Paths, scissor restoration in `emit_images` and `text.emit_draws`, `NS.Block_createLocalWithParam` + atomic `.Release`/`.Acquire` GPU completion handoff, independent lease survival through reader release/cache eviction, and zero leaks under `MTL_DEBUG_LAYER=1`. Fix unchecked `make` in `push_stroke`, add upfront validation guards, and close the missing Metal overlay/clip/thumbnail/lifetime tests. |
| **Lean proofs (`proofs/Reader.lean`)** | **Changes requested (Finding 5).** Compiles cleanly with zero `sorry`/`admit` and clean axiom audit, but lacks most required geometry theorems from `design.md:190-198` (strictly increasing `S`, visible membership iff, past-end case, checked succ/pred, general scroll limits, centered bounds, drag symmetry, projection containment/1-px floor, clipping containment). |
| **Quint & replay (`reader.qnt`, `replay/main.odin`)** | **Changes requested (Finding 4).** Current 7 fixed traces and 100 random traces replay cleanly with 0 leaks/bad frees and reject tampered ITF traces, but 6/8 required `*_run` traces are missing, `bounds`/`zoom`/`wheel`/`demand` and degenerate `mouse_up` are unmodeled, `notify_ok` is tautological, and `apply_init` hides the `INIT.dirty` mismatch. |
| **Tests (`*_test.odin`)** | **Changes requested (Findings 1, 2, 3, 7).** All 52 existing tests pass in debug/speed/noassert with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `MTL_DEBUG_LAYER=1`, and headless/cache/differential/rollback coverage is solid. Major gaps remain in `metal_test.odin` (entire overlay/clip/thumbnail/host-scissor/concurrent-ticket surface), GPU rollback sweeps in `rollback_test.odin`, and a few selection/scroll/poll-error cases. Isolation is clean: no edits outside `odin/pdf_reader` or to `mise.toml`. |
