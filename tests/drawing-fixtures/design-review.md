# Drawing Fixture Migration — Design Review (Round 2)

## Verdict

**APPROVED** (`approved: true`).

All four blocking findings and both non-blocking precision updates from Round 1 have been cleanly resolved in [design.md](design.md), and every newly added operational detail matches Emaki HEAD and the pinned Gekko implementation without contradiction or regression.

## Audit Basis

Re-audited [design.md](design.md) against:
- Current HEAD `45b6f691e0b4512b95cc3d5678fa70170f5b7881` (verified identical to `design.md`'s basis `9fc54aac04eec5a92f7012e312b318d1ae329e87` on `odin/drawing_view`, `odin/drawing_window`, `tests/drawing_roundtrip`, `tests/drawing_bench`, and `vendor/gekko` at pin `ab064e4927a968d9ba694eedcd3b489e3da6556c`).
- All six owned files and their remaining native Metal token inventories (`tests/gpu_boundary.py`), plus untouched sibling tests (`odin/drawing_view/{cpu,differential,gpu,native}_test.odin`), production entry points (`odin/drawing_view/{build,frame}.odin`, `odin/drawing_window/draw.odin`), and reference harness (`odin/diagram_view/harness_test.odin`).
- Published Gekko APIs: `vendor/gekko/gputest/{types,fixture,command,sample,upload,observe,readback,design.md}`, `vendor/gekko/gputest/lifecycle/lifecycle.odin`, `vendor/gekko/gpu/{pass,resources}.odin`, `vendor/gekko/metal/renderer.odin`, and `vendor/gekko/text/{interleave,painter}.odin`.

## Resolution of Round 1 Findings

1. **Build boundary (`#+test`) — Resolved (`design.md:11-13`):**
   - Tags only the three self-contained test files (`odin/drawing_view/acceptance_test.odin`, `odin/drawing_view/interleave_test.odin`, `odin/drawing_window/gpu_test.odin` — cross-file symbol check confirmed zero external references from siblings).
   - Leaves `odin/drawing_view/harness_test.odin` untagged so non-test builds (`odin/drawing_window/app`, `tests/drawing_roundtrip`, `odin/drawing_view/bench_interleave`) continue compiling alongside untouched sibling `*_test.odin` files.
   - Explicitly records tagging `odin/drawing_view/{cpu,differential,gpu,native}_test.odin` (plus then `harness_test.odin` and remaining unguarded `drawing_window` tests) as a coordinator prerequisite for full production `gputest` exclusion.

2. **Autorelease pool contract — Resolved (`design.md:15`):**
   - Removes all manual `NS.AutoreleasePool.alloc()->init()` / `pool->drain()` Objective-C dispatch in `bench_interleave`, `drawing_window`, and `drawing_roundtrip`.
   - Restricts lexical `{ NS.scoped_autoreleasepool() ... }` blocks strictly to external painter/encoding calls (`frame_prepare`, `compose_prepare`, `frame_encode`, `compose_encode`, borrowed encoder open..end), exiting before staging, commit, wait, discard, or close, and never spanning `gt.begin..gt.close` or `gt.init..gt.destroy` — matching `vendor/gekko/gputest/design.md:40`.

3. **Timed benchmark encoder path and pre-submit discard — Resolved (`design.md:23, 126-129`):**
   - Eliminates the `gt.open` vs `gt.pass` contradiction by using `gt.begin`, `gt.pass(&cmd, .Clear, clear)`, `gt.handle(&cmd)`, and `gt.target(color)` before clocks, then timing `gpu.begin_overlay(hcmd, rpd)` (`tp0..tp1`), `frame_encode` (`te0..te1`), and `gpu.end_overlay(enc)` (`tp2..tp3`) inside a narrow lexical `NS.scoped_autoreleasepool()` block. Verified against `vendor/gekko/gpu/pass.odin:81-90` and `vendor/gekko/gputest/command.odin:174-200` that this opens the pre-configured `.Clear`/`.Store` pass with full viewport and scissor and zero `gputest` overhead inside CPU intervals.
   - Requires ending any external encoder and calling `gt.discard(&cmd)` before `frame_done(sub)` and full-mode `frame_destroy(&f)` on every pre-submit failure (descriptor failure, `perr != .None`, nil encoder, `eerr != .None`, rejected commit), preventing leaked persistent color pins.
   - Reads `gt.gpu_interval` after terminal wait and before `gt.close`, times ticket retirement and full-mode destruction only in `teardown_ms`, and closes on both `.Completed` and `.Failed`.

4. **`gt.observe` probe wiring, `events` sizing/overflow policy, and unwind — Resolved (`design.md:31-49`):**
   - Pre-entry ordering verified: `gt.begin` -> `gt.pass` / `gt.diagnostic_pass` -> `gt.handle` / `gt.target` -> `text.validate_pass_descriptor` on the real handle in `.Recording` before entering `gt.observe`.
   - `events = nil` policy cleanly separates large/variable scenes (coalescing, invalid-tail, empty/omitted-only, and all `bench_interleave` parity cameras including `dense-misses` and `scroll`) from bounded ordered verification (`[256]gt.Event` for sprite capacity boundaries `n ∈ {126, 127, 128}`).
   - Verified sprite-capacity event prefix arithmetic (`design.md:45`) directly against `odin/drawing_view/build.odin`, `vendor/gekko/metal/renderer.odin:164-194`, `vendor/gekko/text/painter.odin:526-703`, and `vendor/gekko/gputest/observe.odin:37-66, 336-473`: at 100×70 logical and zoom 1, grid spacing 24 yields 5×3 = 15 dots in 1 batch (`Vertex` 15×32 bytes + `Draw_Instanced` 15 instances), followed by `b ∈ {1, 2}` sprite batches (`Vertex` + `n` `Draw` events of 4 vertices at `4 * local_idx`), giving `event_count = 2 + 2 + b + n <= 134 < 256`, `draws = n + 1`, `instances = n + 15`, `vertex_calls = b + 1`, `vertex_bytes = 32 * (15 + n)`, and zero fragment uploads.
   - Verified window wrong-attachment observation (`design.md:41`) against `odin/drawing_window/draw.odin:109-128`, `vendor/gekko/gpu/pass.odin:55-66`, `vendor/gekko/gputest/observe.odin:224-233`, and `vendor/gekko/gputest/lifecycle/lifecycle.odin:428-441`: `d_pass` is borrowed in `.Recording` before `gt.observe`; `compose_encode` rejects via `gpu.check_overlay` (forwarding `device` and `status` through `cmd_forward`) before opening an encoder; callback returns `false` with `opens == 0`, unwinding cleanly to `.Recording` with `status == .Ok` and zero counts, followed by `gt.discard`, `gt.release_color`, and `gt.release_diagnostic_pass`.
   - Verified `.Discard_Required` unwind (`design.md:47`) calls `gt.discard(&cmd)` before `frame_done(sub)` on any failed observation or callback failure after open.

5. **Non-blocking precision updates — Resolved (`design.md:3, 22, 26-27, 49`):**
   - Basis SHAs updated; `Rig` stores `t: ^testing.T` before acquisition so 1-arg `rig_destroy(&r)` checks `gt.discard`, `gt.release_color`, and `gt.destroy`; `render_frame` settles `sub` after `pass_finish` even on `!ok`; `render_offscreen` settles `enc_sub` on `take_bgra` failure even when `hold == true`; `test_gpu_saved_file_reopens_to_the_same_canvas_pixels` orders `defer gt.destroy(&fixture)` before all three `defer host_free` calls; `acceptance_test.odin` borrows `gt.diagnostic_pass` on a separate `.Recording` command+color of the same fixture because `pass_begin`'s command is already `.Encoding`.

## Coverage & Boundary Verification

- **39/39 acceptance matrix rows verified** against HEAD (`acceptance_test.odin`: 13, `interleave_test.odin`: 9, `drawing_window/gpu_test.odin`: 8, `bench_interleave/main.odin`: 8, `drawing_roundtrip/main.odin`: 1; 0 missing).
- **Complete Metal token mapping:** Every direct `gekko/metal`, `vendor:darwin/Metal`, `MTL.*`, and native command/encoder/blit/texture reference across all six owned files has a direct, published `vendor/gekko/gputest` or `vendor/gekko/gpu` replacement (including `gpu.set_clip` for the 4×4 scissor handoff in `interleave_test.odin:818`).

## Coordinator Prerequisites (Tracked, Non-Blocking for Design)

1. **Gekko 2D array texture diagnostic kind** (`design.md:51`): Required to isolate the non-2D texture-type guard in `acceptance_test.odin:261-322`; all other rows proceed independently.
2. **Frozen `drawing_view_base` baseline staging** (`design.md:131`): Required at the import path for building/running `odin/drawing_view/bench_interleave`.
3. **Sibling `#+test` guards** (`design.md:13`): Required on untouched `odin/drawing_view/{cpu,differential,gpu,native}_test.odin` (then `harness_test.odin`) and unguarded `drawing_window` tests for `--forbid-tests-under odin` production exclusion.
