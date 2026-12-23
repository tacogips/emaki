# Native diagram consumer

Implemented after design review in [consumer.odin](consumer.odin), [recovery.odin](../diagram_watch/recovery.odin) and [consumer.qnt](consumer.qnt) with [its replay](consumer_replay/main.odin). Gate results and independent implementation review are pending. The nested-contour and backing scale checks under the render decision are not written. The text below is the reviewed design. Extend [native actions](native_actions.md) under the [window](design.md), [watcher](../diagram_watch/design.md) and [view](../diagram_view/design.md) contracts.

## Source comparison

At `6937479572a8e8fa83aecd514469fa73a44d409d`, `crates/emaki-gpui/src/kit/diagram_canvas/mod.rs` lines 47–149 open with joined warnings, poll, force reload and emit events. Lines 168–464 bind named toolbar buttons and canvas input. In this checkout [run_host](run.odin) registers Gekko input and draw hooks. [host_init](draw.odin) installs focus and timers. Neither connects [host_action_menu and host_action_invoke](actions.odin) or assigns [on_reloaded](watch.odin). [actions_test.odin](actions_test.odin) calls those interfaces directly. The supplied pin contains no Odin snapshot for `e1e04ba4`. Its historical diff remains unverified.

## One live registration

In Edit initialization install an AppKit Actions pull-down in the window's title bar and assign the reload hook before starting the timer. Preserve canvas coordinates and existing pointer handling. Keep accessory ownership in diagram_window. Leave Smoke, Journey, public APIs and the allocation work in actions.odin and alloc_test.odin alone.

* Refresh on opening from host_action_menu. Copy enabled flags and labels into native items. Resolve shape display names from catalog metadata by ID since the current entry label is the ID. Use distinct checked positive native tags mapped to owned keys including `shape:<id>`. Never dispatch by title or current catalog position.
* Bind each sender to its original registration, menu ID and both epochs. Resolve a live owner before dereferencing the host. Reject foreign or detached senders, stale identity, exhausted IDs, failed, closing, busy or incoherent hosts and disabled actions. Route valid keys through host_action_invoke. Recheck read-only admission. Publish only complete menus. Invalidate old senders on rebuild and catalog swap even when IDs recur.
* Keep the target alive through callback return. Under the guard only copy scalars and invalidate admission. Defer AppKit changes until host_leave. On partial init, close and destroy revoke registration and clear hooks before timer drain or freeing borrowers. Disconnect targets, remove the accessory and release native objects and host-allocated copies once. A retained old sender must be harmless after host destruction.

## Startup and repair

Keep host_open_path, host_open_document and host_libs_start strict, including [failed_startup_publishes_nothing](watch_test.odin). Only run_host's Edit branch opts into a private policy on the shared open path. Preserve document file guards, path validation, quotas and the [Darwin reader](../diagram_watch/reader_darwin.odin).

Allow recovery only for first-pass Missing or deterministic malformed library input. Record the typed cause at its origin. Read and Parse phases also include allocation failures. Never infer eligibility from text. Refuse unsafe files, other I/O errors, limits, allocation, merge conflicts, incompatible documents, verification races and exhausted counters. A failed source cannot mask an unsafe later source. Check every remaining operand under the same limits before allowing recovery. Refuse if safety cannot be established.

Discard the whole failed proposal. On the fresh host borrow only host-owned builtins. Require parse, catalog_validate_doc against builtins, session, controller, presenter, serialization and coherent binding before exposing a warning. Keep the [watcher](../diagram_watch/watcher.odin) enabled with copied original paths, no proposal, no merged owner and has_active false. read_pass dereferences every active slot when true. Skip initial verify and accept only for this baseline. Schedule the next attempt normally. Never retire or free builtins through the watcher.

Copy the first diagnostic before retry. Preserve it separately from transient tool and save status in the first and subsequent titles. Write the full diagnostic once to stderr with the `diagram-window: libraries: ` prefix. New reload failures update the warning. Suppress repeats. Clear on verified replacement only. First-error reporting differs from Rust's joined list.

Reuse [host_reload_stage](watch.odin) for repair and manual Reload Libraries. Check current and history compatibility, counters, staging and second read before publication. Destroy the displaced presenter before retirement. A manual request bypasses cadence and unchanged suppression for a fresh verified proposal. Ordinary unchanged polls stay silent. Refusal preserves the live catalog, history, dirty state and save error.

## Observable results

Use one window-owned receiver for synchronous results. Show the committed total alongside `libraries reloaded` and expose the latest command or JSON result in the accessory. Copy result state inside the guard and refresh outside it. Preserve dirty calculation and redraw through [host_after](host.odin). In host_reload_stage the failed host_single_authority branch currently falls through to the hook. Return before success status or delivery on that path.

| Production route | Required delivery |
| --- | --- |
| Reloaded_Hook after coherent publication | One LibrariesReloaded with fresh epoch and total shapes including builtins. No success on startup, skip, cached rejection, race, failure or stop. Deliver a new library error through the warning path. |
| Menu, key and gesture dispatch | One Changed for successful ApplyOps, Undo or Redo, including return to clean. Inspect the actual controller outcome before destruction. Done only means the plan ran. Exclude tools, camera, selection and rejected edits. Check no-op successes against Rust separately. |
| Editable native Run JSON action with explicit text input | Call [execute_json_borrowed](../diagram_command/wire.odin) under the guard on the same session, camera and catalog. Synchronize controller and lifecycle before notification. Consume the reply before json_result_destroy on every path. Emit one Changed for every success including queries and camera changes, never a second edit event. Preserve diagnostic refusal on errors. |

## Acceptance after approval

1. Exercise the production installer, native item IDs, target selector and receiver without presenting a window or tracking a menu. Assert visible titles, enabled state, every [action result](native_actions.md), duplicate names, reordered shapes, removal and return, stale epochs, two hosts, nested callbacks, failed install and late delivery. Check literal geometry, history, redraw and error text. Direct host calls alone cannot establish registration.
2. Use separate strict and Edit fixtures under private temporary roots with the default reader. Capture actual stderr with quiet off in isolation and restore descriptors on all exits. Match exact bytes including newline, ordinal, escaped path, line and reason. For missing `lib.jsonl` expect `diagram-window: read: source 1 (lib.jsonl): file not found` in strict mode and insert `libraries: ` after the prefix on recovery. Assert strict refusal before native setup, cleanup and clean reopen. Independently exercise malformed input, unsafe later operands, custom-shape dependency, allocation failure and pass-two change. Check the production title sink since headless update_title returns early.
3. Edit through the warning, retry unchanged failure, repair the same path, then replace with equal and different counts. Compare against an independently enumerated builtin inventory plus one and two additions. Check event order, exact multiplicity, manual unchanged reload, timer suppression, generation retry and teardown. Assert real consumer output for edit, undo, redo, typed camera, JSON query, mutation, malformed JSON and reducer failure. Check reply, session and warning independently.
4. Preserve [busy draw, generation and close invariants](Window.lean) and [watch ownership and rejection](../diagram_watch/Watch.lean). Extend Lean admission cases for strict refusal and safe fallback. Extend Quint and executable replay for baseline, repair, force, registration, stale selection and stop. Compare actual state and event deltas at init and after each input. Keep minimized divergences under tests. Proofs cover decisions, native fixtures cover delivery.

## Independent render decision

Pinned `render.rs` lines 525–1086 map to [frame construction](../diagram_view/frame.odin) and [encoding](../diagram_view/view.odin). [Geometry tests](../diagram_view/geometry_gpu_test.odin) sample the even-odd hole, cubic circle, both flips, quarter turn, nine heads at each end alone, absent and None controls, crow-foot gap and diamond selection changes. [Paint tests](../diagram_view/paint_order_gpu_test.odin) compare prepared operation order and rules from grid through previews and sample dash phase, zoom, overlap, rotated handles, labels, draft and fallback text.

Keep render open independently. The prepared Nonzero assertion and convex diamond pixels leave the [nested-contour discriminator](native_actions.md) outstanding. Require paired winding readbacks through the production fill path and verify actual backing scales separately from zoom. Preserve physical Metal checks and [platform differences](../diagram_view/review.md).

The coordinator owns parity and disposable-index checks, test:diagram-view, verify:diagram-watch and test:diagram-window. Require complete log paths, terminal exit statuses and independent review per row. Keep unresolved gaps explicit. No activation or user files.
