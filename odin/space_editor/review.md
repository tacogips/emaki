# Implementation review: `odin/space_editor`

**Verdict: Approved (`approved: true`)**

Independently reviewed the full diff from workflow baseline (`13820bf..HEAD` plus working-tree updates across all 16 files under `odin/space_editor/`) against `.riela/workflows/space-editor/README.md`, `.riela/workflows/space-editor/verify.py`, the frozen contract (`odin/space_editor/design.md`, `odin/space_editor/proofs/SpaceEditor.lean`, `odin/space_editor/editor.qnt`, `odin/space_editor/design-review.md`), adjacent `odin/space` and `odin/rich_editor` packages, `tests/gpu_boundary.py`, `.agents/skills/odin-package-design/scripts/darwin_imports.py`, and the fresh verification log (`space-editor-verify.log`, evidence directory `space-editor.jw8pj7d6`, and every subprocess log under `controls/`).

## Baseline, scope, and freshness verification

- **Scope & contract integrity:** Every changed or added file since baseline `13820bf` resides strictly under `odin/space_editor/`. The frozen contract files (`design.md`, `proofs/SpaceEditor.lean`, `editor.qnt`) match the SHA-256 digests recorded in `space-editor-contract.json` verbatim. `tests/gpu_boundary.py` reports `0` native GPU references, `darwin_imports.py` passes across all 7 production files, and `odin/space_editor/` contains no machine-specific paths.
- **Fresh verification log (`space-editor-verify.log`):** Strictly newer than every file under `odin/space_editor/`. All stages exited `0` with complete output:
  - Lean proof audit: `axiom audit ok: odin/space_editor/proofs/SpaceEditor.lean (44 declarations, 18 theorems, only propext/Classical.choice/Quot.sound)`.
  - Quint check: `odin/space_editor/editor.qnt` exited `0`.
  - Package dependency closure (`deps.py` on `odin/space_editor/consumer`): requires `odin/space_editor`, `odin/space`, and `odin/rich_editor`; forbids test files under `odin/space_editor`; no unintended packages or `quint-odin` leak into production.
  - Unit suite (`odin test odin/space_editor -vet`, seed `12345`, `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`): `100` tests passed in both `-o:none` and `-o:speed` with zero memory leaks or bad frees.
  - Executable consumer (`odin run odin/space_editor/consumer -vet`, `MTL_DEBUG_LAYER=1`): printed `SPACE_EDITOR_CONSUMER_OK` in both `-o:none` and `-o:speed`.
  - Quint trace replay (`.raven/raven quint test odin/space_editor/editor.qnt safe 100 60 12345` via `odin/space_editor/replay`): `Replayed 100 traces`, exit `0`.
  - Independent controls (`controls.py`): all 17 stages logged and verified, printing `SPACE_EDITOR_CONTROLS_OK` at exit `0`.

## Resolution of prior blocking findings

1. **Host `Key`/epoch validation in `set_connectors` (`space_editor.odin`, `snapshot.odin`, `map.odin`):**
   - Defined host-level `Anchor` (carrying `Key` on `.Element` anchors), `host_world_anchor`, `host_element_anchor`, and `Connector` (`space_editor.odin:55-83`), backed by a fixed `capacities.links`-bounded `connector_scratch: []space.Connector` allocated in `init`/`load` and freed in `destroy_storage`/`dispose_candidate`.
   - `set_connectors` (`space_editor.odin:853-910`) validates shape, checks every `.Element` anchor's `Key` (both `epoch` and live `serial`) through `lookup`, enforces `Invalid` -> `Stale` -> `Duplicate` -> `Full` precedence, converts into `connector_scratch`, and forwards to `space.set_connectors`. `map.odin` converts derived links through `host_anchor_of` into current-epoch `Connector`s.
   - Verified by `test_review_set_connectors_epoch_stale` (pre-load epoch keys rejected as `.Stale` even when the same serials are live in epoch `2`) and `test_independent8_host_connector_precedence_and_conversion`.

2. **Mind-map batch revision preflight, disposable-scene candidate centres, and `issued` wrap guard (`map.odin`):**
   - `validate_candidate` (`map.odin:279, 312`) preflights the full batch revision budget (`st.revision <= max(u64) - u64(len(nodes) + 2)`) and assigns `plane.centre = nd.centre` before validating planes and derived connectors in the disposable `space.Scene`.
   - `map_add` (`map.odin:397-426`) preflights its 3-revision batch budget, guards `iss == max(u64)` against unsigned wrap, derives `new_visible` from `visible_in`, and publishes the new plane with `visible = new_visible` directly so children under a collapsed parent are never transiently visible.
   - Verified by `test_review_map_revision_batch_preflight` and `test_independent8_map_batch_exhaustion_collapse_relink_undo`.

3. **Counter-exhaustion preflights and `.Hidden` precedence (`input.odin`, `space_editor.odin`, `frame.odin`):**
   - `focus_idx` (`input.odin:54-86`) preflights `st.focus_rev < max(u64)` and `gen_ok` for both target and previously focused panels before calling `release_binding`, and calls `bump_rev(st)` whenever `old` was released prior to a downstream failure.
   - `blur` (`input.odin:137-139`), `invalidate` (`input.odin:197-199`), and `set_visible(..., false)` (`space_editor.odin:767-769`) preflight `gen_ok` before multi-step `release_binding`; `touch_end` (`input.odin:1155-1165`) preflights `rev_ok` before zeroing `st.touch`/`st.bg`.
   - `geometry()` (`frame.odin:231-233`) and `ime_bounds()` (`frame.odin:325-327`) return `.Hidden` immediately after `space.get` when `!plane.visible`, outranking scrolled-off/absent fragments and out-of-range `.Miss`.
   - Verified by `test_independent8_counter_preflight_focus_switch`, `test_independent8_counter_preflight_blur_invalidate_hide`, `test_independent8_touch_end_revision_preflight`, `test_review_geometry_hidden_and_full_buffer`, and `test_independent8_geometry_hidden_precedence_matrix`.

4. **Review tests and independent controls strengthened (`space_editor_test.odin`, `controls.py`):**
   - `test_review_overlap_misleading_centre_depth` constructs `small` (`centre_depth = 9800`) and `tilted` (`centre_depth = 10000`, overlap-centroid depth `9600`), asserts `r_tilted.centre_depth > r_small.centre_depth` while `fr.paint == [small, tilted]`, and verifies `down()` focuses and captures `tilted`.
   - `test_review_pinch_pan_failure_rollback` uses separation `4e8 -> 6e8` (non-unit zoom factor `4/6`) so `space.zoom` modifies camera distance before `space.pan` fails, proving exact rollback of camera distance and staged finger positions.
   - `controls.py` (`VECTOR_HARNESS` and `stage_vectors`) now exercises `se.frame` + `se.ime_bounds` on the tilted perspective plane, independently re-projects all four recovered axis-aligned panel corners via 4x4 homogeneous matrices within `1e-7`, proves `true_min`/`true_max` strictly differ from a TL/BR two-corner shortcut (observed in `vectors-harness.log`: `min_y` on `tr = 294.986`, `max_y` on `bl = 414.737`), and asserts `quad.min`/`quad.max` match the four-corner extrema; `test_review_tilted_perspective_ime_quad` mirrors this check in the unit suite.
   - Negative replay stages in `controls.py` assert exact failure steps and kinds (`step 5 action focus kind ACTION_REJECTED` for unused arg, `step 1 action init kind ACTION_REJECTED` for repeated init, `step 0 action - kind BAD_TRACE` for empty trace), confirmed against the preserved subprocess logs.
   - `validate_body` (`space_editor.odin:400-407`) also rejects degenerate/unbounded quaternions consistently across `add`, `update`, and `load` on both billboards and fixed planes, verified by `test_independent10_quaternion_gate_add_update_load`.

## Contract, proof, consumer, and handoff correspondence

- **Proof & replay alignment:** `proofs/SpaceEditor.lean` theorems (`removal_valid`, `routed_live`, `no_late_drag`, `unique_join`, `reject_missing`) match `release_binding`/`remove` and two-sided snapshot validation without overclaiming Odin memory, graph, or floating-point behavior. `replay/main.odin` decodes only `op`/`id`/`arg`, checks every public query status, verifies unique panel `focused`/`dragging`/`marked` ownership across live panels, and checks active text `"m"` while marked (`== committed` otherwise).
- **Consumer & controls coverage:** `consumer/main.odin` exercises overlapping documents with `beta` unconditionally foremost, drag selection, focus-switch preview discard, commit/undo/redo, focused wheel scroll vs zoom, background orbit/pan/tap-blur, both touch orders (unconditional editor-first capture before second-touch cancel and pinch) with ignored third finger and consumed survivor, interrupted flight, resize, priorities and stale geometry refusal, branch collapse/expand preserving text history, move/relink with graph undo/redo, read-only enforcement, rejection of duplicate/cyclic/dangling/version/over-capacity snapshots against populated targets, reopen with stale pre-load keys, continued editing, and `Busy`-refused plus clean repeated teardown.
- **Explicit scope boundary:** `implementation.md` and `consumer/main.odin` accurately state that this headless delivery does not certify live AppKit keyboard/IME or Gekko texture-pass GPU presentation, and enumerate the remaining native integration work explicitly.
