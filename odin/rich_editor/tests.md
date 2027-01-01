# rich_editor test status (round 6)

## Status

Last verified by the independent reviewer in round 4 (`review-r4.md`, logs under
`.raven/rich-editor-review-r4.cnoXQua7/`): `odin check -vet` clean, Lean axiom audit, Quint
check, 8/8 `_run` witnesses, 1000x60 `safe` simulation, replay self-tests, 8/8 `_run` replays,
`tests/ime-copy.json`, 100x60 Raven traces. The coordinator fixed R4-1 afterwards (78 native
tests pass in both modes).

The coordinator ran 83 native tests in debug and speed modes with Metal
validation and memory tracking. Both passed. AppKit requires the main thread.
Use `-define:ODIN_TEST_INLINE=true` even when running a single window test.
The marked-text test queries firstRectForCharacterRange before reading
the panel bounds so the selector must refresh stale layout.

## Round 5 additions

| File | What |
| --- | --- |
| `window.odin` | `host_bind` is the bridge, callback and session-attach wiring that `host_init` used to do inline. `host_init` calls it with the production screen conversion and pasteboard; the offline tests call it with injected ones. No behavior change in the window path. |
| `window_test.odin` (new) | Windowless AppKit tests of the real adapter. A registered `NSView` subclass receives `install_class`; a real `Host` is bound with `host_bind`; every case sends Objective-C messages (`insertText:`, `setMarkedText:`, `unmarkText`, `doCommandBySelector:`, `cancelOperation:`, `keyDown:`, `performKeyEquivalent:`, `copy:` and the other actions), so the production `wrap_*`, `key_equivalent` and `act_*` run and then the saved Gekko implementation. `interpretKeyEvents:` is overridden: no input method, no window, no GUI. |
| `round4_test.odin` | The two tautological R3-3 tests (R4-2) are removed. The real paths are in `window_test.odin`. |
| `gpu_test.odin` | `gpu_poisoned_media_frame_aborts` (1x and 2x). |

### `windowless_adapter_scenarios` (one test, sequential: the class, the interpret counter and `saved` are process-wide)

| Scenario | Covers |
| --- | --- |
| `run_win_ime` 1x and 2x | Japanese `setMarkedText:` plain then attributed, UTF-16 selected range, `firstRectForCharacterRange:` equal to `bounds_for_range` plus panel offset, flipped y and injected screen origin, `characterIndexForPoint:`, commit, `unmarkText`, `cancelOperation:`, `doCommandBySelector:` cancel and `moveLeft:`, one client notification per delivery, blur refusing a nil payload with `Not_Ready` before conversion and without notification. |
| `run_win_insert_paths` | Single-line `wrap_insert`; multiline `wrap_insert` clearing a stale `session.last` itself (R4-2.2); a refused multiline insert recording `Invalid_Range`; a lone-surrogate string reported once as `Invalid` via `conversion_failed` without failing the host. |
| `run_win_native_begin_allocation_failure` | The payload copy in `begin_native` fails under `wrap_insert` and `wrap_mark`: `session.last == Allocation`, `h.failed`, `h.err == Allocation`, one notification with `Allocation`, no open delivery, document untouched (R4-2.1). |
| `run_win_keys_and_actions` | Control-W and Control-U (also upper case with Caps Lock) through `keyDown:` without `interpretKeyEvents:`; an ordinary key reaching it; Control-W suppressed while composing; `performKeyEquivalent:` handled (Command-A, Command-Return submits) and silent pass-through (Command-Q, no notification, unchanged viewport); `copy:`, failing and succeeding `cut:`, `paste:`, `undo:`, `redo:`, `selectAll:`. |
| `run_win_install_and_close` | `install_class(nil)` and a second install on a registered class fail and leave `saved` untouched; `host_close` after a failed attach (`.Bridge` only) destroys the bridge and leaves the first session bound; full `host_close` detaches. |
| `run_win_clipboard_reentrancy` | A real `Clipboard.write` callback calls `dispatch`, `destroy`, `run_window` and a native `insertText:` while the panel is inside `dispatch`: all report `Busy`. |

### Other new tests in `window_test.odin` (no view class, safe in parallel)

`cut_deletion_failure_after_clipboard_write` (OOM injected from inside the successful write),
`repair_failure_kills_input` (`b.dead`, `input_dead`, `dispatch` returns `Native`),
`undo_redo_restore_spans_and_markers`, `shift_click_and_drag_across_wrapped_rows`,
`stale_geometry_after_unmark_and_failed_reflow`.

## Remaining integration coverage

The AppKit adapter suite uses a windowless view. A real rich editor
window with an external input method remains a separate integration check.

## Commands to run

From the repository root, in the foreground, one log each under `.raven/rich-editor-r5`.

```sh
d=$(mktemp -d .raven/rich-editor-r5.XXXXXXXX)
odin check odin/rich_editor -no-entry-point -vet > "$d/check.log" 2>&1
odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/default" > "$d/default.log" 2>&1
odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/speed" > "$d/speed.log" 2>&1
```

plus the Lean, Quint and replay commands at the end of `review-r4.md`.

## Round 6 additions (review-r5.md R5-1, R5-2)

After refreshing layout before the pointer-down failure sweep, all
92 tests passed under Metal validation with memory tracking in debug
and speed modes. The main-thread runner flag is required. Both runs
exited successfully. Logs are `.raven/co-cut2-debug.log` and
`.raven/co-cut2-o:speed.log`.

| File | Test | Covers |
| --- | --- | --- |
| `round6_test.odin` | `gpu_classify_rows_1x`, `gpu_classify_rows_2x` | `rich_paint.classify_rows` for a font-size span, a justified block, a plain block and a partially overlapped font-size span, strict `(line, segment)` order, then `encode_frame` through the real painter (`validate_meta`), ink inside the clip, no ink outside. |
| `round6_test.odin` | `gpu_gutter_scroll_1x`, `gpu_gutter_scroll_2x` | `style.gutter.enabled` with `scroll_y = 40`: scrolled-off row has no bounds, the first visible glyph starts at or past the gutter seam, `character_index` inverts scrolled glyphs, rejects the gutter band, a gutter press does not drag, Metal readback shows the gutter background and numerals in the strip, text ink right of the seam, no stray ink. |
| `round6_test.odin` | `marker_ids_survive_undo_redo` | element ids, positions and the bold span are identical after undo and redo of two inserted markers; `next_id` never regresses. |
| `round6_test.odin` | `media_marker_click_hits_the_marker` | `media_hit` through `character_index` and a `.Down` event on the visible slot; a point outside the slot is not a media hit. |
| `round6_test.odin` | `identical_revision_preview_replacement_invalidates` | Cancel plus an identical Mark yields the same preview revision, a larger serial, and geometry queries miss until `layout`. |
| `round2_test.odin` | `failed_acceptance_aborts_cut`, `failed_acceptance_aborts_pointer_down` | `Abort_Case` gains `.Cut` (no clipboard write, no deletion) and `.Down` (no drag, caret not moved to the click) in the allocation-failure sweep. |
| `window_test.odin` | `windowless_adapter_scenarios` (`run_win_install_and_close`) | `install_class` on a disposable class whose `copy:` already exists fails after all swaps and leaves the published `saved` table untouched. |

The cut test now composes over the nonempty selection 0..3 and verifies
the original selection and clipboard on rejection, and the committed
Japanese text and caret on success. Each sweep includes a control with
failure injection disabled. An isolated mutation that continued into
copy_selection on acceptance failure was rejected at allocation 1
(`.raven/co-cut-mutant.log`).

## macOS inline formatting shortcuts

- The AppKit view receives Shift-Command-X through performKeyEquivalent. The text and clipboard must remain intact, and a strike span must appear.
- The headless test covers all four styles on a reversed Japanese and emoji selection, exact span bounds, undo, empty selection, redo and modified shortcuts.
- The allocation sweep injects failure during Japanese IME acceptance. Neither the restored selection nor the committed caret may acquire a strike span.
- With Metal validation enabled, the GPU test compares the same selection before formatting, after each shortcut and after undo at both 1× and 2×. Every style changes the rendered bytes. Undo restores the entire original frame.

The Lean toggle lemmas and Quint history model cover the underlying style operations. Native key routing and GPU output are checked by Odin tests.


## Pipe tables and editor geometry

`source_resize_test.odin` checks layout and shape counters over 20 widths for 400 and 5,000 lines. It also checks cache budget boundaries and growth after inserting text.
