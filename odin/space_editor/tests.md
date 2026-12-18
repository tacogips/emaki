# Tests: `odin/space_editor`

Independent `#+test` suite in `space_editor_test.odin`, plus the executable
consumer, Quint replay and `controls.py` stages. Run with the pinned
toolchain: `odin test odin/space_editor -vet -o:none|speed
-collection:emaki=odin -define:ODIN_TEST_RANDOM_SEED=12345
-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (as driven by the workflow
verify gate in both compilation modes). Bad-memory tracking makes leaked or
double-freed allocations fail the run, so the allocation sweeps below prove
cleanup rather than merely tolerating failure.

Production sources, the consumer, the replay and `controls.py` are unchanged
by the test step; only `space_editor_test.odin` tests and this file were
added or updated. Two hand-derived absolute witnesses in
`test_independent_coordinate_roundtrip` were also corrected in place: the
body-local point for panel `(100,60)` at `units=0.5`, insets `12/8` is
`(62,38)` (not `(62,68)`), and the plane-local Y offset flips sign
(bottom-origin), giving billboard `(391,266.25)` and perspective
`(349, 235.333…)` under the design mapping that the fixed
`test_coordinate_witness` witnesses already pin.

| Test | Coverage |
| --- | --- |
| `test_coordinate_witness` | Design numerical witnesses: orthographic `(330,260) -> (20,16)` with viewport origin `(50,20)`, insets `10/6/10/6`, `b=1.5`, scale 2; inverse client point; outside drag point `(-80/3,16)`; resized height 1200 -> `(210,500)`; `+90` degree Z-rotation perimeter quad `(390,440),(390,410),(402,410),(402,440)`; perspective identity plane at `z=100` -> `(270,230)`; NaN client, zero-unit body and zero-pointer rejections |
| `test_focus_mark_commit_reuse` | Focus/capture on down, wrong-pointer `up` leaving capture untouched, `cancel` preserving focus, marked preview active-only and discarded on focus switch with committed text intact, unfocused input denied, commit, command-Z undo, removal of the focused panel clearing focus, old point missing, stale old key, serial never reused |
| `test_geometry_stale_frame_and_ime` | `frame` token issuance, caret quad with ordered extrema, IME bounds for a UTF-16 range, `Stale_Frame` refusal for geometry and IME bounds after a revision change |
| `test_busy_teardown` | Panel-busy `close` returns `Busy` with storage still owned for retry, then clean close and repeated close |
| `test_allocation_sweep` | Failing-allocator sweep through init, add (×2), save and staged load: every injected failure unwinds with no leak (bad-memory tracking) and a later clean attempt succeeds |
| `test_map_and_snapshot_reject` | Map collapse hiding descendants in place and expand restoring, map save, self-parent cycle rejected as `Invalid` with the live epoch unchanged, successful reopen making old keys stale, read-only denial after reopen |
| `test_independent_coordinate_roundtrip` | New hand-derived witnesses from the design mapping (focal = height / (2 tan(fov/2)), orthographic divides by distance, perspective by depth): asymmetric body (insets `12/8/20/16`, `b=0.5`, scale 3, viewport origin `(17,9)`, 1000×700, distance 400) billboard panel `(100,60)` -> client `(391,266.25)` and back; identity-plane perspective panel `(100,60)` -> `(349, 235.333…)`; panel→client→panel round trips on billboard, identity and tilted (normalized-quaternion) planes in both projections, including outside-body points; non-finite panel coordinates are `Invalid` |
| `test_independent_body_rejections` | Negative and infinite insets, `units` 0 / `1e7` / NaN, insets consuming the plane, panel extent below 1 point, panel extent above `1e6`, and invalid UTF-8 text are all `Invalid` with no plane published and `issued` still 0 |
| `test_independent_capacity_enumerate_ownership` | Capacity `Full` at the plane bound; `enumerate` ascending by serial (not binding slot) after remove/re-add into a freed slot, short buffer returns its length with `Full`; serial never reused, `issued` preserved; zero/wrong-epoch/unknown keys are `Stale`; dimension-changing `update` is `Invalid` with the plane unchanged, pose update applies; busy panel refuses `remove` with `Busy` and stays live until cleared |
| `test_independent_input_precedence` | Forged `Down`/`Scroll` kinds, invalid UTF-8 and reversed ranges are `Invalid` before the focus check; valid unfocused input is `Unfocused`; zero and wrong-epoch keys are `Stale`; `input_tagged` with a wrong focus revision is dropped `Unfocused` with text untouched, the current revision lands, and a pre-switch tag stays dropped after focus moves |
| `test_independent_readonly_hidden_reconcile` | Read-only allows `Select`/`Cancel` and denies `Insert`/`Key`/`Mark`/`Commit`/`Unmark` with text intact; hiding a focused marked panel discards the preview, clears focus and then reports `Hidden` ahead of `Unfocused` (wrong tag) and `Read_Only`; `focus` on a hidden panel is `Hidden`; showing again preserves history and editing; `invalidate` reconciles preview and focus the same way |
| `test_independent_wheel_background_touch` | Unfocused plain wheel zooms by `exp(0.002·d)` without scrolling; exponent outside `[-13,13]` and NaN deltas are `Invalid` with the camera intact; focused plain wheel scrolls only, modified wheel zooms only; background `Orbit` on a plane is `Miss`, wrong-pointer move/end are `Wrong_Pointer` and inert, 40px orbits exactly +10°; a sub-8pt tap blurs, `Pan_Anywhere` starts over a body and blocks `down` with `Busy`; first touch captures the editor, duplicate touch ID is `Invalid`, second touch cancels capture keeping focus, pinch zooms by the independently computed old/new separation ratio, a third finger's begin/move/end change nothing, the survivor is consumed until lift, and a fresh background touch orbits afterwards |
| `test_independent_flight_numerics` | Cubic ease sampled at t = 0.25/0.5/0.75 (e = 0.0625/0.5/0.9375) against design formulas for target, yaw, pitch, near/far, FOV and log-distance; backwards `tick` is `Invalid` and inert; exact target at completion and inert idle ticks after; zero-duration flight is immediate; wrapped yaw 170° → −170° passes through 180°; projection switches at flight start; NaN distance, `far ≤ near`, negative duration and negative/NaN tick elapsed are `Invalid` with the camera intact; a `pan` interruption is not overwritten by a late tick |
| `test_independent_frame_geometry_counterexamples` | Undersized `frame` buffers are `Invalid`, publish no counts and leave the revision (hence the old token) valid; consecutive frames advance the token by exactly one revision; stale-token-plus-stale-key reports `Stale_Frame` before `Stale`; focused work item first with current generation, positive raster scale and matching handle; hidden panels leave the work list; a drag selection publishes a quad whose extrema equal its corner extrema; a marked range publishes a marked quad; reversed IME range is `Invalid`, a collapsed range at the first scalar bounds as a caret stop |
| `test_independent_closed_and_reinit` | Zero host reports `Closed` and closes cleanly; re-`init` of a live host is `Busy`; after `close`, queries and mutations report `Closed` (not `Stale`) and repeated close is `Ok`; the same shell reinitializes to epoch 1 with serials restarting |
| `test_independent_snapshot_counterexamples` | Snapshot rows are owned (live edits after `save` do not reach saved text); shuffled doc rows reload by serial in both directions (the Lean `unique_join` witness), advancing the epoch exactly once, preserving bodies/texts and the `issued` high-water (next add gets serial 3); corrupted candidates — version 2, duplicate serial, dangling serial 9999, zero serial, dangling plane serial, zero `units` body, invalid UTF-8 text — are each `Invalid` with live epoch/keys/texts unchanged; an over-capacity candidate into a 1-plane host is `Full` and publishes nothing; double `snapshot_destroy` is safe |
| `test_independent_map_derived_and_history` | Second root is `Invalid` and stale parent is `Stale`, both with no orphan plane or node; deterministic placement (root at origin, +320 per level, siblings on the radius-140 golden-angle circle); derived connectors checked exactly (ID, anchors `(1,.5)`/`(0,.5)`, cubic kind, style, `(dx/2,0,0)` tangents) and re-derived after `map_move`; root collapse hides all descendants and empties connectors, interior collapse hides only its subtree; self/descendant/root/stale relinks are rejected with parents, centres, planes and connector count untouched; legal relink re-derives endpoints; graph undo/redo leaves a panel text edit intact, a new graph edit clears redo, and undoing a move restores node and plane centres |
| `test_independent_map_snapshot_counterexamples` | Duplicate node serials report `Duplicate`; two roots, dangling parent, centre mismatch, connector ID/tangent tampering, visibility mismatch, unknown node serial, map version 99 and host version 99 are each `Invalid` with live epoch, keys, root text, connectors and graph unchanged (each mutation restored before the next case); the pristine snapshot loads with epoch +1, old keys stale, parents/centres surviving by serial and graph history cleared; double `map_snapshot_destroy` is safe |
| `test_independent_map_capacity_bounded_history` | Empty undo/redo are `Invalid`; host plane capacity binds before graph capacity (fourth add is `Full`, no node or plane published); with history capacity 1 a second edit is `Full` before any mutation (collapsed flag, centre and parent untouched), and the single entry still undoes/redoes cleanly |
| `test_independent_allocation_map_sweep` | Failing-allocator sweep through host init, `map_init`, `map_add` (×2), `map_save` and staged `map_load`: every injected failure unwinds with no leak (bad-memory tracking) and a clean retry succeeds |
| `test_independent_overlap_padding_and_outside_drag` | Foremost-plane routing derived from displayed paint: a hit in the front body's left padding is `Miss` with focus untouched even though the same client point lies in the back body (no click-through); a body hit in the overlap focuses and captures the foremost plane, a second `down` while captured is `Busy`, wrong-pointer `drag`/`up` are `Wrong_Pointer` and leave selection/capture untouched, and a captured drag outside the viewport and plane forwards its unrestricted inverse coordinates while the panel retains the out-of-clip selection and capture/focus stay on the foremost plane; a back-only point routes to the back plane |
| `test_independent_connectors_and_init_rejection` | Negative plane/link/span capacities, a nil allocator and a zero-size style font are `Invalid` before allocation with the host still `Closed` and safe to close; `capacities_of` reports exactly; `set_connectors` publishes a cubic element connector verbatim, then duplicate ids are `Duplicate`, a dangling element anchor is `Stale`, an over-capacity list is `Full`, and zero stroke / zero id are `Invalid`, each with the published connector intact; an empty list clears, and a closed host reports `Closed` |
| `test_independent_edgeon_depth_hidden_and_camera_rejection` | Edge-on (90-degree Y-rotated) plane maps in neither direction (`Miss`), a centre `down` misses and leaves focus at zero, and a behind-camera plane is depth-rejected (`Miss`); a hidden panel reports `Hidden` from both mapping directions and maps again when reshown; zero/NaN `zoom`, NaN `orbit`, zero-width `resize` and NaN-distance `set_camera` are `Invalid` with the camera/viewport mapping unchanged, while `zoom` by 2 doubles distance exactly and pitch clamps at 89 degrees |
| `test_independent_scrolled_geometry_and_panel_history` | A second-line selection quad before and after a focused precise wheel scroll: scroll increases, the quad moves up in client space by the scroll delta applied exactly once (scale 1, units 1, focal = distance = 300 fixture); `panel_history` undo removes and redo restores an insert exactly, and both are `Read_Only` on a read-only panel |
| `test_independent_tilted_plane_oracle` | Forward (not merely round-trip) witnesses for a plane with a general normalized quaternion: a test-local quaternion rotation and the top-origin-to-bottom-origin plane-local Y flip compute the world point, then the design projection (focal 350, midpoint `(517,359)`; orthographic divides by 400, perspective by depth `400 - world.z`) predicts the client point for three panel points in both projections, and production `panel_point` inverts each predicted client point back to the panel point |
| `test_independent_flight_replacement_and_wheel_interrupt` | A second `fly_to` mid-flight restarts from the interpolated camera with a fresh monotone clock: `tick(0)` inert, `t=0.25` sampled against design formulas from the interruption point (yaw `36.5625`, pitch `8.75`, target.x `87.5`, log-distance from 600), backwards tick `Invalid`, exact landing on the second target; a plain unfocused wheel zoom then stops a third flight (its own `exp(0.2)` zoom applies) and a late tick cannot resume it |
| `test_independent_pinch_floor_and_midpoint_pan` | Coincident-finger pinch: separation floored at 1 in both directions (zoom `4/1` to distance 1200, then `1/4` back to 300); the midpoint pan runs at the post-zoom distance, so the accumulated target.x shift is exactly `-8` then `-6` at yaw/pitch 0; the survivor after a lift is consumed with the camera untouched |
| `test_independent_load_clears_transients_and_hidden` | A marked preview never reaches `save` (snapshot row keeps the committed text); `load` under an active capture, preview and mid-flight camera retires all of it (focus/owner/pointer zero, saved camera restored, late tick inert, pre-load token `Stale_Frame`, old keys `Stale`); a hidden panel round-trips hidden and edits after being reshown; an empty snapshot loads into a non-empty host (0 live, epoch +1, host still usable) |
| `test_independent_frame_buffer_capacities_and_resize_token` | Each `frame` caller buffer short by one against capacity (records, paint, spans, work) is `Invalid` publishing nothing, with the revision — hence the live token — unchanged; a successful `resize` then retires the pre-resize token (`Stale_Frame`) at unchanged epoch, and the next frame token is exactly two revisions on |
| `test_independent_save_allocation_ownership` | Failing-allocator sweep through `save` alone and through `map_save`: every injected failure returns `Out_Of_Memory` with a zeroed, safely destroyable shell and the live host/graph untouched (epoch, texts, node count, keys), partial space/row/text allocations unwind leak-free under bad-memory tracking, and a clean save eventually publishes all rows |
| `test_independent_map_hidden_node_edit` | Editing under a collapsed ancestor lands in the graph: collapsing the hidden child and moving the hidden grandchild are recorded; expanding the root alone reveals only the child (grandchild still hidden, one connector), and expanding the child reveals the grandchild at the moved centre with the connector re-derived (endpoints child→grandchild, tangents `(160,0,0)`) |
| `test_independent_replay_determinism` | The `editor.qnt` replay fixture (down at a panel point, mark `[0,1)`, commit, unfocused denial, version-tampered restore rejected with epoch unchanged, pristine restore, post-restore edit) driven on two twin hosts: absolute expectations per host plus final agreement on committed texts, epoch, issued and focus serial |
| `test_independent2_add_and_mapinit_allocation` | Failing-allocator sweeps through a single `add` (every failure leaves 0 live planes and `issued` 0, the first success takes serial 1, a clean retry after removal takes serial 2) and through `map_init` (every failure is `Out_Of_Memory` with a zero shell answering `Invalid` from `map_count`, safe to destroy twice, host panels untouched), under bad-memory tracking |
| `test_independent2_load_allocation_counterexample` | Failing-allocator sweep through staged candidate construction in `load` alone: every failure leaves the live epoch at 1 with old keys valid and texts intact, a later attempt succeeds, and a clean load afterwards advances the epoch by exactly one and preserves read-only denial |
| `test_independent2_camera_numerics_counterexamples` | Pan oracle at yaw/pitch 0 with distance = focal = 300 (`pan(10,-20)` -> target `(-10,-20,0)` and back to the origin); orbit yaw wraps at `190` -> `-170` and `-190` -> `170`; negative/infinite zoom, NaN/infinite pan and orbit are `Invalid` with the whole camera struct unchanged; a plain wheel over the background zooms `exp(0.2)` even while a panel is focused without scrolling it; line-unit wheel zooms by `exp(0.032)`; the wheel exponent gate admits `12.998` and rejects `13.002` with the camera intact; tick/duration past `1e9` ms are `Invalid` |
| `test_independent2_pointer_background_touch_counterexamples` | No-capture `drag`/`up` are `Wrong_Pointer` (nonzero pointer) and `Invalid` (pointer zero); background move/end with no gesture are `Wrong_Pointer`; zero-pointer and forged-kind (`Bg_Kind(99)`) background begins and zero-id/NaN touch begins are `Invalid`; a second background begin and a touch begin during an active orbit are `Busy`; wrong-pointer orbit move/end are inert while the correct pointer still orbits +10 degrees and keeps focus; the `.Pan` gesture moves the target to `(-10,-20,0)` for a `(+10,-20)` client delta at identity yaw/pitch |
| `test_independent2_query_ownership_counterexamples` | Zero host answers `Closed` (with a `None` panel-error cause) from `active_text`, `viewport`, `panel_error`, `document` and `focus_revision`; `viewport` returns the installed viewport exactly; empty-host `enumerate` is `(0, Ok)` and empty-buffer `enumerate` on a live host is `(0, Full)`; negative `connector_at` is absent; `active_text` shows the marked preview while committed text is unchanged and rejoins it after `Cancel`; all keyed queries reject zero/wrong-epoch/unknown keys as `Stale`; a hidden panel still answers `document` with `visible = false` and readable committed text |
| `test_independent2_map_ownership_counterexamples` | Zero-map queries are `Invalid` and destroy is safe; `map_init` rejects a closed host (`Closed`), negative capacities and a nil allocator (`Invalid`), and re-init of a live map (`Invalid`, original still usable); a directly-added host panel cannot parent a node (`Stale`), be found by `map_key` or addressed by `map_node`; NaN `map_move` is `Invalid` and stale-key `map_collapse` is `Stale` with the node centre untouched; closing the host under a live map makes `map_count` `Closed`, and double `map_destroy` afterwards stays safe with queries then `Invalid` |
| `test_independent2_replay_foreign_and_double_load` | A snapshot authored by host A restores into host B by serial (texts `aaa`/`bbb` replace `111`/`222`, epoch 2) without mutating A's edited text, A's epoch, or the snapshot rows; loading the same snapshot again re-reads its current contents (tampered `ccc` lands at epoch 3, the restored owned text returns at epoch 4) and superseded B keys are `Stale` |
| `test_independent2_frame_geometry_counterexamples` | `frame` on a zero host is `Closed` publishing nothing; a wrong-epoch token is `Stale_Frame` for both `geometry` and `ime_bounds` at the live revision; zero-length selection/marked buffers publish count 0 with `Ok`; an IME range beyond the text is `Miss`; the caret quad inverse-mapped corner-by-corner through `panel_point` is an axis-aligned bar-caret-width (2 panel points), positive-height panel rectangle whose extrema equal its corner extrema |
| `test_independent3_camera_boundaries_flight_normalization_and_control_wheel` | `fly_to` camera-domain counterexamples (forged projection, FOV 0/171/NaN, near 0, far `2e9`, distance 0, infinite target) are each `Invalid` with the camera unchanged; inclusive FOV boundaries 170 and 1 land exactly; flight normalization wraps yaw 540/-540 to |180| and clamps pitch to ±89 in both zero-duration and ticked flights; `orbit` clamps pitch at -89 symmetrically; a Control wheel over the focused body zooms `exp(0.2)` without scrolling while a Shift wheel still routes as plain and scrolls only |
| `test_independent3_pointer_and_snapshot_nil_counterexamples` | `down` with NaN/infinite/over-bound (`2e9`) clients is `Invalid` before any pick (focus untouched); a NaN `drag`/`wheel` with the correct pointer is `Invalid` preserving capture and camera; zero touch IDs are `Invalid`; a NaN background move/end leaves the orbit gesture active for the correct pointer (+10° oracle intact) and a post-end move is `Wrong_Pointer`; nil-allocator `save` is `Invalid` with a zeroed double-destroyable shell, `snapshot_destroy(nil)` is safe, nil/zero `load` is `Invalid` with the epoch unchanged, and a zero host answers `Closed` from both `save` and `load` |
| `test_independent3_remove_reconcile_and_map_counterexamples` | Invalid-UTF-8 `map_add` publishes no node or plane; nil-allocator `map_save` is `Invalid` with a zero shell and nil snapshot destroy is safe; infinite `map_move` and zero/stale-epoch `map_relink` parents are rejected with the node record unchanged; idempotent collapse records a before==after history entry (first undo keeps collapsed, second expands); removing a captured composing panel zeroes focus/owner/pointer, makes the old key `Stale`, leaves the sibling text intact, and the next serial is fresh (3) |
| `test_independent3_foreign_map_replay_with_load_allocation_failure` | A map snapshot authored by host A replays by serial into host B's different scene (texts, parents, moved centre `{640,300,10}`), advancing B's epoch once, clearing B history, and accepting further edits, while A's epoch/texts/centre/history survive; with B's allocator failing its first `map_load` staging allocation the load is `Out_Of_Memory` with B epoch/texts/graph count unchanged and a clean retry succeeding; nil/zero map snapshots are `Invalid` with the epoch unchanged; under a fresh token, `ime_bounds` reports `Stale` for a stale key before the reversed-range `Invalid` a live key reports, and `geometry` with a zero key is `Stale` |
| `test_independent4_coordinate_copy_and_serial_ownership` | `client_point` rejects NaN, infinite and over-bound (`2e9`) panel points as `Invalid` before any transform, and a wrong-epoch key is `Stale` from `panel_point`; the `get_plane`/`body_of` results are copies (mutating centre/units/left on the returns leaves the live plane at x=-150 and the binding body unchanged); invalid-UTF-8 `add` is `Invalid` before serial issuance (`issued` stays 2, next valid add takes serial 3 with no gap) |
| `test_independent4_forged_kind_precedence` | Forged pointer kinds (`.Up`, `.Drag`) through `input()` are `Invalid` on the focused panel, ahead of `Unfocused` on an unfocused panel, ahead of `Hidden` on a hidden panel (where a real insert reports `Hidden`), and ahead of `Read_Only` on a focused read-only panel (real insert reports `Read_Only`), while a stale key still reports `Stale` first; forged events leave committed text and focus untouched |
| `test_independent4_frame_damage_priority` | Damage k2 in one inter-frame interval and k1 in a later one, then blur: the work list orders the most recently changed panel first (`changed` descending, neither focused), ahead of paint order, with handles matching keys, positive raster scales, and generations equal to each panel's `document` generation |
| `test_independent4_snapshot_count_and_magic_counterexamples` | Truncating the snapshot doc rows (a plane without a doc) and truncating the space planes (a doc without a plane) are each `Invalid` with epoch 1 and live texts unchanged, as is a zeroed snapshot magic; restoring every field lets the same snapshot load cleanly, advancing the epoch exactly once and retiring the old keys |
| `test_independent4_map_idempotent_move_relink_history` | `map_move` to the node's current centre and `map_relink` to its current parent each succeed and record a before==after history entry: undo and redo keep centre, parent, the single derived connector and both panel texts |
| `test_independent4_add_allocation_mid_session` | Failing-allocator sweep through `add` on a host already owning two panels: every injected failure is `Out_Of_Memory`/`Panel_Error` with both live panels, their texts and `issued` = 2 intact under bad-memory tracking; the first success takes serial 3, and after its removal a clean retry takes the fresh serial 4 |

| `test_independent5_fov60_witnesses` | Forward witnesses at FOV 60° (focal `900/(2·tan30°)`, not the fov-90 special case): identity plane at z=100, depth 400 — orthographic divides by distance 500, perspective by depth 400; panel corners `(0,0)`, `(100,60)`, `(416,272)` match the hand-derived client points in both projections and invert back exactly |
| `test_independent5_map_sibling_golden_circle` | All four siblings recomputed on the radius-140 golden-angle circle (`+320` per level): centres `{320, 140cos(i·g), 140sin(i·g)}` for i=0..3 in node and plane records; a grandchild under the third child derives from that child's centre; five connectors with the grandchild's endpoints/anchors by serial |
| `test_independent5_flight_interrupted_by_orbit_zoom_setcamera` | `orbit`, `zoom` and `set_camera` each stop a flight at the interpolated camera (yaw stays 55 after orbit+late tick; distance doubles from the interpolated value after zoom; the installed camera survives a late tick), while `resize` does not stop the flight (midpoint and exact landing still reached after a resize) |
| `test_independent5_utf16_astral_editing_and_ime` | Text `a😀b` (UTF-16 length 4): whole-range IME quad bounds, range starting at unit 5 is `Miss`, reversed range `Invalid`; selecting UTF-16 `[1,3)` replaces exactly the astral scalar (`aZb`), then `[2,3)` (`aZ!`), and panel undo restores `aZb` |
| `test_independent5_snapshot_issued_gap_connector_and_serial_tamper` | Removing the middle panel leaves an issued gap (high-water 3) across save/load with the cubic connector surviving by serial and the next add taking serial 4; a doc serial above `issued` is `Invalid` and a dangling connector endpoint is `Stale`, each with the live epoch/texts untouched |
| `test_independent5_map_snapshot_connector_order_tamper` | Swapping the two derived connector rows in a map snapshot is `Invalid` (exact list, in order) with epoch/graph/texts/connectors unchanged; restoring the order loads cleanly at epoch 2 with parents intact by serial |
| `test_independent5_load_allocation_sweep_populated` | Failing-allocator sweep through staged `load` on a populated host (three docs plus a connector): every failure is `Out_Of_Memory`/`Panel_Error` with epoch 1 and all live keys/texts intact under bad-memory tracking; the first success advances the epoch exactly once, preserves the read-only row's text, and keeps the connector |

| `test_review_overlap_misleading_centre_depth` | The `odin/space` paint/pick witness scaled by 10 (small plane centre depth 9800, tilted plane 10000, surface depth 9600 at the overlap centroid): frame paint places the deeper-centre tilted plane foremost (reversing centre-depth order) and `down` at the centroid client point focuses and captures it, so a centre-depth sort would pick the wrong plane |
| `test_review_set_connectors_epoch_stale` | After `load` advances the epoch to 2 with serials 1/2 live again, `set_connectors` with the pre-load epoch keys is `Stale` with nothing published; the same serials under epoch-2 keys publish and convert to the live handles, and a world anchor converts verbatim |
| `test_review_map_revision_batch_preflight` | With 2 revisions of headroom, `map_move` (batch budget `len(nodes)+2 = 4`) and `map_add` (budget 3) both reject `Exhausted` with node, plane, issued, connectors and graph count unchanged; at the exact preflight boundary the move applies |
| `test_review_tilted_perspective_ime_quad` | On a tilted perspective plane, `ime_bounds` returns all four quad corners whose recovered panel corners form the axis-aligned IME rectangle and match the independent oracle projection; `min`/`max` are the four-corner extrema |
| `test_review_panel_point_narrowing_bound` | `units=1e-6` on a 1x1 plane at scale 1e6 (panel extent exactly 1e6, admitted): a far client point mapping to 2e7 panel points is `Miss`, and `client_point` at exactly ±1e7 is `Invalid`, while an in-domain point maps `Ok` |
| `test_review_scrolled_fragments_scroll12_and_clipping` | Scroll exactly 12 (document y 28 appears at panel y 16): caret, selection and IME fragments each shift by 12 within 1e-3; a selection scrolled partly off clips to panel y 0, a wholly scrolled-off selection publishes 0 quads, and `clip_panel_rect` retains zero-width visible rects while clipping partial and omitting wholly-outside rects |
| `test_review_failed_captured_drag_inverse` | Capturing then rotating the plane edge-on: `drag` fails the captured inverse, cancels capture and focus, invalidates the editor, bumps the revision (old tokens retire), and a retry is `Wrong_Pointer` |
| `test_review_pinch_pan_failure_rollback` | Pinch with the camera target parked at x=9e8: separation 4e8 -> 6e8 zooms by 4/6 (distance 300 would become 200), then the -5e8 midpoint pan would push the target past 1e9 and fails `Invalid` with the camera (distance included) restored exactly; a following move of the other finger pans by the uncorrupted +50 midpoint delta |
| `test_review_touch_tap_blur_and_mouse_guard` | While a background touch owns its orbit, mouse `background_move`/`background_end` are `Busy` and `cancel` does not clear it (the touch still orbits +10 degrees); a single-finger background touch ending within 8 points is a tap and blurs |
| `test_review_geometry_hidden_and_full_buffer` | A two-line selection into a one-slot non-nil buffer is `Full` (into a fitting buffer it publishes both quads); after hiding, both `geometry` and `ime_bounds` under a fresh token report `Hidden` — including a hidden panel whose only selection is scrolled wholly off-panel (empty `Ok` while visible) and an out-of-range IME range (`Miss` while visible), both still `Hidden` |
| `test_review_map_add_link_capacity_rollback` | With link capacity 1 already used and a redo entry live, `map_add` of a second child is `Full` before publishing: issued high-water, graph count, live planes and the redo stack are unchanged, and `map_redo` still reapplies the move |
| `test_review_frame_damage_between_frames` | Damaging k2 then k1 with no frame in between, then blurring: the work list orders k1 first with a strictly greater `changed` revision, proving damage is stamped at edit time, not frame time |
| `test_independent6_fov45_forward_witnesses` | Forward (not merely round-trip) witnesses at FOV 45° (focal `600/(2·tan22.5°)`, not the fov-90 or fov-60 special cases): identity plane at centre `(10,20,100)`, distance 500 — orthographic divides by 500, perspective by depth 400; panel points `(80,40)` (world `(-130,120,100)`) and `(0,0)` match the hand-derived client points in both projections and invert back to the panel points |
| `test_independent6_pinch345_separation_and_postzoom_pan` | 3-4-5 pinch oracle with diagonal geometry (not axis-aligned): fingers `(400,300)`/`(430,340)` (separation 50) move to separation 100, zooming by `50/100` to distance 150; the `(15,20)` midpoint delta pans at the post-zoom distance (`k=0.5`) to target `(-7.5,10,0)`, and the reverse move restores distance 300 with target `(7.5,-10,0)` |
| `test_independent6_snapshot_body_and_version_counterexamples` | Snapshot tampering beyond the earlier serial/text set: doc body `units=300` on a 200-wide plane (panel extent below 1 point) is `Invalid`, a negative body inset is `Invalid`, and snapshot version 0 is `Invalid` — each with epoch 1 and both live texts/keys unchanged; restoring all three fields loads cleanly at epoch 2 |
| `test_independent6_save_load_save_fixpoint_and_ownership` | Save→foreign-load→save fixpoint: host A (visible `alpha`, hidden read-only `beta`, removed third panel leaving an issued gap at 3) snapshots; host B loads it and the snapshot is destroyed, after which B's texts, hidden flag, epoch 2 and issued 3 are intact (owned copies); B's save then reproduces the original doc rows (serial, body, text, read-only) and planes field-for-field, and A is untouched |
| `test_independent6_stale_key_precedence_matrix` | Every keyed operation (`get_plane`, `body_of`, `document`, `committed_text`, `active_text`, `panel_point`, `client_point`, `focus`, `set_visible`, `update`, `remove`, `input`) reports `Stale` for each bad-key shape — zero key, wrong epoch, unknown serial 9999, and a removed panel's former key — with the live plane, its text, focus state and live count untouched |
| `test_independent6_map_move_allocation_sweep` | Failing-allocator sweep through staged `map_move` validation only (map allocator swapped per attempt, restored before any further map operation): every injected failure is `Out_Of_Memory`/`Panel_Error` with node centre, plane centre and undo history unchanged under bad-memory tracking; the first success lands on the target centre and a clean retry moves and undoes normally |
| `test_independent7_fov30_forward_witnesses` | Forward witnesses at FOV 30° (focal `600/(2·tan15°)`, not the fov-90/60/45 special cases) with scale 0.5 and units 4: identity plane at centre `(-20,10,50)`, distance 400 — orthographic divides by 400, perspective by depth 350; panel points `(40,20)` (world `(10,5,50)`) and `(0,0)` match the hand-derived client points in both projections and invert back to the panel points |
| `test_independent7_map_collapse_allocation_sweep` | Failing-allocator sweep through staged `map_collapse` validation only (map allocator swapped per attempt, restored before any further map operation): every injected failure is `Out_Of_Memory`/`Panel_Error` with the node still expanded, the grandchild plane still visible, both connectors present and undo history unchanged under bad-memory tracking; the first success hides the grandchild with one connector, and a clean retry collapses and undoes normally |
| `test_independent7_map_relink_allocation_sweep` | Failing-allocator sweep through staged `map_relink` validation only: every injected failure is `Out_Of_Memory`/`Panel_Error` with parent (child serial), node centre, plane centre and undo history unchanged under bad-memory tracking; the first success reparents the grandchild to the root at its unchanged centre, and a clean retry relinks and undoes normally |
| `test_independent7_twin_snapshot_divergent_replay` | One snapshot replayed into two fresh foreign hosts B and C: appending `!` to B's first document (select end, insert) leaves C's and the authoring host A's texts at `a` with epochs 2/2/1; B's divergent save differs only in the edited row (`a!`/`a`); reloading the shared snapshot into C advances its epoch exactly once (3) with the original text |
| `test_independent7_flight_equal_camera_and_tick_zero` | A flight to the current camera interpolates onto itself (log-distance ratio exactly 1, wrapped yaw delta 0): midpoint and landing equal the start camera struct exactly; `tick(0)` at a real flight's start is inert, and the flight still lands exactly on its target afterwards |
| `test_independent7_wheel_negative_fractional_and_line_direction` | Wheel sign/direction counterexamples to the earlier negative-delta oracles: positive pixel delta 100 zooms out by `exp(-0.2)`, a fractional 37.5 contributes `exp(-0.075)` (cumulative `exp(-0.275)`), and a positive line-unit delta contributes `exp(-0.032)` by exact multiplication of the previous distance |
| `test_independent7_geometry_nil_buffer_decline` | With a marked panel under a fresh token, nil geometry buffers decline their output with `Ok` and count 0 (never `Full`) while the caret quad still publishes; declining only the selection still publishes the marked quad, and the same token then serves a fitting selection buffer with the marked count declined to 0 |
| `test_independent8_host_connector_precedence_and_conversion` | Host `set_connectors` field conversion (keys to live handles, uv, kind, tangents, stroke, color) and its per-item precedence: shape `Invalid` (zero stroke, NaN world anchor, forged anchor kind, color above 1, stroke above 1e9) before key lookup; unknown serial 9999 and a removed panel's key are `Stale`; a stale second item is `Stale` before `Duplicate`, duplicate ids are `Duplicate` before `Full`, and distinct ids over the 1-link capacity are `Full` — the published connector intact after every rejection, then cleared by an empty list |
| `test_independent8_counter_preflight_focus_switch` | Focus-revision exhaustion (`focus_rev == max(u64)`) and generation exhaustion on the panel being released both reject `Exhausted` before release: old focus, marked preview and the pre-change frame token all survive; with headroom restored the switch succeeds and discards the preview |
| `test_independent8_counter_preflight_blur_invalidate_hide` | Generation exhaustion on the focus target rejects before the old panel is released; on the focused panel it preflights `blur`, `invalidate` and `set_visible(false)` — all `Exhausted` with focus, preview, committed text and visibility untouched — and all succeed again after recovery |
| `test_independent8_map_batch_exhaustion_collapse_relink_undo` | With 2 revisions of headroom against the 3-node batch budget of 5, `map_collapse` and `map_relink` reject `Exhausted` with collapsed flag, parent, grandchild visibility and connector count unchanged; a move's undo and redo likewise reject `Exhausted` with centre and both history stacks preserved, then succeed after recovery |
| `test_independent8_geometry_hidden_precedence_matrix` | A hidden panel under a stale token reports `Stale_Frame` (not `Hidden`) from both `geometry` and `ime_bounds`; under a fresh token both report `Hidden`, except a reversed IME range reports `Invalid` before the visibility check; after reshow under a fresh token both queries serve the panel again |
| `test_independent8_fov120_forward_witnesses` | Forward (not merely round-trip) witnesses at FOV 120° (focal `600/(2·tan60°)`, not the 30/45/60/90 special cases) with scale 0.5 and units 2: identity plane at centre `(30,-40,200)`, distance 800 — orthographic divides by 800, perspective by depth 600; panel points `(10,5)` and `(130,80)` match the hand-derived client points in both projections and invert back to the panel points |
| `test_independent8_touch_end_revision_preflight` | At revision exhaustion the pinch-lift and consumed-survivor `touch_end` paths still complete and clear touch state (no revision bump), while a background tap end rejects `Exhausted` before zeroing touch state: the same touch id is still active (duplicate begin `Invalid`) and focus survives, then the recovered tap end blurs |
| `test_independent9_fov75_forward_witnesses` | Forward witnesses at FOV 75° (focal `800/(2·tan37.5°)`, not the 30/45/60/90/120 special cases) with scale 1.25 and units 4: plane at centre `(-60,80,150)`, distance 700 — orthographic divides by 700, perspective by depth 550; panel points `(0,0)`, `(37.5,12.25)` and the `(90,50)` corner match the hand-derived client points in both projections and invert back to the panel points |
| `test_independent9_body_boundary_neighbours` | Body-boundary neighbours: units `9e-7` (below the `1e-6` floor) and `1000001` (above the `1e6` ceiling), panel extent `0.99` points in each dimension (`pw`/`ph < 1`), and extent `1000001` (`pw > 1e6`) are each `Invalid` with no plane published and `issued` still 0; extent `999999` just inside the bound is admitted at serial 1, and a later below-floor rejection leaves `issued` at 1 |
| `test_independent9_update_pose_rejections_and_shift` | `update` pose counterexamples: a zero quaternion and a NaN centre are each `Invalid` with the stored centre/orientation unchanged; a pose-only centre move of +100 in x applies and shifts the mapped client point by exactly +100 at focal = distance = 300 |
| `test_independent9_snapshot_camera_tamper_counterexamples` | Saved-camera tampering in a host snapshot: FOV 0, NaN distance and zero distance are each `Invalid` on staged `load` with the live epoch, key and text unchanged (each field restored before the next case); the pristine snapshot then loads cleanly at epoch 2 with the old key `Stale` |
| `test_independent9_map_snapshot_collapsed_flag_tamper` | Collapsed-flag tampering in a map snapshot of a collapsed child (grandchild hidden, one connector): clearing the child's `collapsed` and marking the root `collapsed` are each `Invalid` with the live epoch, connector count, collapsed flag and hidden grandchild unchanged; the pristine snapshot loads at epoch +1 with the flag and hidden grandchild surviving by serial |
| `test_independent10_quaternion_gate_add_update_load` | Regression for the last failed verify case (`test_independent9_update_pose_rejections_and_shift` expected a zero-quaternion billboard `update` to be `Invalid`): zero, below-floor (1e-13/5e-13), over-bound (2e9), NaN and infinite quaternions are each `Invalid` in `add` on billboard and fixed planes (no plane published, `issued` still 0) and in `update` (stored plane and mapping untouched); norm just above the 1e-12 floor and a non-unit `{0,0,0,2}` are admitted (fixed plane normalized by `space`), the negated identity maps exactly like identity, and the same degenerate shapes tampered into a saved snapshot plane are each `Invalid` on `load` with epoch 1 and live text intact before the pristine snapshot loads at epoch 2 |
| `test_independent10_fov100_forward_witnesses` | Forward witnesses at FOV 100° (focal `900/(2·tan50°)`, not the 30/45/60/75/90/120 special cases) with scale 0.8 and units 2.5: plane at centre `(40,-30,120)`, distance 900 — orthographic divides by 900, perspective by depth 780; panel points `(0,0)`, `(55.5,33.25)` and the `(180,108)` corner match the hand-derived client points in both projections and invert back to the panel points |
| `test_independent10_revision_exhaustion_add_update_remove` | At revision exhaustion (`revision == max(u64)`) plain `add`, `update` and `remove` each reject `Exhausted` before publishing, moving or removing anything: live count 2, `issued` unchanged, stored centre/orientation and the second panel's text intact; with headroom restored the update applies, the add takes the next fresh serial, and the remove succeeds |
| `test_independent10_twin_map_divergent_replay` | One authored map snapshot replayed into two fresh foreign hosts B and C (epochs 2/2, author 1): moving B's child to `{640,300,10}` diverges only B's graph node and live plane centre, while C and the author keep the authored centre and all three hosts keep the `child` text; reloading the shared snapshot into C after moving its child restores the authored centre at epoch 3 |
| `test_independent10_map_load_allocation_sweep_populated` | Failing-allocator sweep through staged `map_load` on a populated three-node graph diverged from its snapshot by a move: every injected failure is `Out_Of_Memory`/`Panel_Error` with live epoch, graph count, connector count, moved centre and text intact under bad-memory tracking; the first success restores the snapshot centre at epoch +1 and a clean retry advances exactly one further epoch with count/connectors unchanged |

Executable evidence outside the unit suite (unchanged by the test step):

- `consumer/main.odin` — end-to-end public scenario (overlapping documents,
  drag selection, marked preview, commit/undo/redo, wheel scroll vs zoom,
  background orbit/pan/tap, both touch orders with ignored third finger and
  consumed survivor, interrupted flight, resize, fresh work priorities,
  stale geometry, collapse/move/relink with graph undo/redo, read-only
  denial, duplicate/cyclic/dangling/version/over-capacity snapshot
  rejection with unchanged live state, reopen and continued editing, busy
  and repeated teardown). Prints `SPACE_EDITOR_CONSUMER_OK` alone.
- `replay/main.odin` — 100 Quint traces (60 steps, seed 12345) of
  `editor.qnt` replayed through the public API, comparing status and every
  `st` field including committed texts, epoch, issued, marked owner and
  scene interaction.
- `controls.py` — directed Quint tests through replay, tampered-trace
  rejection at `st.marked`/`st.epoch`, malformed-trace rejection,
  independent numerical witnesses against an isolated-mirror harness
  (within `1e-7`), the directed coordinate/allocation/busy tests above, and
  the omitted-left-inset mutation failing `test_coordinate_witness` with
  its intended diagnostic between two passing baselines. Prints
  `SPACE_EDITOR_CONTROLS_OK` only on complete success.

Pass/fail status for this delivery is recorded by the separate workflow
verify step in its evidence log; unexecuted results are pending, not
assumed. The test step ran no shell checks (file-tools only), so
compilation and execution of the new tests above are pending that verify
step; any failure it reports is to be repaired in the test sources without
changing production behavior.

Repair note: the first verify run reported `Cannot test package; no
procedures with @(test) attribute found.` because every test procedure
above lacked the `@(test)` attribute (the file-level `#+test` tag alone
does not register tests). All test procedures now carry `@(test)`;
execution results remain pending the verify step.

Repair note: the verify run after the test steps reported four failing
procedures. `test_independent_frame_geometry_counterexamples` used a
4-entry spans buffer against a 16-span host capacity, so `frame` correctly
returned `Invalid`; the buffer is now 16 (its later `{0,0}` IME assertion,
masked by that abort, now expects the caret-stop hit `rich_editor`
reports). `test_independent2_...` expected
a zero-width caret and a clamped beyond-text IME hit: the bar caret is
2 panel points wide, and `ime_bounds` now reports `Miss` for a range
starting beyond the active text. `test_independent_overlap_...` expected
an out-of-clip drag to extend the selection, but the frozen design
forwards the unrestricted coordinates and the panel retains the
out-of-clip selection; the assertion now pins retention with capture and
focus unchanged. `test_independent3_foreign_...` inserted at the initial
caret (prepending) and framed a two-cubic-connector scene (48 spans)
against 16-span capacities; it now selects the end of `A-child` first
and uses 64 spans. No production behavior changed except the
beyond-text `ime_bounds` `Miss` above. Execution results remain pending
the separate verify step (file-tools only here).

Second test-step note: four further `independent3` procedures (camera
domain/normalization and Control/Shift wheel routing, pointer and
snapshot nil/zero counterexamples, remove-reconcile and map
counterexamples, and foreign map replay with a forced `map_load`
staging-allocation failure) bring the suite to 44 test procedures.
No production code was changed by either test step. Compilation and
execution of the whole suite remain pending the separate Riela verify
step (file-tools only here); any failure it reports is to be repaired
in the test sources without changing production behavior.

Third test-step note: six further `independent4` procedures (coordinate
copy/serial ownership, forged-kind precedence, frame damage priority,
snapshot count/magic counterexamples, idempotent map move/relink
history, and a mid-session `add` allocation sweep) bring the suite to
50 test procedures. Only the test sources and this file changed;
execution remains pending the separate Riela verify step.

Fourth test-step note: seven further `independent5` procedures (FOV-60
orthographic/perspective forward witnesses, golden-angle sibling
placement beyond the first child, orbit/zoom/`set_camera` flight
interruption with `resize` as the non-interrupting control, astral-plane
UTF-16 editing and IME bounds, snapshot issued-gap/connector round-trip
with serial-above-issued and dangling-endpoint tamper rejection,
map-snapshot connector-order tampering, and a populated-host `load`
allocation sweep) bring the suite to 58 test procedures (the enumerated
`@(test)` count was 51 before this step; earlier notes' "50" was stale
by one). Only the test sources and this file changed; no production,
design, proof or Quint file was modified. Compilation and execution of
the new procedures remain pending the separate Riela verify step
(file-tools only here); any failure it reports is to be repaired in the
test sources without changing production behavior.

Review-repair note: nine further `test_review_*` procedures (misleading
centre-depth overlap, the 1e7 narrowing bound, scroll-12 fragment shifts
within 1e-3 with clipping and zero-width retention, the failed captured
drag inverse, pinch pan-failure rollback, touch tap-to-blur with the
mouse takeover guard, geometry `Hidden`/`Full`, map_add link-capacity
rollback preserving redo, and inter-frame damage priority) bring the
suite to 67 test procedures. The earlier scrolled-geometry tolerance is
now 1e-3, and nil geometry buffers are documented as declining that
output while a too-small non-nil buffer is `Full`. Production, consumer,
replay and controls fixes accompany these tests in this repair pass;
execution remains pending the separate Riela verify step (file-tools
only here).

Fifth test-step note: six further `independent6` procedures (FOV-45
forward orthographic/perspective witnesses, a diagonal 3-4-5 pinch
separation/post-zoom-pan oracle, snapshot body/version tamper
counterexamples, a save→foreign-load→save fixpoint with snapshot
destruction between load and re-save, a stale-key precedence matrix
across every keyed operation, and a failing-allocator sweep through
staged `map_move` validation) bring the suite to 73 test procedures.
Only the test sources and this file changed; no production, design,
proof or Quint file was modified. Compilation and execution of the
new procedures remain pending the separate Riela verify step
(file-tools only here); any failure it reports is to be repaired in
the test sources without changing production behavior.

Dependency-gate repair note: the latest verify log failed at the
`deps.py` closure check with an Odin syntax error in the disposable-scene
staging added to `validate_candidate` (`var` is not Odin declaration
syntax). The declaration is now `dsc: space.Scene`. No behavior changed;
all review repairs above remain as described, and execution remains
pending the separate Riela verify step (file-tools only here).

Execution repair note: a fresh verify run then reported two compile
errors in that staging (`space.add` returns `(Handle, Status)`; a
by-value binding loop cannot take `&b.panel`) and one failing test.
The compile errors are fixed in `map.odin`. In
`test_review_scrolled_fragments_scroll12_and_clipping` the caret
witness now uses a collapsed selection `{9,9}` on line two, because
the layout view emits no caret fragment for a non-empty selection;
IME fragments are captured under the pre-collapse frame tokens, and
the scrolled selection quad is saved before collapsing. Production
behavior is unchanged by the test repair.

Sixth test-step note: seven further `independent7` procedures (FOV-30
forward orthographic/perspective witnesses at scale 0.5/units 4,
failing-allocator sweeps through staged `map_collapse` and
`map_relink` validation, a twin-snapshot divergent replay across two
foreign hosts plus the authoring host, an equal-camera flight with
inert `tick(0)`, positive/fractional/line wheel-direction oracles,
and nil-buffer geometry decline) bring the suite to 80 test
procedures. Only the test sources and this file changed; no
production, design, proof or Quint file was modified. Compilation
and execution of the new procedures remain pending the separate
Riela verify step (file-tools only here); any failure it reports is
to be repaired in the test sources without changing production
behavior. Reproducible evidence is the workflow verify gate
(`verify.py` in the repository root): Lean axiom audit, Quint check,
`deps.py` closure, `odin test odin/space_editor` in both `-o:none`
and `-o:speed` with bad-memory tracking, the consumer
(`SPACE_EDITOR_CONSUMER_OK`), 100 Quint traces replayed, and
`controls.py` (`SPACE_EDITOR_CONTROLS_OK`), with pass/fail recorded
in the gate's evidence log.

Seventh test-step note: seven further `independent8` procedures (host
connector conversion and shape/stale/duplicate/full precedence, focus
switch counter preflights for focus-revision and released-panel
generation exhaustion, blur/invalidate/hide generation preflights, map
batch exhaustion for collapse/relink/undo/redo, the hidden-vs-stale-token
geometry precedence matrix, FOV-120 forward orthographic/perspective
witnesses, and `touch_end` revision preflight distinguishing the
bump-free pinch/survivor paths from the tap-blur path) extend the suite.
Only the test sources and this file changed; no production, design,
proof or Quint file was modified. Compilation and execution of the new
procedures remain pending the separate Riela verify step (file-tools
only here); any failure it reports is to be repaired in the test sources
without changing production behavior.

Eighth test-step note: five further `independent9` procedures (FOV-75
forward orthographic/perspective witnesses, body units/extent boundary
neighbours with `issued` preservation, `update` zero-quaternion and
NaN-centre pose rejections with an exact centre-shift mapping witness,
saved-camera FOV/distance snapshot tamper rejection, and map-snapshot
collapsed-flag tamper rejection in both directions) extend the suite.
Only the test sources and this file changed; no production, design,
proof or Quint file was modified. Compilation and execution of the new
procedures remain pending the separate Riela verify step (file-tools
only here); any failure it reports is to be repaired in the test sources
without changing production behavior.

Ninth test-step note: five further `independent10` procedures (the
quaternion gate across `add`/`update`/snapshot `load` as the regression
for the last failed verify case, FOV-100 forward
orthographic/perspective witnesses, revision-exhaustion preflight on
plain `add`/`update`/`remove`, a twin divergent map replay across two
foreign hosts plus the author, and a populated-graph `map_load`
failing-allocator sweep) extend the suite. Only the test sources and
this file changed; no production, design, proof or Quint file was
modified. Compilation and execution of the new procedures remain
pending the separate Riela verify step (file-tools only here); any
failure it reports is to be repaired in the test sources without
changing production behavior.
