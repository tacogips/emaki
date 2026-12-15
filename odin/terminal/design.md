# Terminal shell editor for Odin

Design for review · Odin dev-2026-12 · macOS Metal

## Scope and source review

The behavioral baseline is `6937479572a8e8fa83aecd514469fa73a44d409d` under
`.raven/terminal-reference`. This stage delivers this document only. All proposed
packages, proofs and tests live under `odin/terminal`. The coordinator owns task
registration, full-suite verification and live smoke. Use existing dependencies only.

| Source reviewed | Contract and deliberate changes |
| --- | --- |
| `crates/emaki-core/src/term.rs` | Keep the two-line banner and tips, basename prompt `emaki:<dir>$ ` (root stays /), initial Insert at EOF, protected transcript, selection, history, builtins, stdout then red stderr, Vim and Hop. Restore the draft where Rust replaces it with empty text. Replace blocking execution and global directory changes with explicit asynchronous requests. |
| `crates/emaki-gpui/src/term_view.rs` | Keep focus on click, mode badge, hints, active target count, Hop Jump (f) button, dark Menlo rows, prompt and cursor highlights, labels and three caret shapes. Replace the differing last-40 and last-36 slices with one measured viewport. Paint actual styles and selection. |
| `proofs/Emaki/{Sgr,Term}.lean` | Use pen transitions, ordered chunk processing and ignored OSC as references. This is an append-only shell transcript with an editable tail. A PTY, persistent shell state beyond cwd, alternate screens, cursor-addressed rewrites and full VT emulation are outside the Rust editor contract. Historical screen proofs do not prove this editor. |

## Package boundaries and ownership

Paths below are relative to this directory. Arrows denote allowed project imports.
Keep implementation helpers private. Public operations return consumed, changed,
redraw, optional effect and error separately where applicable.

| Owner | Imports and responsibility |
| --- | --- |
| `.` package emaki_terminal | → document, vim and portable runtime utilities. Own one document, directed selection, Vim controller, spans, history, draft, cwd, focus, phase and request identity. Expose init/destroy, read-only queries, select, edit, key, jump, submit, complete, cancel and close. No process, filesystem, clipboard, worker, window, GPU or verification runtime. |
| `process` Darwin adapter | → terminal and system APIs. Own worker, synchronization, child and pipe handles, request and result storage. Implement start, poll, cancel and shutdown. Only interactive app wiring opts in. |
| `view` Darwin adapter | → terminal, document, vim, hop, Gekko metal/text/window/ime. Borrow the session and renderer. Own layout, scroll, Hop session, painter, input projection and frame resources. Emit effects to the host. No process import. |
| `app` executable | → terminal, view, process and Gekko window/ime. Own stable host storage through blocking window.run, runner selection, event delivery, clipboard, polling and shutdown. Accept normal launch or `--smoke` only. Never infer commands from startup arguments, files or environment. |
| `consumer` and `replay` separate executables | Import terminal externally. Consumer exercises the public API with a scripted runner and no GUI. Replay additionally imports the existing Raven Quint Odin driver. Neither may import app, process or view. |

On Darwin `../hop/controller.odin` imports editor and metalview even if only
session functions are called. Keep that transitive dependency in view. Use
`hop.session_start`, `session_feed`, `session_target` and `session_suffix` with a
synchronous hop.Filter on prepared rows. The editor-bound controller used in
`../mac/hop_host.odin` would require a second mutable document. Give the scanner
a synchronous read-only document borrow and send the chosen byte and revision
through terminal.jump. Exercise Hop separately from the core dependency check.

Initialize each owner in place with an explicit persistent allocator. Never copy a
live owner. Destroy in reverse acquisition order, including partial init. Document
text, line slices, snapshots, labels and effect views expire on mutation or
destruction of their owner. Copy before retention or thread transfer. Stage all
fallible state, including aliased insertions and Vim register changes, before
publishing. Distinguish invalid input from resource failure. On failure discard
staging without changing live state or issuing effects. Use checked uint byte
arithmetic, checked int slice conversions, nonwrapping u64 revisions and IDs,
fixed-width Darwin ABI fields and checked native range and pixel conversions.

## Reviewed invariants

These are acceptance obligations derived from the sources and the session safety
requirements. They remain to be proved and tested.

1. **Containment.** Let D be valid UTF-8, N its byte length and P the first byte
   after the protected prompt. P, anchor and head are scalar boundaries in [0,N].
   A raw replacement [f,t) requires Ready, focus, P ≤ f ≤ t ≤ N, exact boundaries,
   valid insertion I and representable size. Reject CR, LF and NUL in shell input,
   including whole multiline pastes. Successful replacement yields
   D[0:f] ++ I ++ D[t:N], N′ = N − (t − f) + |I|, selection collapsed at f + |I|.
   D[0:P], P and spans are unchanged. Use document_apply_edit for final validation.
   Only explicit clear can remove prior transcript. Submission and completion only
   extend it. While busy set P to EOF and disable editing independently of P.
2. **History.** H contains owned trimmed nonempty accepted commands in order,
   including duplicates, builtins and failed executions. Browsing implies
   0 ≤ i < |H| and an owned draft. First Up saves the exact tail including spaces
   and recalls newest. Further Up saturates at zero. Down advances or restores
   the draft and exits browsing. Idle Down and empty history are identities.
   Recall replaces exactly [P,N) and places the caret at EOF. Editing a recalled
   line detaches it as the new working input without mutating H. Submission
   resets browsing once. Neither cancellation nor completion pushes history.
3. **Authority.** Only a fresh explicit Submit from focused Ready Insert with
   no Hop or marked text can accept the current tail. Return must be an unmodified
   non-repeat command event. Consume its delivery once. No typing, paste, mark,
   recall, Vim Ex, callback replay, focus, redraw, output or initialization can
   submit. One accepted action produces at most one owned request. The worker
   has no reference to live session state.
4. **Identity.** At most one request is live. Accept a result only in Running
   with the exact session generation, serial and request kind. Closing is
   absorbing. Cancellation revokes authority before signaling the worker.
   A stale, duplicate, wrong-kind or post-close result is released without
   changing document, selection, cwd, history, focus, mode or pending request.
   Never reuse a token, including after clear or session replacement.
5. **Presentation.** Every span is nonempty, ordered, disjoint, boundary-aligned
   and inside committed output. Selection can traverse the entire document.
   Neither navigation nor painting grants edit authority. Geometry, labels and
   IME queries must describe the current revision, selection and viewport.

### Input transactions

Keep the input owner (ordinary, Hop or composing) in core as a small tag.
The view reports begin/end through public transitions, including immediate
jump, failed start and cancellation. A pending Vim prompt owns Return too.
Submit checks the tag, mode, focus, phase and a fresh delivery serial itself.
Replay supplies the same public events without constructing native sessions.

Route close and focus first. Blur cancels capture, Hop, pending Vim prefixes
and composition, hides the caret and blocks input. It leaves a running job
alone. Refocus resynchronizes before accepting events. Click to focus and hit
test, drag or Shift to extend a directed selection. Cmd+A selects the input
in Insert and the transcript plus tail in Normal. Cmd+C copies exact selected
plain bytes anywhere. Cmd+X requires a wholly editable selection and successful
clipboard write before deletion. Cmd+V uses one validated replacement. Refuse
crossing destructive ranges. For ordinary typing and Backspace follow Rust by
intersecting selection with the tail first, snapping typing before P to P.
Backspace at P or over only protected text does nothing. Use document previous
and next scalar boundaries for deletion and arrows. Never split emoji.

Active Hop owns every key, including Return. Escape cancels, a scalar narrows
or jumps, a miss cancels. Normal unmodified f/s start Word/Line, and the button
focuses and starts Word. Handle empty and immediate singleton results too.
Enter Normal for button navigation. Collapse at a fresh jump and reveal it.
Cancel on document, selection, focus or placement changes before using labels.
Normal i/a clamp head into [P,N], A chooses EOF. Escape leaves Insert.
Route Insert Up/Down, Backspace and Return as above. Delegate remaining Vim
keys including counts, Ctrl, hjkl, w/b, gg/G, searches and operators to
vim.handle_key. Apply Move over all rows and Replace only through the guard.
Stage with controller_clone so rejected edits cannot publish register changes.
Ignore Undo, Redo and Ex effects as in Rust. Never dispatch them to a shell.

Use window.Key_Mode.Text_Client and ime.install/attach as in `../mac/host.odin`.
One owner per key. Let the text client interpret printable Insert input once.
Consume shortcuts and Hop before interpretation. During composition Return
belongs to the IME. Project just the editable tail into ime.Session. Convert
exact UTF-16 endpoints through its index table then add P, rejecting surrogate
interiors, overflow and stale generations. Explicit replacement precedes mark
then selection. Keep provisional marks in the projection, paint preedit and
commit once through the guard. Cancel restores the pre-mark state. On rejected
notification rebuild from core after the callback unwinds, blocking reentry
and further input until synchronized. Restore Odin context in native callbacks.

## Submission and process lifetime

| Event | Atomic outcome |
| --- | --- |
| Ready Submit | Snapshot trimmed tail and absolute session cwd. Keep raw echo. Empty adds LF and a fresh prompt without history or request. Exact clear resets document to prompt only and drops spans, labels and scroll while retaining history and cwd. |
| Directory request | Treat `cd ` plus trimmed literal path as a distinct request, with bare cd using the host-supplied home or a diagnostic. Resolve relative to session cwd and validate directory access off-thread. No shell expansion or process-wide chdir. Publish canonical cwd only on matching success. |
| Other nonempty command | Append LF, seal echo, enter Running and transfer an owned Run request. A failed handoff becomes a matching error result. Continue servicing navigation, copy, repaint and cancel. |
| Matching completion | Append cleaned output, LF if nonempty and missing, then a fresh prompt. Set P and caret to EOF, return Ready Insert, preserve focus and reset transient input. On allocation failure retain the result for retry without redispatch. |
| Ctrl-C while running | Revoke token, enter Cancelling and request stop. Discard racing results. After matching worker retirement acknowledgment append a cancellation diagnostic and exactly one prompt. Refuse submit until retirement. |
| Close from any phase | Disable callbacks and polling, invalidate identity, signal stop, drain and join, then dispose queued payloads. No prompt or redraw after close. Repeated close is harmless. |

Only the interactive adapter may launch /bin/sh with separate -c and command
arguments, explicit child-local cwd, closed stdin and captured stdout/stderr.
Use Darwin spawn file actions for cwd and descriptor setup, a dedicated child
process group and close-on-exec descriptors. Never change parent cwd even
temporarily. A joinable worker drains both pipes concurrently using nonblocking
reads and a cancellation wakeup, checks exit and reaps the child exactly once.
Bound capture before allocation, for example 512 KiB per stream, with one
visible truncation marker. Continue draining excess without retaining it.
Bound parser carry, span count and decoded expansion as well. Apply the same
limits at core ingress to injected results. At a span limit keep plain text
and report truncation. These bounds are per submission. Total retained history
and transcript grow until session destruction, with clear resetting transcript. Cap queued work
at one request and one result. Use bounded post-exit pipe drain for inherited
writers. On cancellation signal the owned group, escalate after a finite grace
period, close descriptors and reap. Never signal a recycled identity. Handle
cancel before spawn and between spawn and publication. No detached work.

Transfer immutable copies with a thread-safe allocator and explicit release
on rejection, error, cancellation and shutdown. Worker publishes through a
synchronized mailbox. The UI polls while work is pending. No worker callback
touches a view. Stop timers and detach IME before freeing callback storage.
Drain GPU completions before releasing referenced sprites, painter or renderer.
Each encoded frame has one terminal outcome. Pin live resources and report
failure on a drain timeout. Never free storage beneath a callback.

### Output decoding

Decode each bounded stream lossily at scalar boundaries, preserving incomplete
UTF-8 and escape state across reads. Finish stdout before stderr with a fresh
red pen for stderr and diagnostics. Normalize CRLF, retain LF and tabs, ignore
unsupported control events including OSC and non-SGR CSI without acting on
their contents. Drop unfinished escapes at EOF. Limit parameter count and
numeric accumulation, consuming malformed sequences through their terminator.
Flush runs at pen changes and EOF using absolute **clean byte** offsets from
the sealed echo end. Reset before the next prompt. Chunk splits must produce
the same text and coalesced runs as a single feed within the same budgets.

Preserve Rust 31–36 colors (#bf616a, #a3be8c, #ebcb8b, #81a1c1, #b48ead,
#88c0d0) and bold. Follow Sgr.lean for empty/0 reset, 1–9, 21–25, 27–29,
4:0, default 39/49, basic and bright foreground/background, 38/48 indexed
and RGB with colon or semicolon parameters and byte reduction. Unknown codes
leave the pen unchanged. Track bold, dim, italic, underline, blink, inverse,
conceal and strike separately. Keep output inert even if it resembles a prompt.

## Visible Metal frame

Reserve the header, padding and content clip in logical points. Use fixed
unwrapped row pitch h and clamp vertical offset y to [0,max(0,rows*h−height)].
For positive area intersect [floor(y/h),ceil((y+height)/h)) with document rows.
Suspend zero-sized targets and reject nonfinite geometry. Clamp on resize,
support horizontal overflow, and convert wheel deltas once. Follow appended
output only at the bottom, preserve a scrolled reader's anchor otherwise.
Explicit movement and typing reveal the head. Invalidate on scroll, scale,
resize, revision, preedit, mode, selection, focus or Hop changes.

Shape only visible rows via Gekko text.Line. Keep a source-byte to display-stop
map for tabs and preedit. Share it across pointer hits, IME bounds, caret,
selection including LF, Hop clipping and style projection. Binary-search the
first intersecting span, clip and translate to local display bytes. Use sorted
text.Color_Run ranges for ink. Draw style backgrounds, selection, current row,
prompt, block/bar/underline caret and decorations with ordered quads and
styled sprites via text.encode_composite. Apply weight and slant to glyph ink
separately from color, honor inverse, dim, blink phase and conceal. Draw opaque
Hop badges above ink. Never insert cursor glyphs into text. Cache by generation
and scale, bound resident rows and retire images only after completion.

## Verification and acceptance matrix

Lean in `proofs/Verified.lean` should quantify over byte lists split at valid
scalar boundaries. Prove prefix equality, resulting length and caret bounds
by splice decomposition, rejection identity and preservation under sequences
of edits. Prove history index bounds by cases, saturation, draft round-trip
without intervening edit and append iff accepted nonempty submit. Induct over
events to show only eligible submit emits work, at most one live identity,
matching completion consumes it once, cancellation revokes it and stale results
preserve state. State explicitly the valid-encoding and checked-arithmetic
premises. No sorry, admits or added axioms. These theorems do not establish
native decoding, scheduling, process teardown or pixels.

In `terminal.qnt` define init (op = "init"), step and safe independently.
Use bounded command and output fixtures including multibyte text, byte cuts,
directed selections, focus, mode, mark/Hop gating, history, draft, cwd, phase,
serial, pending kind, cancellation acknowledgment and issued/accepted counts.
Record operation and all inputs in each post-state. Compare pre/post protected
bytes for edits, check boundaries, history and authority, and assert identity
on stale completion. Include both orders of cancel and completion, blur while
busy and old-token delivery during a newer job. Model bounds limit exploration.

| Gate | Required witnesses and pass criteria |
| --- | --- |
| Core and external consumer | Reproduce Rust guard test, banner, root prompt, gg and snap. Test reversed, crossing, empty, EOF, continuation, combining, emoji, invalid bytes, huge offsets, aliasing and allocation failure. Compare full bytes, P, directed selection, spans and effects. |
| History and commands | Empty, duplicates, oldest saturation, draft restore, edit after recall, blank, clear, cd success/failure in two sessions and unchanged parent cwd. Fake runner records exact command, cwd and count. Zero requests for paste, repeat, mark, blur, redraw and Ex. |
| Named Quint runs | Require guardTest, draftTest, submitOnceTest, focusTest, cancelTest, staleTest, completeFirstTest and closeTest. Export each ITF and replay every row including init. Also run seeded randomized safe checks and Raven replay. |
| Replay integrity | Separate driver uses public transitions and deterministic runner only. Decode inputs alone, copy retained values, observe actual bytes, offsets, mode, focus, history, draft, cwd, phase, tokens, effects and counts after each action. Fail on missing/unknown inputs, empty traces or any mismatch. Alter one expected field and require nonzero exit with row and field. Preserve seed and minimize failing traces under .raven for later regression review. |
| SGR | Split at every byte, malformed and unfinished sequences, reset and adjacent spans, RGB/indexed, Unicode offsets, stderr, missing LF and capture limits. Verify no style leakage or control side effects. |
| Native callbacks | Inject fake window, runner and clipboard. Exercise actual handlers for focus, drag, copy/cut/paste, UTF-16 mark/commit/cancel, duplicate key delivery, button, narrowing, singleton, stale Hop, resize, scroll, callback reentry and teardown. No real user data or process capability. |
| Metal 1x and 2x | Offscreen BGRA readback after successful completion. Check interior background samples and bounded ink masks for header, prompt, red/bold, selection, each caret, blur and labels. Check clip sentinels, partial rows, scrolled targets, scale rebuild and zero-size recovery. Count shaped rows on long scrollback. Fail on GPU errors or skipped readback. |
| Lifetime | Tracking allocator in debug and speed, forced allocation failures, rejected init, queue rejection, close before/during/after completion, repeated cancel/close, failed encode and late callbacks. Zero leaks, invalid frees, outstanding frames, handles and workers. |
| Isolated process adapter | Separate opt-in fixture test only. Fixed literal printf and pwd in controlled directories with sanitized environment. Never pass user, clipboard, model or replay data. Use injected pipe/child doubles for pressure, escalation, spawn failure and races. |
| Coordinator smoke | Finite --smoke with in-memory fixture, fake runner and clipboard, no process creation. Require focus, edit, navigation, Hop, resize, scroll, completed frames and clean exit within a deadline. Timeout or missing callback fails. |

### Proposed commands after implementation

From the checkout root with the pinned toolchain and existing .raven/raven.
Run each gate in the foreground. Record the exact command, seed, final exit
status and absolute complete log path under .raven for each gate. A truncated
log, missing named trace or still-running session cannot pass. Keep generated
artifacts under .raven. For other scratch resolve $HOME/.builds/odin/emaki/tmp
before any HOME change, use an absolute mktemp template there, set TMPDIR,
TMP and TEMP to that private run and clean up only that run.

```sh
set -eu
work=$(mktemp -d "$PWD/.raven/terminal.XXXXXXXX")
t=odin/terminal
deps=.agents/skills/odin-package-design/scripts/deps.py
mise exec -- python "$deps" "$t/consumer" --require "$t" --forbid vendor/gekko --forbid "$t/process" --forbid "$t/view"
mise exec -- python "$deps" "$t/view" --require odin/hop --forbid "$t/process"
mise exec -- odin build "$t/consumer" -out:"$work/consumer"
otool -L "$work/consumer"
"$work/consumer"
mise exec -- .raven/raven lean prove "$t/proofs/Verified.lean"
mise exec -- .raven/raven quint check "$t/terminal.qnt"
mise exec -- odin build "$t/replay" -vet -vet-packages:main -out:"$work/replay"
mise exec -- quint test "$t/terminal.qnt" --match 'Test$' --backend typescript --seed=12345 --out-itf "$work/{test}.itf.json"
for name in guard draft submitOnce focus cancel stale completeFirst close; do
  test -s "$work/${name}Test.itf.json"
done
"$work/replay" "$work"/*Test.itf.json
mise exec -- quint run "$t/terminal.qnt" --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
RAVEN_RUNNER="$t/replay" mise exec -- .raven/raven quint test "$t/terminal.qnt" safe 100 60 12345
for mode in none speed; do
  for pkg in "$t" "$t/view" "$t/app" "$t/replay"; do
    MTL_DEBUG_LAYER=1 mise exec -- odin test "$pkg" -vet -o:"$mode" -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/${pkg##*/}-$mode"
  done
done
mise exec -- odin test "$t/process" -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-fixtures"
mise exec -- odin build "$t/app" -out:"$work/terminal"
```

Coordinator only, after the gates above, run `"$work/terminal" --smoke` and
`mise run test`. No implementation, proof, model, replay, native test, live
window or full-suite result is claimed by this design.
