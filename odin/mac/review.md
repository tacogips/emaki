# Review (R2): `odin/mac` (Native Emaki macOS Host)

- **Targets reviewed:** `odin/mac/{main,host,native,commands,frames,geometry,file,smoke}.odin`, `odin/mac/{main,commands,file}_test.odin`, `odin/mac/sync/{offsets,sync,sync_test,boundary_test}.odin`, `odin/mac/replay/{main,replay_test}.odin`, `odin/mac/proofs/Offsets.lean`, `odin/mac/input.qnt`, `odin/mac/{design,implementation,tests}.md`
- **References audited against:** `.raven/emaki-baseline/crates/emaki-gpui/src/kit/{code_editor,code_editor/dispatch,input}.rs`, `vendor/gekko/{window,ime,metal,text,ui,bridge}/*.odin`, `odin/{editor,metalview,document,heightmap}/*.odin`, `mise.toml`, `tests/mac_offsets_oracle/check.sh`
- **Constraints honored:** No code edited, no git writes, no GUI windows launched (`--smoke` / `mise run smoke:mac` intentionally left to the coordinator).
- **Verdict:** **APPROVE** (pending coordinator GUI `--smoke` run) — All **4 High** and **6 Medium** findings from R1 plus the Low test-coverage gaps are resolved and independently verified. `mise run test:mac` exits `0` in `36.35s`, `mise run build:mac` (`-vet -o:speed`) exits `0`, all **56/56** unit tests across `odin/mac`, `odin/mac/sync`, and `odin/mac/replay` pass with **0B** leaked (`#Free == #Alloc`), `Offsets.lean` passes the Raven axiom audit (72 theorems, standard Lean axioms only) and agrees on all **4,732** native ranges, and `input.qnt` checks cleanly, passes all 3 deterministic witness runs (`joinedCancelTest`, `surrogateTest`, `undoBranchTest`), and replays **100 × 60** traces plus all regression/witness traces against the real Odin engine with **0 diffs and 0 leaks**. Only minor non-blocking documentation/nit items remain.

---

## Independent verification results (R2)

All commands were executed independently in the foreground from `/Users/taco/gits/tacogips/emaki` with generated binaries, traces, and complete logs under `.raven`.

| Check | Command | Exit | Result & Complete Log |
| --- | --- | --- | --- |
| Full macOS non-GUI suite | `mise run test:mac` | `0` | **PASS** (`36.35s`): Lean audit (`72` theorems, standard axioms only), `4732/4732` offsets oracle, `odin/mac/sync -vet` (`24/24`), `odin/mac -vet` (`25/25`), `odin/mac/replay` (`7/7`), regression replay (`tests/regression/mac-input-action.itf.json`, `leaks=0 bad_frees=0`), `quint test` (`3/3` witness runs + replay, `leaks=0 bad_frees=0`), `quint check`, `scripts/quint-test.py` (`100 × 60`, `6469ms` at `15 traces/sec`, `leaks=0 bad_frees=0`). Log: `.raven/mac-review-r2-mise-test-mac.log` |
| Static checks (`-vet`) & release build | `odin check odin/mac -vet`, `odin check odin/mac/sync -no-entry-point -vet`, `odin check odin/mac/replay`, `mise run build:mac` | `0` | **PASS** — zero warnings or errors across all packages; built `.raven/emaki` with `-vet -o:speed` (`ld` duplicate `-lobjc` warning only). Log: `.raven/mac-review-r2-checks.log` |
| Memory-tracked tests (`odin/mac`) | `odin test odin/mac -vet -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/mac-review-r2-test-mem` | `0` | **PASS** — `25/25` passed, `0B` leaked (`#Free == #Alloc` on every test). Log: `.raven/mac-review-r2-mem.log` |
| Memory-tracked tests (`odin/mac/sync`) | `odin test odin/mac/sync -vet -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/mac-review-r2-sync-test-mem` | `0` | **PASS** — `24/24` passed, `0B` leaked (`12960/12960` in `test_differential_index_table_vs_boundary_table`). Log: `.raven/mac-review-r2-mem.log` |
| Memory-tracked tests (`odin/mac/replay`) | `odin test odin/mac/replay -define:ODIN_TEST_ALWAYS_REPORT_MEMORY=true -define:ODIN_TEST_THREADS=1 -out:.raven/mac-review-r2-replay-test-mem` | `0` | **PASS** — `7/7` passed, `0B` leaked. Log: `.raven/mac-review-r2-mem.log` |
| Import hygiene | `grep -rn "^import " odin/mac/` | `0` | **PASS** — all Gekko/Raven imports point to `vendor/gekko/...` and `vendor/raven/...`; zero `.raven/gekko-reference` imports. |
| Native `--smoke` GUI run | `mise run smoke:mac` / `.raven/emaki --smoke` | not run | Intentionally skipped per review rules; coordinator owns GUI smoke execution. |

---

## R1 finding reassessment

### High (Blocking) — all resolved

1. **`do_paste` double/triple-free, empty pasteboard, and CRLF mangling (`odin/mac/commands.odin:333-364`) — RESOLVED**
   - Removed both `strings.replace_all` calls; `data` returned by `pasteboard_read` is now the single owned allocation freed once via `defer delete(data, h.allocator)`.
   - Added `len(data) == 0` early return before touching the engine or selection.
   - Passes exact clipboard UTF-8 bytes (including CRLF/CR) directly to `msync.replace_selection(&h.sync, string(data), .Input_Paste)`.

2. **`host_draw` fatal `.Draw_Rejected`, 100 ms blocking sleep, `request_close` inside draw, and missing guards (`odin/mac/frames.odin:195-291`, `odin/mac/host.odin:251-271`) — RESOLVED**
   - Removed the `CAPACITY_WAIT_NS` busy-sleep loop completely.
   - Added guards for `f.renderer == nil || f.renderer != h.renderer || f.pass == nil || f.command_buffer == nil`, `att == nil`, and `target == nil`.
   - Transient backpressure (`pending_frames >= pending_limit(h)`, `slot == nil`, `encode` returning `.Stale_Target` / `.Too_Many_Pending` / `.Suspended`) and zero-size suspension (`ensure_prepared` returning `.Suspended`) now call `window.defer_frame(w)` (paired with `retain_damage(h)` where timer-driven retry is needed), transitioning `window` cleanly to `.Waiting` without triggering `.Draw_Rejected` or advancing `gpu.submitted`.
   - Overlay encoder failure (`frames.odin:251-257`) calls `metalview.frame_complete(&h.view, tok, false)` and returns `false` instead of calling `request_close` before returning `true`.
   - `frames.odin:204-213` exercises `window.defer_frame(w)` on the first drawable in `--smoke` and asserts that the retry receives the identical submission sequence.

3. **Missing Tab, Document Start/End, and Cmd+Arrows (`odin/mac/commands.odin:29-31, 76-85, 133-153, 243-251`, `odin/mac/native.odin:164-174`, `odin/mac/commands_test.odin:35-39, 110-134`) — RESOLVED**
   - Added `Insert_Tab`, `Doc_Start`, and `Doc_End` to `Command` and implemented them in `run_command` (preserving `sel.anchor` when `req.extend` is set).
   - Mapped `insertTab:` and `moveTo{Beginning,End}OfDocument[AndModifySelection]:` in `command_of_selector`.
   - Wired `req_of_shortcut` / `req_of_arrow` in `performKeyEquivalent:` (`native.odin:164-174`) for Cmd+Left/Right (line start/end) and Cmd+Up/Down (doc start/end) with optional Shift, properly permitting `.Function` and `.Numeric_Pad` modifier flags that AppKit sets on arrow keys, and verified exact `U+F700`–`U+F703` code points.
   - Covered by `test_selector_mapping_table` and `test_command_arrow_equivalents`.

4. **`--smoke` protocol divergences (`odin/mac/smoke.odin:70-79, 153-377`, `odin/mac/main.odin:225`, `odin/mac/main_test.odin:61-72`) — RESOLVED**
   - Switched `smoke_fixture` to `"a😀b\n..."` (verified in `test_smoke_fixture_has_scrollable_rows`).
   - Drives synthetic `Down`/`Drag`/`Up` across measured emoji boundaries `[1, 5)`, verifies `sel == {1, 5}` and capture release (`!h.view.adapter.dragging && ui.window_capture(&h.scene) == ui.NO_ID`).
   - Verifies actual clipped selection-quad emission from `h.view.quads` (`selection_quad_emitted`) after the frame completes.
   - Decodes `attributedSubstringForProposedRange:actualRange:` via `plain->odinString()` (borrowing `UTF8String` inside `service_tick`'s autorelease pool) and compares against `"にほん"`.
   - Asserts exact `"aにほんb\n"` / `"a日本b\n"` text and idle session/composition state after `Undo` and `Redo`.
   - Compares `Synthetic_Scroll` returned `dx`, `dy`, `precise` against delivered `s.seen`.
   - `Settle` checks metrics `revision`, `width`, and `height` change, matching completed frame dimensions and sequence, `snap.settled`, and `snap.submitted >= h.last_seq`.
   - `smoke_verdict` (`main.odin:225`) reconciles `h.frames_ok + h.smoke.abandoned == h.frames_encoded`.

### Medium — all resolved

5. **Stale geometry before pointer/wheel picks and missing focus-change damage (`odin/mac/host.odin:455-485, 506-515`) — RESOLVED**
   - Both `host_pointer` and `host_scroll` call `if !ensure_ready(h) { return }` before dispatching to `metalview`.
   - `host_pointer` captures `focused_before := h.view.adapter.focused` and schedules `request_damage(h)` when focus changes without an engine change (e.g. gutter click).

6. **Cmd+S writing clean files (`odin/mac/commands.odin:379-383`) — RESOLVED**
   - `do_save` calls `refresh_dirty(h)` and returns early with status `"no changes"` when `!h.dirty`, performing no filesystem I/O.

7. **`update_title` invalid UTF-8 truncation (`odin/mac/host.odin:209-212`, `odin/mac/main_test.odin:11-23`) — RESOLVED**
   - Truncates via `title[:msync.align_down(title, len(h.title), 0)]` on the full string before slicing, backing up before any straddling multi-byte scalar. Verified by `test_title_truncation_keeps_valid_utf8`.

8. **IME geometry hook edge cases (`odin/mac/geometry.odin:66-164`) — RESOLVED**
   - `host_caret_hook` validates `lo < 0 || hi < lo || hi > s.proj.length || base < 0` before `uint(...)` conversion and returns at least `CARET_RECT_WIDTH` (`1`) for empty caret requests.
   - `host_hit_hook` rejects points outside `committed_content` (`[c.left, c.left+c.width]`, `[c.top, c.top+c.height]`) and outside the matched row band (`[band_top, band_top+band_h)`).
   - `screen_rect` and `host_hit_hook` convert through `view->bounds()` with `window.from_top_left` / `window.to_top_left` (matching `top + hgt` to the unflipped bottom edge).

9. **`file_save` special permission bits & redundant reopen (`odin/mac/file.odin:427, 589`, `odin/mac/file_test.odin:410-431, 484-498`) — RESOLVED**
   - `metadata_supported` rejects `(st.mode & 0o7000) != 0` (setuid/setgid/sticky).
   - `file_save` reuses `fs.ident.mode & 0o777` without reopening `fs.base`. Verified by `test_special_mode_bits_are_unsupported_metadata` and `test_saved_mode_has_no_special_bits`.

10. **Quint `input.qnt` simulation speed & doc command mismatch (`odin/mac/input.qnt:556, 729-760`, `odin/mac/{tests,implementation}.md`) — RESOLVED**
    - Short-circuiting `step` when blurred (`if (not(st.foc)) focus_a else any { ... }`) eliminated disabled-product blowup: `python scripts/quint-test.py odin/mac/replay odin/mac/input.qnt safe 100 60 12345` now completes in **6.47s** (`15 traces/sec`) under Raven's TypeScript backend and replays all 100 traces cleanly.
    - Added 3 deterministic witness runs (`joinedCancelTest`, `surrogateTest`, `undoBranchTest`) covering all 7 `w_*` witnesses, executed and replayed as part of `mise run test:mac`.
    - Replaced `quint run` with `quint simulate` in `tests.md` and `implementation.md`.

### Low — resolved / minor remaining notes

11. **Test coverage in `sync_test.odin` and `file_test.odin` — RESOLVED**
    - Added `test_native_command_escape_cancels_a_mark` and `test_native_command_idle_escape_and_selector_forwarding` in `sync/sync_test.odin`.
    - Added `test_hard_link_is_unsupported_metadata`, `test_special_mode_bits_are_unsupported_metadata`, `test_parent_directory_replacement_is_refused`, `test_fsync_failure_leaves_destination`, and `test_saved_mode_has_no_special_bits` in `file_test.odin`.

12. **Minor non-blocking notes (no code changes required to approve)**
    - **Stale status notes in docs (`odin/mac/tests.md`, `odin/mac/implementation.md`):** Both files still state that R2 additions were "never compiled or run" because the prior session's shell was refused. Updating them with the passing `mise run test:mac` results is a clean bookkeeping follow-up. (`file.odin:214` comment and unused `runtime` import in `main.odin` are already fixed.)
    - **Paragraph modify-selection selectors (`odin/mac/commands.odin:68-75`):** `moveToBeginningOfParagraph:` and `moveToEndOfParagraph:` are mapped, while `moveToBeginningOfParagraphAndModifySelection:` / `moveToEndOfParagraphAndModifySelection:` (Ctrl+Shift+A/E) are not. Non-blocking; Cmd+Shift+Left/Right and line modify-selection selectors are all covered.
    - **Tail elements in `selection_quad_emitted` (`odin/mac/smoke.odin:362-377`):** `metalview.encode` resizes `v.quads` to `len(ui.window_commands(v.scene))` and writes `n <= len(v.quads)` quads via `bridge.project` without truncating `v.quads` to `n`. In `--smoke`, `.Caret` is the first frame with a selection so no stale selection quad can exist in `v.quads[n:]`, making the check sound as used.

---

## Review matrix (R2)

| Dimension | Status | Summary |
| --- | --- | --- |
| **Build & static checks** | **Pass** | `odin check odin/mac -vet`, `odin check odin/mac/sync -no-entry-point -vet`, `odin check odin/mac/replay`, and `mise run build:mac` (`-vet -o:speed`) all exit `0`. Clean `vendor/gekko` imports only. |
| **Lean proof & offset arithmetic** | **Pass** | `Offsets.lean` passes `.raven/raven lean prove` (`72` theorems, standard axioms only), `tests/mac_offsets_oracle/check.sh` confirms all `4,732` native ranges match Lean, and `sync/boundary_test.odin` passes exhaustively. |
| **Quint model & actual replay** | **Pass** | `input.qnt` typechecks, passes all `3/3` deterministic witness runs (covering all `7` `w_*` witnesses), passes `safe` on `100 × 60` under `.raven/raven quint test` in `6.47s`, and replays all regression, witness, and simulation traces against real `editor.Engine` + `ime.Session` + `emaki_sync` with `0` diffs and `0` leaks. |
| **Memory ownership & AppKit safety** | **Pass** | All **56/56** tests pass with `0B` leaked (`#Free == #Alloc`); `do_paste` triple-free and `update_title` UTF-8 truncation are fixed; ObjC blocks, NSString lifetimes, and autorelease pools are balanced. |
| **Rust baseline & `design.md` parity** | **Pass (non-GUI verified)** | `frames.odin` (`window.defer_frame`), `commands.odin`, `native.odin`, `host.odin`, `geometry.odin`, `file.odin`, and `smoke.odin` match `design.md` and the Rust baseline. Coordinator GUI execution of `mise run smoke:mac` remains the final runtime gate. |
