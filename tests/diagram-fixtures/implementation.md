# Diagram GPU fixture migration: implementation

Implements `design.md` (approved in `design-review.md`, round 2) for the five harnesses. The design baseline is `38d585c`. The checkout's latest commit is `b533d41`. I could not run `git diff` to confirm that the five files are unchanged between the two. I read the files as they stood in the working tree before editing them.

## Status

**Source edits are complete. Nothing has been built, run or verified.**

- **No command could be run from this worker.** Every `odin` call (`odin version`, `odin check`), the `python3` patch scripts and `sed -i` were refused with "requires approval". `git -C … diff/status` and compound `cd … && …` commands were refused too. Only `Read`, `Write`, `Edit`, `grep`, `du`, `rm` and similar simple commands ran.
- No `mise run test:diagram-view`, `mise run test:diagram-window`, speed build or `--warmup 1 --pairs 2` run was possible. There is no log, no exit status and no device result to report.
- `.raven/diagram-fixtures-check.log` did not exist when I looked. I created no `.raven` evidence of my own. The scratch directory I used for patch scripts was removed.
- **The code has never been through the Odin compiler.** Expect the coordinator's first build to find ordinary compile errors. I tried to rule out the likely ones (shadowing, unused names, switch exhaustiveness), but a source read is not a compile.
- A static scan of the five files found no `MTL.`, `gekko/metal`, `vendor:darwin` or native selector tokens. Those are the patterns `tests/gpu_boundary.py --strict` rejects. The scan was a grep, not a run of the script.

## Retry 1: verifier result and what changed

The external verifier ran `mise run test:diagram-view` and it exited 1 (log: `.raven/diagram-fixtures-check.log`, 2448 bytes). `odin test odin/diagram_view -vet` reported errors only in `interleave_gpu_test.odin`, and every one traces to the three names below:

- `text.PREPARED_BATCH_CAP` is "not declared by 'text'" (lines 23, 29, 33).
- `text.upload_prepared_constants` is "not declared by 'text'" (line 36).
- `text.draw_prevalidated_at` is "not declared by 'text'" (line 39).
- The `Undeclared name: j` errors at lines 35, 38 and 39 are follow-on errors from the failed `text.PREPARED_BATCH_CAP` constant. The loops `for j in 0 ..< k` are well formed.

The log shows no error in `harness_test.odin`, `interleave_test.odin` or any other file of the package. That is partial evidence that those files type-check. It is not a pass, because the run stopped at the Route B errors. `test:diagram-window` and the benchmark build did not run in this log, so they have no result.

`grep` over `vendor/gekko` still finds none of the three names. I made no source change in this retry. Every available fix is either a native workaround, a local copy of the missing primitive or a weakened Route B check, and the task forbids all three. The retry run did not allow `odin`, `cp` or compound shell commands from this worker either, so I could not build a scratch copy with stand-ins to check the other files further.

**Action for the coordinator:** publish the three names below in `vendor/gekko/text/prepared.odin`, then re-run the four verifier commands. No harness edit should be needed.

## Retry 2: still blocked on the Gekko publication

The verifier ran `mise run test:diagram-view` a second time and it exited 1 with the same errors as retry 1 (log: `.raven/diagram-fixtures-check.log`). `grep -rn` over `vendor/gekko` still finds 0 matches for `PREPARED_BATCH_CAP`, `upload_prepared_constants` and `draw_prevalidated_at`. The coordinator has not published them.

I made no harness edit. Every available fix is a native workaround, a local copy of the missing primitive or a weakened Route B check, and the task forbids all three. The log shows no error in the other four files, which is partial evidence only. The window test, the speed build and the benchmark have not run, so they have no result.

**Needed from the coordinator:** publish the contract below, then re-run the four verifier commands.

## Retry 3: still blocked on the Gekko publication

The verifier ran `mise run test:diagram-view` a third time. It exited 1 with the same errors (log: `.raven/diagram-fixtures-check.log`, 2448 bytes, unchanged). `grep -rn` over `vendor/gekko` still finds 0 matches for `PREPARED_BATCH_CAP`, `upload_prepared_constants` and `draw_prevalidated_at`.

I made no harness edit. The only available fixes are a native workaround, a local copy of the missing primitive or a weakened Route B check, and the task forbids all three. The log shows no error in the other four files. That is partial evidence only. The window test, the speed build and the benchmark have no result.

**Needed from the coordinator:** publish the contract below, then re-run the four verifier commands. Further retries without that publication will fail identically.

## Retry 4: still blocked on the Gekko publication

The verifier ran `mise run test:diagram-view` a fourth time and it exited 1 with the same errors (log: `.raven/diagram-fixtures-check.log`). `grep -rn` over `vendor/` finds 0 matches for `PREPARED_BATCH_CAP`, `upload_prepared_constants` and `draw_prevalidated_at`. `SPRITE_BATCH_CAP :: 127` exists only in `vendor/gekko/text/painter.odin:526`, and no published proc draws one prepared sprite at a batch index.

I made no harness edit. Every available fix is a native workaround, a local copy of the missing primitive or a weakened Route B check, and the task forbids all three. The window test, the speed build and the benchmark have no result. Further retries without the publication will fail identically.

## Blocking dependency: Route B needs a Gekko publication

`vendor/gekko/text/prepared.odin` still lacks the three names the design gates Route B on. `grep` finds no `PREPARED_BATCH_CAP`, `upload_prepared_constants` or `draw_prevalidated_at` anywhere under `vendor/gekko/text`. I did not write to vendor, and I added no native workaround or local substitute.

The Route B code is written against the exact designed contract, so **both test packages and the benchmark fail to compile until the coordinator publishes it**. Missing names are only used by Route B:

| Name | Used in |
| --- | --- |
| `text.PREPARED_BATCH_CAP` (`#assert == 127`, stack array size) | `interleave_gpu_test.odin`, `bench_interleave/main.odin` |
| `text.upload_prepared_constants(enc, consts[:k])` | `emit_sprite_span_batched_test` and `emit_sprite_span_batched_candidate` |
| `text.draw_prevalidated_at(enc, &op.rec.sprite, &op.prepared, j)` | the same two procs |

`diagram_window/gpu_test.odin` and every route-A path need only published API. They do not reference the three names. Because `diagram_view` is one Odin package, the missing names still break `odin test odin/diagram_view` as a whole.

Contract to publish in `vendor/gekko/text/prepared.odin`, as pinned in the design. This is a reference for the coordinator and is not applied anywhere:

```odin
PREPARED_BATCH_CAP :: SPRITE_BATCH_CAP // 127

// Nonnil encoder and 1..127 records; one setVertexBytes of exactly 32 * len(consts) bytes at slot 0.
upload_prepared_constants :: proc(enc: ^gpu.Encoder, consts: []Sprite_Constants)

// Guards nonnil enc, s, s.texture, draw and 0 <= index < SPRITE_BATCH_CAP. Binds s.texture at
// fragment slot 0 unconditionally, sets the half-open scissor
// (left, top, right-left, bottom-top), then one four-vertex .TriangleStrip at vertexStart 4*index.
draw_prevalidated_at :: proc(enc: ^gpu.Encoder, s: ^Sprite, draw: ^Prepared_Sprite, index: int)
```

Observed result per chunk of k sprites: one slot-0 `.Vertex` of 32k bytes, then k `.Draw` events at starts `4*j`, with no extra uploads, planning or allocation.

No other primitive was found missing. `gputest.{init,destroy,renderer,make_color,release_color,begin,pass,handle,open,end,stage_bgra,commit,wait,take_bgra,gpu_interval,observe,discard,close,memory,device_name}` and `gpu.{set_clip,reset_clip,begin_overlay,end_overlay,owns_encoder,emit_quads,ndc_x,ndc_y,Rect,Quad,Pixel_Box,Clear_Color}` cover everything else.

## Changes by file

### `odin/diagram_view/harness_test.odin`

- `Rig` embeds `using fixture: gputest.Fixture` and has `t: ^testing.T`. Untouched callers keep `&rig.renderer`. `rig_init` checks that `gputest.renderer(&r.fixture) == &r.renderer` and is ready, and checks every `gputest.destroy` status on the rollback paths.
- `rig_destroy` destroys the view, the painters and then the fixture, and checks `destroy == .Ok` against `r.t`.
- New shared helpers:
  - `clear_color`.
  - `command_discard`.
  - `readback_bgra`.
  - `bgra_to_image`.
- `readback_bgra` ends the encoder, stages, commits and waits through `.Pending`. It then takes exactly `4wh` BGRA bytes and closes. Any pre-submit failure discards, and every path leaves the command empty.
- `render_raw` uses a private color, `begin`, `open(.Clear, CLEAR)` and, for narrow-first, `gpu.set_clip(enc, size, {5,5,12,12})`. The encode target is passed unchanged. `view_encode` runs in a narrow `NS.scoped_autoreleasepool()` block. R and B are swapped once into temp storage. The view token is balanced once after the terminal wait or discard.
- The compositor oracle, fixtures and `compare_image` are unchanged apart from `metal.Rect` becoming `gpu.Rect`.

### `odin/diagram_view/interleave_test.odin`

- The two trace tests stay CPU-only.
  - `Sprite_Trace_Sink.draw` and `Trace_Draw` carry a borrowed `^text.Sprite`, an `int` vertex start and an `[4]int` (x, y, width, height) scissor.
  - `recs: [4]Sprite_Rec` stays in place, with no fabricated texture pointers.
  - Every draw is compared with `&want.rec.sprite`.
  - The batch-size copy there stays a local `127`.
- `render_expect_rejected` renders on a private color through `gputest`. Even rejected cases are submitted and every clear pixel is inspected. The assertions on `err`, nil submission, in-flight and encodes stay before any token release.
- `encode_once_no_done` runs `begin`, `open(.Clear, 0.1/0.2/0.3/1)`, an allocator-counted `view_encode` (allocators restored before any later step), `end`, `commit`, `wait` and `close`, with no staging. It returns the token for delayed reporting.
- In the retirement test:
  - The view is reinitialised from `gputest.renderer(&rig.fixture)` with the tracking allocator.
  - `defer view_destroy` is registered right after that and runs before the allocator's destroy.
  - A `toks: [4]Submission` array has a defer registered last, so it runs first and balances unreported tokens.
  - Reported entries are zeroed, and the explicit `view_destroy` before the leak asserts is kept.

### `odin/diagram_view/interleave_gpu_test.odin`

- `render_bgra_route` renders each route on its own private color through `gputest`. It returns tightly packed BGRA (stride `4w`), freed with the default allocator. Comparison, sentinel, coverage and no-sprite checks are untouched.
- The Route B candidate is `view_encode_batched_candidate` on `gpu`, `paths` and `text`:
  - production preflight order;
  - `gpu.reset_clip` at entry, after sprite spans, on path error and at exit;
  - `gpu.emit_quads`, `paths.emit_paths`, `text.bind_prepared` and `text.emit_prevalidated` for singletons;
  - chunked `upload_prepared_constants` and per-sprite `draw_prevalidated_at` for longer spans, with a stack array sized by `text.PREPARED_BATCH_CAP`.

### `odin/diagram_view/bench_interleave/main.odin`

- `Host` holds a `gputest.Fixture` at a stable address. Separate A and B colors are made per scale and released on every path.
- Failed releases and a failed `destroy` set a nonzero exit code through the named result of `run`.
- The old `encode_instrumented` is gone. Diagnostics run through `gputest.observe`:
  - `pass(.Clear, clear)` is prepared immediately before the observe call.
  - The callback uses only the borrowed command with `begin_overlay`, runs route A or B and always ends after a successful open.
  - The `dv.Submission` is saved in caller storage.
  - Event storage is allocated outside timing from a checked bound: 2 + 2·quads + 2·sprites + 3·draws.
  - `parse_events` implements the design's grammar with checked sums. It requires encoder 1, one Open and one End, and rejects truncated, unmatched, extra or trailing events.
  - Recomputed totals must equal the observed `gputest.Counts` field by field.
  - Sprite uploads and draws are checked against Σn for A and Σceil(n/127) for B.
  - Counts reported come from events only.
  - Any pre-submit failure discards first and then retires the token once. Submitted work is waited and closed, and never discarded.
- Parity renders A and B separately and compares every packed BGRA byte. It requires positive B coverage against the rounded clear, equal quad, path and sprite counts, and zero remaining in-flight.
- The allocation check tracks the view, context and temp allocators from `begin` through `end` and restores them before commit. It requires zero allocations, zero peak bytes and zero bad frees for each route.
- Timed samples:
  - `begin`, `pass(.Clear)` and `handle` happen before timing.
  - A narrow pool wraps `t0`, `gpu.begin_overlay`, the route, `gpu.end_overlay` and `t1`.
  - Commit and wait are outside the interval.
  - `gputest.gpu_interval` supplies GPU time before `close`.
  - Failed encodes are discarded and tokens retired.
- `gputest.device_name` is used once and its clone deleted. `gputest.memory(...).device_valid` is required at the before-warmup, after-samples and drained points.
- Scenes, CLI, defaults (30 warmup, 120 pairs), filters, CSV and reporting lines are unchanged.

### `odin/diagram_window/gpu_test.odin`

- `render_offscreen` takes the fixture. It uses `make_color(.Private)`, `begin`, `pass(&cmd, .Load)` and `handle`. `compose_encode` runs alone inside a narrow `NS.scoped_autoreleasepool()` block, ending before staging.
- A nonnil submission is required. Then comes the stage, commit, wait, take and close sequence, and the token is balanced once.
- `readback_at` initialises the fixture first and destroys it last. The host is freed before it, and the host renderer is `gputest.renderer(&fx)`.
- Probes, tolerances and red-area bounds are unchanged.

## Review finding mapping

| Round 1 finding | Where |
| --- | --- |
| CPU trace sprite identity | `interleave_test.odin` `Sprite_Trace_Sink`, `Trace_Draw` and the two trace tests |
| Lexical pool | `NS.scoped_autoreleasepool()` blocks in the window test, `render_raw` and the other render helpers, the allocation check and timed samples |
| Timed path and observed-failure retirement | `run_timed_sample`, `observe_route` |
| Coordinator API contract | Section above |
| `Rig` teardown and retirement defer order | `rig_destroy`, retirement test |
| Event parser invariants | `parse_events`, `events_bound`, `expected_sprite_uploads` |
| Baseline SHA | `design.md` |

## Residual risks the coordinator should expect

- **Compile-level.**
  - `run` assigns the exit code from defers through its named result. If Odin does not allow that, move the checks into `finish_*` helpers.
  - `defer if st := …; st != .Ok {…}` is used in `run`.
  - `defer { for … }` and `defer testing.expect_value(…)` with arguments evaluated at scope exit.
- **Observed grammar.** `parse_events` follows the design review's reading of `paths/encode.odin` (path = `.Vertex` + `.Fragment` of equal length + `.Draw`, slot 0). I did not run it against a live observation. A mismatch would fail the benchmark's observed step loudly, not weaken it.
- **Sample intervals.** `t0` sits just before `begin_overlay` and `t1` just after `end_overlay`, per the design. The timings are therefore not comparable with the pre-migration numbers, which started the clock before opening the native encoder.
- **Autorelease.** Only the external encode regions are pooled. Everything else relies on gputest's internal pools.

## Verification the coordinator must run

After publishing the three names:

1. `mise run test:diagram-view`
2. `mise run test:diagram-window`
3. `odin build odin/diagram_view/bench_interleave -vet -o:speed -out:.raven/diagram-fixture-bench`
4. `.raven/diagram-fixture-bench --warmup 1 --pairs 2`, which must run all eight case-and-scale combinations with both routes
5. `python3 tests/gpu_boundary.py --strict`

Record each exit status and complete log path. An incomplete log is not a pass.

## Retry 5

Grep over vendor still finds none of PREPARED_BATCH_CAP, upload_prepared_constants, draw_prevalidated_at. No harness edit made. This worker could not run mise/odin (approval refused), so no new log; the last log is .raven/diagram-fixtures-check.log from the earlier failing run. Coordinator must publish the three names in vendor/gekko/text/prepared.odin, then rerun the verifier commands.

## Retry 6

Still blocked. `grep -rn` over `vendor/` finds no `PREPARED_BATCH_CAP`, `upload_prepared_constants` or `draw_prevalidated_at`. `vendor/gekko/text/prepared.odin` still exposes only `prepare_sprite`, `validate_prepared`, `bind_prepared` and `emit_prevalidated`, and the last two take `^MTL.RenderCommandEncoder`, not `^gpu.Encoder`. Route B therefore also needs `bind_prepared` and `emit_prevalidated` on `gpu.Encoder`, or the three designed names must be the only entry points. Coordinator: confirm which. I made no harness edit.

Mise was refused again (requires approval), so there is no new log. The failing log is `.raven/diagram-fixtures-check.log`, exit 1, with the same errors as before.

## Retry 7

Still blocked. `grep -rn` over `vendor/` finds none of `PREPARED_BATCH_CAP`, `upload_prepared_constants` or `draw_prevalidated_at`. `bind_prepared` and `emit_prevalidated` in `vendor/gekko/text/prepared.odin` (lines 47 and 55) still take `^MTL.RenderCommandEncoder`, not `^gpu.Encoder`. I made no harness edit, because every available fix is a native workaround, a local copy of the missing primitive or a weakened Route B check.

`mise run test:diagram-view` was refused in this session (requires approval), so there is no new log. The last verifier log is `.raven/diagram-fixtures-check.log` (exit 1, same errors as retry 1).

Needed from the coordinator, in `vendor/gekko/text/prepared.odin`:
- publish `PREPARED_BATCH_CAP`, `upload_prepared_constants` and `draw_prevalidated_at` as pinned in the contract above;
- confirm that `bind_prepared` and `emit_prevalidated` also take `^gpu.Encoder`.

Then re-run the four verifier commands. Further retries without this fail identically.

## Retry 8

Re-checked: `vendor/` still lacks `PREPARED_BATCH_CAP`, `upload_prepared_constants` and `draw_prevalidated_at`; `bind_prepared` and `emit_prevalidated` (prepared.odin:47, 55) still take `^MTL.RenderCommandEncoder`. `mise run test:diagram-view` was refused again (command could not be approved), so there is no new log. No harness edits. Same coordinator action as Retry 7.

## Retry 9

Still blocked. `grep -rn` over `vendor/` finds none of `PREPARED_BATCH_CAP`, `upload_prepared_constants` or `draw_prevalidated_at`. `bind_prepared` and `emit_prevalidated` (`vendor/gekko/text/prepared.odin`, lines 47 and 55) still take `^MTL.RenderCommandEncoder`. The latest verifier log is `.raven/diagram-fixtures-check.log` (2448 bytes, exit 1, the same Route B errors in `interleave_gpu_test.odin` only). I made no harness edit and ran no new verifier command, because the result would be identical. Coordinator action is as in Retry 7: publish the three names and give `bind_prepared` and `emit_prevalidated` `^gpu.Encoder` overloads, then rerun the four verifier commands.

## Retry 10

Still blocked. `grep -rn` over `vendor/` finds none of `PREPARED_BATCH_CAP`, `upload_prepared_constants` or `draw_prevalidated_at`. `bind_prepared` (prepared.odin:47) and `emit_prevalidated` (prepared.odin:55) still take `^MTL.RenderCommandEncoder`, so the Route B singleton path also cannot use `^gpu.Encoder`. `.raven/diagram-fixtures-check.log` (2450 bytes, exit 1) shows the same Route B compile errors, all in `interleave_gpu_test.odin`. `tests/diagram-fixtures/review.md` does not exist. I made no harness edit and re-ran no verifier, because the result would be identical. Coordinator action as in Retry 7.

## Retry 11

Still blocked. `grep -rn` over `vendor/` still finds none of `PREPARED_BATCH_CAP`, `upload_prepared_constants` or `draw_prevalidated_at`; `bind_prepared` (prepared.odin:47) and `emit_prevalidated` (prepared.odin:55) still take `^MTL.RenderCommandEncoder`. `review.md` does not exist. No harness edit, no verifier rerun (identical result expected). Coordinator action as in Retry 7.

## Retry 5: Gekko publication is now present; still not compiled

The verifier's last log (`.raven/diagram-fixtures-check.log`, `mise run test:diagram-view`, exit 1) is the retry 1-4 failure: three undeclared `text` names. That log predates the publication.

`vendor/gekko/text/prepared.odin` now declares all three names:

- `PREPARED_BATCH_CAP :: SPRITE_BATCH_CAP` (127, per `painter.odin`).
- `upload_prepared_constants(enc, consts: []Sprite_Constants)` guards nil enc and 1..cap records, then does one `setVertexBytes` of `32 * len` bytes at slot 0.
- `draw_prevalidated_at(enc, s, draw, index)` guards nil enc, s, s.texture and draw and `0 <= index < cap`. It binds the texture at fragment slot 0, sets the half-open scissor, then draws one four-vertex `.TriangleStrip` at `4*index`.

This matches the contract pinned in `design.md`. Both procs take `^MTL.RenderCommandEncoder`. `gpu.Encoder` is `:: MTL.RenderCommandEncoder` (`vendor/gekko/gpu/pass.odin:23`), so the harness's `^gpu.Encoder` arguments type-check against them without a cast. The harness calls (`interleave_gpu_test.odin:23-39`, `bench_interleave/main.odin:128-167,427,1095`) use the names as published.

I made no harness edit in this retry, since none is needed.

**Not verified.** This worker still cannot run `mise` or `odin`; every attempt was refused with "requires approval". There is no new log, exit status or device result.

The status of the four verifier commands is therefore unchanged:

- `test:diagram-view`: no result since publication.
- `test:diagram-window`: never run.
- speed build: never run.
- `--warmup 1 --pairs 2` benchmark: never run.

**Action for the coordinator:** re-run the four verifier commands against the current vendor tree. Any new failure should be ordinary compile or runtime findings in the five harness files.
