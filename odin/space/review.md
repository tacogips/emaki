# Implementation review: `odin/space`

**Verdict: Approved (`approved: true`)**

Independently reviewed the full branch diff from baseline (`a96971f..HEAD` plus working-tree updates across 10 files under `odin/space/`), against the frozen contract (`odin/space/design.md`, `odin/space/proofs/Space.lean`, `odin/space/scene.qnt`, `odin/space/design-review.md`), `.riela/workflows/space-core/README.md`, and the fresh verification log (`.raven/space-core-verify.log`, evidence directory `space-core.b9604rui`).

## Resolution of prior blocking findings

1. **Plane classification, mapper suppression, and connector endpoint suppression (`geometry.odin`, `connector.odin`, `geometry_test.odin`, `coverage_test.odin`):**
   * Added `Plane_Classification` (`Hidden`, `Depth_Rejected`, `Degenerate`, `Side_Culled`, `Displayed`) to `Plane_Record` and extracted shared `classify_plane(basis, cam, vp, plane, handle, rec)` implementing exact contract precedence (`Hidden` -> `Depth_Rejected` -> `Degenerate` -> `Side_Culled` -> `Displayed`).
   * `compute_displayed` records all live planes in ascending serial order in `frame().records` while restricting `fr.paint`, pairwise overlap graph, `pick`, and connector occlusion (`process_chord` via `scr.records[scr.order[k]]`) strictly to `.Displayed` planes.
   * `to_client`, `to_local`, and `resolve_with_basis` all call `classify_plane`: returning `.Hidden` for `.Hidden`, `.Miss` for `.Depth_Rejected` and `.Degenerate`, and permitting mapping/resolution for `.Side_Culled` and `.Displayed`.
   * Verified by `test_classification_precedence_and_mapper_suppression`, `test_near_far_side_culling_and_edge_on`, and `test_depth_rejected_occluder_and_pick_fallthrough`.

2. **Validation and pre-allocation overflow checks (`space.odin`, `geometry.odin`, `space_test.odin`, `geometry_test.odin`, `coverage_test.odin`):**
   * `up(&s, 0)` now rejects `pointer == 0` with `.Invalid` before state checks (tested in `space_test.odin` and `test_interaction_precedence_mirrors`); `down` keeps `Stale` -> `Hidden` -> `Busy` -> `Invalid` (`pointer == 0`), aligned with `design.md` and `scene.qnt`.
   * Added `vec2_bounded` (`1e9` input coordinate bound) to `ray`, `to_client`, `to_local`, and `pick`; `test_miss_vs_invalid_and_resize` checks `1e10` -> `.Invalid` on all four alongside a bounded-input derived-overflow case (`{1e9, 0, 0}` + local `{100, 50}` -> `.Miss`).
   * Added `alloc_size_ok` pre-allocation checks for every buffer product/size in `init`, `restore`, and `scratch_init` before the first allocation; `test_restore_allocation_failure_and_exhausted` verifies nonzero `plane_capacity` with overflowing `link_capacity`/`span_capacity` returns `.Exhausted` with `f.calls == 0`.

3. **Replay unused-field validation (`replay/main.odin`, `controls.py`):**
   * `apply_step` now validates unused action fields per operation (`add`/`blur`/`cancel`/`unlink` require `id == 0 && arg == 0`; `remove`/`hide`/`show`/`focus` require `arg == 0`; `up` requires `id == 0`).
   * `controls.py` adds a negative control (`unused-field.itf.json` setting `arg = 7` on step 1 `add`) verified to exit `1` with `step 1 action add kind ACTION_REJECTED` (`replay-unused-field.log`).

4. **Independent controls and previously omitted tests (`controls.py`, `geometry_test.odin`, `coverage_test.odin`):**
   * `controls.py` `stage_vectors()` now computes rotated perspective camera basis, projection, ray, orthographic overlap witness depths/hits/locals, and raster scale independently in plain Python and numerically compares all 23 emitted values against an Odin harness built and run inside `space-core.b9604rui/controls/vecmirror` (`vectors-harness.log`), in addition to running the three Odin vector tests (`independent-vectors.log`).
   * Raster half-up boundary test now uses the exact IEEE 754 `f64` negative half-step `2^(-0.625)` (`4 * log2(v) == -2.5`, expecting `2^(-0.5)` rather than half-away-from-zero `2^(-0.75)`).
   * Added end-to-end public-API 3D geometric cycle test (`test_true_3d_geometric_cycle`, three tilted strips forming `A -> C -> B -> A`, deterministic paint `[A, C, B]`, pick agreement at all three pairwise overlaps) and shuffled-permutation invariance test (`test_shuffled_permutation_invariance`, distinct-depth invariance and ascending-serial ties across slot reuse).

## Scope, proof, and fresh verification evidence

* **Scope and contract integrity:** All changed files since workflow baseline `a96971f` are confined to `odin/space/`; frozen files (`design.md`, `proofs/Space.lean`, `scene.qnt`, `design-review.md`) are unchanged since `5e1556c` and match `space-core-contract.json` SHA-256 digests. All package imports are strictly `core:math`/`core:mem` (`core:testing` in `#+test` files, `core:fmt`/`core:os` in `consumer/` and `replay/`, `vendor/raven/quint-odin` only in `replay/`).
* **Freshness:** Every file under `odin/space/` has an mtime strictly earlier than `.raven/space-core-verify.log`.
* **Verification log (`space-core-verify.log`, evidence `space-core.b9604rui`):**
  * `.raven/raven lean prove odin/space/proofs/Space.lean`: exit `0`, `axiom audit ok` (53 declarations, 25 theorems, standard axioms only).
  * `.raven/raven quint check odin/space/scene.qnt`: exit `0`.
  * `deps.py odin/space/consumer --require odin/space --forbid-tests-under odin/space`: exit `0` (`odin/space`, `odin/space/consumer`).
  * `odin test odin/space -vet` with `ODIN_TEST_RANDOM_SEED=12345` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`: `74/74` tests passed in both `-o:none` and `-o:speed` (matching all 74 `@(test)` procedures).
  * `odin run odin/space/consumer -vet`: `SPACE_CONSUMER_OK` in both `-o:none` and `-o:speed`.
  * `.raven/raven quint test odin/space/scene.qnt safe 100 60 12345`: exit `0`, `Replayed 100 traces`.
  * `python -B odin/space/controls.py .../space-core.b9604rui/controls`: exit `0`, `SPACE_CONTROLS_OK` — directed Quint witnesses (`visibilityTest`, `reuseTest`, `captureTest`) replayed individually and combined (`Replayed 3 traces`), tampered `st.issued` rejected with `step 10 ... STATE_MISMATCH` / `field st.issued: expected 3 actual 2`, malformed trace rejected (`PARSE`), unused field rejected (`ACTION_REJECTED`), Odin/Python vector harness numeric comparison passed, and isolated baseline/mutation/restored runs for ordering (`witness paint must be [3 12], got [12, 3]`), picking (`witness pick must be 12, got 3`), and clipping (`behind stroke has exactly 2 spans, got 3`) all passed with intended diagnostics.
