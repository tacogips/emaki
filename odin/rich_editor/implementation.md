# odin/rich_editor implementation

Implements `design.md`. Round 1 was verified by the coordinator and reviewer (49/49 Odin tests in
default and `-o:speed`, Lean proof, Quint check, 8/8 `_run` witnesses, 100 replayed traces). This
file records round 2, which addresses findings 1-11 of `review.md`.

## Files

| File | Purpose |
| --- | --- |
| `offsets.odin` | Pure UTF-16/byte helpers: `checked_native_range`, scalar prefix lattice, `Projection`. |
| `panel.odin` | Public types, `init`/`destroy`, UTF-16 queries, caret bounds, freshness. |
| `layout.odin` | `configure`, `layout`/`build_locked`, scroll clamp and reveal, `lose_focus`. |
| `compose.odin` | IME composition over a preview owner. |
| `dispatch.odin` | Keys, clipboard, pointer capture, wheel, selection, style/align/element commands. |
| `frame.odin` | `prepare` (segment classes, never paints stale) and `frame_finished`. |
| `draw.odin`, `lifecycle.odin` | Shared encode path and slot accounting. |
| `native.odin`, `window.odin` | Bridge transactions and the Gekko window adapter (`run_window`). |
| `proofs/Editor.lean`, `editor.qnt`, `replay/` | Proof, model and real replay (round 1, unchanged except `editor.qnt` below). |

No new editing engine; `mise.toml` was not edited.

## Round 2 changes by finding

1. **Allocation failure (compose, paste, bridge).** `commit_payload` clones the payload with a checked
   allocation before touching `p.cmds`; on failure it cancels the preview and returns `.Allocation`
   with the committed document intact. `ime_commit` and `accept_composition` both go through it.
   `paste` returns `.Allocation` without editing. `begin_native` returns `ime.Error.Allocation`
   before any state change, so the session is never given an empty payload.
2. **AppKit wrappers (`window.odin`).** Each wrapper is `native_begin` -> saved Gekko IMP ->
   `end_native` -> `after_native`. `doCommandBySelector:` detects `cancelOperation:` with
   `objc_find_selector`, so Escape cancels the composition. `end_native` is the only place that
   invalidates the input context and calls `client.notify`; `after_native` only fails on fatal
   errors and requests display (`settle` is for non-native events). A refused delivery records its
   error in `session.last`; an NSString conversion failure is recorded and reported, not dropped.
   Multiline `insertText:` bypasses the single-line session by design (`bridge_insert`).
3. **Explicit replacement inside a composition (`compose.odin`, `native.odin`).** `mark_inside`
   applies explicit and implicit (active-mark) marks to the preview at the resolved range, so the
   preview mark covers only the new text while `comp.ins` stays the whole replacement. An empty
   payload ends the composition. `ime_commit` splices the final payload, places the caret after the
   inserted text and uses the preview mark for implicit commits. `consistent` compares the session
   mark with the preview mark.
4. **Native range arithmetic.** `begin_native` and multiline `bridge_insert` validate explicit ranges
   with `checked_native_range` against the session line text. `target_of` is overflow checked.
   `change_matches` in `bridge_changed` verifies the unchanged prefix and suffix against the captured
   request and marks the delivery diverged instead of forwarding a mismatched change.
   `b.proj.to` is updated before callbacks can observe new text.
5. **Adapter ownership.** `Panel.adapters` pins the panel for the duration of `run_window`; `destroy`
   and a second `run_window` return `.Busy`. The host is always freed after `window.run` unless a
   completion is still outstanding. `Up_Item.Bridge` tracks `bridge_init` separately from the attached
   session, and `host_close` detaches, then destroys the bridge even when `ime.attach` failed.
   `resolve_composition` returns a bool and every caller aborts when acceptance failed.
   `lose_focus` returns and merges the error.
6. **Menu actions and selectors.** `install_class` adds `copy:`, `cut:`, `paste:`, `selectAll:`,
   `undo:`, `redo:` and wraps `keyDown:` so Control-W and Control-U (no default AppKit binding) reach
   the Readline profile outside a composition. The six missing Shift-extension selectors are mapped.
   Cross-line implicit marks no longer pre-delete the selection: the panel replaces the whole
   selection through the preview and `reseed` rebuilds the session around the mark. A cross-line
   implicit commit reprojects instead of failing `consistent` and repairing.
7. **Paint classes and geometry.** `prepare` derives `Paint_Meta.classes` (justified block or an
   overlapping font-size span) per (line, segment). `bounds_for_range_ex` reports the covered endpoint
   and queries row by row when the first fragment is clipped, so `bridge_caret` returns a true
   `actual_hi`. `style_ok` validates every color and gutter float; `rect_ok` bounds `x` and `y`.
8. **Spurious invalidation.** An error alone no longer bumps the generation (`editor.qnt` clipboard
   failure transitions changed to match). `lose_focus` reports `selection_changed` only when the
   directed endpoints changed. `Insert_Element` clears the preferred column.
9. **Proof, Quint, replay.** Only `design.md` verification commands changed
   (`-vet -vet-packages:main`). Lean/replay work from finding 9 is **not done**: the symmetric UTF-16
   floor theorems, explicit width preconditions, `re.selected_range`/`marked_range`/`length_utf16`
   comparison in replay, `.Stale` vs `.None` frame checks and an ITF form of `tests/ime-copy.json`.
10. **Test gaps.** Left to the tester (see below).
11. **Cleanup.** Dead `floor_to_i32` and the redundant clipboard assignment removed. A failed
    `rp.submit` after a proven completion now aborts the frame; before completion the frame stays
    pinned so the painter is never left with an unreachable pin. `design.md` lists the `vim` word-class
    dependency. The `fmt` import and `fmt.eprintln` no longer exist in `frame.odin`.

## Round 3 production changes (implementer; not compiled, see status)

- **R2-2 cross-line cancel.** `Bridge.cross_comp` is set when `reseed` succeeds. A `.Cancel`
  delivery that ends such a composition skips `consistent`/`repair`; the idle `bridge_sync`
  reprojects the session from the restored multiline document. It is cleared whenever the
  composition is no longer active and in `repair`.
- **R2-3 empty marks.** `finish_at` ends a composition with one committed edit and a caret at the
  mapped preview offset (`orig.from + at - ins.from`), used by `mark_inside` and the empty-text
  case of `start_mark`. An empty mark of an empty explicit target moves the caret to its start.
- **R2-4 AppKit wrappers.** `delivery_gate` (shared with `begin_native`) runs before the NSString is
  converted; a conversion failure goes through `conversion_failed` (`Allocation` stays
  `Allocation`, the client is notified once). `install_class` publishes `saved` only after every
  swap and `addMethod` succeeded. `readline_key` accepts `w/W/u/U`. `resample` only settles (and so
  notifies) when the viewport actually changed, so unhandled Command shortcuts are silent.
- **R2-5 bounds.** `covered_hi` is gone: a non-empty range is queried row by row and the endpoint
  is the end of the first row whose fragment is visible in the effective clip.
- **R2-6 allocation and invalidation.** `splice_payload` allocates once in the panel allocator with
  a checked allocation and is handed to `commit_payload(take = true)`. `bridge_command` reports
  `Allocation` instead of dropping a queued selector. Multiline `bridge_insert` maps
  `Allocation` to `ime.Error.Allocation`. `cancel_preview` no longer forces `selection_changed`;
  `dispatch` and `configure` compare the directed endpoints.

Not changed (tester/coordinator): `round2_test.odin:250` must expect `"abかY"`; Lean symmetric
UTF-16 floor theorems and replay public-API checks (R2-7); acceptance-matrix tests (R2-8). Quint
`editor.qnt` was not touched; an empty-mark caret and `selection_changed` on cancel must be
re-checked against the 8 named runs and the 100x60 replay.

## Tests that must change or be added (tester)

- `explicit_mark_targets` (`headless_test.odin`) and any test asserting that an explicit mark inside
  the interval marks the whole interval: the preview mark now covers only the new text.
- OOM during commit, paste and `begin_native`: expect `.Allocation` and an unchanged document.
- `bridge_mark` with an explicit range inside the active mark, and an empty explicit mark.
- Multiline `bridge_insert` with valid, outside, wrapping and mid-surrogate `repl`: `.Invalid_Range`.
- Cross-line implicit mark, commit and cancel (selection preserved on cancel, one undo entry).
- `doCommandBySelector:` with `cancelOperation:` through the wrapper path, and notify/invalidate
  counted once per delivery.
- `destroy` and a second `run_window` while the adapter is active; `ime.attach` failure cleanup.
- Failed acceptance aborts undo, cut, paste and pointer actions.
- Clipboard failure leaves `is_current` true; `lose_focus` with unchanged endpoints; NaN style fields.
- Segment classes for justified and sized text; wrapped and clipped caret `actual_hi`.

## Known limits

- Segment classes ignore span boundaries that are not scalar boundaries (the planner skips those).
- A cross-line mark whose payload exceeds the projection window falls back to repair (cancel).
- Selection after undo/redo is not modelled in `editor.qnt`; replay skips that comparison.
- Replay does not drive Metal; `gpu_test.odin` covers the real painter.

## Commands to run (from the repository root, foreground, one log each under `.raven`)

```sh
d=$(mktemp -d .raven/rich-editor.XXXXXXXX)
odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/default"
odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/speed"
.raven/raven lean prove odin/rich_editor/proofs/Editor.lean
.raven/raven quint check odin/rich_editor/editor.qnt
quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json"
quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript
odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests"
odin build odin/rich_editor/replay -vet -vet-packages:main -out:"$d/replay"
"$d/replay" "$d"/*_run.itf.json
RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345
```

Scratch copies of the pre-edit `window.odin` head and the new tail are under
`.raven/rich-editor-r2/` (generated files only).

## Round 4 (review-r3.md R3-1 .. R3-5)

Status: the independent round 4 review compiled and ran this round's code (all gates passed
except the R4-1 test, which the coordinator then fixed); see `review-r4.md` for logs.

- R3-1 `round2_test.odin`: the emoji replacement uses `ime.Range{2, 2}` (line units 2..4 of
  `"qa😀b"`), so it no longer cuts the surrogate pair.
- R3-2 `native.odin`: `end_native` treats an empty cross-line implicit mark that leaves no
  composition like a cross-line commit (idle reprojection, no `repair`). `Bridge.cross_serial`
  binds `cross_comp` to the panel serial of the composition that was reseeded; `refresh_cross`
  (run in `begin_native`, `bridge_sync`, `end_native`) drops the flag when the composition ended
  or was replaced, and the idle `bridge_sync` path clears it unconditionally.
- R3-3 `window.odin`: `native_begin` routes `.Allocation` through `settle` (host failure plus one
  client notification); the multiline `wrap_insert` records `session.last = e` unconditionally,
  so a success clears an earlier error.
- R3-4 `compose.odin`: an empty explicit mark that moves the caret resets `has_pref`.
- R3-5 (partial): `round4_test.odin` adds regressions for R3-2..R3-4. Windowless AppKit wrapper
  tests, the extra `gpu_test.odin` cases and the remaining acceptance-matrix cases of R2-8 are
  still open; `wrap_*` allocation reporting is only covered through `begin_native`.

## Round 5 (review-r4.md R4-2, R4-3)

The coordinator ran 83 native tests in debug and speed modes with Metal
validation and memory tracking. Both passed. AppKit requires the main thread.
Use `-define:ODIN_TEST_INLINE=true` even when running a single window test.
The marked-text test queries firstRectForCharacterRange before reading
the panel bounds so the selector must refresh stale layout.

Production change (`window.odin` only):

- `host_bind(h, screen, clip, view)` now holds the bridge creation, the callback wiring
  (`clipboard`, `user`, `notify`, `invalidate`) and `ime.attach` that `host_init` did inline. It
  records `h.err`, `h.failed` and `h.up` exactly as before, so `host_close` still undoes what was
  built after a failed attach. `host_init` calls it with `screen_of_window`/`window_of_screen`
  and `production_clipboard`. This is the seam for the offline injected bridge: the tests bind a
  real `Host` to a windowless view with their own screen conversion and clipboard and run the
  identical wiring. Behavior of the window path is unchanged.

Tests (details in `tests.md`):

- R4-2: `round4_test.odin` loses the tautological `multiline_insert_resets_session_last` and the
  duplicate `begin_native_allocation_failure_leaves_no_delivery`. `window_test.odin` exercises
  the real `wrap_insert` (single and multiline, clearing `session.last` itself), `wrap_mark` and
  `native_begin` allocation failure (host failed, one notification, no open delivery) by sending
  AppKit messages to a view that went through `install_class`.
- R4-3.1: windowless coverage of `install_class` atomicity, `wrap_mark/unmark/cancel/
  do_command/key_down`, `readline_key`, `key_equivalent`, `act_*`, `host_close` after a failed
  attach and real `Clipboard` callback reentrancy.
- R4-3.2: `gpu_poisoned_media_frame_aborts`. The `derive_classes` and gutter cases remain open.
- R4-3.3: cut deletion failure after a successful write, session repair failure, undo/redo of
  spans and a marker, Shift-click and drag across soft-wrapped rows, stale geometry after
  unmark and after a failed reflow. The remaining items are listed in `tests.md`.

Known risks the first compile or run may expose: a Control-W or Command-Return expectation that
differs from the panel's actual key handling; `run_win_ime` caret bounds if `markedRange`
reports session units that the hook maps differently from the panel's marked range; the
sweeps in `cut_deletion_failure_after_clipboard_write`, `repair_failure_kills_input` and
`stale_geometry_after_unmark_and_failed_reflow`, which require at least one injected
allocation failure to land inside the operation under test.

## Round 6 (review-r5.md R5-1, R5-2)

No production code changed. Round 5 results and evidence above remain valid. Added tests only
(`round6_test.odin`, `Abort_Case.Cut/.Down` in `round2_test.odin`, the colliding-class case in
`run_win_install_and_close`); see "Round 6 additions" in `tests.md`. `install_class` already
publishes the `saved` table only after every swap and `addMethod` succeeded, so the new case
guards that behavior rather than changing it.

After refreshing layout before the pointer-down failure sweep, all
92 tests passed under Metal validation with memory tracking in debug
and speed modes. The main-thread runner flag is required. Both runs
exited successfully. Logs are `.raven/co-cut2-debug.log` and
`.raven/co-cut2-o:speed.log`.

The cut test now composes over the nonempty selection 0..3 and verifies
the original selection and clipboard on rejection, and the committed
Japanese text and caret on success. Each sweep includes a control with
failure injection disabled. An isolated mutation that continued into
copy_selection on acceptance failure was rejected at allocation 1
(`.raven/co-cut-mutant.log`).


## Pipe tables and editor geometry

The panel first tries the existing staged refresh for size-only changes. If the layout requires width-dependent measurements, the call falls back to its cold path. An edit coupled with a size change takes the cold path.
