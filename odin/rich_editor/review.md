# Independent Review: `odin/rich_editor`

## Verdict

**CHANGES REQUESTED** — do not integrate or mark complete yet.

All automated gates pass on the settled tree (`odin test` 49/49 in both default and `-o:speed` with `-vet` and memory tracking, zero leaks or bad frees; `proofs/Editor.lean` proves cleanly with standard axioms only; `editor.qnt` passes `quint check`, 8/8 `_run` witnesses, 1000×60 `quint run`, and 100×60 Raven ITF replay with zero leaks/bad frees when building replay with `-vet -vet-packages:main`). Public signatures match `design.md:14-88`, and excluded features (disk IO, drawing gestures, playback controls) are cleanly absent.

However, independent verification against `design.md`, the reference Rust sources (`6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-gpui/src/kit/{rich_editor.rs, rich_editor/view.rs, input.rs}`), `odin/mac`, `odin/rich_commands`, `odin/rich_layout`, `odin/rich_paint`, and `vendor/gekko/{ime,window}` found **silent data corruption on OOM**, **broken production AppKit IME wrappers** (Escape/`cancelOperation:` broken via `doCommandBySelector:`, saved IMPs bypassed, double notifications/invalidations), **explicit-target composition divergence against `gekko/ime`**, **unchecked native range arithmetic** (with `checked_native_range` unused in production), **adapter ownership/cleanup bugs**, **missing menu actions and segment-class metadata**, and **significant acceptance-matrix test gaps**.

---

## Verification Evidence (Foreground Runs)

All checks were run in the foreground from the repository root with complete logs saved under `.raven/`.

> **Timeline note:** During review, `editor.qnt` and `replay/main.odin` were updated in the workspace (settled mtimes: `odin/rich_editor/*.odin` at `2026-12-15 06:05–06:31`, `proofs/Editor.lean` at `06:30:17`, `replay/main.odin` at `06:37:12`, `editor.qnt` and `tests/ime-copy.json` at `06:37:48`). Earlier runs on the pre-update Quint model failed `shift_drag_blur_run` and `safe` (`rejected_ok`) and hit a `paste` empty-edit history mismatch (`STATE_MISMATCH`, `.raven/rich-editor-review-v2.SwDjzmpt/raven-quint-test.log`). The table below records final runs against the settled tree.

| Check | Command | Exit | Log | Result |
| --- | --- | ---: | --- | --- |
| Odin tests (default, `-vet`, tracked) | `odin test odin/rich_editor -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review.8YbpOzg7/default` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review.8YbpOzg7/default.log` | 49/49 tests passed (597.189ms), 0 leaks, 0 bad frees |
| Odin tests (`-o:speed`, `-vet`, tracked) | `odin test odin/rich_editor -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review.8YbpOzg7/speed` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review.8YbpOzg7/speed.log` | 49/49 tests passed (250.525ms), 0 leaks, 0 bad frees |
| Lean proof + axiom audit | `.raven/raven lean prove odin/rich_editor/proofs/Editor.lean` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review.8YbpOzg7/lean.log` | `axiom audit ok` (197 declarations, 123 theorems, only `propext`/`Classical.choice`/`Quot.sound`) |
| Quint check | `.raven/raven quint check odin/rich_editor/editor.qnt` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review-v3.Off80Edt/quint-check.log` | Clean |
| Quint named witnesses (`_run$`) | `quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf .raven/rich-editor-review-v3.Off80Edt/{test}.itf.json` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review-v3.Off80Edt/quint-test.log` | 8/8 passed (all 7 required witnesses + `ime_copy_run`) |
| Quint invariant simulation | `quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review-v3.Off80Edt/quint-run.log` | 1000 samples × 60 steps, no violation |
| Replay tests (unscoped `-vet`, per `design.md:154`) | `odin test odin/rich_editor/replay -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review.8YbpOzg7/replay-tests` | `1` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review.8YbpOzg7/replay-tests.log` | Fails in `vendor/raven/quint-odin` (`replay.odin:5`, `contract.odin:23-24`, `itf.odin:338`) |
| Replay tests (`-vet -vet-packages:main`, tracked) | `odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-v3.Off80Edt/replay-tests` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review-v3.Off80Edt/replay-tests.log` | 2/2 passed (15.776ms), 0 leaks, 0 bad frees |
| Replay build (`-vet -vet-packages:main`) | `odin build odin/rich_editor/replay -vet -vet-packages:main -out:.raven/rich-editor-review-v3.Off80Edt/replay` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review-v3.Off80Edt/replay-build.log` | Clean |
| Witness ITF replay | `.raven/rich-editor-review-v3.Off80Edt/replay .raven/rich-editor-review-v3.Off80Edt/*_run.itf.json` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review-v3.Off80Edt/replay-runs.log` | `Replayed 8 traces (rich_editor) leaks=0 bad_frees=0` |
| Raven Quint ITF replay | `RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345` | `0` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review-v3.Off80Edt/raven-quint-test.log` | `Replayed 100 traces (rich_editor) leaks=0 bad_frees=0` |
| Replay on `odin/rich_editor/tests/ime-copy.json` | `.raven/rich-editor-review-v3.Off80Edt/replay odin/rich_editor/tests/ime-copy.json` | `1` | `/Users/taco/gits/tacogips/emaki/.raven/rich-editor-review-v3.Off80Edt/replay-reg.log` | `PARSE / Bad_Trace: trace must be a JSON object` (not ITF format) |

---

## Actionable Findings

### High Severity (Blocking)

#### 1. Silent data corruption on allocation failure in `strings.clone`
- **Locations:** `odin/rich_editor/compose.odin:34` (`accept_composition`), `odin/rich_editor/compose.odin:170` (`ime_commit`), `odin/rich_editor/dispatch.odin:515` (`paste`), `odin/rich_editor/native.odin:191` (`begin_native`)
- **Contract violated:** `design.md:101, 112, 140` (*"Failed clipboard access or invalid UTF-8 leaves commands unchanged"*, *"On failed acceptance retain the original and cancel preview"*)
- **Problem:** `strings.clone` uses `#optional_allocator_error`; discarding its error returns `""` on OOM:
  1. In `accept_composition:34` and `ime_commit:170`, OOM produces `payload == ""` / `saved == ""`. The code then calls `discard_preview(p)` and passes `""` to `rc.replace_ime(&p.cmds, target, "", .Commit)` — **silently deleting `orig` and returning `Error.None`** instead of failing with `Error.Allocation` and retaining the original.
  2. In `paste:515`, OOM produces `owned == ""` and calls `insert_text(p, "", r)` — **silently deleting the active selection and returning `Error.None`** instead of leaving commands unchanged with `Error.Allocation`.
  3. In `begin_native:191`, OOM sets `b.payload = ""`, so `bridge_changed` forwards an empty string to `Panel` while `ime.Session` inserted the real text.
  4. `allocation_failure_is_clean` (`headless_test.odin:539-560`) only checked for memory leaks, so none of these silent corruptions were caught.
- **Fix:** Capture `(s, aerr) := strings.clone(...)` at all four sites. On `aerr != nil`: return `.Allocation` before mutating `&p.cmds` (cancelling preview cleanly in `accept_composition`/`ime_commit` so the original committed document is retained, and returning `.Allocation` from `begin_native`). Add OOM tests asserting document preservation and `Error.Allocation`.

#### 2. Production AppKit wrappers break `cancelOperation:` via `doCommandBySelector:`, bypass saved IMPs, and double-notify/double-invalidate
- **Locations:** `odin/rich_editor/window.odin:749-826` (`wrap_do_command`, `wrap_cancel`, `wrap_insert`, `wrap_mark`, `wrap_unmark`), `odin/rich_editor/window.odin:181-194` (`settle`), `odin/rich_editor/window.odin:239-241`, `odin/rich_editor/native.odin:281-286` (`end_native`)
- **Contract violated:** `design.md:98, 108, 112`; reference `odin/mac/native.odin:107-193`, `vendor/gekko/ime/appkit.odin:300-308`
- **Problem:**
  1. **Broken Escape/IME cancel in production:** `wrap_do_command:758` hardcodes `is_cancel = false` (`bridge_do_command(&h.bridge, rawptr(command), false)`) instead of calling `saved.do_command` or checking `command == intrinsics.objc_find_selector("cancelOperation:")` (as `vendor/gekko/ime/appkit.odin:306` does). When macOS `interpretKeyEvents:` delivers Escape via `doCommandBySelector:@selector(cancelOperation:)`, `ime.command` does not cancel composition and `selector_event("cancelOperation:")` returns `false`, so composition is never cancelled.
  2. **Saved IMPs bypassed:** `wrap_do_command`, `wrap_cancel`, `wrap_insert`, `wrap_mark`, and `wrap_unmark` save the original IMPs in `install_class` (`window.odin:883-892`) but never invoke them when `h != nil` (contradicting `design.md:108` and `native.odin:15`). In `wrap_insert:787` and `wrap_mark:806`, `ns_to_utf8` failures return silently without updating `session.last` or reporting error.
  3. **Duplicate notifications and invalidations:** `host_init` wires `h.bridge.notify = bridge_notify` and `h.bridge.invalidate = bridge_invalidate`, so `end_native` (`native.odin:281-286`) calls `invalidate_input(h)` and `client.notify(r)`. Every `wrap_*` then immediately calls `settle(h, r)` (`window.odin:759, 773, 792, 811, 825`), invoking `invalidate_input(h)` and `client.notify(r)` a **second time** for the same event.
- **Fix:** Check `command == intrinsics.objc_find_selector("cancelOperation:")` (or wrap and invoke `saved.*` around `begin_native`/`end_native` as in `odin/mac/native.odin`). Eliminate the duplicate `notify`/`invalidate_input` call path so each native transaction settles, invalidates, and notifies `client.notify` once. Add tests exercising the wrapper/command dispatch path including `doCommandBySelector:@selector(cancelOperation:)`.

#### 3. Explicit replacement inside active composition violates `design.md:110` and triggers `consistent(b)` failure / cancellation
- **Locations:** `odin/rich_editor/compose.odin:127-149` (`ime_mark`), `odin/rich_editor/native.odin:223-228` (`consistent`)
- **Contract violated:** `design.md:110` (*"For explicit replacements inside that interval splice into its current payload and track the resulting interval separately from the new mark."*), `vendor/gekko/ime/session.odin:448-462`
- **Problem:** When `ev.target` lies inside `p.comp.ins`, `compose.odin:132-139` splices `ev.text` into the whole `comp.ins` payload and calls `replace_interval(p, payload, rel, r)`:
  1. `p.preview`'s marked range becomes the entire `comp.ins` span instead of `[ta, ta + len(ev.text))`.
  2. If `ev.text == ""` deletes a sub-range while leaving `payload` non-empty, `Panel` stays composing whereas `gekko/ime` (`session.odin:448-458`) ends the composition (`has_mark = false`).
  3. If `ev.relative` is absent, `Panel` puts the caret at the end of `comp.ins` instead of `ta + len(ev.text)`.
  4. When driven through `bridge_mark`, `gekko/ime` sets `mark_lo = a, mark_hi = a + p`, while `consistent(b)` (`native.odin:225`) checks `v.mark_lo == ins.from - base && v.mark_hi == ins.to - base`. They disagree, so `end_native` runs `repair(b)` and **cancels the composition**.
- **Fix:** Keep `p.comp.ins` as the total preview replacement span of `p.comp.orig`, but apply explicit sub-range `.Mark` directly to `p.preview` at `ev.target` so `p.preview.mark` tracks only `[ta, ta + len(ev.text))` (and ends/accepts composition when `len(ev.text) == 0`). Update `consistent(b)` to compare `v.mark_lo..v.mark_hi` against `p.preview.mark`, not `p.comp.ins`. Update `explicit_mark_targets` (`headless_test.odin:399-414`) and add a `bridge_mark` test in `ime_test.odin`.

#### 4. Unchecked native range arithmetic and missing validation in multiline `bridge_insert` (`checked_native_range` is unused)
- **Locations:** `odin/rich_editor/native.odin:291-296` (`target_of`), `odin/rich_editor/native.odin:300-324` (`bridge_changed`), `odin/rich_editor/native.odin:461-477` (`bridge_insert`), `odin/rich_editor/offsets.odin:43-60` (`checked_native_range`)
- **Contract violated:** `design.md:106, 108` (*"Check NSNotFound before adding location and length, reject wrap and invalid native scalar cuts... Reject explicit native ranges outside the projection... verify unchanged prefix and suffix in the changed hook"*)
- **Problem:**
  1. `checked_native_range` in `offsets.odin:43` is never called by any production code — only by tests.
  2. `target_of` (`native.odin:295`) computes `b.base_units + b.repl.location` and `b.base_units + b.repl.location + b.repl.length` without overflow checks.
  3. Multiline `bridge_insert` (`native.odin:462-477`) skips both `begin_native` and `ime.insert_text`, so `repl` is never validated by `ime.resolve_range` or `checked_native_range`. An explicit `repl` outside the projection, inside a surrogate pair, or wrapping `uint` is silently accepted or overflows instead of returning `.Invalid_Range`.
  4. `bridge_changed` (`native.odin:300-324`) ignores its `old` and `new` `ime.View` arguments and does not verify unchanged prefix and suffix (`design.md:108`).
- **Fix:** Validate explicit `repl` against `projection_text(rc.text(owner(b.panel)), b.proj)` via `checked_native_range` (including in multiline `bridge_insert`), guard `b.base_units + loc` / `+ end` against `max(uint)` overflow, and verify unchanged prefix/suffix of `old`/`new` in `bridge_changed`.

#### 5. Adapter ownership, `bridge_init` leak on attach failure, and unchecked `resolve_composition` / `lose_focus` errors
- **Locations:** `odin/rich_editor/window.odin:91-132` (`run_window`), `odin/rich_editor/window.odin:233-247` (`host_init`), `odin/rich_editor/dispatch.odin:66, 114, 122, 130, 175-179, 350-442, 563`, `odin/rich_editor/layout.odin:91` (`lose_focus`)
- **Contract violated:** `design.md:93, 112` (*"Destroy is repeatable and refuses active adapter or callback use... Reject reentrant mutation with Busy"*, *"On failed acceptance retain the original and cancel preview"*)
- **Problem:**
  1. `run_window` does not reject `p.busy != 0` at entry and does not hold an active-adapter flag/pin on `Panel`. Because `client.viewport` (`window.odin:204`) and `client.notify` (`window.odin:193`, `native.odin:285`) run with `p.busy == 0`, calling `destroy(p)` from a client callback succeeds and frees `p` while `Host` still holds `h.panel = p`. Also, `if p.busy == 0 { free(h, p.allocator) }` (`window.odin:128`) leaks `h` if `p.busy != 0`.
  2. In `host_init:233-247`, if `ime.attach` fails after `bridge_init` succeeds, `host_init` returns `false` before `h.up += {.Session}`. `host_close` only destroys the bridge when `.Session in h.up`, leaking `b.queue` and `b.session`.
  3. Every caller of `resolve_composition(p, r)` in `dispatch.odin` ignores `r.err != .None` and proceeds to run the subsequent edit/undo/cut/paste/pointer action on the restored original `&p.cmds` even when composition acceptance failed.
  4. `lose_focus` (`layout.odin:91`) discards the `Error` returned by `accept_composition(p, r, true)`.
- **Fix:** Track an active-adapter count on `Panel` (checked by `run_window` and `destroy`, returning `.Busy`), track bridge init separately from view attachment in `Up_Item` (or destroy `&h.bridge` on `ime.attach` failure), abort dispatch immediately when `resolve_composition` fails, and propagate `accept_composition`'s error in `lose_focus`.

---

### Medium Severity

#### 6. Missing menu responder actions, incomplete Readline selector routing, and cross-line IME cancel loss
- **Locations:** `odin/rich_editor/window.odin:875-900` (`install_class`), `odin/rich_editor/native.odin:176-185, 339-386`
- **Contract violated:** `design.md:99, 108, 112`; reference `odin/mac/native.odin:262-303, 347-354`
- **Problem:**
  1. `install_class` installs no AppKit responder actions (`copy:`, `cut:`, `paste:`, `selectAll:`, `undo:`, `redo:`), so Edit menu actions are unhandled in `run_window`.
  2. `selector_event` (`native.odin:339-386`) omits macOS Readline Shift-extension selectors (`moveBackwardAndModifySelection:`, `moveForwardAndModifySelection:`, `moveToBeginningOfParagraphAndModifySelection:`, `moveToEndOfParagraphAndModifySelection:`, `moveToLeftEndOfLineAndModifySelection:`, `moveToRightEndOfLineAndModifySelection:`). Additionally, because `window.odin` does not wrap `keyDown:`, `Ctrl+W` and `Ctrl+U` (not bound by default macOS AppKit keybindings) do not reach `dispatch` in `run_window`.
  3. Cross-line implicit `bridge_mark` (`native.odin:176-185`) immediately deletes the cross-line selection via `backspace` before marking (ignoring `r.err != .None`), which both inserts an extra undo entry (`implementation.md:31`) and permanently destroys the original selection if the user cancels the mark. Cross-line implicit single-line `bridge_insert` is unhandled by `begin_native`, causing a `consistent(b)` failure and `repair(b)` cycle on every cross-line typing replacement.
- **Fix:** Register responder actions in `install_class`, complete the Readline selector table (and intercept Ctrl+W/Ctrl+U or wrap `keyDown:`), and route cross-line implicit marks/commits without pre-deleting committed text before acceptance.

#### 7. Missing `Paint_Meta.classes`, approximate `bridge_caret` `actual_hi`, and unvalidated float fields in `Style`/`rect_ok`
- **Locations:** `odin/rich_editor/frame.odin:42`, `odin/rich_editor/native.odin:417`, `odin/rich_editor/panel.odin:197-204, 329, 375`, `odin/rich_editor/layout.odin:16-18`
- **Contract violated:** `design.md:97, 118, 119`
- **Problem:**
  1. `frame.odin:42` leaves `Paint_Meta.classes` empty (`implementation.md:33`), so sized/justified text fragments are never classified for phase-3b painting (`design.md:119`).
  2. `bridge_caret:417` always returns the requested `hi` as `actual_hi` even when `bounds_for_range` returned only the first visible wrapped row or clipped fragment (`design.md:118`). Also, `b.proj.to` is only refreshed in `bridge_sync` after `end_native`, so a `bridge_caret` callback invoked mid-delivery rejects offsets beyond the old `proj.to`.
  3. `style_ok` (`panel.odin:197-204`) does not validate `foreground`, `caret`, `composition`, or `gutter` floats. A `NaN` in any of those fields passes `configure`, after which `snapshot_equal` (`a.style == b.style`, `panel.odin:329`) evaluates `NaN == NaN` -> `false` forever, making `is_current(p)` permanently `false`. Similarly, `rect_ok` (`layout.odin:16-18`) does not bound `r.x`/`r.y` against `f32` overflow in `window_origin`.
  4. When `viewport.clip` is strictly smaller than `viewport.bounds`, `bounds_for_range` (`panel.odin:383-387`) queries only the first row visible in `bounds` and then intersects with `p.text_clip`, which can miss a visible second row if the first row lies outside `viewport.clip`.
- **Fix:** Derive `Segment_Class` entries in `prepare` (or obtain an explicit contract amendment), compute `actual_hi` from the matched first visible `Ime_Row`/fragment, validate all float fields in `style_ok` and coordinate magnitudes in `rect_ok`, and update `b.proj.to` before callbacks can observe the new text.

#### 8. Error results spuriously invalidate layout (`dispatch.odin:161`) and `lose_focus` misreports `selection_changed`
- **Locations:** `odin/rich_editor/dispatch.odin:161-164`, `odin/rich_editor/dispatch.odin:128-135`, `odin/rich_editor/layout.odin:94`
- **Contract violated:** `design.md:98, 100, 116`
- **Problem:**
  1. `dispatch.odin:161` triggers `bump(p)` and `r.redraw = true` whenever `r.err != .None`. Purely rejected or failed no-op operations (e.g., failed clipboard Copy/Paste, `.Select` with `!target.present`, `.Scroll` with `dy = NaN`) advance `generation`, set `dirty = true`, and invalidate a current layout (`p.built = false`) despite zero visual change. (Note: `editor.qnt:295, 307, 317` currently mirrors this behavior.)
  2. `lose_focus` (`layout.odin:94`) unconditionally sets `r.selection_changed = true` even when directed endpoints did not change (`design.md:98`).
  3. `.Insert_Element` (`dispatch.odin:128-135`) does not reset `p.has_pref = false` after moving the caret past U+FFFC (`design.md:100`).
- **Fix:** Remove `r.err != .None` from `dispatch.odin:161` (and update `editor.qnt` accordingly), set `r.selection_changed` in `configure` by comparing directed endpoints before/after `lose_focus`, and clear `p.has_pref = false` in `.Insert_Element`.

#### 9. Proof, Quint, and Replay correspondence gaps
- **Locations:** `odin/rich_editor/proofs/Editor.lean`, `odin/rich_editor/replay/main.odin:254-256, 492, 510-555`, `odin/rich_editor/design.md:154-155`, `odin/rich_editor/tests/ime-copy.json`
- **Contract violated:** `design.md:125, 129, 154-155`
- **Problem:**
  1. `proofs/Editor.lean` proves byte-floor existence/greatest/uniqueness (`bFloor_isPref`, `bFloor_greatest`, `bFloor_unique`) and round-trips (`b2u_u2b`, `u2b_b2u`), but omits the symmetric UTF-16 unit-floor theorems (`IsPrefU`, `uFloor_isPref`, `uFloor_greatest`, `uFloor_unique`), `bFloor_mono`/`uFloor_mono`, and explicit 64-bit machine-width preconditions on the projection/edit theorems (`design.md:125`).
  2. `replay/main.odin` directly accesses internal `Panel` fields (`p.cmds`, `p.preview`, `p.comp`, `p.scroll_y`, `p.focused`, `p.dragging`, `p.reveal`) from `package main` instead of exercising `re.selected_range`, `re.marked_range`, and `re.length_utf16` (`design.md:129` explicitly requires comparing UTF-16 ranges). It also checks only `frame_finished(...) == .Invalid` (`replay/main.odin:492`), not `.Stale` vs `.None`.
  3. `design.md:154-155` runs `odin test`/`odin build` on `odin/rich_editor/replay` with unscoped `-vet`, which fails in `vendor/raven/quint-odin` (`EXIT=1`). Passing `-vet -vet-packages:main` (matching `mise.toml`) passes cleanly.
  4. `odin/rich_editor/tests/ime-copy.json` is a bare JSON action array rather than an ITF trace, so `replay` rejects it with `PARSE`.
- **Fix:** Add the symmetric `uFloor` uniqueness/monotonicity theorems and explicit width bounds in `Editor.lean`; assert `re.selected_range`, `re.marked_range`, `re.length_utf16`, and `frame_finished` `.Stale`/`.None` in `replay/main.odin`; update `design.md:154-155` to `-vet -vet-packages:main`; store a valid ITF regression trace (or remove the non-ITF file) under `tests/`.

#### 10. Acceptance-matrix test gaps
- **Locations:** `odin/rich_editor/headless_test.odin`, `odin/rich_editor/ime_test.odin`, `odin/rich_editor/gpu_test.odin`, `odin/rich_editor/lifecycle_test.odin`
- **Contract violated:** `design.md:133-140`
- **Missing coverage:**
  - **Rich undo/redo:** No test checks that undo/redo restores rich spans and marker IDs, or that cut reports deletion failure even when clipboard write succeeded.
  - **Pointer & media hits:** No test clicks a visible media marker (`media_hit`) or Shift-drags across soft-wrapped rows.
  - **Stale geometry:** `stale_geometry_misses` does not test misses after `unmark`, failed reflow, or identical-revision preview changes.
  - **Metal 1×/2× with gutter, scroll, and poisoned encode:** No test enables `style.gutter` or checks inverse hits with `scroll_y > 0` + gutter. `Media_Log.failed` is defined in `gpu_test.odin:356` but never set to `true`, leaving poisoned-frame encoding untested.
  - **IME & native edge cases:** No test exercises explicit `repl` inside active mark through `bridge_mark`, multiline `bridge_insert` with explicit `repl` (valid/invalid/overflowing), cross-line IME mark/commit/cancel, or session repair failure (`b.dead = true`, `panel.input_dead = true`).
  - **Window adapter & real reentrancy:** `window.odin` (`install_class`, `wrap_*`, `key_equivalent`, `host_draw`, `drain_slots`, `reconcile`, `host_close`) has zero tests, and `reentrant_and_closed` manually sets `f.p.busy = 1` instead of testing real reentrant calls from `Clipboard`/`Client` callbacks.
- **Fix:** Add targeted tests for each missing acceptance-matrix row above.

---

### Low Severity / Docs & Cleanup

#### 11. Stale/inaccurate docs, dead helpers, and `vim` dependency
- **Locations:** `odin/rich_editor/implementation.md:3-6, 22, 34-37`, `odin/rich_editor/tests.md:3-8, 43`, `odin/rich_editor/dispatch.odin:9`, `odin/rich_editor/layout.odin:231`, `odin/rich_editor/window.odin:232, 383-392`
- **Details:**
  - `implementation.md:3-6` and `tests.md:3-8` still report everything as uncompiled/not run; `implementation.md:22` inaccurately states that `proofs/Editor.lean` proves composition restoration, scroll/reveal bounds, and slot accounting (it covers offsets, selection, and projection only).
  - `implementation.md:34-37` and `tests.md:43` cite a nonexistent `fmt.eprintln` in `frame.odin` and describe `import vim "../vim"` in `dispatch.odin` as an unused foreign edit. In reality `dispatch.odin:286, 295, 299` uses `vim.is_white_space`/`vim.is_word_char` (which match Rust's Unicode word/whitespace tables), though importing `../vim` is unlisted in `design.md:3, 5`.
  - Dead/redundant code: `floor_to_i32` (`layout.odin:231`) is unused; `window.odin:232` sets `h.bridge.clipboard` immediately before `bridge_init` zeroes `h.bridge`.
  - In `window.odin:383-392` and `350-359`, if `rp.submit` returns an error, `hs.has_frame` is cleared without aborting `hs.frame`, leaving the painter pinned on close.
