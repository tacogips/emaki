# Native terminal implementation

The coordinator verified the implementation in both build modes and ran the
native smoke. See tests.md and review-r3.md for coverage and remaining gaps.

## Layout

| Package | Files | Role |
| --- | --- | --- |
| `process` (`terminal_process`) | `ledger`, `runner`, `exec` (portable); `darwin`, `adapter` (darwin); `fake`; tests | One-slot job ledger and mailbox, `Runner` interface, injectable `Ops`, bounded exec loop, Darwin `posix_spawn` adapter with per-session cwd, one worker, wake pipe, cancellation, release |
| `view` (`terminal_view`) | `geometry`, `rows`, `style` (portable); `view`, `rowcache`, `ime_view`, `hop_view`, `paint` (darwin) | Gekko Metal painter: shaped rows, ANSI styles, selection, carets, Hop labels, IME projection, scroll |
| `app` (`package main`) | `main`, `smoke`, `host`, `hooks`, `native`, `clipboard` | Executable, finite `--smoke`, host decisions, window hooks, Objective-C class swizzles, clipboard |
| `native_notes` | `Lifetime.lean`, `native.qnt`, `replay/`, reports | Verification artifacts and reports |

Import direction: `app` -> `view`, `process`, core; `view` -> core, Gekko,
`hop`; `process` -> core only (no Gekko). The core `emaki_terminal` imports
none of them.

## Authority (the central rule)

Nothing in this code decides to run a command. `host_return` is the only path
to `session_submit`. It requires: not closing, a plain Return (no repeat, no
modifiers other than caps/numpad/function), a fresh native delivery (timestamp
and event identity not older or equal to the last), Ready phase, focus,
ordinary owner and no composition, no Vim prompt, Insert mode, and a
synchronized IME projection. It mints one delivery serial and calls
`session_submit` once; only a `Dispatched` result with an owned `Request`
reaches `Runner.start`. Paste, history recall, Hop, IME commit, selectors,
`performKeyEquivalent:` and redraw never call it. Smoke and tests install
`Fake_Runner` and the memory clipboard; `host_use_real` is called only by the
interactive path. The default spec is `/bin/sh -c <command>` with the command
as a single argv element (no interpolation, no startup files); it is reachable
only via an interactive Return.

## Process adapter

* `ledger.odin`: stages Idle/Queued/Working/Published/Held, key
  `(generation, serial, kind)`, stop flag, absorbing shutdown, counters
  `started`/`released`. Law: `started = released + live`. Start is refused when
  busy, shut down, invalid or at counter overflow. Stop applies only to the exact
  `(generation, serial)` while Queued or Working; later stages report Late.
* `exec.odin`: `run_exec` over an injectable `Ops` table. Order: stop check,
  spawn, immediate stop re-check, TERM then KILL after a grace period, exit
  observed with `waitid(WNOWAIT)` so the process-group identity stays valid
  until the single final reap, fair 64 KiB-per-turn reads, 512 KiB capture cap
  that keeps draining, post-exit drain deadline with a group KILL for inherited
  writers, and a failed peek still reaching cleanup.
* `darwin.odin`: libc bindings declared locally with `link_name` (the Odin core
  posix package was not inspectable from the sandbox). Pipes get fds >= 3,
  cloexec and nonblock; environment is sanitized in `.Sanitized` mode;
  `resolve_dir` is literal (realpath, opendir, access X_OK; no `~`/`$`
  expansion; never `chdir` in the parent).
* `adapter.odin`: one worker thread, mutex+cond, wake pipe; `adapter_start`
  clones the request before the ledger accepts it; `adapter_cancel` records a
  stop and wakes the worker; `adapter_shutdown` joins; `adapter_destroy`
  reports whether `stats_outstanding == 0`. `Change_Dir` is resolved off the UI
  thread and reports the new cwd in the envelope; failure leaves the parent
  cwd unchanged.
* `fake.odin`: ledger-faithful runner with no thread or process, call
  recording, delayed publication, held jobs and start refusal injection.

## View

Geometry is logical points; content rect = window minus header and padding;
visible rows = `[floor(y/h), ceil((y+H)/h))` clamped; scroll clamps on resize;
follow-append only when already at the bottom; reveal on edit/jump; reset on
clear epoch. `Row_Layout` is the single table for tabs, U+FFFD substitution,
preedit insertion, pointer hits, IME bounds, selection and caret. Style
projection binary-searches spans and emits sorted display-byte `Color_Run`s
(inverse, dim, conceal, blink, bold overlay, underline, strike, indexed/RGB).
Ink is `rasterize_styled`; quads and draws go through `text.encode_composite`.
Hop labels bake an opaque badge under premultiplied ink so one composite pass
orders correctly. The row cache is signature-keyed, bounded by visible demand;
retired sprites are freed only after the GPU snapshot is settled.

IME: the editable tail `[P,N)` is projected into `ime.Session`; marked text is
preedit only (core untouched, owner `.Composing`); commit is exactly one
`session_replace`; cancel discards; a rejected replacement marks the
projection dirty and rebuilds after callbacks unwind. UTF-16 endpoints map
through the pair table with checked bounds.

## App

`parse_args` accepts nothing or exactly `--smoke`; anything else exits 2 before
any native initialization. Smoke uses a fixed cwd/home, fake runner, memory
clipboard, no activation, ignores real user input, drives every step through
Gekko synthetic events, requests close by 20 s, and has a joined watchdog that
exits 1 at 35 s. Window hooks gate events on `closing`; the close hook runs
`session_close`, stops the timer, detaches IME after callbacks unwind, shuts
the runner down and joins the worker before view and session are destroyed.
`native.odin` follows `odin/mac/native.odin` for the class swizzle; every
Objective-C entry restores `runtime.default_context()`.

## Known gaps (also in `review.md`)

* Italic is not slanted (no oblique transform); bold is an overlay offset.
* The Hop button hit area is a fixed rectangle.
* Tab stops for CJK are approximate (cell widths 1/2).
* The worker join has no timeout; the smoke watchdog is the backstop.

# Round 2 (review.md F1–F14)

The coordinator's earlier fixes (F1 IME diff base, host
setup, cancellation fixtures, smoke, initial Lean compilation) are untouched.

| Finding | Change |
| --- | --- |
| F2 sprite UAF | `retire_sprite` returns `bool`; a refusal (hard cap `2*MAX_RETIRED`, `View.retire_cap`, or allocation failure) leaves the sprite untouched. `entry_destroy`, `entry_ensure_sprites`, `view_row_entry`, `view_evict`, `view_release_rows` and `view_drop_labels` free nothing whose image could not be pinned; an entry or label that refuses stays cached and is retried. Labels remember their raster scale and are replaced only after their old image is pinned. Only `view_release_all` (GPU drained) destroys images directly. |
| F3 close in callback | `view_destroy` and `view_proj_destroy` return `bool` and never zero a bound projection. `host_close` releases the view only when `host_detach_text` completed; otherwise `.View` stays set and `host_unwind` (closing branch) or `host_teardown` finishes through `host_release_view`. |
| F7 Return | Plain Return submits only in Insert with no prompt; otherwise (prompt, Normal, Visual) a fresh, non-repeat Return is forwarded as `"enter"` to the core, which refuses it in Insert, so it cannot submit. |
| F8 cut | Cut validates Ready, non-empty and `selection_from >= prompt_start` before the clipboard write. |
| F9 stranded Cancelling | `host_service` retires a pending rejected start with `session_retire` when the session is `.Cancelling` (retained on `.Failed`). |
| F10 caret | While composing, the caret row is the prompt row and the caret width decodes `e.src`, never the core document. |
| F11 | `resolve_dir` uses `stat` (S_ISDIR via st_mode at byte 4) plus `access(X_OK)`; execute-only directories are valid. |
| F12 | `adapter_release` asks the ledger first and frees and counts the envelope only when the held key matched, so a stale or duplicate copy cannot double-free or skew `stats_outstanding`. |
| F13 | `host_fresh_event` rejects non-finite timestamps without recording them. |
| F14 | Header hint is clipped before the status badge. |

Formal artifacts (F4–F6), rewritten consistently:

* `Lifetime.lean` and `native.qnt` share one semantics: `cancel` (session
  `.Cancelling`) then `retire`, or a normal `apply`, mutually exclusive per key;
  `rejectStart` / `completeRej` / `retireRej`; `applyFail` (held retry); `release` needs
  resolution or close; `close` withdraws credit so
  `started + rejects + credit + withdrawn = minted`; `stop` needs `cancelling or closed`.
  `Inv` has 19 conjuncts (`a0..a18`), including `stopped → cancelling ∨ keyRetired ∨ closed`.
* `native.qnt` is rebuilt from pure `St => St` transitions committed to the same flat
  variables, so every action is one recorded row. Named tests use `.expect(...)` instead
  of the repeating `step_hold` (F5). `safe` includes `transition_safe` and a strengthened
  `signal_recorded` (`op == "signal" and ok → child == 1`).
* `replay/main.odin` drives the production `term.Session` (submit of a benign typed line,
  cancel, complete, retire, close; the Request is destroyed, never run) next to the
  production `Ledger`. Delivery credits, child, capture, callbacks, GPU frames, owner and
  the retry counter remain declared mirrors. `retire` no longer keys off a ledger key that
  `release` cleared.

Still open: italic slant, a worker-join timeout, the `start_dirs` exit-time leak (freeing
could hit the static `"/"` fallback), offscreen Metal 1×/2× tests, and live-session
View/IME/Hop tests beyond `retire_test.odin`.
