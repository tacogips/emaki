# drawing_view implementation

Implements [design.md](design.md): a production macOS Metal painter for the canvas portion
of `draw_canvas.rs` (commit 6937479) over a real `drawing.Canvas_Doc`, an optional
`drawing_input.Preview`, a camera, a clipped viewport and the target scale. Odin
dev-2026-12, Darwin only. Only `odin/drawing_view` was touched. No Gekko, `mise.toml`,
dependency, git or network change.

## Round 2 (review.md blockers)

Round 3 review verified the changes below.

| Review item | Change |
| --- | --- |
| 1 High, text beyond 65536 physical px | `build_text`/`build_line` now return `.Limit` unless `lh`, each line `top`, the pen origin, `top + lh` and the final `baseline` pass `derived_ok`/`phys_ok`, before any shaping, upload or `text.Draw` append. Replaced the dead `o.x - size >= box.x1` guard. A prepare that would fail at `text.validate_draws` is now rejected at prepare. |
| 2 High, 2^24 component ceiling | `validate_rect` split into `validate_rect_scalars` (Bad_Input) and `validate_rect_limits` (Limit, now including width and height); `validate_geometry` runs both scalar checks before either limit check. `d.Text` `w`/`h` use `check_coord_f32`. |
| 3 Medium, `Storage` exported | `@(private)` on `Storage`; `Frame.storage` remains a field of it. Removed unused `Test_Hooks.fail_stage`. |
| Low 1 | `painters_ready` also checks `pp.pipeline`. |

Tests added: `cpu_test.odin` (viewport/clip width 2^25, Bad_Input-before-Limit precedence,
text w/h 2^25), `native_test.odin` (four label rows in `numeric_boundaries_through_prepare`
at 1x and 2x, and a scale 8 / zoom 100 case that asserts `.Limit` and an intact prior slot).

**Not done (review item 4, matrix coverage):** text between paths ordering, left/top and
baseline-outside clipping, a live `drawing_input.Controller` freehand preview destroyed
after prepare, nil-encoder/format/usage preflight negatives, `e == .Allocation` in the OOM
sweep, late-error retirement, fractional-scale GPU case, exact cap/cap+1 tests for
`MAX_COMMANDS`, `MAX_COMMANDS_PER_PATH`, `MAX_TEXT_LINES`, `MAX_GRID_CANDIDATES`,
`MAX_RETAINED_BYTES`, grid dot on `x == viewport.width` with a wider clip. These need a
working compiler to write against real pixel output and remain open for the next round.
`Paint.lean` and `frame.qnt` were not changed; no new lifecycle state was added.

## Verification status (read first)

See [verification results](tests.md) and the [independent review](review.md).

## Files

| File | Role |
| --- | --- |
| `types.odin` | Frozen public declarations (`Error`, `Painters`, `Prepare_Input`, `Frame`, `Submission`, `Storage`) and package-private ceilings, `Payload`, `Range`. |
| `geometry.odin` | Pure finite-domain arithmetic: bit classification, checked sum/product guards, half-open intersection, projection, the grid index interval. No Metal. |
| `build.odin` | Whole-input validation, the candidate builder (grid, shapes, selection outline, preview, text) and payload release. |
| `frame.odin` | `frame_prepare`, `frame_encode`, `frame_done`, `frame_destroy` around the reducer, plus the encode preflight and emission. |
| `lifecycle/lifecycle.odin` | Pure slot reducer `step` (package `drawing_view_lifecycle`), shared by the adapter and the replay. |
| `frame.qnt` | Two-slot model, independent invariants `safe`, three deterministic runs. |
| `replay/main.odin` | Typed Raven driver: feeds decoded inputs to the production reducer and compares every observable after every step. |
| `Paint.lean` | Exact integer proofs (no `sorry`, no axioms, no Mathlib). |
| `*_test.odin` | `cpu_test` (no GPU), `gpu_test` and `native_test` (real Metal), `harness_test`. |

## Decisions that refine the design

- **Reducer is a subpackage.** `lifecycle` is a separate directory/package so the replay can
  import it without Metal. It is not part of the frozen `drawing_view` surface. Everything
  else not in the frozen list is `@(private)`; tests reach it from inside the package.
- **One reducer call per transition.** The adapter computes the outcome (staging result,
  preflight result) with real work and then calls `lifecycle.step` once. Prepare in a Held
  slot is judged by the reducer on a copy of the slot before any staging, so Busy never
  allocates. Encode in Empty or Held is judged before preflight.
- **Invisible shapes are culled before the physical bound.** A path whose projected bounds,
  padded by `2 * width + 1`, miss the effective rectangle is skipped after its command count
  is charged; no point of a skipped path is checked against 65536 physical pixels. A path
  that can reach the rectangle must have every point within the bound or the whole
  preparation is `Limit` (never clamped). Validation of values (Bad_Input) still covers
  hidden shapes.
- **Counts that include hidden items.** Shapes, input points and label bytes are counted
  over the whole document during validation. Text lines are counted for labels whose box
  intersects the effective rectangle, including blank lines, before shaping.
- **Grid.** `grid_axis` returns the padded index interval (one index each side, lower bound
  zero); `build_grid` guards the padded product by division and rechecks each candidate with
  the strict overlap and extent test. Quads are emitted x outermost.
- **Text.** Lines are shaped whole with the system family (`""`), `14 z` point size, `18 z`
  line height, baseline from `text.baseline_y`; lines more than one font size beyond the
  clip are skipped, never partially shaped. Empty bitmaps (spaces) produce no sprite.
  `text.validate_draws` needs the attachment, so sprites are validated at encode; prepare
  checks the Gekko limits through `rasterize` and `upload` and charges the texel bytes.
- **Late error.** `frame_encode` returns the live submission together with an error found
  after the first setter. The reducer has already entered Held; the host discards the
  buffer and calls `frame_done`.
- **Test hooks.** `test_hooks` (thread local, private, zero by default) lowers the draw,
  sprite and ticket ceilings so exact-cap and one-over behaviour is testable without 4096
  Gekko preparations. Allocation failure is tested with a failing allocator instead.

## Behavior summary

- Paint order: grid, shapes in `d.shapes` order, the selection outline right after its shape
  (exact `u64` match, `d.bbox` expanded by 4 world units, 1.5 points, `(235,203,139,255)/255`),
  the preview last. A rectangle emits its fill quad then its closed stroke; ellipses are
  stroke-only with 28 segments; arrows are one three-subpath stroke; persisted `Text` is
  clipped Gekko-shaped text. Stroke width is `max(1, width * zoom)` points.
- Frames are caller-owned per slot (`Frame` is zero-initialized by the caller). Encode needs
  no application allocation and uses `metal.emit_quads`, `paths.emit_paths` and
  `text.emit_draws` on the borrowed encoder; the full scissor is set first and restored on
  every touched exit.
- Failure never changes the slot, its payload or its serial (staging failures, preflight
  failures, `Busy`, `Stale`, ticket exhaustion). Replacement releases the old payload once.

## Tests

- `cpu_test`: bit classification, every geometry ceiling at and one over, scene and preview
  validation, 65536/65537 shapes, 1048576/1048577 points, label byte caps, grid interval
  against brute force over 8 zooms x 7 pans x 4 extents x 5 clips, checked arithmetic,
  lifecycle table and a 20000 step random walk.
- `gpu_test` (1x and 2x, real Metal): grid against an independent Rust-style loop (origin,
  signed pan, fractional phase, minimum spacing, clip mask, partial first dot), empty and
  disjoint clips, clipping of mixed scenes, ordered translucent fills/strokes, reversed
  rectangle, freehand bends, width floor, arrow wings (zoom dependent, single coverage),
  unfilled ellipse, selection (high ID, gap, constant width at two zooms, stale/absent,
  covered by a later shape), preview last, `Cancel` and `Focus_Lost` with the real
  controller.
- `native_test`: text against independently placed Gekko line draws (Latin, Japanese,
  mixed, hard breaks, NUL, zoom 1.5), distinct Japanese glyphs, narrow-box clipping with a
  following quad to catch a leaked scissor, empty/degenerate labels, document and preview
  mutation after prepare, repeated frames, two slots with different sizes, reverse
  completion, Busy/Stale rejection, discard before submit, no allocation in encode,
  allocation failure at every stage, preflight failures, ticket exhaustion, path and sprite
  limits, huge/subnormal/largest-finite inputs through the whole preparation.
- ITF replay covers the lifecycle transitions only, never actual GPU completion.

## Not done or not claimed

- No result of any command (see top). No generated files exist under `.raven`.
- No minimized regression traces exist because nothing was run; add them under
  `odin/drawing_view/tests` when a replay fails and is shrunk.
- `mise.toml` was not edited. Suggested task for the coordinator, mirroring `test:drawing`:

```toml
[tasks."test:drawing-view"]
depends = ["build:port-raven"]
run = [
  "odin test odin/drawing_view -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-debug",
  "odin test odin/drawing_view -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-speed",
  ".raven/raven lean prove odin/drawing_view/Paint.lean",
  ".raven/raven quint check odin/drawing_view/frame.qnt",
  "odin build odin/drawing_view/replay -debug -vet -vet-packages:main -out:.raven/drawing-view-replay-debug",
  "odin build odin/drawing_view/replay -o:speed -vet -vet-packages:main -out:.raven/drawing-view-replay-speed",
  "RAVEN_RUNNER=odin/drawing_view/replay .raven/raven quint test odin/drawing_view/frame.qnt safe 100 60 12345",
]
```

- Neon owns tuning; nothing here optimizes. Known cost to revisit: one `paths.Prepared` and
  three Metal buffers per shape, and per-line sprites with no cache across frames.
- Gaps against the design to check on review: path sample work is validated only by
  `paths.validate_draws` over the whole array (no separate counter); the 256 MiB retained
  budget charges buffer lengths and texel bytes but not the Odin-side arrays.

## Commands for the coordinator (from the repository root, foreground)

```sh
odin check odin/drawing_view -vet -no-entry-point
odin test odin/drawing_view -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-debug
odin test odin/drawing_view -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/drawing-view-speed
.raven/raven lean prove odin/drawing_view/Paint.lean
.raven/raven quint check odin/drawing_view/frame.qnt
odin build odin/drawing_view/replay -debug -vet -vet-packages:main -out:.raven/drawing-view-replay-debug
quint test odin/drawing_view/frame.qnt --match '_run$' --backend typescript --seed=12345 --out-itf ".raven/drawing-view-traces/{test}.itf.json"
.raven/drawing-view-replay-debug .raven/drawing-view-traces/*_run.itf.json
RAVEN_RUNNER=odin/drawing_view/replay .raven/raven quint test odin/drawing_view/frame.qnt safe 100 60 12345
```

Create `.raven/drawing-view-traces` first. Record the native device name with the review.
GPU tests need a real Metal device; a missing device fails them by design.

## Round 3: acceptance matrix tests (`acceptance_test.odin`)

Reproduce the acceptance checks from the repository root with

    odin check odin/drawing_view -vet -no-entry-point
    mise run test:drawing-view

New tests (all on the real Metal rig at 1x and 2x unless noted):

| Review item | Test |
| --- | --- |
| Order path -> text -> path, text -> path | `path_text_path_overlap_keeps_submission_order` |
| Preview over shape and selection outline | `preview_overlaps_shape_and_selection_outline_last` |
| Labels clipped at left/top/bottom, baseline outside clip | `glyph_ink_is_clipped_on_left_top_and_below_the_baseline` |
| Live Pen controller destroyed between prepare and encode | `payload_survives_pen_controller_mutation_and_destruction` |
| nil encoder, RGBA8Unorm, no RenderTarget, non-2D attachment | `encode_rejects_nil_encoder_and_bad_attachments_before_any_setter` |
| Late emit error: live ticket, Held, `frame_done` | `late_emit_error_returns_live_ticket_that_frame_done_retires` |
| Fractional 100.4x70.2 on 201x141 (quads oracle; quads+paths+text) | `fractional_anisotropic_target_*` |
| Grid dot exactly on far viewport edge | `grid_dot_on_far_viewport_edge_is_excluded` |
| `MAX_COMMANDS_PER_PATH`, `MAX_COMMANDS` cap and cap+1 | `command_ceilings_are_inclusive` |
| `MAX_TEXT_LINES` cap and cap+1 | `text_line_ceiling_is_inclusive` |
| `MAX_GRID_CANDIDATES` through `frame_prepare` | `grid_candidate_ceiling_is_inclusive_through_prepare` |
| `MAX_RETAINED_BYTES` cap and cap-1 | `retained_byte_ceiling_is_inclusive_and_failure_is_atomic` |
| Injected allocator failure reports `.Allocation` | assertion added to `allocator_failure_at_every_stage_preserves_prior_frame` |

Production changes are private test seams only (public API unchanged): `Test_Hooks.max_bytes`
(`charge` in build.odin) and `Test_Hooks.late_error` (`emit` in frame.odin, fails after the
first range is recorded). Zero values are the production behaviour.

Risks to check first if a test fails: pixel-region constants in the order/clip tests were
derived by hand (glyph ink positions), the fractional oracle assumes the same pixel-center
rule as the 1x/2x oracle, and the grid ceiling test allocates about 21 MB of quads.
