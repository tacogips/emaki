# bento_view implementation

## Packages

| Path | Package | Imports | Role |
| --- | --- | --- | --- |
| `interaction/` | `bento_interaction` | core, `odin/bento_grid`, Gekko `color`, `popup`, `ui` | Headless view: themes, icons (as primitive lists), content store, layout, routing, capture, focus, tooltip, snapshot, frame lifetime state machine. |
| `.` | `bento_view` | interaction, `vendor/gekko/gpu`, `vendor/gekko/shapes`, `vendor/gekko/text` | Ordered shape and sprite painter (SDF instance pipeline in `vendor/gekko/shapes/shapes.metal`, CoreText sprites). No window dependency. |
| `example/` | `main` | painter, interaction, `vendor/gekko/window` | Interactive window, adapter, service timer, `--smoke`. |
| `replay/` | `main` | interaction, `vendor/raven/quint-odin` | ITF replay driver. |
| `tests/consumer`, `tests/render_consumer` | test | public APIs only | External consumers (headless and native pixel readback). |
| `view.qnt`, `proofs/View.lean` | | | Quint model and Lean proofs. |

`odin/bento_grid` is the only card layout authority and is used through its public API:
`grid_committed` for hits and scroll extent, `grid_view` for paint and preview, a single
`grid_load` for each content edit, `grid_set_visible`, and its drag session procedures. The grid
sources are unchanged.

## Behavior notes and decisions

- Capture is Idle, Armed, Pointer_Drag or Keyboard_Drag. A pointer outside the viewport forces a
  grid miss. Release inside commits at the fresh point. A release with no target or outside
  explicitly cancels the grid session. If a terminal event fails, only the still-current capture
  is cleaned up and the grid's rejection status stays visible in `Result.grid`.
- Focus order is toolbar first, then committed cell order. Repair order after content or
  visibility change: counterpart action (Chip_Remove to Chip_Add and back), next surviving key in
  the old order, previous, first, none.
- `view_update` is a staged replacement: allocate, copy, one `grid_load`, then swap. On any
  failure the old content, arrangement and focus remain.
- Device edges are `ceil(scale * e - 0.5)` clamped to the target; the shader clips against an
  integer half-open pixel box. Scroll clamp is `[0, max(0, content - viewport)]`.
- Painter: one instanced pipeline (`vendor/gekko/shapes/shapes.metal`, 96 byte `Inst`; fill, border, round and butt
  line, arc), straight source-over blend like Gekko, one persistent shared instance buffer
  reused across frames, spans in paint order, cards outside the viewport culled before any
  instance or text shaping. Identical frames (same view stamp, target, content revision) are
  served without rebuilding. The in-flight lifetime is the `chart_view` state machine
  (`interaction/lifetime.odin`).
- Semibold text is faux bold (second draw offset by 0.4 pt) because Gekko text has one weight.
- Interaction for the example: the host applies effects after the event hook returns
  (`Activated`, `Chip_Remove`, `Chip_Add`, `Hide_Panel`) with `view_set_visible` / `view_update`.
  The example assumes the view reports visibility effects without applying them itself; if
  `view_set_visible` is already applied by routing, the host call is idempotent.

## Review round 2 changes

- Interaction: `view_update`/`view_load` keep the previous focus order across the store swap, so
  focus repair finds the next, then previous surviving key. A hidden panel's control, a removed
  toolbar chip or a restore chip with a different local id repairs to the same panel's
  counterpart chip (`panel_counterpart`). `Effect.id` for chips is the item's target, else its
  local id (an in-panel chip no longer reports its panel). `make_key` only overrides the panel
  with the item's target in toolbar scope. `Pointer_Kind.Leave` marks the frame dirty when it
  clears hover. `Capture.rev` stores the grid revision observed at drag begin and is used for
  every move, commit and cancel. Rejected and no-target drag ends refresh the layout in the same
  dispatch. `view_clip_rect` intersects with the viewport. `Snapshot.pointer_cursor` is set for an
  enabled hovered control.
- Painter: empty or negative bounds emit no primitives for all 21 icons and the spinner,
  standalone `.Header` (`bento_section_header`) draws the semibold title and right-aligned
  subtitle, and hover/press styling is gated on enabled.
- Example: in-panel controls change host state, in-panel chips edit the host list and never hide
  a panel, toolbar chips are rebuilt from `view_all_items` and `view_visibility` (removable chip
  while shown, add chip while hidden, including all hidden), and the initial arrangement has
  paired and single rows. `--smoke` freezes spinner time and waits for a newly encoded, settled
  frame after each step. It checks hover, theme, refresh, spinner toggle, exact wheel sign,
  focus, selection, pill, disabled click, pointer drag preview and cancel, drag commit, keyboard
  reorder, commanded spinner phase, chip remove and add (18 checks) and then resize.
- Tests: `interaction/regression_test.odin`, `painter_test.odin` (allocation sweeps for init
  and prepare, instance limit, warm heap calls, offscreen culling, prepare timings that are
  printed, never asserted), `example/adapter_test.odin`, exact wheel sign in
  `tests/consumer`. `check.py` now tests all six packages, inspects linkage of the replay runner
  and the example, and tampers initial, middle and final states, `cons`, `stat`, `effs` and an
  extra field.

The external render consumer reads back an encoded frame after replacing its
view content. A second prepare returns Busy and the first generation remains
unchanged until Metal reports completion. The icon atlas test checks landmarks
and negative space for each of the 21 symbols. Both tests exercise 1× and 2×.

## Frame validation and warm rendering

The smoke driver waits for a submitted frame with current metrics and a settled
painter before advancing interaction steps. Metal validation on Apple M4 passed
18 interaction checks, with 20 submissions, 20 completions and no GPU failures.
The demo and replay dependency checks reject production imports of
Odin test sources. The 66 interaction tests include custom theme tokens, tooltip
placement and dismissal even when a scroll event cannot change the offset.
Allocation failure tests rebuild the painter for each failure ordinal. The icon
oracle also checks swapped and omitted glyphs.

The external consumer's `test_warm_view_cost` alternates toolbar hover and
updates the spinner phase on every frame. It renders to a reusable private
320×240 target at 1×. Each case warms 16 frames, then measures 1,000 new command
buffers. The CPU timers exclude submission and waiting for completion.

Apple M4, Odin dev-2026-12, `-o:speed`, Metal API validation off, concurrent
test workload. Times are microseconds from one run, not pass thresholds.

| Panels | Visible | Prepare median | Prepare p95 | Encode median | Encode p95 |
| ---: | ---: | ---: | ---: | ---: | ---: |
| 8 | 2 | 5.38 | 24.67 | 25.58 | 110.12 |
| 400 | 2 | 7.54 | 38.62 | 39.79 | 167.33 |

Both cases emitted 47 instances in 7 spans, 4 instance draws and 5 text draws,
with one 4,512-byte upload per frame. Every measured frame checks instance and
span counts against the corresponding hover state. Each case recorded zero
context, temporary and painter allocator calls, instance buffer creations,
array growth events, sprite misses, evictions and native text measurements.
These counters exclude driver internals. No GPU timing was inferred.

The Quint model does not cover capture revision, cursor hints or leave redraw.
The native regression tests exercise these separately.

## Known limitations

- Translucent overlapping icon stroke joints can blend twice (each primitive is its own
  instance).
- Instance upload is the whole array per rebuild; unchanged frames reuse via the frame key.
- `vendor/gekko/paths` is not used (its prepared paths are position-baked).
- Items are top-aligned in flow rows. Chip and remove-button sizes are this port's own choices;
  icon-label button text is 12 pt.
- The archived Rust sources were ported from `.raven/bento-reference` (commit 6937479); exact
  palette literals are in `interaction/theme.odin`.

## Verification

Run `mise run verify:bento-view` for the package checks and
`mise run smoke:bento-view` for the native macOS interaction sequence.
See [test coverage](tests.md) for the model boundary and replay checks.

## Drag and allocation checks

The render consumer uses a 240 × 320 target so both cards can participate
in drag and drop. It checks every skeleton bar at its interior, endpoint
and gap. Moving the translucent chip within the target exposes the pixels
under the original probe, allowing a source-over comparison for each theme
and scale. The snapshot's borrowed slices are read before moving the chip.

The warm benchmark captures the original context and temporary allocators
before either trial. It restores both after each trial and on exit. This
keeps the second trial from wrapping its own counting allocator.

The ghost-layering probe is moved to the flat interior of the toolbar button
(`tool.x+4`, `tool.y+10`) and asserted to lie inside it. The expectation is
relative to the pixel rendered in the same scene before the drag
(`over(base, surface_elevated)`), not to a standalone-button fill, so the
toolbar's own compositing in the view cannot invalidate it.
