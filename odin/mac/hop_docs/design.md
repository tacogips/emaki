# Hop in the native macOS editor

Design only · Odin dev-2026-12 · macOS Metal

## Scope and contract review

Give the focused editor one temporary navigation session. A start can jump immediately, show labels over the current editor, or ask for a character. The first ordinary key after the session ends belongs to the existing editor again. Navigation changes only selection, reveal position and presentation.

Reviewed against the following contracts. These are proposed integration invariants. The approval in [Hop round 2](../../hop/review-r2.md) covers the library. Host verification remains pending.

| Source | Consequence for the host |
| --- | --- |
| Git `6937479`, `crates/emaki-gpui/src/kit/code_editor.rs` and `kit/document_view/interaction.rs` | Platform-J starts Word at the selection head over visible lines. Consume Hop input and collapse on success. |
| [Hop design](../../hop/design.md), `controller.odin`, `overlay.odin` | Use the approved controller with default keys and style. It owns scanning, clipping, smart case, ranking, the 4096 cap, suffixes, selection application and Metal badges. Its encode includes the base frame. |
| [Vim contracts](../vim_docs/design.md), [review](../vim_docs/review.md), `native.odin`, `vim_native.odin`, `commands.odin` | Intercept before the disabled-Vim fast path and before Vim dispatch. Cover equivalents, direct keys and native callbacks. Keep the existing single interpreter, permission checks, queued selectors, Ex and save path. |
| `host.odin`, `geometry.odin`, `frames.odin`, `metalview/frame.odin`, Gekko `window/appkit.odin` | Reuse committed geometry, one scene, one drawable and the host completion slots. Deferral is legal only before GPU work. |
| `main.odin`, `smoke.odin`, `vim_smoke.odin` | Reuse standalone smoke policy, direct view messages, synthetic pointer events, deadline, retained damage, GPU settle and verdict. |

Only this file changes in this phase. Later work stays under `odin/mac`. Prefix new main-package declarations with `hop_` or `Hop_` and constants with `HOP_`. Keep reports in `hop_docs/`. Leave existing reports, bindings outside mac, dependencies and mise tasks untouched.

## Ownership

* The stable heap Host owns one noncopied `hop.Controller`. Initialize after view and syntax setup with the host allocator, before attaching input. Track successful initialization in `up`. The controller borrows the engine, view and renderer. Keep them alive and serialize calls on the host thread. On init failure report the specific error and unwind initialized owners only.
* The engine owns document bytes, directed selection, history, composition and Vim state. The existing scene adapter and metalview own layout, syntax, focus, capture, hit testing and caret. Gekko and mac/sync own the text session, UTF-16 projection and rollback. Borrow event strings only for a call, release converted bytes on every path and copy only scalar values into frame metadata. Never keep row lines, suffix slices or snapshots with borrowed strings across mutation.
* Put the ordered decision and application of start, feed, sync and cancel in importable `hop_route/`. Accept value facts, current prepare parameters and the borrowed production controller. Return owner, consumed status, outcome, error and presentation changes. Derive phase from the controller. Keep only missing host facts such as row restriction and repeat suppression beside it. Host and `hop_replay/main.odin` call this same transition. Keep AppKit messages, window scheduling, file and pasteboard effects out of the route. Replay can use a real offscreen view without importing the executable or opening a window. No second session reducer, scanner, scene, editor or render loop.

## Keys and exclusive dispatch

| Exact chord | Controller start | Visible state before any query |
| --- | --- | --- |
| Command-J | Word | Remaining labels if multiple targets |
| Command-Shift-J | Line | Remaining labels if multiple targets |
| Command-Control-J | Char | Hop · type a character |
| Command-Control-Shift-J | Char with `cursor_row_only = true` | Hop · type a character on this row |

These chords leave A/C/X/V/S/Z, Shift-Z, arrows with selection extension and plain Vim keys free. Decode logical ASCII j/J from `charactersIgnoringModifiers` with Shift and Control from flags, ignoring Caps Lock. Reject extra modifiers including Option. Match before the existing shortcut filter, which excludes Control. Use explicit lengths and checked conversion. Preserve case for query and label input.

**I1. Decide once from entry facts.** Share chord classification between `performKeyEquivalent:` and `keyDown:`. A handled equivalent returns true and ends delivery. Direct keyDown covers deliveries that bypass equivalents. Never repost. Guard the whole delivery in both editor modes, using one outer guard around the existing Vim inner path. Keep command and native transaction guards separate. Allow synchronous text callbacks only for their authorized route. Unwind deferred blur after releasing the guard, including early returns.

| Priority | Decision and effects |
| --- | --- |
| Detached, nil, failed, dead, nested or busy | No Hop mutation or dispatch. Preserve unbound forwarding and superclass handling. Require live attachment, active window and scene focus for Hop even with Vim off. Unfocused equivalents stay with the responder chain. |
| Recognized start | Consume even on rejection, repeat, failed prepare or allocation error. Ignore held starts. Refuse during a mark, pending native command or incompatible Vim state. Otherwise cancel drag capture, ensure current geometry and call `controller_start` once, replacing any old session. A failed restart clears the old session. |
| Other Command or explicit menu action | Cancel Hop first. Run an existing mapped request once through `run_command`, preserving held-S suppression, selection extension, read-only, save and clipboard checks. Keep unknown equivalents with super and prevent unknown direct Command keys becoming label or inserted text. Apply cancellation also at the common command boundary for responder actions. |
| Active at entry | Own the delivery through terminal results and errors even if freshness checks clear the session or `handled` is false. Escape or Ctrl-[ cancels only Hop. For plain or shifted printable input decode exactly one Unicode scalar from event characters and feed once. Empty, malformed, multiple scalars, dead keys, control/function keys, Option and unsupported selectors cancel and consume. Never truncate or synthesize insertion. |
| Idle | Preserve the existing ordinary Gekko path or Vim delivery, including marked Escape, Ctrl-[, Option, movement, deletion, prompts and legitimate native text callbacks. A non-Command equivalent probe alone never feeds a key. |

Use direct keyDown as the sole scalar source while active. Skip interpretation for owned keys. Suppress auto-repeats of owned starts and scalars, including repeats after a terminal jump, miss or cancellation. Track the consumed physical key code through its repeat stream, release on a fresh nonrepeat delivery and reset on detach. Leave ordinary typing repeats intact. A conversion failure on a potential shortcut must never leak text.

**I2. Preserve input authority.** Allow navigation in ordinary and read-only editors, and stable Vim Normal, Insert or Replace with no prompt or pending prefix/count. Refuse starts in Visual, Visual_Line and Operator_Pending to preserve anchors and pending actions. Never inject a Vim escape to make a start legal. Recheck permission before feed and paint. If it changes, cancel. A Hop Escape in Insert leaves Insert intact. The next idle Escape follows Vim.

A stable active session implies no IME mark, rollback or engine composition. Never finish a live mark to start Hop. Preserve native commit, unmark, rollback, marked Escape and the ordinary save rules while idle. Gate insert, mark, unmark, cancel and command wrappers before saved IMPs and before queuing selectors, including replacement ranges. While Hop owns a delivery, reject reentrant mutations even after it becomes idle. An unsolicited text or mark callback during Hop cancels and consumes without applying bytes. Treat cancelOperation as cancellation. Guard against a stale queued edit escaping through flush. Outside Hop retain existing begin/end pairing and permission checks. A genuine mark discovered during reconciliation takes priority over Hop. Preserve its lifecycle and underline. Never resync over a mark. AppKit supplies no identity for arbitrary late commits after normal input resumes.

## Selection, freshness and feedback

**I3. One fresh jump.** Start with valid published metrics, `ensure_ready` and `prepare_params`. Use the same unwrapped view and current parameters for feed, sync and paint. Word and Line collect immediately. Char enters Await_Query with zero labels. Its query collects once. Zero targets cancel, one jumps immediately and many enter Choosing. A partial code can leave one incomplete suffix. Only a completed code jumps. The controller already calls `engine_set_selection` with both endpoints at the original UTF-8 byte. For `selection_changed` call `after_engine_change(h, true)` once to resync, reveal, refresh dirty and Vim status, invalidate candidate coordinates and damage. A failed resync is fatal. Never retry the key. No navigation edits, history entries, baseline changes or IO. Cancellation preserves both endpoints including reverse selections. A subsequent ordinary action may have its own effects.

**I4. No stale use.** Cancel on window or scene blur, resize including zero size and scale changes, accepted pointer down/drag/up, wheel delivery, command, edit/restore, composition change and teardown. Do so before forwarding the original action once, even for a gutter press or clamped scroll. Ignore hover. Retain synthetic-event filtering, coordinate validation, focus cleanup and mark policy. Recheck after reprepare and before exposure or encode with `controller_sync` and live host facts. Check the controller snapshot even when geometry is fresh. Revision including equal-text replacement, directed selection, scroll, resident rows, heightmap, font, content, viewport, logical size and clip must still match. Identical syntax-only reprepare may keep labels. Invalid metrics or prepare failure cancel. A stale active feed is consumed. Never restart from old offsets.

**I5. Phase changes are observable.** Compare phase, kind and row restriction before and after each operation including sync and encode. Show the Char prompt in a dedicated leading title segment while awaiting input, reserving space before UTF-8 truncation of long names. Preserve file identity, dirty marker, Vim and host feedback. Remove the segment on every exit or replacement. Refresh even when `Outcome.redraw` or the sync return is false, which is possible without labels. For appearance, narrowing, restart, removal and jump advance a host presentation generation, call `metalview.invalidate` before requesting damage and coalesce with existing movement damage. During draw, include the latest state in this frame or retain a follow-up through the timer. Never request display recursively. Already submitted frames may finish. Their completions cannot restore old state or clear newer damage.

## One Metal frame and one retirement per token

**I6.** At settled host boundaries, occupied slots = host pending = controller outstanding = metalview pending, bounded by `pending_limit(h)` and `MAX_SLOTS`. The current default is three pending and four slots. Count idle frames too.

1. In `host_draw` drain slots first. Keep the smoke first-draw skip, capacity and free-slot checks, `ensure_prepared` and syntax refinement. Before encoding, defer with retained damage on pressure. Wait for resize on suspension. A deferral consumes no token, handler or sequence. Retry fresh state through the service timer.
2. Replace the sole base encode with `controller_encode` for every frame using the same command buffer, descriptor, attachment texture and frame metrics. It encodes metalview once and composites remaining suffixes in a Load/Store pass only when Choosing. Keep the existing marked underline pass afterwards. Preserve caret, selection and syntax layers. Never clear the target a second time.
3. Inspect the returned metalview error first. Stale target, too many pending and suspension are pre-encode skips. Other base failures return no token. On overlay failure the controller already failed the base token and balanced its outstanding count. Cancel, report allocation or overlay error distinctly, reject the partial buffer and follow the failed-close path. Gekko forbids deferral after encoding. Never present partial work or complete a nonexistent token.
4. A successful token belongs to the draw until slot registration. If underline encoding or block creation fails, call `controller_frame_complete(..., false)` once, roll back reservations and reject. Publish counters only with a ready slot. Record sequence, generation, phase, live count, used depth and selection by value alongside existing metadata. Once the handler is attached, retain the existing commit decision even if refinement scheduling fails.
5. Only the completion block writes the atomic result. Main-thread acquire drain calls `controller_frame_complete` once with actual GPU success or failure, including idle frames. Use false also for proven unsubmitted abandonment by sequence, retain damage and release the slot. Replace every direct host token completion. Cancellation and cache replacement cannot free in-flight sprites. When scale or font churn leaves retired glyphs, let outstanding frames drain to zero before another cache rebuild to bound retirement storage.
6. Stop timers and input, cancel and drain before teardown. Destroy the controller once before the view, scene, renderer or engine disappear. Preserve bounded close and failure diagnostics. On timeout pin the host and referenced resources, skipping destructive cleanup for outstanding work. Never manufacture completion or free callback storage. Input allocation failures clear presentation and consume the delivery without changing selection. Test partial initialization and all discard paths with tracking allocators.

## Verification contract

In `proofs/Hop.lean` use a distinct namespace. Define the ordered decision over independent entry facts and the abstract effect on phase, labels, selection and owners. Prove at most one primary owner, no edit/Vim/IME fallback on owned input, start eligibility, no feed or jump from stale or marked state, selection movement only on fresh Jump, and idempotent cancellation to Idle with empty labels and unchanged selection. Separate the ordinary continuation after cancellation. No sorry, admits or new axioms. Assume the approved controller's jump contract. Native decoding, callback order, allocation and GPU lifetimes require executable evidence.

In `hop_route.qnt` define `safe` independently from pre-state witnesses and observed deltas for I1–I6. Bound fixture documents, eligibility, phase, ordered suffixes, selection, revision, damage and outstanding frame identities. Record `op = "init"` initially and op plus every input in each post-state. Include named runs `wordJumpTest`, `lineImmediateTest`, `charQueryTest`, `rowOnlyTest`, `restartMissTest`, `escapeRepeatTest`, `markedVimTest`, `shortcutOnceTest`, `blurResizeTest`, `staleFeedTest`, `deferredCancelTest` and `abandonTest`. Check owner counts, unchanged text/history on Hop, prompt iff awaiting, labels iff choosing, no stale movement and no old completion consuming newer damage.

Use the vendored Quint Odin Driver with typed input dispatch and fresh fixtures per trace. Drive production route and controller transitions from decoded inputs alone. Share any modeled slot bookkeeping with the real host. Compare all modeled fields after init and every action including prior witnesses, owner calls, results, ordered bytes and suffixes, damage and completion effects. Use independent fixture expectations. Reject unknown operations and corrupt expected rows at the precise step. Release owners on all paths and copy retained arena values. Record named coverage separately from seeded samples. Keep failing ITF and seed under `.raven`, shrink deterministic failures and replay before and after correction. Only a minimized regression belongs in `odin/mac/tests/`.

## Acceptance matrix

| Exercise | Required observation |
| --- | --- |
| Production installer on windowless NSView with attached Host, real sync, engine, scene, view and renderer | Reuse the serial Vim native harness and process-global saved IMP table. Send typed NSEvents through both equivalents and direct keyDown. Override only interpretation to count calls and script callbacks. All four chords work in both editor modes. Verify Caps Lock, wrong modifiers, repeats, nil, detached, busy, recursive and two-host isolation. No event posting. |
| Regular editing, Vim and file actions | Idle typing inserts once. Test Escape, Ctrl-[, normal i, Insert, counts, g, operators, visual states and prompts. Test Command arrows, Shift extension, A/C/X/V/S/Z/Shift-Z, menu and unknown commands while active. Assert one owner, held-save suppression, unchanged read-only enforcement, populated undo/redo and original save/conflict behavior using isolated fixtures and clipboard spies. |
| IME and invalid input | Mark Japanese over emoji, attempt start, marked Escape, commit, unmark and rollback. Verify byte and UTF-16 ranges, composition underline and next valid key. Inject unsolicited mark, replacement, selector, multiscalar, malformed and dead-key input in both active phases. No insertion, queued mutation or double feed. |
| Actual key-to-pixel path at **both 1× and 2×** | Exercise the production frame path offscreen on real Metal. Wait for successful completion and read pixels. Compare base, Choosing, narrowed suffix and cancelled base. Predict regions independently from measured caret stops and row clips. Distinguish badge fill from glyph ink using a same-color control. Check gutter, tabs, Unicode, CRLF, partial rows, overlap, syntax and unchanged pixels outside clips. Missing GPU is unverified. |
| Selection and cancellation at **both 1× and 2×** | Start from reverse selection. Test zero, singleton, more than 26 targets, partial survivor, miss, Escape, restart, smart case, row-only exclusion and blank-line EOF. Assert exact collapsed byte, projected native range and completed caret pixels against fresh jumped base. Verify prompt with long title, cancellation restores selection pixels and no label survives blur, gutter, drag, wheel, resize, external selection, equal replacement, undo or redo. |
| Pressure, failure and teardown | Hold completions through capacity, cancel and restart at equal revision, release older frames, abandon an unsubmitted frame and retry. Check last generation, syntax follow-up, scale churn, no busy loop and balanced counters. Inject init, scan, overlay, block and sync failures. Check GPU failure and timeout separately. Require zero leaks/bad frees on drained paths and no early retirement under Metal validation. |
| CLI and opt-in window smoke | Accept standalone `--smoke-hop` in .Smoke with a distinct script. Reject mixed flags or paths before IO. Preserve literal `-- --smoke-hop`, scratch, file, `--vim`, `--smoke` and `--smoke-vim`. Require the Hop script's own terminal step and counters in `smoke_verdict`. |

For the future nonactivating smoke, wait for live focus, metrics and the first completed frame of a fixed multiline memory fixture. Send synthetic NSEvents directly to the installed Gekko text-client view as in Vim smoke. Use Gekko `send_synthetic_mouse` and `send_synthetic_scroll` for selection and cancellation. Exercise Word narrowing and jump, Line, Char prompt and query, row-only jump, Escape, pointer, wheel and resize. Check fixture bytes, revision, selection, prompt, phase and label count at each step. Use `smoke_acted`, `smoke_ready` and successful completion metadata matching the new sequence and generation. Require settled GPU, zero pending, no deferred damage, zero IO or frame errors, successful plus abandoned equal encoded, Done and requested close within the existing ten-second deadline. No file or pasteboard access. Pixel readback remains a separate offscreen gate.

## Planned checks

No executable checks run in this design phase. After implementation run from the checkout root, offline in the foreground with a fresh output directory. Record each final exit and absolute complete stdout/stderr log path under `.raven`. Incomplete logs cannot pass. Check the named trace list before replay.

```sh
mkdir -p .raven/mac-hop
mise exec -- odin check odin/mac -vet
mise exec -- odin test odin/mac/hop_route -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/mac-hop/route-tests
MTL_DEBUG_LAYER=1 mise exec -- odin test odin/mac -vet -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/mac-hop/mac-tests
mise exec -- .raven/raven lean prove odin/mac/proofs/Hop.lean
mise exec -- .raven/raven quint check odin/mac/hop_route.qnt
mise exec -- quint test odin/mac/hop_route.qnt --backend typescript --seed=12345 --out-itf '.raven/mac-hop/route-{test}.itf.json'
mise exec -- odin build odin/mac/hop_replay -vet -vet-packages:main -out:.raven/mac-hop/replay
.raven/mac-hop/replay .raven/mac-hop/route-*.itf.json
RAVEN_RUNNER=odin/mac/hop_replay mise exec -- .raven/raven quint test odin/mac/hop_route.qnt safe 100 60 12345
mise exec -- odin build odin/mac -vet -out:.raven/mac-hop/emaki
```

The coordinator owns task integration and `mise run test`. Window checks require separate GUI authorization and are excluded here. The intended invocations are `.raven/mac-hop/emaki --smoke`, `.raven/mac-hop/emaki --smoke-vim` and `.raven/mac-hop/emaki --smoke-hop`.
