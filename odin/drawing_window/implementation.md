# drawing_window implementation

The drawing window connects the drawing controller and Metal painter to
AppKit through Gekko. The [round two review](review.md) and [coordinator
checks](tests.md) cover the integrated behavior.

## Files

| File | Purpose |
| --- | --- |
| `checked.odin` | checked `succ`, `add`, `mul`, BGRA byte count over a configurable limit |
| `lifecycle.odin` | pure `Lifecycle` state machine (slots, obligations, demand/ack, close veto, save guard) shared by host, Lean, Quint and replay |
| `layout.odin` | toolbar flow layout, hit testing, control state, swatch/size validation |
| `plan.odin` | key to intent plan (Cmd-S, Cmd-Z, Cmd-Shift-Z, Escape, Space, Cmd-W/Q) |
| `file.odin` | this host's rules over `odin/document_file` (no-follow walk, 64 MiB cap, writable admission, staged check, parent sync first) |
| `document.odin` | single-writer document owner, lossless admission, dirty test, `verify_proposed` |
| `toolbar.odin` | Metal quads and Core Text sprites for the toolbar, validated before the encoder opens |
| `host.odin` | Gekko hooks (resize, pointer, key, focus), gesture routing, save, close decision, unwind |
| `draw.odin` | compose/prepare/encode, completion slots, reconcile, service timer, draw/close/init hooks |
| `close.odin` | answers for Gekko's `close_request` hook, NSAlert |
| `smoke.odin` | deterministic finite phase machine (demo 8 phases, fixture 9) with GPU completion |
| `run.odin`, `app/main.odin` | CLI parsing, `run_app`, entrypoint |
| `testsupport.odin` | headless host construction shared by tests and replay |
| `*_test.odin` | logic, diff, doc, host, file/sandbox, round 2 regressions, matrix gaps, offscreen Metal |
| `Window.lean` | proofs of the lifecycle contract and the checked arithmetic |
| `window.qnt` | Quint model, `safe`, fourteen named `_run` witnesses |
| `replay/` | ITF replay driving the real headless host through the production hooks, plus adapter tests |

## Contract implemented

* CLI exactly as frozen in `design.md`: `drawing-window [--read-only] [--file FILE]`,
  `--smoke`, `--smoke --file .raven/drawing-window-smoke/fixture.json`; exit 2 for usage
  (before any IO), 1 for load/safety/native/GPU/smoke failure, 0 for clean or discarded close or
  verified smoke.
* Demo: canvas 1 "Demo", identity camera, one blue line, default Pen/Cyan/2.5; Save disabled.
* `--file` edits the first canvas of an `emaki-doc-v1` document; all other canvases and
  document content are preserved because only `canvases` is replaced in the codec view.
  Writing is admitted only for a lossless source; lossy files open read-only only.
* Save (Cmd-S or button): **never for a clean document** (both routes share the rule, no
  encode, no I/O, status "nothing to save"); otherwise encode, independent `verify_proposed`
  (re-decode, stable re-encode, float-bit canvas comparison and field-for-field comparison of
  every span, block and element), preallocated next baseline, guarded `renameat` replacement,
  post-rename verification; conflict/failure keeps edits and disk; an uncertain replacement
  disables saving. Never on startup, close or after a failed read.
* Unsaved close: window and application delegate proxies veto while dirty; the decision
  (Cancel/Discard/Save) is asked from the service tick, never inside a nested callback.
* Dirty = persistent bytes differ from the clean canonical baseline; camera counts, tool,
  colour, width, selection and history do not.
* Completion safety: two slots, incarnation-checked completions, one release obligation per
  nonzero submission, bounded close wait with pinning on timeout, first-resize and nested-resize
  coalescing.

## Round 2 changes (finding numbers refer to `review.md`)

1. **Offscreen Metal readback** (`gpu_test.odin`): `host_init_render`, `compose_prepare`,
   `compose_encode` (with `toolbar_build`, `toolbar_validate`, `toolbar_emit`) render into a
   private BGRA8 texture at 1x and 2x and read back. Checks: bar background, every control's
   fill (active, disabled, default), swatch chips, label glyph pixels in every cell, status line
   text; tool and swatch transitions (Pen to Rect, Cyan to Red); canvas pixels across base,
   live preview, committed, undo (exactly the base) and redo (exactly the final), all confined
   to the dragged rectangle; viewport clipping under Space-pan; a toolbar-only (zero canvas)
   encode without a debt; reopened saved file equals the final canvas pixels. Negative controls:
   blank picture, stale and premature highlight expectations, wrong-size and wrong-format
   attachment (no submission debt), `frame_destroy` while held is `Busy`, duplicate
   `frame_done` is `Stale`.
2. **Cmd-S on a clean document** (`host_save`): returns before any encode or I/O.
3. **Quit and close**:
   * Gekko's window and application delegates ask `host_close_request`. A quit is always
     refused and unwinds through `window.run` (failed, stopping or approved sessions request the
     stop they owe), so the GPU drain, `host_close`, `host_destroy` and the failure exit status
     run. Gekko does not ask the hook while an alert or sheet is up, so such a request is not
     recorded in `close_intent` (the decision being asked covers it). Gekko also stops asking
     once the window stops and would then let a quit terminate; no event is processed between
     the stop and the delegate detach on this window's blocking drain (read, not tested);
   * `g_prev_win`/`g_prev_app` are cleared in `guard_uninstall` and `guard_release`;
   * `host_run_decision` applies what the modal alert queued (resize, blur, Space release,
     redraw, title) through `host_unwind`, shared with `host_leave`; a close intent queued by the
     alert is dropped (the decision it asks for was just made).
4. **Deferred-draw unwind and clean stop**: `draw_deferred` stays set for the whole unwind of the
   outermost `host_leave` (an `unwinding` flag distinguishes nested leaves), a request that
   arrives meanwhile is folded back into retained damage after the blur and close work, and
   `host_tick` clears `redraw_pending` when it consumes the wake. `host_draw` returns false right
   after `drain_slots` latches a failure, and `host_defer_frame` answers true for a window
   Gekko already stopped, so a clean close is `Abandoned`, not `Draw_Rejected`.
5. **File safety**: `guard` reopens the parent through `open_dir_nofollow`; `Ident` carries
   `gid` and BSD flags, a nonzero flag word or a group differing from the directory's refuses
   the replacement; the staged file is checked (size, link count, owner, group, permission bits,
   flags) and reread through its name before the rename; after the rename the parent is synced
   first, then the installed inode, bytes and metadata are verified.
6. **`verify_proposed`** compares every span, block and element field (float bits, ids, media)
   against the intended view; `rich_codec.json` replaces the private `Encoded.bytes` reads.
7. **Escape** clears Space state and redraws a cancelled button press; matrix gaps closed in
   `round2_test.odin` and `matrix_test.odin` (see `tests.md`).
8. **Proof, model, replay**: `Window.lean` `changeReq`/`changeWait` allow camera-only dirty
   transitions (`c ≠ s.clean → s.editable = 1`), new theorem `encode_any_exact` covers empty
   encodes; `lc_save_end` fails at the baseline ceiling (Quint `saveR`, invariant
   `baseline <= lim`, witness `baseline_ceiling_run`); the replay asserts
   `host_single_authority` after every step of a live session; checked-arithmetic names in
   `checked.odin` match Lean.
9. **Polish**: labels `Width -`, `Width +`, `Zoom -`, `Zoom +` (cells widened to fit one row),
   `Set_Bounds` errors fail a valid layout, Pan and canvas gestures refresh the toolbar,
   the toolbar bar is clamped to the target height, the fixture directory mode is compared with
   `0o7777`, stale comments fixed.

## Deliberate model/host agreements

The Quint model counts descriptor revisions per hook, and `replay/` asserts them against the
real host:

* a stroke (Down, Drag, Up) and a cancelled stroke (Down, Drag, Escape) are three revisions;
* a toolbar click (press, release, activation) is three revisions;
* a key undo/redo is one revision with one generation step (read-only: one status revision);
* `host_resize_apply` does not observe the controller's own `Set_Bounds` redraw, so a resize is
  exactly one revision.

Not modelled (host-level rules over the lifecycle): the clean Cmd-S refusal (the model's
`saveAct` is the lifecycle contract and stays allowed on a clean document), the deferred-draw
unwind order, and `host_defer_frame` on a stopped window. They are covered by
`round2_test.odin` and, for the Gekko classification, by the coordinator smoke.

Replay limits: `prepare` exercises the lifecycle stamp only; `save` uses
`lc_save_begin`/`lc_save_end` with the verdict and the real baseline refresh, not the file layer
(that is `file_test.odin`, `round2_test.odin`); `busy` enters the section by hand and calls
`host_draw_nested`.

## Verification

From the repository root on a Mac with an active GUI session run
`mise run test:drawing-window ::: smoke:drawing-window`. The smoke task
uses disposable files and compiles the Rust reference encoder.

## Residual risks

* Delivery from AppKit to the close hook is Gekko's code with Gekko's tests; it is not
  verified in this window (`smoke:drawing-window` shows a window and was not run). The NSAlert
  path is reachable natively only. `host_close_request` and `host_defer_frame` are tested
  through seams.
* `Window.lean` models counters over `Nat` with an explicit limit; the 64-bit narrowing is
  covered by `add_no_wrap`/`succ_no_wrap`, not by a Lean-native-call binding.
* A noncooperating writer can still race the final guard and the rename (`file.odin` header).
