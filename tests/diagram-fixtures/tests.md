# diagram-fixtures: test audit and verification status

## Status: NOT VERIFIED. Nothing was built or run.

This worker (second attempt) could not run `odin`, `mise`, `python3` or any
compound shell command. Every attempt returned "requires approval". Only
single read-only commands (`grep`, `ls`, `cat`) ran. There is no
`.raven/diagram-fixtures-check.log`, no exit status and no pixel or timing
output. No result below is a pass.

## Blocker for the coordinator (Gekko repair)

`vendor/gekko/text` does not export these three names. A grep of
`vendor/gekko/text` for each name found nothing on 2026-12-15:

| Name | Needed signature / value |
| --- | --- |
| `PREPARED_BATCH_CAP` | `:: 127` (`size_of([127]Sprite_Constants) == 4064 < 4096`, the Metal inline-bytes limit) |
| `upload_prepared_constants` | `(enc: gpu.Encoder-like handle, consts: []Sprite_Constants)`, one upload per call, at most `PREPARED_BATCH_CAP` entries |
| `draw_prevalidated_at` | `(enc, sprite: ^Sprite, prepared: ^Prepared, index: int)`, draws one pre-validated sprite from the constants uploaded last |

`implementation.md` has a reference body. Until these exist, the whole
`diagram_view` test package and `bench_interleave` fail to compile. The
use sites are `interleave_gpu_test.odin:23-39` and `bench_interleave/main.odin`
lines 128-167, 427 and 1095. `diagram_window` doesn't depend on them.

I added no native workaround. The Route B candidate would have to go
through the missing text API or else lose the Route B vs Route A comparison.

## Static audit (grep only, not a compile)

- The five owned files have no `MTL.`, `gekko/metal`, `vendor:darwin` or
  `objc` matches. `tests/gpu_boundary.py --strict` has not been run.
- The only matches for the three missing names are the use sites above.

## Coverage map (original behavior to ported harness)

| Original coverage | Where it lives now |
| --- | --- |
| Real render and readback of A/B interleave scenes, independent pixel oracle | `harness_test.odin` (`Rig` embeds `gputest.Fixture`, oracle code unchanged), `interleave_gpu_test.odin` |
| CPU trace tests (sprite pointer, integer scissors) | `interleave_test.odin` |
| Rejection and retirement lifetime negatives | `interleave_test.odin` via `gputest`, with the design's defer order |
| Draw counts and encoder order from real events | `bench_interleave` via `gputest.observe`, with a checked event parser |
| Allocation check, timed samples, parity check | `bench_interleave/main.odin` |
| Window compose path | `diagram_window/gpu_test.odin` (`pass(.Load)`, `handle`, `compose_encode` in a narrow autorelease pool) |

## Unverified at runtime (check first after publication)

1. The path-draw event shape (`.Vertex`, `.Fragment`, `.Draw`) must match
   what the observer records.
2. Whether `run` can set its exit code from a defer. If not, move those
   checks into helper procedures.
3. Ordinary compile errors, since the code has never been through the compiler.

## Commands to run after publication

```
mise run test:diagram-view
mise run test:diagram-window
odin build odin/diagram_view/bench_interleave -vet -o:speed -out:.raven/diagram-fixture-bench
.raven/diagram-fixture-bench --warmup 1 --pairs 2
python3 tests/gpu_boundary.py --strict
```

Read `.raven/diagram-fixtures-check.log` after any failure.

## Regression strengthening

I added no new tests in this attempt, because I can't compile to confirm
they're correct. Adding unbuilt tests on top of unbuilt ports would hide
failures. I recommend the following once the build is green:

- A test that fails if the observer records zero draws for a non-empty scene.
  That would catch an observer that counts nothing.
- A chunk-boundary test with spans of exactly 126, 127 and 128 sprites, to
  cover the `PREPARED_BATCH_CAP` split.

## Retry 2 (2026-12-15)

A grep of vendor/gekko for the three names still finds nothing. The last recorded
`mise run test:diagram-view` run (exit 1, `.raven/diagram-fixtures-check.log`) fails only in
`interleave_gpu_test.odin` on those names. Window test, speed build and benchmark are
unverified. No harness edits were made. Re-run the verifier commands once Gekko publishes the names.

## Retry 5 (2026-12-15)

Still NOT VERIFIED. `mise run test:diagram-view` was refused for approval in this worker, so the last log is the earlier exit-1 run in `.raven/diagram-fixtures-check.log`.

Gekko gaps for the coordinator (`vendor/gekko/text/prepared.odin`):
1. Missing: `PREPARED_BATCH_CAP` (127), `upload_prepared_constants(enc: ^gpu.Encoder, consts: []Sprite_Constants)`, `draw_prevalidated_at(enc: ^gpu.Encoder, s: ^Sprite, p: ^Prepared_Sprite, index: int)`.
2. `bind_prepared` and `emit_prevalidated` still take `^MTL.RenderCommandEncoder`. `view.odin` and the harnesses call them with `^gpu.Encoder`. Production `view.odin` has the same mismatch, so Gekko needs `gpu.Encoder` versions.

No harness edits were made. No native workaround, local copy or weakened check was added.

## Retry 6 (2026-12-15)

Still NOT VERIFIED. `mise run test:diagram-view` was refused ("requires approval") in this worker, so no new log exists. The last log is the old exit-1 run in `.raven/diagram-fixtures-check.log`.

Source reads this round:
- `vendor/gekko/text/prepared.odin` now defines `PREPARED_BATCH_CAP` (line 62), `upload_prepared_constants` (64) and `draw_prevalidated_at` (72). The earlier blocker is gone.
- `bind_prepared` (47) and `emit_prevalidated` (55) take `^MTL.RenderCommandEncoder`. `gpu.Encoder :: MTL.RenderCommandEncoder` (`vendor/gekko/gpu/pass.odin:23`) is an alias, so the harness calls type-check by reading. This is not a compile.
- A grep for `MTL.`, `gekko/metal` and `vendor:darwin` finds 0 hits in all five owned files.
- `@(test)` counts: `interleave_test.odin` 4, `interleave_gpu_test.odin` 2, `diagram_window/gpu_test.odin` 2.

No harness edits were made. Unrun, with no result: `test:diagram-view`, `test:diagram-window`, the `-o:speed` benchmark build, the `--warmup 1 --pairs 2` benchmark and `gpu_boundary.py --strict`. Re-run these four verifier commands plus the boundary check. The proposed new tests from "Regression strengthening" stay unwritten until a build is green.
