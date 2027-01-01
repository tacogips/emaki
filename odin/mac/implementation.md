# Emaki native macOS host: implementation record

Source of truth: `design.md`. Everything lives under `odin/mac`. No other package, vendor
directory or git state was modified. Generated output belongs under `.raven`.

## Layout

| File | Role |
| --- | --- |
| `main.odin` | CLI (`parse_cli`), process lifecycle, `window.Config`/`Hooks` wiring, post-run verdict |
| `host.odin` | `Host` owner, window hooks, damage, title, service timer |
| `native.odin` | typed Objective-C wrappers installed by `install_class`, pasteboard |
| `commands.odin` | selector/shortcut mapping and the command dispatcher, copy, paste, save |
| `frames.odin`, `geometry.odin` | demand-driven drawing and completion slots, measured geometry |
| `file.odin`, `file_test.odin` | the editor's file rules over `odin/document_file` (guarded open and atomic save), isolated file tests |
| `smoke.odin` | `--smoke` phases |
| `sync/` | `offsets.odin`, `sync.odin`, `sync_test.odin`: UTF-16 to document-byte translation and input transactions |
| `proofs/Offsets.lean` | Lean theorem for line-local UTF-16 to document-byte translation (72 theorems, audited earlier) |
| `input.qnt` | bounded Quint model of input synchronization |
| `replay/main.odin`, `replay/replay_test.odin` | actual replay of `input.qnt` traces and adapter tests |
| `main_test.odin` | CLI validation and fixture shape tests |

## main.odin

* `emaki`, `emaki [--] PATH` and `emaki --smoke` are the only accepted forms. Unknown switches,
  an empty path, extra arguments and `--smoke` with anything else exit with status 2 before any
  IO. The `--smoke` flag requires `build:mac-check` (`EMAKI_SMOKE=true`).
* The `Host` is heap allocated once (`new`) and is never copied. For a path, `file_open`
  validates and reads the file through a retained directory descriptor, `engine_init` copies the
  bytes, and `host_load` frees the load buffer and the smoke fixture there, before the window
  loop. Scratch and smoke start from empty bytes and
  the in-memory fixture. Smoke never opens a file.
* `window.run` receives `Text_Client` key mode, `install_class` as the installer and the hooks
  `init, resize, pointer, scroll, focus, draw, close`. There is no key hook: Gekko's text-client
  mode never delivers key-down to it.
* After `run`: result failure, a failed host or a failed smoke verdict gives exit status 1.
  `smoke_verdict` requires phase `Done`, reason `Requested`, zero IO calls and complete frame
  accounting. If a GPU completion never arrived (`h.leaked`) the host memory is intentionally kept
  and the process exits with failure. Otherwise the engine, path, file state and smoke clone are
  released in `run_window`, then the host.
* The smoke watchdog is the 10 s monotonic deadline in `smoke_tick`, driven by the service timer
  that `host_init` starts before the first display, so a missing first frame also fails.

## Quint model: `input.qnt`

Scalars: `a` (UTF-8 1, UTF-16 1), LF (1, 1), `猫` (3, 1), `😀` (4, 2). All offsets are derived by
prefix sums over scalar lists. Stored document offsets are UTF-8 bytes; the session fields
`su_*` and `mu_*` are UTF-16 units of the projection.

Bounds: document ≤ 8 scalars, payloads ≤ 2, `done + undone ≤ 4`, native range arguments
0..17 plus a distinct `rm`/`sm` missing tag. Over-capacity transitions are disabled by a
`cap` guard before generation. Each step draws its choices with `nondet` scoped inside the
action body.

Actions: `select`, `move_left`, `move_right`, `mark`, `commit`, `unmark`, `cancel`, `return`,
`paste`, `delete_backward`, `delete_forward`, `select_all`, `undo`, `redo`, `blur`, `focus`.
Input actions other than `unmark`, `cancel`, `mark` and `commit` need an idle session; the host's
"finish the mark first" is the separate `unmark` or `blur` action. `blur` while marked unmarks.

State `st` (post-state) and `pre` carry: document, directed selection, composition, rollback
(span, original bytes, original directed selection), projection base/length/local selection,
UTF-16 selection and mark, both history stacks, revision, focus, command count, status and the
op name. The post-state also records `op` and all raw inputs (unused ones reset).

Model semantics follow `sync.odin`: head-row projection with the anchor collapsing the local
selection when it leaves the row; fixed projection while composing; explicit range wins over the
mark, then the selection; the joined prefix + suffix projection for a missing replacement over a
cross-row selection (whole-span edit); first mark stages the original span and directed
selection; cancel replaces the span with the original (a compensating recorded edit when bytes
differ, a selection restore when they do not); empty mark and commit end composition; unmark
keeps bytes; one revision bump per accepted replacement or restore, history only for a changing
edit and redo cleared by it.

`safe` conjoins: selection and saved snapshots on scalar boundaries, mark containment and
rollback iff marked, exact projection (slice of the document, single line, UTF-16 fields map
back to byte boundaries, idle selection equals the independent projection), bounds, rejected
step identity apart from diagnostics, revision accounting, command count, history push shape,
undo/redo shape, commit and unmark effects, cancel restore, focus.

Witnesses (`w_*`, false exactly where reached; reported separately from the trace count):
`w_cancel_reversed_rows`, `w_override_marked`, `w_split_surrogate`, `w_undo_after_commit`,
`w_redo_invalidated`, `w_joined_mark`, `w_cancel_compensates`.

## Actual replay: `replay/main.odin`

Follows `odin/editor/replay`: `q.Driver`, strict hand decoders with exact field lists, a fresh
`editor.Engine` and `ime.Session` built from constants, and a full post-state derived from real
queries. Native operations call `msync.native_mark`, `native_insert`, `native_unmark`,
`native_cancel` (real `ime.mark_text`/`insert_text`/`unmark`/`cancel` plus the sync `changed`
hook). Paste uses `msync.replace_selection`; undo and redo use `msync.after_restore`; other
engine operations call the editor procedures then `msync.resync`. The adapter derives status
from the implementation's own results, never copies expectations, rejects malformed or
out-of-order actions (unknown op, out-of-bound or unreset inputs, input while unfocused), and
also compares `pre` against the actual pre-state and that the session text is exactly the
document slice. The `State` is initialized in place and never copied.

## Tests added in this step

* `main_test.odin`: accepted and rejected command lines, fixture shape.
* `replay/replay_test.odin`: ID round trip, malformed input rejection, the design example
  (select 😀, mark 猫, commit, undo), split-surrogate rejection identity, cancel across rows
  with a reversed selection and the joined projection, a corrupted expectation failing on its
  step, unfocused input.

## R2 corrections (review.md #3-#9, #11, #12; #10 docs)

Written without a compiler (shell refused `odin`); not launched, no GUI, no real pasteboard or
user files. Coordinator-owned (untouched): #1 paste, #2 `frames.odin` backpressure
(`retain_damage`, `request_damage`, `CAPACITY_WAIT_NS`, `deferred_seq`), `input.qnt`, replay.

* #3 `commands.odin`: `Insert_Tab`, `Doc_Start`, `Doc_End`; selectors `insertTab:` and
  `moveTo{Beginning,End}OfDocument[AndModifySelection]:`; `req_of_shortcut` adds Cmd+arrows
  (Left/Right line ends, Up/Down document ends, Shift extends; anchor kept) wired in
  `native.odin` `key_equivalent`.
* #4 `smoke.odin`: fixture `a😀b`; drag selects [1,5) between measured stops; capture release
  checked; selection quad verified from metalview's projected quads (`selection_quad_emitted`);
  marked substring text, exact undo/redo text and idle state, synthetic scroll deltas and
  `precise` against the created event, resize requires new metrics revision/width/height and a
  matching completed frame, finish requires `snap.settled` and `submitted >= last_seq`.
  `main.odin` verdict reconciles `frames_ok + abandoned == frames_encoded`; unused `runtime`
  import removed (#12).
* #5 `host.odin`: `ensure_ready` before pointer and wheel picks; focus change without engine
  change requests damage.
* #6 `do_save`: clean files are a no-op ("no changes"), no filesystem access.
* #7 `update_title`: truncation by `msync.align_down`.
* #8 `geometry.odin`: caret hook bounds check and a narrow caret for an empty request; hit hook
  rejects points outside content or the row band; `window.from_top_left`/`to_top_left` with
  the view's `bounds`.
* #9 `file.odin`: setuid/setgid/sticky refused as unsupported metadata; destination mode is
  `fs.ident.mode & 0o777` (no reopen). Comment on `before_rename` corrected (#12).
* #11 tests: see tests.md R2 additions.
* #10 docs: `quint run` replaced by `quint simulate` (Raven) or `quint run --backend rust`.

Unchecked commands (shell refused): `odin check odin/mac -vet`, `odin test odin/mac`,
`odin test odin/mac/sync`, `odin check odin/mac/replay`, `.raven/raven lean prove`.
Compile risks: `ui.NO_ID`/`ui.window_capture` use in `smoke.odin`, `h.view.quads` field access,
`window.Synthetic_Scroll` tuple return, `plain->odinString()`.

## Verification status (earlier session)

The shell in this session refused `odin`, `mise exec`, `.raven/raven` and every Odin build with
"requires approval", so **nothing below was run**. All files in this step were written with
Write/Edit only.

Unchecked, to be run foreground from the repository root with logs under `.raven`:

```sh
mise exec -- odin check odin/mac
mise exec -- odin test odin/mac/sync -out:.raven/mac-sync-test
mise exec -- odin test odin/mac -out:.raven/mac-test
mise exec -- odin check odin/mac/replay
mise exec -- odin test odin/mac/replay -out:.raven/mac-replay-test
mise exec -- .raven/raven quint check odin/mac/input.qnt
mise exec -- .raven/raven quint simulate odin/mac/input.qnt safe 5 20 12345
RAVEN_RUNNER=odin/mac/replay mise exec -- .raven/raven quint test odin/mac/input.qnt safe 100 60 12345
mise exec -- .raven/raven lean prove odin/mac/proofs/Offsets.lean
```

Known risks for the coordinator when these first run:

* `input.qnt` is untested Quint: expect first-run typechecking or evaluation fixes (for example
  the list/set fold forms and the multi-line `emit` signature). Model/implementation divergences
  that the replay reports are the intended output of this check and each needs a decision:
  model bug or sync bug.
* The replay assumes the Raven checkout exposes `q.check_list`, `q.check_field`, `q.expect_*`
  as used by `odin/editor/replay`.
* `main.odin` assumes `window.run` accepts a nil `Hooks.key` in `Text_Client` mode (the session
  source only calls it when non-nil) and that `install_class` matches `window.Class_Installer`.
* Not touched, per instructions: `smoke.odin` and `frames.odin` (the coordinator is fixing the
  smoke compile errors and the draw backpressure issue), `sync` and the Lean proof.
* The GUI was not launched.
