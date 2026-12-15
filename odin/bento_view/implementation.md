# bento_view implementation

## Packages

| Path | Package | Imports | Role |
| --- | --- | --- | --- |
| `interaction/` | `bento_interaction` | core, `odin/bento_grid` | Headless view: themes, icons (as primitive lists), content store, layout, routing, capture, focus, tooltip, snapshot, frame lifetime state machine. |
| `.` | `bento_view` | interaction, `vendor/gekko/metal`, `vendor/gekko/text` | Darwin Metal painter (SDF instance pipeline in `bento.metal`, CoreText sprites). No window dependency. |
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
- Painter: one instanced pipeline (`bento.metal`, 96 byte `Inst`; fill, border, round and butt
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
