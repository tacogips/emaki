# Native diagram actions and paint acceptance

Design approved by the design review. Both inventory rows remain open. The source comparison uses `diagram_canvas/mod.rs` and `render.rs` at `6937479572a8e8fa83aecd514469fa73a44d409d`. The action menu in [actions.odin](actions.odin), the `Reloaded_Hook` in [watch.odin](watch.odin) and the diamond readback are implemented. The recoverable open, stderr capture, a native consumer and the nonzero rule proof remain open.

## Ownership and freshness

Keep the [window contract](design.md), [presenter contract](../diagram_presenter/design.md) and [view contract](../diagram_view/design.md). The window owns action admission, files, callbacks, display requests and completion. The presenter borrows one matching session and catalog and forwards fresh camera, viewport and overlay inputs. The view prepares and encodes. Only the offscreen harness submits and waits in pixel tests.

Preserve [busy draw retention](Window.lean), [cache identity](../diagram_presenter/Presenter.lean) and [paint ordering](../diagram_view/Paint.lean). Keep both Quint models and replay adapters unchanged. These contracts do not establish callback payloads or pixels. Reject stale session or catalog epochs, failed or closing hosts and nested actions before mutation. Never reuse a borrowed bundle after replacement. Preserve atomic prepare failure, deferred wakes, completion drain and destruction of the displaced presenter before catalog retirement.

## Canvas actions

The [window review](review.md) maps keyboard and gesture paths. [run.odin](run.odin) installs pointer and key hooks. [host_run_plan](host.odin) consumes key plans. A key test alone cannot establish a clickable route.

Provide a window-owned native action menu with a production selection callback. Build entries from the live catalog with copied names and stable IDs. Bind each invocation to its originating host and epochs. Invalidate entries on replacement and detach callbacks before teardown. Resolve IDs again before dispatch. Share admission and execution with the existing host plans. Keep GPUI widgets and focus handles retired.

| Rust action | Required result through the registered handler |
| --- | --- |
| Select, named shape, Straight, Orthogonal | Cancel the drag on tool change. Pick a nondefault custom shape by ID after reorder. Drive pointer down, move and release to check inserted shape and both connector routings. Removal resets Insert to Select. Reject old entries even if an ID returns. |
| Flip H, Flip V, Undo, Redo | Check each axis independently, empty selection, restored geometry, history, dirty state, redraw and exact dispatch failure text. Successful edits must remain observable after undo back to clean. |
| −, +, Fit | Check center preservation after pan, factors 0.8 and 1.25 and the 24 point margin. Reuse the 400 by 300 expectations in [outcome_test.odin](outcome_test.odin) including fit zoom 7040. Check unavailable bounds separately. Rust uses zero center and skips fit. |

Exercise the same registration and callback used in production with a headless receiver. Record labels, enabled state, consumption and actual session results. Hide editing entries in read-only mode and reject direct mutation attempts. Keep Select and camera controls available. Preserve draft precedence, escape, text deletion and commit, shift selection, select all, delete, space and middle pan, capture loss, outside release, final move, wheel and pinch. Keep focus, save and reentrancy gates. Audit Rust command and JSON success notifications separately from dirty state. Identify the actual native consumer or leave that outcome open.

## Open and reload

Rust joins initial errors with `"; "` and opens with a warning. [host_libs_start](watch.odin) returns the first diagnostic and refuses startup. Preserve [failed_startup_publishes_nothing](watch_test.odin), including missing, malformed, incompatible and changed-between-passes inputs. Capture actual stderr through the open boundary, including the `diagram-window: ` prefix, ordinal, line and reason where present. Check failure before window creation, complete teardown, repair and clean reopen. A fatal log alone cannot establish continued use with a warning. Keep this gap open pending approval of a recoverable open policy that validates the document against a usable catalog and retains failed paths for retry.

Proposed recovery is an explicit retry with builtins after a library read or parse failure. Keep strict open unchanged. Require a fresh host, full compatibility validation and no partial proposal. Check the first title and full diagnostic, continued editing, repair of the original path and warning clearance only after verified replacement. If the watcher cannot retain those paths with a builtin baseline, request that initialization mode in `diagram_watch` before claiming recovery.

Use private synthetic document and library files through `host_open_path` and the default reader. Drive due ticks and a manual reload request through the same guarded transaction. Rust force reload returns count or errors. Check unchanged manual requests separately from timer suppression. If watcher support is needed outside scope, identify the missing force operation in `diagram_watch` and leave the row open.

* After verified publication and coherent binding, deliver one synchronous `LibrariesReloaded` result with the total active shape count including builtins. Copy scalar values before leaving the guard. Record callback order, epoch and count using a known builtin inventory plus fixtures with one and two additions and a same-count replacement. Keep `libraries reloaded` in the title.
* On a new diagnostic check `diagram-window: libraries: <text>` on stderr and `libraries: <text>` in the title against literal fixture expectations. Preserve save failures and dirty state. Check cached rejection, generation retry, repair and warning clearance. No success on initial load, skipped or unchanged ticks, rejection, verification race, exhausted counters or shutdown. Keep the old catalog and editing state on failure. Attempt nested delivery and verify no stale callback after close.

## Paint readback

Compare [frame.odin](../diagram_view/frame.odin) with Rust in draw order. Check grid, visible scene items by z and ID, element fills and strokes, labels and draft, selection outline, adjust diamonds, resize and rotate squares, ports, connector stroke then label then heads, preview elements, marquee and preview connector. Use overlapping colors to expose reordering. Check dash gaps and phase with fixed samples, including the 4 on, 3 off preview. Retain the [existing geometry readbacks](../diagram_view/geometry_gpu_test.odin) and [documented platform replacements](../diagram_view/review.md).

* Select one adjustable element with a known handle away from squares. Sample orange inside the five point diamond and background outside its sloping edges. Repeat unselected and multi-selected. A simple diamond cannot distinguish winding rules. Exercise the same production adjust fill operation with two nested same-direction contours. Require a painted center for nonzero and a clear center through the even-odd shape path. Also check the rule actually passed by selection so bypassing that operation fails.
* Render start alone and end alone for Arrow, Triangle, Dot, Open, Diamond, Diamond_Open, Circle, Bar and Crow_Foot. Include absent and None controls. At stroke width 4 use a 16 unit depth and 8 unit half-width for the triangle fixture. Mirror hand-tabulated offsets at opposite tips. Check ink and clear regions off the shaft, opposite-end absence, triangle base, round shoulders, diamond taper, hollow interiors and transverse bar. Use a shaft dash gap to expose the crow foot stem against Open. Arrow and Triangle intentionally coincide. Never derive expected pixels from routing or rendered output.
* Use fresh scene revisions for changed content and overlay revisions for selection changes on one rig. Check readback after completion at 1× and 2× with a nonidentity zoom case. Keep samples away from antialias boundaries. Release images, frame resources and fixtures on every exit.

## Evidence gate

After design approval the coordinator owns disposable-index parity checks and the three package gates. Require terminal status and complete log paths. Keep all existing tests. Independent review should reject either checked row if a material route, recovery case or discriminating assertion is absent. Record remaining gaps and concrete next steps beside the tracked Odin, tests and review links. No UI activation or user files.
