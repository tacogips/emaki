# diagram_input test status

## Evidence, by source

| Source | What it shows |
| --- | --- |
| Round 1 review (foreground logs `.raven/diagram-input-review-*.log`) | `odin check -vet` exit 0; **19/19** tests in `input_test.odin` passed (25.273 ms, memory tracking on, 0 leaks); `input.qnt` typechecks; replay runner builds |
| Coordinator after round 1 (reported, not re-run in round 2) | Lean compiles; flipped-label replay fixed with regression trace `tests/regression/diagram-input-flipped-label.itf.json`; `mise run test:diagram-input` passes |
| Round 2 review | `input_atomic_test.odin:56` did not compile (`Snap.drag_adj` was `[dynamic]f64`), so nothing but Lean (70 theorems, axiom audit clean) and `quint check`/`quint test` ran (`.raven/diagram-input-r2-review-*.log`) |
| Coordinator after round 2 (`.raven/input-coord-r2b.log`, reported, not re-run in round 3) | `Snap.drag_adj` repaired; `mise run test:diagram-input` passed **47 native tests** (19 + 28), the flipped-label regression and **100 replays** (`RAVEN_RUNNER=odin/diagram_input/replay ... safe 100 60 12345`: `Replayed 100 traces ... leaks=0 bad_frees=0`, `Finished in 26.44s`) |
| Round 3 (this change) | **Nothing compiled or run.** `odin`, `mise` and `.raven/raven` calls were refused ("This command requires approval"). No round 3 exit status or log exists. |

Verified gate: 47 native tests + 100 replays (coordinator). Written, unverified:
the round 3 additions below. Native count after round 3 is expected to be
19 (`input_test.odin`) + 30 (`input_atomic_test.odin`, +2 sweeps) + 8
(`input_round3_test.odin`) = 57. Only source of the 47 figure is the
coordinator log above; the 57 is a count of `@(test)` attributes.

## Round 3 tests (unrun): all Round 2 Finding 2 items

Finding 2.1, acceptance-matrix items (`input_round3_test.odin`; each fixture is
local, built with typed reducer batches, and expected values are hand computed
or taken from a direct call into `diagram`, never from the controller itself):

- `diagram_input_snap_tie_last_wins_and_other_scene_excluded`: element-two's
  east port and a new element's west port coincide at (300, 50), so the
  pointer is exactly equidistant and the later document-order site wins (press
  and move sample); a lone site away from the tie still wins; a port of an
  element in scene "other" never snaps (free endpoint); `Select_All` selects
  the other-scene element (sorted byte order) although a click on it hits
  nothing.
- `diagram_input_snap_rotated_span_ports`: element-one rotated 90 degrees; the
  ports n, e, s, w land on (100,50), (50,100), (0,50), (50,0) by hand
  computation; near-but-off-site presses snap to the evaluated site; the old
  east position is now `n`; a committed connector keeps the rotated attachment.
- `diagram_input_overlapping_elements_use_topmost`: z-order of overlapping
  elements for click, shift add/remove and press-move.
- `diagram_input_mixed_group_move_keeps_locked_and_order`: locked + unlocked +
  connector group; `drag.ids` is document order (`element-one`, `aaa-late`, not
  byte order), the locked element does not move, one generation, undo restores,
  flip and delete skip the locked element.
- `diagram_input_label_uses_first_declared_slot`: a local JSONL shape whose
  first slot is `title` (second `body`): the draft slot, seed text, sibling
  preservation and "never main" for an unlabeled element.
- `diagram_input_move_overflow_is_rejected_without_mutation`: element at
  x = 1e308 plus a pointer delta of about 1e308 overflows to +Inf; both the
  sample and the release are `Invalid_Input`, no batch is attempted, the full
  state snapshot is unchanged and the gesture remains usable.
- `diagram_input_adjust_handle_independent_expectation`: expected adjustment
  from direct `dg.drag_adjust_handle` calls plus the closed form
  (default 16667 at the handle, plus 25000 for +25 world units, tolerance 10);
  preview, commit and the release-with-final-sample path are all compared with
  it. The older `diagram_canvas_input_adjust_handle` still compares commit with
  preview and is kept as the port of the Rust test.
- `diagram_input_teardown_with_outstanding_host_frames`: two host-owned frames
  and a presenter built on a tracking allocator outlive `rig_destroy`; they
  are released afterwards (frame twice) with no leak and no bad free.

Finding 2.2, `diagram_input_interrupting_every_drag_kind` now covers all eight
drag kinds (Pan, Marquee, Move, Resize, Rotate, Adjust, Insert, Connect). For
each: the kind is asserted after the press, `Pointer_Exit` of its own button
ends it, `Pointer_Exit` of the other button does not, `Focus_Lost` and a tokened
`Escape` end it, the frame has no preview, the following release is a no-op and
the generation never moves.

Finding 2.3, the infinite marquee test asserts its setup (`Ok`, drag kind
`Marquee`) instead of skipping when the press fails, and asserts the gesture is
still a marquee afterwards.

Finding 2.4, fault sweeps (`input_atomic_test.odin`):

- New variants `Rotate` (select, rotation handle, drag, snapped final sample,
  undo) and `Adjust` (rounded rectangle fixture, handle drag, undo) with the
  sweep tests `diagram_input_atomic_sweep_{rotate,adjust}`: `adj_clone` in
  press and publish, `dg.drag_adjust_handle` and the result path are now swept.
- The `Select_Edit` label text is 16 bytes (was 2), larger than the 8 bytes
  `begin_label` reserves, so `draft_text_input`'s `reserve` failure is swept.
- `Snap` now also compares a `%v` dump of every element (labels, flips, all
  fields), connector and scene, the full ordered undo and redo stacks (each
  revision's address and contents) and the borrowed identities (`snapshot.doc`,
  `geo`, `catalog`, element and connector array data, `current`, `undo_top`,
  `redo_top`), in addition to everything it compared before.

## Round 2 tests (`input_atomic_test.odin`, 47 passing under the coordinator)

Failure atomicity:

- `diagram_input_atomic_sweep_{select_edit,connect,insert,resize,flip_and_navigation}`:
  for every event of five scripts (click, move, drag release with a final
  sample, label draft, marquee, fit, delete, undo, redo, connector, insert,
  resize, flip, wheel, pinch, middle pan) fail the controller allocator and,
  separately, the result allocator at each allocation of that step. On every
  rejection the full input snapshot and the document geometry, generation and
  stacks must equal the pre-step values, a swallowed failure is an error, the
  retry must succeed, and leak tracking must be clean.
- `diagram_input_frame_build_failure_sweep`: allocation failure at each site of
  `frame_build` leaves input unchanged and the frame zero (the old test ignored
  the `frame_build` status).
- `diagram_input_failing_release_preserves_drag_and_revision`: a reducer-rejected
  release with a new final sample keeps drag, sample, hover target and revision.
- `diagram_input_second_op_failure_preserves_session`: a two-op batch failing on
  its second op reports `op_index == 1` and changes nothing.
- `diagram_input_failed_bind_keeps_gesture`.

Tokens and guards:

- `diagram_input_obsolete_tokens_do_not_touch_newer_work`: obsolete
  `Pointer_Exit`, `Escape`, `Focus_Lost`, `Backspace`, `Enter`, `Pointer_Move`,
  `Pointer_Up` and `Text_Input` are `.Stale` and change nothing.
- `diagram_input_stale_flags_are_separate`: a stale draft no longer stales a
  later release and a stale drag no longer stales a later `Enter`.
- `diagram_input_nil_allocator_guards`: nil result allocator, nil frame
  allocator, nil controller allocator.
- `diagram_input_tool_switch_refused_at_revision_exhaustion`,
  `diagram_input_revision_floor_continues_across_controllers`.

Geometry, capacity, ownership:

- `diagram_input_rejects_infinite_derived_extents` (marquee and insert, move
  and release), `diagram_input_zoom_out_underflow_clamps`.
- `diagram_input_checked_counts` (`count_fits`, `add_count`, `make_slice`,
  `make_list` boundaries), `diagram_input_oversized_text_is_capacity`
  (overflowing and over-bound lengths, invalid UTF-8).
- `diagram_input_deep_copies_borrowed_strings`: the tool shape and `Text_Input`
  buffers are overwritten after the call and the controller is unaffected.

Acceptance-matrix gaps from the review (finding 8):

- Camera: non-unit zoom pan, anchor rounding, `MAX_ZOOM` clamp, zero-size
  viewport `Fit`, `Fit` on an empty document, redo preserved across camera
  operations (`diagram_input_camera_matrix`,
  `diagram_input_fit_empty_document_and_redo_preservation`).
- Selection: `Select_All` with hidden and locked elements, locked elements
  skipped by flip and delete (`diagram_input_select_all_hidden_and_locked`).
- Delete: `Backspace` when not drafting; an element and its incident connector
  both selected (`diagram_input_backspace_deletes_when_not_drafting`).
- Resize: handles `N`, `S`, `W`, `Ne`, `Sw`, crossing clamp, both Shift ratio
  branches and the full rectangle of a rotated resize, hand computed
  (`diagram_input_resize_handles_and_aspect`); unsnapped versus snapped rotation.
- Snapping: locked targets, flipped span ports.
- Labels: connector draft overlay (`diagram_input_connector_draft_overlay`).
- Cancellation of every drag kind by outside release, focus loss and a tokened
  `Escape` (`diagram_input_interrupting_every_drag_kind`).
- Presenter: `diagram_input_presenter_boundary` (round 1 file) now includes an
  explicit cancel-then-assemble check.

The items previously listed here as "still not covered" (snap tie, other-scene
exclusion, rotated span ports, `Move` overflow, z-order, mixed group move,
non-main first slot, teardown with outstanding frames) are written in
`input_round3_test.odin` (above, unrun).

## Commands, from the repo root, in the foreground

1. `mise exec -- odin check odin/diagram_input -no-entry-point -vet`
2. `mise exec -- odin test odin/diagram_input -vet -out:.raven/diagram-input-tests`
3. `.raven/raven lean prove odin/diagram_input/Input.lean`
4. `.raven/raven quint check odin/diagram_input/input.qnt`
5. `mise run test:diagram-input` (runs the above plus the 100x60 seed 12345
   replay: `RAVEN_RUNNER=odin/diagram_input/replay .raven/raven quint test odin/diagram_input/input.qnt safe 100 60 12345`)

Pass criteria: every exit status is 0 and the replay compares 100 traces times
60 actions. On a replay divergence, shrink it with the real runner and check
the minimized trace in under `tests/regression`. No step bound is below 60.

## Limitations

- The round 3 tests were never compiled. Assumptions most likely to need a fix
  on the first run: (1) `Add_Element` at x = 1e308 and at scene "other" are
  accepted by the reducer and projection (the fixture helper `apply` fails the
  test visibly if not); (2) the JSONL row `TITLED_SHAPE` passes the catalog
  loader (labelSlots rect form copied from `diagram_catalog/eval_test.odin`);
  (3) later document order is topmost and `z` strings sort document order
  (taken from `diagram/diagram_test.odin: hit_scene_order_and_marquee`);
  (4) `%v` of elements/connectors/scenes is deterministic and `%p` formats a
  `^Revision`; (5) the 16667/41667 adjustment closed form holds within 10
  units for the rounded rectangle; (6) `-vet-shadowing` accepts the new code;
  (7) a sweep step count above 5 / 8 is reached for the Rotate / Adjust
  variants (thresholds are lower bounds, lower them only after reading the
  actual count).
- The Round 2 Low observations (1-4 in `review.md`) were not in scope and are
  not addressed.
- The sweeps depend on `diagram_edit` and `diagram` propagating every
  allocation failure. If a sweep reports a swallowed failure, that is a defect
  to fix at the source package, not a test to loosen.
- `diagram_canvas_input_adjust_handle` still compares the commit with the
  controller's own preview; the independent expectation lives in
  `diagram_input_adjust_handle_independent_expectation`.
