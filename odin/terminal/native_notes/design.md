# Native terminal design

Odin dev-2026-12 · Darwin · Gekko Metal

This stage delivers the design only. The reviewed [parent contract](../design.md)
governs behavior. The obligations below refine its five invariants against the
public [emaki_terminal implementation](../implementation.md). Native proofs,
model runs, builds and tests remain pending.

## Scope and source review

* Under `.raven/terminal-reference/crates`, `emaki-core/src/term.rs` defines
  the protected tail, history, directory prompt and ordered output.
  `emaki-gpui/src/term_view.rs` supplies the dark Menlo presentation, mode,
  hints, Hop button and cursor shapes. Use one measured visible range for
  both paint and Hop in place of the two fixed 36/40-row slices.
* Keep the existing banner, draft restoration, Vim semantics, command parsing,
  history, prompt construction, UTF-8 and SGR decoding in the core. Use
  `import term ".."` and public procedures only. No PTY, persistent shell,
  shell expansion for cd, alternate screen or execution of control sequences.
* Follow `vendor/gekko/window/demo/main.odin` for blocking run, timer and
  settled frames, `odin/mac/{host,native}.odin` for the text client and
  guarded key delivery, and `vendor/gekko/text/composite_test.odin` for
  offscreen readback. These are examples, with no dependency on the mac host.
* Future production changes are confined to the three sibling directories
  below. Keep all native reports, Lean sources, Quint models and replay
  harnesses in `native_notes`. Generated evidence goes under `.raven`.
  Leave core, vendor, dependencies, task registration and full-suite execution
  to their existing owners.

## Ownership and imports

| Directory | Owns | Borrows and restrictions |
| --- | --- | --- |
| `app` | Stable main-thread host, core session, runner and clipboard procedure tables with contexts, timer/block, callback guards and pending delivery | Imports process, view, terminal and Gekko window/ime. Keep storage alive through return from `window.run`. Window owns native objects, renderer and submission. |
| `process` | One joinable worker per active runner, lock, wakeup, mailbox, child group, pipe ends, capture and result allocations | Imports terminal and system APIs only. No UI, document pointers, clipboard or callback into the host. Keep spawn and native handles private. |
| `view` | Row maps, scroll offsets, capture, Hop session, IME projection, painter, caches and frame leases | Imports terminal, document, vim, hop and Gekko window/ime/text/metal. Borrows session on UI thread and renderer during its native lifetime. Returns input intents and damage to app. No process import. |

Keep the headless dependency graph unchanged. Darwin Hop pulls editor and
metalview transitively. Use its session API with a synchronous read-only
`session_document` scan, never a second editor. Initialize owners in place.
Use explicit persistent allocators, acquisition flags and reverse rollback.
Session queries expire on mutation or destruction. Copy retained bytes first.
Use fixed-width Darwin ABI values and checked lengths, endpoint sums, casts,
pixel products and nonwrapping identities. Fail closed on exhaustion.

## Reviewed invariants and native transitions

### 1. One user delivery can authorize at most one dispatch

Only normal interactive startup wires the real runner. Accept no arguments
or exactly `--smoke`. Reject everything else before native initialization.
Never source startup commands. Smoke and callback tests construct a fake
runner and memory clipboard with no fallback to live capabilities.

In `.Text_Client` mode install `ime.install` on the fresh class and wrap
its saved `keyDown:` as in `odin/mac/native.odin`. Attach the session and
make the view first responder. The IME command selector alone lacks repeat
and modifier provenance. Only the outer interactive native key delivery
may recognize physical Return. Require a live focused first responder,
fresh non-repeat unmodified down, synchronized projection, Ready, Ordinary,
Insert, no Vim prompt and no mark at entry. Bind the delivery to the native
event before any forwarding, reject repeated or older event identities and
recursive delivery, and consume it before effects. Use a strictly increasing
host serial once per eligible delivery. Never mint another for a selector,
key equivalent, forwarded event or retry. A composition-ending Return
stays with the IME through the whole delivery.

Call `session_submit` once and dispatch only on `.Dispatched`. The core
consumes a fresh serial even on rejection or failure. Blank, clear and
local errors need no runner. Text, paste, history, Vim Ex, Hop, IME commits,
output, redraw, timers and replay cannot submit. Synthetic tests may drive
the same decision against the fake runner only. No real shell in development.

### 2. One owner per job and one terminal delivery

Track K = (generation, serial, kind). Use a fresh generation on replacement.
At most one K is outstanding across queued, working, published and UI-held
states. Runner operations are start, nonblocking poll, cancel, release and
shutdown. Clipboard operations are synchronous write and owned read with
release. Contexts outlive all calls.

1. App owns the returned Request. Start copies immutable fields into
   thread-safe storage before publishing under the lock. App always calls
   `request_destroy` once on the original. Rejection leaves no worker claim.
   Convert it to a matching diagnostic completion using reserved host storage.
2. The worker takes the slot once. Reserve a result envelope before accepting
   work so even allocation failure can terminate it. Under the same lock
   publish exactly one envelope after job resources are retired. Transfer it
   to the UI on poll. Never block on a full queue or hold the lock across
   native work, callbacks or join. A main-loop timer services pending work
   independently of drawing or focus.
3. A Completion borrows its envelope for `session_complete`. Only Running
   with exact K applies. Release once on application, stale identity, wrong
   kind, duplicate or close. On allocation failure keep the envelope and
   retry application only. On permanent failure report and close safely.
4. Ctrl-C via `session_key` already returns a Stop after revocation. Forward
   active Stop once. While Cancelling, reject submissions and discard result
   content. A matching terminal envelope also certifies retirement, even
   if queued or held for retry before cancellation. Check full K before
   `session_retire(generation, serial)`. Keep the acknowledgment on retry.
   Never wait for a second publication. Completion applied first leaves
   cancel idle. Cancellation first yields exactly one cancellation prompt.

### 3. Child and descriptor lifetime

Resolve Change_Dir literally against the snapshot cwd off-thread. Canonicalize,
check directory type and search access, and return a valid absolute UTF-8
cwd only on success. Failure returns empty cwd and a bounded diagnostic.
Never change the parent cwd. Only the matching core transition publishes it.

For interactive Run use Darwin posix_spawn with separate /bin/sh, -c and
command arguments, child-local cwd file action, stdin at EOF, dedicated
process group and distinct stdout/stderr pipes. Restrict descriptor inheritance,
close unused ends immediately and roll back partial setup. The worker alone
signals and reaps. Record stop under lock and wake the worker. Check before
spawn, immediately after acquiring child identity and throughout polling.
Stop during spawn must reach the new group before normal publication.

Poll nonblocking read ends fairly with bounded work per turn and a wake
descriptor. Retry interrupted calls, distinguish would-block from EOF and
service exit even when pipes are quiet. Keep at most `MAX_STREAM_BYTES`
(512 KiB) per stream before allocation, flag excess independently and keep
draining. Bound diagnostics to `MAX_DIAGNOSTIC_BYTES`. Pass raw prefixes to
core for stdout then red stderr, one truncation marker and clean spans.
These limits do not bound lifetime scrollback.

Observe exit without surrendering identity while group signals are possible.
Use monotonic deadlines, for example 250 ms TERM grace before KILL and
250 ms post-exit drain for inherited writers. Flag cut streams. Close all
ends and reap the direct child once. Never signal after reap or by a stale PID.
A failed poll after spawn still enters cleanup. Directory calls and kernel
reaping require OS progress. No detached fallback or guarantee about children
that deliberately leave the group.

### 4. Protected input and consistent geometry

* Route close and focus first. Blur cancels capture, prefixes, Hop and marks,
  hides the caret and leaves running work alone. Honor owner cancellation
  from core transitions. Refocus rebuilds projection before accepting input.
  Route Hop, composition, shortcuts and ordinary keys exclusively. Delegate
  Vim, history, arrows, Backspace and cancellation to `session_key`. Forward
  printable Insert input to the saved text client once.
* Click focuses, drag and Shift extend directed selection. Use core select-all,
  exact plain copy, cut only after validating the editable selection and
  successful write, and one guarded paste. Recheck selection and revision
  after clipboard callbacks. Reject entire CR/LF/NUL or invalid UTF-8 input.
  No direct document writes.
* Normal f/s requests Word/Line. The button focuses and enters Normal for
  Word. Acquire `.Hop` via `session_begin_owner`, filter prepared visible
  targets, show remaining suffixes and count, and feed one scalar at a time.
  Consume Return, cancel on miss or Escape, end ownership on empty/error.
  Keep ownership through singleton or narrowed `session_jump(byte, revision)`.
  Invalidate before using a changed selection, viewport, focus or revision.
* Project only [P,N) into `ime.Session`, where P is `session_prompt_start`.
  Track the original replacement and a provisional mark separately. Prefer
  explicit replacement, then mark, then projected selection. Map exact UTF-16
  endpoints through the projection index back to original scalar boundaries
  before adding P. Reject surrogate interiors, stale revisions and overflow.
  During `.Composing` paint preedit without touching core. Commit once via
  `session_replace`, end ownership and resync. Cancellation discards preedit.
  Block nested input and defer rejected projection rebuild until callbacks
  unwind. Restore Odin context at native entries.
* Use logical points and positive row pitch h. After header and padding,
  clamp y to [0,max(0,rows·h−height)]. Intersect [floor(y/h),
  ceil((y+height)/h)) with rows. Clip horizontally with independent x scroll.
  Convert precise and line wheel deltas once. Suspend empty targets, reject
  nonfinite geometry, reclamp on resize, follow append only from bottom,
  preserve other anchors, reveal explicit edits/jumps and reset on clear epoch.
* Shape visible unwrapped rows with `text.Line`, Menlo and Japanese fallback.
  Share scalar/display stops for tabs, combining text, preedit, hit tests,
  IME bounds, LF selection, caret and labels. Binary-search absolute spans,
  clip to each row and translate to sorted display-byte Color_Run ranges.
  Paint dark background, prompt/current row, ANSI backgrounds, selection,
  ink, decorations, focused block/bar/underline caret and opaque Hop labels
  in order. Apply inverse, dim, conceal, blink, bold, italic, underline and
  strike, including indexed and RGB pens. Use `text.encode_composite`.
  Bound caches by visible demand and invalidate on generation, revision,
  metrics/scale, scroll, selection, owner, preedit, mode, focus and blink.

### 5. No release beneath a callback or frame

Window owns the pass and command buffer. Encode only. Each frame is abandoned
before submission or retired once after GPU completion, including errors.
Pin referenced images and painter storage until retirement. A draw return
alone does not certify submission. Reconcile with window submission accounting,
using a fully settled batch before reuse when individual completion order
is unknown. Coalesce damage under backpressure and retry from the timer.

On close gate new events immediately, call `session_close`, honor Stop,
invalidate the timer, detach IME after active callbacks unwind, wake and
join the worker, then release mailbox and held payloads. Never append or
redraw after close. Use the window close hook while native objects remain
valid. Confirm GPU drain before destroying sprites and painter, then destroy
projection, view, session and callback storage in lifetime order. Repeated
close and partial initialization follow the same acquisition flags. Timeout
is failure and leaves reachable resources pinned until safe. Never infer
successful drain from elapsed time.

## Verification obligations

Future `Lifetime.lean` must induct over native transitions from empty ownership.
Prove dispatch implies unique eligible delivery, ownership conservation
(acquired = released + live for each resource), stop excludes application,
retirement consumes K at most once, signals require unreaped ownership,
and release implies zero callback and GPU references. Prove bounded prefix
capture and checked projection endpoint containment. Include refusal, failed
handoff, retry and close cases. No sorry, admits or new axioms. State OS,
allocator, event provenance and GPU assumptions separately.

Future `native.qnt` must independently model those transitions with two
generations, reused serial across generations, both kinds, two deliveries,
small stream caps and frame counters, composition/Hop, callbacks, failure
and close. Record op and all inputs from init onward. Check safe on named
interleavings and seeded runs. Replay through production decisions with
injected devices, comparing actual state, effects, ownership counts and
identities at init and every step. Never derive actual outputs from expected
rows. Reject empty or malformed traces and demonstrate a mutated expected
field fails. Keep seed and minimized divergence under `.raven`. Bounded
exploration and abstract proofs cannot establish AppKit behavior or pixels.

## Acceptance matrix

| Gate | Required observations |
| --- | --- |
| Imports and executable | External consumers compile against public APIs. Source dependency check keeps Gekko and native adapters out of core, Gekko out of process and process out of view. Invalid arguments fail before window or runner setup. |
| Authority and callbacks | Drive actual handlers with fake backend, runner and clipboard. Check one dispatch for fresh eligible Return and zero for repeat, modifiers, duplicate, reentry, blur, busy, mark confirmation, selector, paste, recall, Vim prompt, Ex, Hop, replay and redraw. Verify failed cut preserves bytes. |
| Editing and navigation | Japanese conversion, emoji surrogate cuts, combining marks, cancel, stale replacement, protected reversed drag, gg/i/A, f/s, button, empty/singleton/multi-label, narrowing and scroll invalidation. Check exact bytes, owner, revision, selection and caret bounds. |
| Process fixtures | Separate opt-in direct fixed printf and pwd executables with literal argv, sanitized environment and private directories. No shell or interpolated data. Verify two independent cwd values, failed cd, unchanged parent cwd, EOF, status and release. Inject spawn failures, both pipes over cap, split UTF-8/SGR, inherited writer, wake, escalation and reap races. |
| Lifetime and replay | Named runs for duplicate Return, stop before/during spawn, publish first, cancel first, apply first, retry then cancel, stale K, close during callback, encode rejection and late GPU completion. Exercise allocation failure at each acquisition and repeated shutdown in both build modes. Require zero outstanding owners, descriptors, workers and frames after drain. |
| Offscreen Metal | At 1× and 2× require successful BGRA readback, clip sentinels and ink masks for Japanese, preedit, header, prompt, ANSI styles, selection, all carets, blur and Hop. Exercise partial rows, horizontal overflow, long scrollback, zero-size recovery and scale change. Count shaped rows. Missing device/readback cannot pass. |
| Coordinator smoke | Finite window run with fixed in-memory data, fake responses and clipboard only. Observe focus, edit, navigation, Hop, resize, wheel, settled frames and clean close. Request close by 20 s and use a joined watchdog with 35 s hard failure as in the demo. Missing callbacks, timeout or GPU errors fail. |

## Pending coordinator checks

From the checkout root after implementation, use the pinned tools and the
existing Raven binary. Resolve ODIN_BUILD_ROOT before any HOME change, use
a private absolute run directory under its tmp subtree for TMPDIR, TMP and
TEMP, and remove only that run. Keep generated artifacts under the work
directory below. Run each check in the foreground and record its actual
exit status and complete log path in the future tests report. Missing or
incomplete logs are unverified.

```sh
t=odin/terminal
n="$t/native_notes"
work=.raven/terminal-native
mkdir -p "$work"
mise exec -- .raven/raven lean prove "$n/Lifetime.lean"
mise exec -- .raven/raven quint check "$n/native.qnt"
mise exec -- quint test "$n/native.qnt" --match 'Test$' --backend typescript --seed=12345 --out-itf "$work/{test}.itf.json"
mise exec -- quint run "$n/native.qnt" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
RAVEN_RUNNER="$n/replay" mise exec -- .raven/raven quint test "$n/native.qnt" safe 100 60 12345
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" "$t" --forbid vendor/gekko --forbid "$t/process" --forbid "$t/view"
mise exec -- python "$deps" "$t/process" --forbid vendor/gekko
mise exec -- python "$deps" "$t/view" --forbid "$t/process"
mise exec -- python "$deps" "$t/app" --require "$t/view" --require "$t/process"
for mode in none speed; do
  for pkg in process view app; do
    MTL_DEBUG_LAYER=1 mise exec -- odin test "$t/$pkg" -vet -o:"$mode" -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/$pkg-$mode" || exit $?
  done
done
mise exec -- odin test "$t/process" -vet -define:TERMINAL_FIXTURES=true -out:"$work/process-fixtures"
mise exec -- odin build "$t/app" -out:"$work/terminal"
```

The fixture define and native verification paths are proposed interfaces.
Only the coordinator runs `"$work/terminal" --smoke` in an authorized GUI
session and `mise run test`. No verification result is claimed here.
