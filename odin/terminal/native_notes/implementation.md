# Native terminal implementation

Status: complete scoped source, **not compiled, not run**. The implementing
session had no permission to run `odin`, `mise`, `python3` or compound shell
commands, so every claim below is about what was written, not what was
observed. The exact checks and commands are in `tests.md`
("Coordinator checklist"). Parent contract: `../design.md` (core) and
`design.md` (this directory).

Nothing outside `odin/terminal/{process,view,app,native_notes}` was edited. No
core file, `mise.toml`, vendor file, dependency or git state was touched. No
process, window or shell was started. One probe file exists under
`.raven/native-probe/` (a generated artifact).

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
* Nothing was compiled; expect first-compile fixes (see `review.md` risks).
