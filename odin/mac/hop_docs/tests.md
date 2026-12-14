# Hop in the native macOS editor: tests

Coordinator verification covered 12 route tests, 42 host tests, 103 Lean
theorems, 13 named scenarios, 100 ITF replays and 1,000 Quint samples.
The native window smoke used an in-memory document and real Metal completion.

## Test inventory

| Area | Where | What it covers |
| --- | --- | --- |
| Pure routing | `hop_route/route_test.odin` | `classify`, `decode_scalar`, `is_escape`, Vim eligibility, `decide` priority and exhaustive ownership (2^12 facts × chords), prompt text |
| Real components, pixels, 1x and 2x | `hop_route/route_test.odin` | Engine, `ui.Window`, Metal renderer, `metalview.View`, `hop.Controller` rendered offscreen with readback: base frame has no badge pixels, Word start draws badge pixels, cancel restores the base image exactly, Await draws no labels, a jump leaves no badge, `outstanding == 0`, sync drops stale or resized sessions |
| Native routing | `hop_native_test.odin` | Windowless real Metal view and controller; a private `NSView` subclass counts `interpretKeyEvents:`. Runs for Vim off and Vim on: chords, repeats, Escape, row-only, invalid input, equivalents, Caps Lock, Option, Command-S once, unknown Command, unsolicited insert and `cancelOperation`, resize/scroll/pointer/focus cancellation, unavailable states, a complete-label jump, marks, Vim Visual/Operator-pending refusal |
| CLI and title | `hop_cli_test.odin` | `--smoke-hop` forms and rejections, fixture sanity, `compose_title` truncation (prompt leads, tail preserved, old format unchanged) |
| Model | `hop_route.qnt` | Invariant `safe`; runs `wordJumpTest`, `lineImmediateTest`, `charQueryTest`, `rowOnlyTest`, `restartMissTest`, `escapeRepeatTest`, `markedVimTest`, `shortcutOnceTest`, `blurResizeTest`, `staleFeedTest`, `deferredCancelTest`, `abandonTest`; `never_*` reachability witnesses |
| Replay | `hop_replay/main.odin` | Every ITF row driven through the production `hop_route` transitions with a real engine, view, controller and token ledger; compares the whole post state, the retained pre state, owner counts, consumption, presentation change, jump, prepare and `outstanding == ledger` |
| Proof | `proofs/Hop.lean` | Dispatch safety (unavailable passes, one owner, refused start consumed, repeat consumed, no feed without session) and cancellation (Escape and commands cancel, cancel is idempotent, selection moves only on a fresh jump, stale/permission-lost/refused never move) |
| Smoke | `--smoke-hop` | Synthetic Gekko events through real Metal completion; requires a window |

The 1x and 2x pixel checks exist only in `hop_route` tests and in `odin/hop`'s own tests.

## Round 2 additions

The coordinator ran `mise run test:mac` and the three native smoke modes.
The reverse-selection test covers a same-line range and an anchor on the
following line. The engine preserves both anchors on cancellation. AppKit
projects a caret for the cross-line case because its session holds one line.

| Test | Where | Covers |
| --- | --- | --- |
| `test_decide_exhaustive_ownership` | `hop_route` | 2^13 facts (distinct `repeat` and `owned_repeat` bits) x 5 chords against an independently written first-match table, every decision reachable |
| `test_own_guard_mutates_only_when_available` | `hop_route` | read-only sampling, no mutation for each unavailable fact, probe pass, fresh release, repeat |
| `test_route_narrowed_suffix_and_reverse_selection_at_1x_and_2x` | `hop_route` | >26 targets (depth 2), narrowed suffix pixels (fewer badge pixels, still drawn), reverse selection preserved on cancel with identical pixels, jump collapse equal to a directly placed caret, 1x and 2x |
| `test_route_retirement_is_bounded_under_scale_churn` | `hop_route` | `retirement_blocked` with a held frame, scale churn, drain to zero frees retired sprites |
| `test_native_hop_conversion_failure_fails_closed` | `odin/mac` | fail-once allocator on the event conversion: idle, equivalent and direct Command keys are consumed, active sessions cancelled |
| `test_native_hop_unavailable_delivery_keeps_the_consumed_key_guard` | `odin/mac` | nested, busy, unfocused and passing-probe deliveries leave `hop_own`; the Escape repeat is still swallowed |
| `test_native_hop_frame_ledger_pressure_abandon_failure_and_pinning` | `odin/mac` | real Metal queue slots: held completions, ordering, abandonment, GPU failure, block-creation failure publishes nothing, drain timeout pins view, scene and controller (takes about 3 s) |
| `test_native_hop_cancels_before_commands_and_projects_selection` | `odin/mac` | reverse selection native range, jump collapse, idle insertion afterwards, Command-A/Z/C/X/V and Shift-arrow, all seven responder actions, held-S |
| `test_native_hop_ime_invalid_input_permission_and_recursion` | `odin/mac` | unsolicited mark, unmark and selector, invalid input while Choosing, permission lost on a key and at draw time, recursive `keyDown:` from `interpretKeyEvents:` |
| `test_native_hop_two_hosts_are_isolated` | `odin/mac` | no shared Hop state between hosts |
| `unavailableOwnTest` | Quint | guard unchanged by a nested delivery (13th named run) |
| `own_*` theorems | Lean | guard mutation ordering |

Still open (needs a window or a failing GPU): GPU failure through a real command buffer, `host_draw`
itself under churn (the predicate and the ledger are tested, the call site is a four-line guard),
pointer gutter/drag and undo/redo cancellation through a real window, init-failure injection for
`hop_init`, scan and overlay allocation, IME mark over emoji with commit/rollback, Vim counts, `g`,
Visual_Line, Replace and prompts, read-only editors and detached hosts.

## Reproduction

Run `mise run test:mac` and `mise run smoke:mac-hop` from the root.
The focused `mise run verify:mac-hop` checks the route, proof and model.
The regression in `tests/regression/mac-hop-caret-mutant.itf.json` is a
single key delivery with an invalid expected target list. The old model
offered a label for the caret itself. Replay must reject that exact list.
