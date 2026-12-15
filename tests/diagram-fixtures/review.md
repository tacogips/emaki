# Diagram GPU Fixture Migration — Review

## Verdict

**APPROVED** (`approved: true`).

All five owned diagram test and benchmark harnesses replace direct Metal / `vendor/gekko/metal` / Objective-C pool dispatch with published `vendor/gekko/gputest`, `vendor/gekko/gpu`, `vendor/gekko/paths`, and `vendor/gekko/text` operations (using the coordinator-published `text.PREPARED_BATCH_CAP`, `text.upload_prepared_constants`, and `text.draw_prevalidated_at`), preserve every original assertion, negative case, pixel/ink oracle, allocation check, lifetime invariant, and A/B workload against Emaki HEAD, and pass all verification and boundary gates with a fresh, complete command log.

---

## Scope & Boundary Audit

- **Owned files modified (5/5):**
  - [odin/diagram_view/harness_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/harness_test.odin)
  - [odin/diagram_view/interleave_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/interleave_test.odin)
  - [odin/diagram_view/interleave_gpu_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/interleave_gpu_test.odin)
  - [odin/diagram_view/bench_interleave/main.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/bench_interleave/main.odin)
  - [odin/diagram_window/gpu_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_window/gpu_test.odin)
- **No out-of-scope writes:** `vendor/gekko` is clean in git status; no production files in `diagram_view` or `diagram_window`, no other tests, models, gate scripts, inventory, `mise.toml`, or workflows were modified by this migration.
- **Native leakage check:** Zero `vendor:darwin/Metal`, `gekko/metal`, `MTL.*`, `ObjectiveC`, native selectors, pointer casts, proxy classes, or manual `AutoreleasePool` alloc/drain calls remain in any of the five files. Only narrow lexical `NS.scoped_autoreleasepool()` scopes remain around external encoding calls (`view_encode`, `encode_route`, `compose_encode`, and `gpu.begin_overlay`..`gpu.end_overlay` in timed benchmark samples), matching [design.md](file:///Users/taco/gits/tacogips/emaki/tests/diagram-fixtures/design.md) and `vendor/gekko/gputest/design.md`.
- **Package closure checks (`deps.py`, foreground, exit 0):**
  - `odin/diagram_view` (`--forbid-tests-under odin --forbid vendor/gekko/gputest`): exit 0 (production closure contains no `*_test.odin` and no `gputest`).
  - `odin/diagram_window/app` (`--forbid-tests-under odin --forbid vendor/gekko/gputest`): exit 0 (production closure contains no `*_test.odin` and no `gputest`).
  - `odin/diagram_view/bench_interleave` (`--require vendor/gekko/gputest --require vendor/gekko/gpu`): exit 0.
- **Independent boundary scripts (foreground, exit 0):**
  - `python3 tests/gpu_boundary.py`: exit 0, `0` remaining native tokens across all five owned files.
  - `python3 tests/gekko_boundary.py`: exit 0.
  - Verifier strict check ([.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log#L3490)): `Remaining native references []`.

---

## Per-File Review Against HEAD & Design

### 1. [odin/diagram_view/harness_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/harness_test.odin)
- `Rig` embeds `using fixture: gputest.Fixture` and stores `t: ^testing.T`, preserving `&rig.renderer` for untouched consumers (e.g. [regression_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/regression_test.odin#L95)) while verifying `gputest.renderer(&r.fixture) == &r.renderer && gpu.ready(rend)`.
- `rig_init` unwinds partial setup in reverse order and checks `gputest.destroy(&r.fixture) == .Ok`; `rig_destroy` destroys `view`, `tp`, `pp`, then verifies `gputest.destroy(&r.fixture) == .Ok`.
- `readback_bgra` ends the fixture encoder, stages, commits, loops `wait` through `.Pending`, takes exact `4*w*h` top-down BGRA bytes, closes on both `.Ok` and error waits, discards on pre-submit failure, and leaves the command empty on every path.
- `render_raw` uses a `.Private` color, `open(.Clear, clear_color(CLEAR))`, checked `gpu.set_clip(enc, size, {5, 5, 12, 12})` for `narrow_first`, passes `encode_target` unchanged, wraps `view_encode` in a narrow `NS.scoped_autoreleasepool()`, balances `view_submission_done` after terminal wait/discard, and converts BGRA to RGBA temp `Image`.
- Independent `Oracle`, `oracle_quad`, `oracle_rect_fill`, and `compare_image` are unchanged aside from `metal.Rect` -> `gpu.Rect`.

### 2. [odin/diagram_view/interleave_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/interleave_test.odin)
- Both CPU trace tests (`interleave_batch_chunking_and_scalar_oracle`, `interleave_alternating_spans_preserve_boundaries`) remain CPU-only with all ABI `#assert`s (`32`, `16`, offsets `0/16/24`, `4064 < 4096`), in-place `recs: [4]Sprite_Rec`, borrowed `^text.Sprite` identity comparisons (`&op.rec.sprite`), `[4]int` `(x, y, w, h)` scissors, and integer vertex starts. No native handles or fabricated texture pointers remain.
- `render_expect_rejected` and `interleave_preflight_rejection_and_error_invariants` preserve all 8 negative cases, asserting error codes, nil submission, zero `in_flight`, and unchanged `encodes` before submitting and verifying every clear pixel.
- `encode_once_no_done` omits staging, tracks `context.allocator` and `context.temp_allocator` strictly during `view_encode` (restored before submission), retries `.Pending`, closes, and transfers the token on completion.
- `interleave_submissions_retirement_eviction_and_allocations` reinitializes the view with `gputest.renderer(&rig.fixture)` and tracking allocator `va`, registers `defer view_destroy(&rig.view)` before `toks` cleanup (so tokens retire first, view destroys before `mem.tracking_allocator_destroy(&va)`), and preserves all eviction, retired length (`1/2` -> `2/1/1/0`), and zero-leak / zero-bad-free checks.

### 3. [odin/diagram_view/interleave_gpu_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/interleave_gpu_test.odin)
- Asserts `text.PREPARED_BATCH_CAP == 127` and implements Route B (`emit_sprite_span_batched_test`, `view_encode_batched_candidate`) strictly via `gpu.{owns_encoder,reset_clip,emit_quads}`, `paths.{validate_draws,emit_paths}`, and `text.{bind_prepared,emit_prevalidated,upload_prepared_constants,draw_prevalidated_at}` with identical preflight order and clip resets as production `view_encode`.
- `render_bgra_route` renders each route onto a private color through `gputest` and returns packed `4*w` stride BGRA.
- Both GPU parity tests preserve all scales (`1.0`, `2.0`, unequal-ratio `1.37`), 260-line Unicode text, translucent overlaps, 1-pixel clips at `0/127/128/254/255`, half-pixel ties and negative origins, narrow-sprite -> invisible-path -> exact magenta sentinel quad, zero BGRA diff, `non_clear > 100`, sprite-free diff `> 50` (restoring spans/sprites before checking status), and boundary lengths `1/2/126/127/128/254/255` at `1x` and `2x`.

### 4. [odin/diagram_view/bench_interleave/main.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/bench_interleave/main.odin)
- Stable `Host` owner holds `gputest.Fixture` destroyed last via `defer` (checked into exit `code`); separate `.Private` colors `ca`/`cb` per scale are released via `defer finish_color`.
- Uses `gputest.device_name` once (deleted) and checks `gputest.memory(&h.fixture).device_valid` before warmup, after samples, and drained.
- Replaces native `encode_instrumented` with real `gputest.observe` on separate diagnostic commands:
  - Allocates `events` outside timing using checked `events_bound(f)`.
  - Calls `gputest.pass(&cmd, .Clear, clear)` immediately before `observe`, uses only the borrowed command + pass in `observed_callback` (`gpu.begin_overlay` -> `encode_route` -> `gpu.end_overlay`), and verifies `invoked`, `callback_ok`, `ost == .Ok`, balanced `1/1` open/end, and `2 <= event_count <= len(events)`.
  - `parse_events` enforces encoder `1`, single `.Open`..`.End`, checked sums, exact quad/path/sprite event sequences, rejects truncated/unmatched/extra events, matches all 8 `gputest.Counts` fields (`p.counts == gc`), validates sprite uploads against `Σ n` (A) and `Σ ceil(n/127)` (B), and populates reported `Encode_Counts` strictly from parsed events (confirmed by observed `draws(q=1200)` vs histogram `ops(q=1271)`).
  - Pre-submit failures discard first and balance `ctx.sub` once; submitted commands wait to terminal status, close, and balance `ctx.sub`.
- `measure_encode_allocs` tracks `view`, `context`, and `temp` allocators from `begin` through `end`, restores before commit, and requires `0` allocations, `0` peak bytes, and `0` bad frees on both routes.
- `run_timed_sample` runs `begin`, `pass(.Clear, clear)`, and `handle` before ticks, wraps `t0..t1` (`gpu.begin_overlay`, `encode_route`, `gpu.end_overlay`) in a narrow `NS.scoped_autoreleasepool()`, submits/waits outside timing, reads `gputest.gpu_interval` before `close`, and runs zero observation/readback/alloc-tracking during timing.
- Preserves all 4 scenes, histogram gates, CLI options, defaults (`warmup=30`, `pairs=120`), AB/BA pairing, CSV export, and reporting format.

### 5. [odin/diagram_window/gpu_test.odin](file:///Users/taco/gits/tacogips/emaki/odin/diagram_window/gpu_test.odin)
- `readback_at` initializes `fx: gputest.Fixture` at a stable address, registers `defer testing.expect_value(t, gputest.destroy(&fx), .Ok)` before `defer host_free(h)` (confirmed `host_free` -> `host_destroy` -> `host_destroy_render` runs before fixture destruction), and initializes rendering with `gputest.renderer(&fx)`.
- `render_offscreen` runs real `compose_prepare`, creates a `.Private` color, calls `begin`, `pass(&cmd, .Load)`, and `handle(&cmd)`, wraps only `compose_encode(h, raw_cmd, desc, target)` in `NS.scoped_autoreleasepool()`, requires `eerr == .None` and `sub.frame != nil`, runs `readback_bgra` (`stage_bgra`, `commit`, `wait` loop, `take_bgra` `4*w*h`, `close`), balances `sub`, and converts to RGBA.
- Preserves both `offscreen_readback_at_1x` (`320x240`, area `10000`) and `offscreen_readback_at_2x` (`640x480`, area `40000`), all drag/undo/redo transitions, probes `(95,95)`, `(215,95)`, `(305,205)` at tolerance `3`, and red pixel area bounds `(area/2, area]`.

---

## Verification Evidence Audited

- **Log freshness:** [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log) (`2026-12-15 22:16:04`) is newer than all five modified harness files (`21:52:01`–`21:59:17`), `vendor/gekko/text/prepared.odin` (`22:08:28`), and `vendor/gekko/gputest/*` (`21:27:42`–`22:05:19`).
- **`@(test)` count parity:** HEAD == working tree across all five files (`0/4/2/0/2`); package totals match the executed runner counts (`62` in `diagram_view`, `163` in `diagram_window`).

| Gate | Command | Exit | Observed Result | Log |
| --- | --- | --- | --- | --- |
| Diagram view suite | `mise run test:diagram-view` | `0` | 62/62 tests passed (`-vet`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, Metal API Validation Enabled) + `Paint.lean` (243 decls, 95 thms) + `Interleave.lean` (282 decls, 148 thms) | [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log#L1-L18) |
| Diagram window suite | `mise run test:diagram-window` | `0` | App build + 163/163 tests passed (`-vet`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, Metal API Validation Enabled) + `Window.lean` (324 decls, 203 thms) + `window.qnt` (14/14 runs, 1000 samples) + 10/10 replay tests + 100 replayed traces (`leaks=0 bad_frees=0`) | [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log#L19-L3334) |
| Benchmark build | `odin build odin/diagram_view/bench_interleave -vet -o:speed -out:.raven/diagram-fixture-bench` | `0` | Clean `-vet -o:speed` build | [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log#L3335-L3336) |
| Benchmark run (all 8 cases) | `.raven/diagram-fixture-bench --warmup 1 --pairs 2` | `0` | Apple M4, Metal API Validation Enabled, all 4 cases × 1x/2x: `[BGRA=OK]`, `passes=1/1`, observed `draws(q=1200 ...)` & `sprite_uploads(A=260 B=3/260/8/0)`, `allocs=0/0/0 peak=0B bad=0`, valid `dev_alloc`, `fail=0 bad_ts=0` | [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log#L3337-L3386) |
| Diagram view speed tests | `odin test odin/diagram_view -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | 62/62 tests passed (1.889s, Metal API Validation Enabled) | [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log#L3387-L3396) |
| Diagram window speed tests | `odin test odin/diagram_window -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` | 163/163 tests passed (422.45ms, Metal API Validation Enabled) | [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log#L3397-L3489) |
| Strict boundary check | Verifier boundary check + foreground `tests/gpu_boundary.py`, `tests/gekko_boundary.py`, `deps.py` | `0` | `Remaining native references []`; 0 native tokens in all 5 files; production closures free of `gputest` and `*_test.odin` | [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log#L3490) |

---

## Non-Blocking Notes

1. **Pre-verify worker docs:** [implementation.md](file:///Users/taco/gits/tacogips/emaki/tests/diagram-fixtures/implementation.md) and [tests.md](file:///Users/taco/gits/tacogips/emaki/tests/diagram-fixtures/tests.md) carry their pre-verify worker handoff status ("NOT VERIFIED") because those sandboxed workers ran before the external `verify` step; [.raven/diagram-fixtures-check.log](file:///Users/taco/gits/tacogips/emaki/.raven/diagram-fixtures-check.log) (`2026-12-15 22:16:04`) is the authoritative post-publication verification record.
2. **Error-path discard order hygiene:** On early return after an encode error in `render_bgra_route` ([interleave_gpu_test.odin:123-126](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/interleave_gpu_test.odin#L123-L126)), `render_route_bgra` ([bench_interleave/main.odin:712-716](file:///Users/taco/gits/tacogips/emaki/odin/diagram_view/bench_interleave/main.odin#L712-L716)), and `render_offscreen` ([diagram_window/gpu_test.odin:100-103](file:///Users/taco/gits/tacogips/emaki/odin/diagram_window/gpu_test.odin#L100-L103)), `view_submission_done` executes before `defer command_discard`/`discard_checked`. Because failed encodes always return a nil submission and the command is never submitted, this is harmless; calling discard before `view_submission_done` would match `observe_route` and `encode_once_no_done`.
3. **Coordinator follow-up:** Remove the five migrated diagram harness entries from `tests/gpu-migration.txt` and run the full repository verification suite.
