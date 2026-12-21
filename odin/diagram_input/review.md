# Diagram Canvas Input Port Review — Round 3 (`odin/diagram_input`)

## Verdict: **APPROVED**

All Round 1 and Round 2 blocking findings are resolved and independently verified in the foreground from the repository root with exit status `0` across every required gate:

- **Static check & native tests**: `odin check -no-entry-point -vet` exits `0`; `odin test -vet` passes **57/57** tests (`19` in `input_test.odin`, `30` in `input_atomic_test.odin`, `8` in `input_round3_test.odin`) with memory tracking enabled and **0 leaks / 0 bad frees**.
- **Lean proof**: `.raven/raven lean prove odin/diagram_input/Input.lean` exits `0` (`169 declarations, 70 theorems, only propext/Classical.choice/Quot.sound`).
- **Quint model & real Odin ITF replay**: `quint check` and `quint test` (`flippedLabelTest`) pass; the replay binary builds cleanly under `-vet -vet-packages:main,emaki_diagram_input`; `tests/regression/diagram-input-flipped-label.itf.json` passes (`leaks=0 bad_frees=0`); and the mandatory **100×60 seed `12345`** replay (`RAVEN_RUNNER=odin/diagram_input/replay`) checks all **100 traces × 60 actions = 6,000 transitions** (+ 100 initializations, `min_states=61`, `max_states=61`) with **0 violations, 0 leaks, and 0 bad frees**.
- **Full coordinator task**: `mise run test:diagram-input` exits `0` end-to-end (`Finished in 58.79s`).
- **Prior coordinator fixes preserved**: `Snap.drag_adj` (`[dynamic]i64`), expanded insert sweep coverage (repeated clicks, undo, branch, redo), `Input.lean` proof compilation, and the flipped-label `item_world` fix + checked-in regression trace are all intact.

No code, proof, model, test, doc, or `mise.toml` files were modified during this review; only `odin/diagram_input/review.md` and foreground verification logs/binaries under `.raven/` were written.

---

## Independent Verification Evidence (Round 3)

All commands were executed in the foreground from the repository root to terminal exit, with complete stdout/stderr logs stored under `.raven/`:

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Static check / vet | `mise exec -- odin check odin/diagram_input -no-entry-point -vet` | `0` | **PASS** — clean (no warnings or errors) | `.raven/diagram-input-r3-review-check.log` |
| Native Odin tests | `mise exec -- odin test odin/diagram_input -vet -out:.raven/diagram-input-r3-review-tests` | `0` | **PASS** — `Finished 57 tests in 672.82ms. All tests were successful.` (memory tracking on, 0 leaks) | `.raven/diagram-input-r3-review-tests.log` |
| Lean proof | `.raven/raven lean prove odin/diagram_input/Input.lean` | `0` | **PASS** — `axiom audit ok: odin/diagram_input/Input.lean (169 declarations, 70 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/diagram-input-r3-review-lean.log` |
| Quint typecheck | `.raven/raven quint check odin/diagram_input/input.qnt` | `0` | **PASS** — clean | `.raven/diagram-input-r3-review-quint-check.log` |
| Quint unit test | `mise exec -- quint test odin/diagram_input/input.qnt` | `0` | **PASS** — `flippedLabelTest passed 1 test(s) (228ms)` | `.raven/diagram-input-r3-review-quint-unit.log` |
| Replay runner build | `mise exec -- odin build odin/diagram_input/replay -vet -vet-packages:main,emaki_diagram_input -out:.raven/diagram-input-r3-review-replay` | `0` | **PASS** — clean under `-vet` | `.raven/diagram-input-r3-review-replay-build.log` |
| Flipped-label regression | `.raven/diagram-input-r3-review-replay tests/regression/diagram-input-flipped-label.itf.json` | `0` | **PASS** — `Replayed 1 traces (diagram_input_controller) leaks=0 bad_frees=0` | `.raven/diagram-input-r3-review-regression.log` |
| Quint 100×60 ITF replay (seed `12345`) | `RAVEN_RUNNER=odin/diagram_input/replay .raven/raven quint test odin/diagram_input/input.qnt safe 100 60 12345` | `0` | **PASS** — `[ok] No violation found`, `Replayed 100 traces (diagram_input_controller) leaks=0 bad_frees=0` (verified `.raven/traces.8377101523`: `100` traces, `min_states=61`, `max_states=61`, `6,000` transitions) | `.raven/diagram-input-r3-review-quint-replay.log` |
| Full package task | `mise run test:diagram-input` | `0` | **PASS** — 57/57 native tests, Lean prove, Quint check/unit, replay build, regression trace, 100×60 seed `12345` replay (`Finished in 58.79s`) | `.raven/diagram-input-r3-review-mise.log` |

---

## Round 2 Finding Disposition

| Round 2 # | Finding | Round 3 Status | Verification |
| --- | --- | --- | --- |
| 1 | `input_atomic_test.odin:56` compile error (`Snap.drag_adj` type) & unverified suite | **Resolved (verified)** | `Snap.drag_adj` is `[dynamic]i64` (`input_atomic_test.odin:28`). All 9 foreground checks above exit `0`. |
| 2.1 | Uncovered acceptance-matrix items | **Resolved (verified)** | All 8 new local-fixture tests in `input_round3_test.odin` pass with `-vet` and 0 leaks: equal-distance snap tie (last wins) + other-scene port exclusion + `Select_All` across scenes (`lines 41-92`), rotated 90° span ports (`lines 95-141`), overlapping z-order (`lines 148-182`), mixed locked/unlocked/connector group move in document order + single undo (`lines 185-239`), `Move` overflow at `x = 1e308` rejected without mutation (`lines 246-275`), non-`main` first declared label slot `title` from local JSONL `TITLED_SHAPE` (`lines 284-334`), independent adjust-handle expectation via direct `dg.drag_adjust_handle` + closed form `16667` / `41667` (`lines 341-413`), and teardown with outstanding host-owned frames + presenter on a tracking allocator (`lines 420-465`). |
| 2.2 | Incomplete drag-interruption test | **Resolved (verified)** | `diagram_input_interrupting_every_drag_kind` (`input_atomic_test.odin:948-995`) now covers all 8 drag kinds (`Pan`, `Marquee`, `Move`, `Resize`, `Rotate`, `Adjust`, `Insert`, `Connect`) with `Pointer_Exit` (own & other button), `Focus_Lost`, tokened `Escape`, frame check, and post-cancel release no-op. |
| 2.3 | Potentially vacuous Marquee check | **Resolved (verified)** | `diagram_input_rejects_infinite_derived_extents` (`input_atomic_test.odin:611-612`) now explicitly asserts `Status.Ok` and `Drag_Kind.Marquee` before testing infinite extents. |
| 2.4 | Allocation-failure sweep & `Snap` gaps | **Resolved (verified)** | Added `Rotate` and `Adjust` sweep variants (`input_atomic_test.odin:168-169, 208-216, 400-409`), expanded `Select_Edit` label input to 16 bytes (`line 235`) so `draft_text_input`'s `reserve` growth path is swept, and strengthened `Snap` (`lines 19-155`) with full `%v` dumps of elements/connectors/scenes/labels, ordered undo/redo revision stack dumps (`stack_dump`), and 8 borrowed snapshot/stack raw pointers. |

---

## Functional Parity, Invariants, Proof & Ownership Audit

- **Rust parity (`input.rs` & `design.md`)**: All five Rust interaction tests (`diagram_canvas_input_camera_and_read_only_move`, `diagram_canvas_input_selection_move_and_undo`, `diagram_canvas_input_resize_rotate_flip_and_label`, `diagram_canvas_input_insert_and_connect_ports`, `diagram_canvas_input_adjust_handle`) and every item in the `design.md` acceptance matrix are ported and verified against live `diagram_edit.Session`, `diagram` camera/hit-test/eval, `diagram_view.Overlay`, and `diagram_presenter.Presenter`. Native event translation remains outside the package, and there is no dependency on `diagram_command` or unfinished packages.
- **Invariants & failure atomicity**: `stage_move`/`publish_staged` and synchronous `commit_edit` (`edit.apply_batch_if_current`) ensure rejections leave the session, history stacks, catalog, borrowed snapshot pointers, and prior input state unchanged. All 7 per-variant allocation-failure sweeps (controller and result allocators independently) plus `frame_build` sweep verify full state invariance, successful retry, and 0 leaks.
- **Proof & model correspondence**: `Input.lean` proves authorization, cancellation, rejection preservation, navigation preservation, single-step history + undo/redo restoration, external/reload/swap invalidation, wildcard `resolve`, controller-level `undoC`/`redoC`, and `release` distinction (`70` theorems, standard axioms only). `input.qnt` models all core interactions including `stale_release`, `reject_release`, `invalid`, and `external_lazy`, and `odin/diagram_input/replay` drives production owners directly from decoded `(op, arg, flag)` actions with full overlay and stack comparison across 100×60 traces.
- **Ownership & host safety**: Borrowed event strings are deep-copied (`diagram_input_deep_copies_borrowed_strings`), `Outcome` outlives session teardown (`diagram_input_outcome_survives_session_teardown`), `Frame` is a clearly scoped borrow safe across host teardown with outstanding frames (`diagram_input_teardown_with_outstanding_host_frames`), and identical-address session swap and catalog reload are covered (`diagram_input_session_swap_and_detach`, `diagram_input_catalog_reload_invalidates`).

---

## Rust `input.rs` mapping (recorded evidence, not a reviewer verdict)

- Pointer press. Pan on middle button or held Space, Insert, Connect with the 12 unit port snap, adjust handle then rotate handle then resize handle within 8 over zoom, hit test with Shift toggle, and Marquee on a miss are exercised by `diagram_input_pan_space_fit_and_toolbar_zoom`, `diagram_canvas_input_selection_move_and_undo`, `diagram_canvas_input_insert_and_connect_ports`, `diagram_canvas_input_adjust_handle`, `diagram_input_rotated_handle_fixture` and `diagram_input_snap_boundary_and_hidden` in `input_test.odin`.
- Pan output. The middle drag test moves the pointer by (-10, -30) and expects pan (1000, 3000) in hundredths, which is the Rust rule of pan minus delta over zoom. The document, history and generation stay untouched.
- Wheel and pinch outputs. `diagram_canvas_input_camera_and_read_only_move` expects pan (100, 200) for a plain wheel, a zoom of 9802 for the zoom wheel with the anchor kept, and zoom times exp of the delta for pinch. Invalid numbers are rejected and nonpositive zoom clamps to the minimum.
- Release outputs. Move, Resize, Rotate with the Shift 15 degree snap, Adjust, Insert with default size on a click, Connect with attached or free endpoints, and Marquee are covered by the same tests. A read-only release produces no batch and no history entry.
- Flip, delete and label editing. Flip of the unlocked selection, cascade delete of elements and connectors, begin and commit of element and connector labels, the first declared label slot and locked elements are covered by `diagram_canvas_input_resize_rotate_flip_and_label`, `diagram_input_connector_label_delete_and_history` and `diagram_input_locked_and_slot_labels`.
- Documented differences. Native event translation in `odin/diagram_window/translate.odin` replaces GPUI dispatch. Odin adds cancellation, stale release rejection and atomic rejection that Rust does not have. Toolbar zoom and fit live in this package while Rust handled them in `mod.rs`.

---

## Non-Blocking Observations (Low)

The four Round 2 Low observations were explicitly out of Round 3 scope and remain minor polish candidates:

1. **Inconsistent stale cleanup in `apply_up` after `stage_move` returns `.Stale` (`gesture.odin:421-425`)**: When `ev.pos` is present on `.Rotate`/`.Adjust` and `find_geo_element` misses, line `424` returns `.Stale` without calling `finish_drag(c)` (unlike lines `443, 451, 459`, which call `stale_release(c)`).
2. **Missing `count_fits` check in `own_str` (`controller.odin:20-22`)**: Forwarding directly to `edit.cl_str` reports `.Allocation` instead of `.Capacity` for an oversized `shape` string in `controller_set_tool`.
3. **Minor `input.qnt` / `replay/main.odin` polish**: Align the comment at `input.qnt:250` with the unknown-ID `.Reducer` rejection in `replay/main.odin:517-527`, assert unchanged `overlay_rev` and `last_sample` inside `reject_release`, and optionally add `Key_Event{cmd = .Enter, token = old}` as `stale_release` case `7`.
4. **Stale header comment in `Input.lean:24-26`**: Still states correspondence is not covered despite lines `322-451` proving `resolve`, `undoC`/`redoC`, and `release`.
5. **Round 3 doc sync (informational)**: Because the Round 3 test step could not run commands in its sandbox, `tests.md` and `implementation.md` accurately report the coordinator's 47-test gate and mark Round 3 as unrun, and `implementation.md:56-68` omits `input_round3_test.odin` from its Layout table. The coordinator can update those status tables to reflect the verified 57-test / 100×60 replay gate above if desired.
6. **Minor test polish**:
   - In `diagram_input_interrupting_every_drag_kind` (`input_atomic_test.odin:981-985`), asserting `fr.overlay.marquee_world == nil` and `fr.overlay.preview_connector == nil` alongside `len(fr.overlay.preview_elements) == 0` would directly check overlay clearing for `.Marquee` and `.Connect` as well.
   - In `Variant.Adjust`, `adjust_fixture` creates `rounded` with empty `adj`, so `adj_clone` at `gesture.odin:148` (press) returns early while `gesture.odin:365` (publish) exercises the non-empty clone path; seeding an initial `adj` entry on the fixture would sweep the press-time `adj_clone` allocation site too.
