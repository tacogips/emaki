# drawing_view test status

## Verification

The coordinator ran all 48 tests in debug and speed modes with Metal API
validation. The 1× and 2× readbacks matched across edit, undo, redo, save
and reopen. See [round 3 review](review.md) for the independently checked
GPU acceptance matrix and the Lean and Quint checks.

## Test inventory

| File | Kind | Needs GPU | What it checks |
| --- | --- | --- | --- |
| `cpu_test.odin` | boundary | no | Bit classification of NaN, infinity, subnormal and signed zero. Geometry ceilings at and one past each limit (zoom, pan, rects, pixel axes, logical axes, scale). Half-open intersection. Scene limits (shapes, points, label bytes, coordinate 2^24), malformed UTF-8, preview acceptance. Grid interval against a float brute force. Checked add/mul. Lifecycle table rows and a 20000-step random walk over two slots. |
| `differential_test.odin` (new) | differential | no | `grid_axis` against an independent oracle in exact integer ticks (1/64 point) over 4000 seeded random zoom, pan, extent and clip cases. The hit sets must be equal, and the padded interval must contain every oracle index. |
| `gpu_test.odin`, `native_test.odin`, `harness_test.odin` | integration | yes | 1x and 2x real-Metal readback: grid, geometry, order, selection, preview, text, lifetime, failure injection. |
| `replay/main.odin` with `frame.qnt` | model replay | no | Quint ITF traces replayed through the production lifecycle reducer. |
| `Paint.lean` | proof | no | Intersection, ceil pixel mapping, Euclidean phase, grid index interval and bounds, checked guards. |

The new differential test is independent of the existing grid test. The oracle
uses integers only. The existing test compares against `rem_euclid` and float
stepping. It is the only test added this phase.

## Static review

- Every helper the CPU tests use (`make_doc`, `target_at`, `rem_euclid`,
  `VIEWPORT`, `RED`, `WHITE`, `Counts`, `validate_scene`, `validate_kind`,
  the limit constants) is defined in the package. The new file's names
  (`TICKS`, `DOT_TICKS`, `lcg_next`, `int_mod`) do not collide with anything.
- `geometry.odin` classifies floats by bit tests before arithmetic. Its guards
  match the ceilings in `design.md`.
- I did not read `build.odin`, `frame.odin` or the native tests line by line.
  Their correctness is unreviewed here.
- The `implement` phase reported that `types.odin` and `build.odin` were changed
  on disk by something other than the implementer. Re-run the whole suite
  against the current files.

## Limitations

- Compile errors and Lean lemma-name mismatches are the most likely first
  failures. The new test is also uncompiled.
- In the new test, the oracle skips cases where `pq*zq % 4 != 0`. That never
  happens, because `pq` is a multiple of 4. The line is a guard, not a filter.
- `mise.toml` is untouched, as required. The coordinator owns the
  `test:drawing-view` task and the full `mise run test`.
- No ITF traces, seeds or minimized regressions exist. Nothing has run.
- Path sample work is validated only through `paths.validate_draws`. The 256 MiB
  budget does not count Odin-side arrays.
- Native-device review is pending. GPU pixel tests need a real Metal device.

## Commands (repo root)

```sh
mkdir -p .raven/drawing-view-traces
odin check odin/drawing_view -vet -no-entry-point
odin test odin/drawing_view -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-debug
odin test odin/drawing_view -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-speed
.raven/raven lean prove odin/drawing_view/Paint.lean
.raven/raven quint check odin/drawing_view/frame.qnt
RAVEN_RUNNER=odin/drawing_view/replay .raven/raven quint test odin/drawing_view/frame.qnt safe 100 60 12345
```

Record the complete log path, final exit status, seed, compiler version and
Metal device for each command. Keep outputs under `.raven`.
