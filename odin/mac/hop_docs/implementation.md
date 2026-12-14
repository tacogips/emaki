# Hop in the native macOS editor: implementation

## Layout (all under `odin/mac`)

| File | Role |
| --- | --- |
| `hop_route/route.odin` | Importable package `hop_route`: `classify`, `decode_scalar`, `is_escape`, `vim_allows_start`, `Facts`, `decide`, consumed-key guard (`Own`, `own_begin`, `own_end`), `observe`, `apply`, `sync`, `cancel`, `prompt_text`. Policy over values plus calls into the approved `odin/hop` controller. No AppKit, filesystem, pasteboard or GPU effect. |
| `hop_host.odin` | Host side: owns the `hop.Controller`, reads `NSEvent`s, builds `Facts`, applies the decision, resynchronizes the selection, title segment, damage, diagnostics and the text-callback gate. |
| `hop_smoke.odin` | `--smoke-hop`: synthetic Gekko events through real Metal completion. |
| `hop_replay/main.odin` | Quint ITF replay using the same `hop_route` procedures, a real engine, view, controller and frame ledger. |
| `hop_route.qnt` | Quint model, invariant `safe`, 12 named runs, `never_*` witnesses. |
| `proofs/Hop.lean` | Lean model of dispatch and cancellation. |
| `hop_route/route_test.odin`, `hop_native_test.odin`, `hop_cli_test.odin` | Tests (see `tests.md`). |

The scanner, session, labels and overlay are the approved `odin/hop` package, untouched. There
is no second scanner, scene or render loop: `hop.controller_encode` replaces `metalview.encode`
in the single Metal frame, and the controller's `outstanding` count equals the host's
`pending_frames`.

## Keys

Command-J and its three siblings are matched on logical `j`/`J` with exactly the stated
modifiers (Option or Function/Numeric-Pad reject):

| Chord | Mode |
| --- | --- |
| Command-J | Word (as in 6937479) |
| Command-Shift-J | Line |
| Command-Control-J | Char (prompt, then a query character) |
| Command-Control-Shift-J | Char on the cursor row only |

The existing Command mapping excludes Control and does not use Command-J, so no existing
chord is taken. All four are consumed even when the start is refused (a live composition mark,
a pending native command, Vim Visual/Operator-pending/prompt/pending prefix) so a refused
chord never types a letter or reaches the system menu.

## Dispatch (one owner per delivery)

`decide` is a pure ordered function of `Facts`, sampled live before anything runs:

1. `Pass` if there is no event, the host is not alive, the delivery is nested/busy or the
   editor is not focused (nothing of Hop runs).
2. `Consume` an auto-repeat of the consumed physical key.
3. A chord: `Consume` when it repeats; `Cancel` (active) or `Consume` (idle) when the start
   is refused; else `Start`.
4. `Pass` for a non-Command `performKeyEquivalent:` probe and for idle keys.
5. Active session: `Cancel_Command` for any other Command key, `Cancel` for Escape or when
   permission was lost, `Feed` for exactly one printable scalar, otherwise `Cancel`.

`host_key_down` (`native.odin`) wraps the whole keyDown with the delivery guard `in_key`
(Vim on or off), asks Hop first, and only on `Pass` runs the Vim route or the saved Gekko
`keyDown:`. `key_equivalent` asks Hop first for probes: a Command key other than a chord
cancels and returns `Continue` so the existing mapping runs exactly once; a direct keyDown
runs the mapped command once itself, or swallows an unknown combination.

Text callbacks (`insertText`, `setMarkedText`, `unmarkText`, `cancelOperation`, selectors)
while Hop owns a delivery or a session is active are unsolicited: `hop_text_gate` cancels and
refuses them, so IME or `interpretKeyEvents:` cannot double-insert.

Cancellation points: the common `run_command` boundary, window focus loss, resize, accepted
pointer events, wheel, composition and document change notifications, and teardown.

## Selection, freshness and feedback

A jump collapses the selection in the engine; the host resynchronizes exactly once through
`after_engine_change(h, true)` (fatal on failure). A session whose revision, selection or
layout changed is dropped before it can paint or take a key (`controller_sync`, the
`controller_encode` stale check, and `hop_present_in_draw`, which also re-checks permission);
a late feed is consumed as a cancellation and never moves the selection.

Pending Char state is shown in the window title: `compose_title` puts the Hop prompt segment
first ("Hop · type a character" or "... on this row") and truncates the file name first, so
the prompt is never cut. Labels are drawn by the overlay in the same frame.

## Frames

`token_complete` is the only completion path (4 call sites in `frames.odin`): every encoded
token is completed exactly once, successfully or not. A deferred draw (pending frames at
capacity) creates no token. An overlay error cancels the session, counts an error, fails the
host and returns false; a base-frame error defers or fails as before. On a GPU drain timeout
the host memory is pinned and nothing the outstanding work references is released
(`hop_destroy`).

## CLI

`--smoke-hop` is standalone (rejected when combined with any other mode, which also clears
it), Vim off, uses a distinct 60-line fixture and never reads or writes a file or the
clipboard. `--smoke` and `--smoke-vim` are unchanged.

## Round 2 changes (review.md findings)

All edits are under `odin/mac`; the coordinator's caret-exclusion correction and its permanent
negative replay test are untouched.

| Finding | Change |
| --- | --- |
| 1 Publication before block creation | `frames.odin`: the slot publication moved into `register_frame`. The completion block is created first (through the injectable `block_factory`, default `real_block`). On failure the token is completed once as failed and `fail` is reported; `frames_encoded`, `pending_frames`, `last_seq`, slot metadata, block and state stay untouched. |
| 2 Unbounded retirement under churn | `hop_route.retirement_blocked` (used by `hop_retirement_blocked`): when frames are outstanding, the session is Choosing, sprites are cached and either the raster key (scale, font generation, font size) differs from the cache's or the cache is full, `host_draw` defers with retained damage before `controller_encode`. The in-flight frames drain to zero, the controller frees retired sprites, then the rebuild runs: at most one generation is retired. `Hop_Stats.retire_defers` counts deferrals. |
| 3 Destruction after a drain timeout | `host_close` calls the new `release_render`, which destroys controller, view and scene once, and none of them when `h.leaked` (the outstanding work still references all three). The timer is still released. |
| 4 Ownership guard mutated before availability | `own_begin` is gone. `owned_repeat_of` is a read-only query used for the facts; `available(f)` is the shared gate of `decide`; `own_end(o, f, d, ev)` mutates nothing for an unavailable delivery nor for a passing non-Command equivalent probe (its `keyDown:` follows), otherwise releases on a fresh press and records an owned or consumed fresh key. Model, replay and proof follow (`inv_unavailable` has `st.own == pre.own`, run `unavailableOwnTest`, `own_*` theorems). |
| 5 Conversion failure fell through | `hop_read_event` reports `chars_err`. A Command event whose `charactersIgnoringModifiers` cannot be converted becomes `.Cancel` when the delivery is available (consumed, never interpreted, an active session cancelled, `conv_failures` counted). `shortcut_request` uses checked `ime.ns_to_utf8` instead of `odinString()`. |
| 6 Test gaps | See [tests.md](tests.md). |
| Low 1 | Documented in `hop_route.qnt`: Command keys are modeled as the `performKeyEquivalent:` delivery (unknown combination stays with the superclass); a direct `keyDown:` of the same combination is swallowed by the host, covered natively. |
| Low 2 | `h.hop_in` now also covers `.Cancel_Command` while `hop_cancel` runs (cleared before `run_command`). |
| Low 3 | `eerr == .Suspended` returns `window.defer_frame` without starting the service timer. |
| Low 4 | Detach clears `h.hop_own`. |
| Low 5 | `hop_read_event` converts with `h.allocator` and frees with it. |
| Low 6 | `smoke_key_event` sends the synthetic key without counting; `vim_smoke_key` and `hop_smoke_key` count their own. |
| Low 7 | Banners refreshed; `never_row_empty` and `never_stale_feed` need `--max-samples=2000 --max-steps=60`. |

## Known deviations and assumptions

- The host and replay checks are described in [tests.md](tests.md).
- The draw-time geometry prepare is not part of the shared route: the host prepares in
  `host_draw` / `ensure_ready`; the replay performs the equivalent (`ensure_geometry`) and the
  Quint model carries it as `geo`/`prp`.
- The model's consumed-key identity is the key token; the host's is the physical key code.
  The replay gives every token its own fake key code so the two coincide. Chord families
  share a physical `J` in the real host (Command-J then Command-Shift-J repeat is one held
  key): this is intentional and is covered by `native` tests, not by the model.
- Scanner behaviour assumed by the model (head target counted, ranking order, Line targets at
  row starts, labels `a s d g`, `h` has no label) is checked only by the replay.
- Equivalent probes (`performKeyEquivalent:`) are covered by the routing tests, not modeled.
- Event conversion failures, allocation failures, GPU timeouts and block-creation failures are
  executable-test evidence only (not in Lean or Quint).
- Selection after history restore: the replay preserves the live selection after `undo`.
