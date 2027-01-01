# emaki_diagram_view tests

## Status

- Round 1 (independently reviewed, `review.md`): 39 tests (`cpu_test.odin` 17, `extra_test.odin`
  14, `gpu_test.odin` 8) passed with zero leaks and bad frees under default, `-o:speed` and
  `-disable-assert`; `odin check -vet -no-entry-point` clean; `Paint.lean` proved.
- Round 2 (independently reviewed): `regression_test.odin` (10 tests) and the `Paint.lean`
  additions passed: 49/49 tests, 92 theorems.
- Round 3: `followup_test.odin` (6 tests, below) and two new `Paint.lean` theorems
  (`empty_candidate_within_budget`, `previewsFinite_reject`) were **not compiled, run or
  proved** in the authoring session (the shell refused `odin`, `mise` and `.raven/raven`).
  Treat them as unverified until the commands below pass. No existing test was edited.

Run from the repository root, in the foreground:

```
mise run test:diagram-view
# or
odin test odin/diagram_view -vet -out:.raven/diagram-view 2>&1 | tee .raven/diagram-view-test.log
.raven/raven lean prove odin/diagram_view/Paint.lean 2>&1 | tee .raven/diagram-view-proof.log
```

Metal is required; a missing device or skipped case counts as failure.

## Files

| File | Role |
| --- | --- |
| `cpu_test.odin` | Colors, styles, conversion, handle inversion, ordering, limits, atomic rejection, reuse, generation bounds. |
| `extra_test.odin` | Differential, boundary, allocation counting, validation and integration tests. |
| `gpu_test.odin` | Offscreen Metal readback against an independent oracle at 1x, 2x, 1.37x and zoom 1 / 1.375. |
| `regression_test.odin` | One independent regression per round 2 finding, plus new acceptance readbacks. |
| `harness_test.odin` | Rig, fixtures, readback, oracle. Only place that waits or reads back. |

## `regression_test.odin`

| Test | Finding | Fails on R1 because |
| --- | --- | --- |
| `sprite_scissor_never_leaks_into_quads_after_sprites_or_invisible_paths` | 1 | the quad after a sprite and an invisible path span was clipped by the sprite scissor (readback at 3 scales) |
| `sprite_records_are_allocated_and_freed_with_the_view_allocator` | 2 | `Sprite_Rec` came from `context.allocator` |
| `long_hard_lines_wrap_without_materializing_the_unwrapped_line` | 3 | the full 12000 pt line was rasterized (`Limit` at 2x) and cached |
| `paint_index_covers_the_offset_connector_label_anchor` | 4 | the label anchor was outside the paint box (index query and prepare) |
| `paint_index_covers_the_unrotated_box_of_a_rotated_missing_shape` | 4 | only the rotated box was indexed |
| `checked_u64_helpers_match_the_proved_guards` | 5 | no checked helpers existed |
| `failed_candidates_restore_the_stamps_of_reused_sprites` | 5 | a failed candidate kept the raised `used` stamp and counters |
| `raised_generation_limits_never_allocate_after_publication` | 5 | `v.retired` was reserved only for the default limit |
| `labels_interleave_with_later_translucent_paths_at_every_scale_and_zoom` | 7 | no path, text, path pixel test existed (3 scales x 2 zooms) |
| `multiline_unicode_labels_match_independent_placement` | 7 | wrapped Unicode was never read back (3 scales x 2 zooms) |

## `followup_test.odin` (round 3)

| Test | Follow-up |
| --- | --- |
| `sidecar_build_reports_every_one_shot_allocation_failure` | checked one-shot allocation in sidecar builders (every allocation point, no leaks) |
| `resolve_dash_reports_a_failed_pattern_allocation` | no truncated dash pattern |
| `prepare_is_atomic_under_every_one_shot_view_allocation_failure` | `view_prepare` leaves published frame, scene and cache untouched |
| `element_labels_with_nul_bytes_never_collide` | NUL-safe element label keys |
| `candidate_budget_is_enforced_when_the_clip_draws_nothing` | retained budget for zero-op candidates |
| `nonfinite_previews_are_rejected_atomically` | NaN/inf preview element, marquee, connector |

## Still open (acceptance matrix, `design.md`)

Not yet covered by a test, in decreasing value:

- Metal readbacks: holes under both fill rules; curved, flipped and rotated shapes; selection
  overlay, ports, marquee and previews; editing draft (including an empty draft hiding a
  stored label), missing-shape and connector labels; the full scale x zoom matrix for
  dashes, heads and overlays.
- CPU contract: `Cubic_To`, `flip_y`, full ellipses, multi-contour paths, `Orthogonal` and
  `Manual` routing, all nine arrowhead kinds, `stroke_width = 0`, negative world cells,
  explicit `scene_id`, locked elements remaining visible.
- Fault injection: allocator failure (`Fail_Alloc`), `pp.inject.fail_buffer_at`, stale device,
  bad last sprite, aggregate path limit across text spans, and the `spans`, `sprites`,
  `shaped_bytes`, `scratch_bytes`, `retained_bytes` ceilings.

Label tolerance stays 3 byte levels: CoreGraphics premultiplication rounds the glyph coverage
independently of the oracle's source-over rounding, so 2 is not guaranteed.

## Known limits and risks

- `failed_prepares_do_not_leak_or_grow_state` assumes `limits.commands = 3` makes the order
  fixture fail with `Limit` in frame building.
- `reuse_path_allocates_nothing_from_the_view_allocator` swaps `View.allocator` after init; it
  counts only allocations routed through that field.
- `sprite_records_are_allocated_and_freed_with_the_view_allocator` asserts on the view's
  tracking allocator and on the absence of a `Sprite_Rec`-sized live block in the context
  allocator; it deliberately does not assert on Gekko internals.
- The scissor test mutates the published frame's arrays (same package) to build the order
  Sprites, invisible Paths, Quads; it does not use any production hook.

## geometry_gpu_test.odin arrowheads

`each_arrowhead_kind_has_its_footprint_at_the_start_and_at_the_end_alone`, `absent_and_none_arrowheads_paint_nothing_beside_the_shaft` and `crow_foot_stem_shows_in_a_shaft_gap_where_open_has_none` render a width 4 connector on the offscreen Metal rig and sample whole-number world offsets from each tip. The expected ink and clear pixels are tabulated by hand from the Rust head geometry and never taken from routing or rendered output. The coordinator runs them with `test:diagram-view`.

## paint_order_gpu_test.odin

Paint order with per-path fill rules, dash phase and zoom, crossing and overlap order, rotated selection squares, label order and content, frame composition and a miter limit below one. Expected values are written by hand from the Rust `render.rs`. Label pixels come from a Gekko bitmap placed independently of the view. The mapping is in `review.md`. The coordinator runs it with `test:diagram-view`.

## render_contract_test.odin

`handles_rotate_with_the_element_at_the_rust_values` checks the rotate handle at 50, -12 and the first resize handle at 0, 0 for a 100 by 40 element at zoom 2. It then checks 82, 20 after a 90 degree rotation. The literal values come from the Rust render.rs test and not from Odin code. The coordinator runs it with `test:diagram-view`.

`single_selection_paints_the_diamond_handle_and_other_selections_do_not` reads back the adjust diamond for single, empty, multiple and moved selections. The coordinator runs it with `test:diagram-view`.


## Pipe tables and editor geometry

`label_gap_test.odin` exercises segment clipping and samples offscreen pixels inside and outside the gap and around a short connector.
