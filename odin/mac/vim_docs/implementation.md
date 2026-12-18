# Opt-in Vim for the macOS Metal editor: implementation

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Status: **written, not compiled or run.** The worker shell could not execute `mise`, `odin`, `lean` or `quint` (every invocation was refused for approval), so none of the checks in `tests.md` has run. Everything below was produced with Read, Write and Edit only. Treat all of it as unverified until the coordinator runs the commands listed in `tests.md`.

Scope followed: only `odin/mac` and `odin/metalview` were edited, and the reports only in `odin/mac/vim_docs`. `odin/editor`, `odin/vim`, `vendor/gekko`, `mise.toml`, every existing report and every other workflow's files are untouched. No git writes, network, dependency changes or GUI launches.

## What was added

### `odin/mac/vim_route/` (new package `vim_route`, darwin)

Pure policy over value inputs plus one engine call. No AppKit, filesystem, pasteboard or GPU effect. Both the application and the Quint replay call it.

| Procedure | Role |
| --- | --- |
| `decide(Facts) -> Route` | One owner per delivery: `Ignore`, `Shortcut`, `Gekko`, `Engine`. Mirrors `proofs/VimRoute.lean`. Disabled Vim always returns `Gekko`, so ordinary input is unchanged. |
| `decode_modal(Key_Event)` | NSEvent facts to the controller vocabulary. Uses flags and `charactersIgnoringModifiers`; Escape (key code 53, `\x1b`), Ctrl-[ (by letter or by control byte), Ctrl letters recovered from control bytes, Return and keypad Enter to `enter`, Delete to `backspace`. Forward delete, arrows and function keys (U+F700 to U+F8FF), Tab, empty, malformed, multi-scalar, Option and Command input are `Unmapped` and never truncated. |
| `read_only_allows` | Conservative allowlist over mode, prompt and the last pending byte. |
| `dispatch_key` | One `editor.engine_handle_vim_key`. Records revision, selection, mode and shape by value, classifies undo/redo restore from the matching `Reset` transition, classifies Ex immediately and copies the bounded diagnostic out of the borrowed Ex strings. Never replays. |
| `classify_ex` / `ex_message` | Argument-free `:w` and `:write` save; a write on a read-only document and every other name, argument or forced form is an explicit bounded UTF-8 diagnostic, no IO and no quit. Numeric jumps and `:noh` are controller effects and never reach the host. |
| `settle` | `msync.after_restore` for a restore, `msync.resync` for other revision or selection changes, nothing otherwise. |
| `deliver` | decide, decode, finish a stale mark, dispatch, settle. Shortcut and Gekko are callbacks, so replay supplies spies. |
| `status_text` | `:text`, `/text`, `?text` or `-- LABEL --`, then pending and message, from a fresh snapshot; a long prompt keeps its tail; cuts only at scalar boundaries. |

### `odin/mac` host changes

* `main.odin`: `emaki [--vim] [[--] PATH]`, `--smoke-vim`. `--vim` is accepted only first and at most once; mixed smoke forms, duplicate flags, empty or extra paths and unknown switches are rejected before any IO, and a rejection carries no `vim`, `smoke_vim` or `path`. `cfg.vim_enabled` is set before either file or scratch initialization. Default is off. `smoke_verdict` additionally requires the Vim script to have reached `Finish` with at least one delivered key.
* `native.odin`: typed `keyDown:` wrapper (`wrap_key_down`) installed after `ime.install`. The saved set is gathered locally and published only on full success. Disabled Vim and unbound views forward to the saved Gekko IMP exactly as before. `shortcut_request` is the single Command mapping, shared by `performKeyEquivalent:` and by the Shortcut route. `text_permitted` gates `wrap_insert` and `wrap_mark` on live window, scene focus, session health and `engine_allows_text_input`; unmark and cancel stay allowed so a mark can always be finished.
* `vim_native.odin`: `vim_key_down` (whole-delivery `in_key` guard separate from `in_command`, `sync.in_native`, `sync.in_hook` and Gekko's own busy counter), event reads, spies-free production callbacks for Shortcut, Gekko and mark finishing, Ex handling (`:w` goes through `run_command(.Save)`, which reuses `do_save`), `vim_refresh_status`, `vim_blur`.
* `commands.odin`: `command_permitted` is the central authority before any clipboard, disk or document effect. Read-only refuses Insert_Tab, Delete_*, Newline, Cut, Paste, Undo, Redo and Save from every source. With Vim on, text selectors queued by the text system are refused while the controller forbids text; explicit Command shortcuts keep their writable semantics. `flush_pending` passes `from_selector = true`. `after_engine_change` and restore settle refresh the Vim status.
* `host.odin`: new fields (`in_key`, `blur_deferred`, Vim status segment, `vim_blocked`, `smoke_vim`, `vsmoke`); the window title gets the Vim segment before the transient host status; `host_focus(false)` and a scene-focus loss in `host_pointer` call `vim_blur`. `Frame_Meta` records the engine shape and the shaped caret quad.
* `frames.odin`: records those two in each frame's metadata.
* `smoke.odin`, `vim_smoke.odin`: `--smoke-vim` reuses the `.Smoke` mode (nonactivating window, one 10 s deadline, no file or pasteboard IO) with a distinct script, delivering real `keyDown:` events to the production view class. Text that Gekko would take from the keyboard layout is injected with native `insertText:`/`setMarkedText:`, so the run does not depend on the input source.

### `odin/metalview` changes

* `view.odin`: `Frame_Stamp` gains `shape` and `vim_on`; the `View` records the last shaped caret quad.
* `frame.odin`: `current_stamp` fills them, so a shape-only transition makes geometry stale and forces a prepare at an unchanged revision; `encode` calls `apply_caret_shape` after projection.
* `caret_shape.odin`: reshapes the single caret quad of the scene adapter in place (Bar 2 pt, Block 0.6 of the font size, Underline a 2 pt strip at the bottom of the row band) and clamps it to the content. Disabled Vim leaves the scene bar untouched, so there is one paint source and never a second caret. Note: this file was edited on disk by someone else after I wrote it (it now also checks `caret_visible` and a collapsed selection, and replaces the clip with the content rectangle because the bridge tightens each quad's clip to the original ink). I did not revert that change.

### Proof, model, replay

* `proofs/VimRoute.lean`: exhaustive case proofs (all 1024 fact vectors) of exclusive ownership, nil-event inertness, disabled-is-Gekko, Command-is-Shortcut, Command exclusion from the engine and Gekko, marked-Escape deferral, idle-Escape capture, forbidden-text-is-engine, fatal facts ignore, text-callback permission, the read-only edit/ctrl/Insert closure, Ex save eligibility and shape-implies-damage. No `sorry`, `admit` or axiom.
* `vim_route.qnt`: module `vim_route`, invariant `safe` (15 independent invariants over `pre`, recorded inputs and observed deltas), `never_*` reachability witnesses, init recorded as `iv`, `ir`, `ifo`, `iln` so the replay builds its fixture from inputs.
* `vim_replay/main.odin`: Quint Driver over a fresh real engine, `msync` and `ime.Session`; calls `vim_route.deliver` with spies for the host effects; compares every modeled field of `st` and the retained `pre`, plus route, owner counts, denial and damage, at init and every step; rejects unknown or malformed rows; the caret column is compared only while the model says it is predicted.

## Behavior decisions

* Command beats everything for a live Vim editor and is never forwarded to Vim or synthesized as text. Unknown Command combinations stay with AppKit.
* A marked Escape never changes the Vim mode in that delivery; the input method owns it.
* An idle Escape or Ctrl-[ always reaches the engine, in Insert (with the controller's cursor step-back) and in prompts.
* Anything unmapped in a text-forbidden state is swallowed: no second owner, no AppKit fallback.
* Read-only never simulates denial by applying and undoing. The allowlist denies before the reducer; with populated history the bytes, revision and both stacks are identical afterwards.
* Blur finishes a mark once, clears the count, the prefix and operator-pending (prompt, visual anchor and Insert survive), cancels drag capture, redraws, and calls `discardMarkedText` on the input context after a host-forced mark end.

## Contract gaps found against the current editor, vim and Gekko APIs

These are reported, not worked around by editing the owning packages.

1. `engine_handle_vim_key` has no preview or effect tag, so a read-only guard must be a host-side allowlist that mirrors the controller's key semantics. A new controller command would be undetected until the allowlist is reviewed (it fails closed). An upstream authorization hook would remove the coupling.
2. The engine permits history restore while read-only, so the host enforces it (`command_permitted`, the Vim allowlist). Direct engine users would not be protected.
3. `Frame_Stamp` had no shape, and the scene adapter paints a fixed bar. Handled in metalview, but the caret reshape relies on identifying the one quad of the caret colour and width; a scene change that adds another caret-coloured quad of that width would confuse it.
4. Gekko's `imp_key_down` pins only its own interpretation. The host guard `in_key` is independent, but a hook changed after the fact cannot veto a session mutation already begun.
5. The saved IMP table is process-global and written once by `install_class`; a second installed class would share it (current single-class assumption kept).
6. `AppKit` provides no composition identifier, so a delayed commit arriving after permission returns cannot be told apart from a fresh one; the gate rejects only while text is forbidden.
7. The model cannot predict the selection an undo or redo restores, so the replay does not compare the caret column after a restore (`ck`).
8. Whether consecutive `Input_Paste` edits form separate history entries is assumed (`document` showed no coalescing); the replay's typed insertions and the model's history stacks depend on it.

## Not done / limits

* No runtime toggle UI, formatter or new file commands (out of scope by design).
* Real IME contents are not in the Quint model: the mark is a Boolean fact. Mark text, commit, cancel and rollback are covered by the smoke script and the native tests, not by the replay.
* Two-instance isolation of the native class and the unfocused-gutter blur are not covered by an automated test.
* `mise.toml` was not edited. Registration of the new test targets belongs to the coordinator.

## Round 2: independent review findings 1-8

Not compiled or run by this worker (the shell required approval and was unavailable); the coordinator must run the commands in `tests.md`.

| Finding | Change | Regression test |
| --- | --- | --- |
| 1 Block caret hides glyph | `metalview/caret_shape.odin`: a `.Block` caret quad alpha is capped at `VIM_BLOCK_ALPHA` (0.35); Bar and Underline stay opaque. | `block_caret_stays_translucent` |
| 2 Blur paths | New `vim_end_mark` (finish once, then `discardMarkedText` for Vim hosts outside smoke, with `sync.in_native` set as the callback guard) is used by `focus_lost` (window deactivation), the pointer-down mark finish and `vim_blur`. `host_focus(false)` while `in_key` sets `focus_deferred`/`blur_deferred`; `vim_key_down` runs `focus_lost` after the delivery unwinds. | native test "deactivation deferred while in_key" |
| 3 Status and nil event | `live` now requires `has_event`; a non-empty status is cleared with `set_status(h, "")` so the title refreshes. | native test: nil `keyDown:` keeps status, next `l` clears it |
| 4 Event decoding | `vim_read_event` uses `ime.ns_to_utf8` (explicit length, strict) and frees the copy after delivery; a failed conversion leaves `chars` empty. `decode_modal` maps Return, keypad Enter and Backspace only without Option, Command or Control, and Command-Escape is `Unmapped`. | `test_decode_modal_modified_keycodes`, extended boundaries test |
| 5 `performKeyEquivalent:` | New `key_equivalent_allowed`: not failed, session alive, not in `in_key`/`in_command`/native/hook; with Vim also active and focused. Otherwise the event falls to the superclass. | native test gating block |
| 6 Caret clipping | `caret_quad_index` accepts `0 < width <= caret_width`; `.Underline` uses the unclipped row height from the heightmap so a bottom-cut row paints no strip; `#+build darwin` added. | `caret_found_when_clipped_at_right_edge`, `underline_is_clipped_on_bottom_cut_row` |
| 7 Docs | Fixed the two `odin check` flags in `tests.md`. Remaining acceptance rows (IME mark/commit on `a😀b`, filesystem `:w`, OOM recovery, two-host isolation, `Frame_Stamp` staleness) are still open. | |
| 8 Minor | `do_paste` calls `vim_refresh_status`; `read_only_replace_closed` theorem added; `needs_damage` is documented in the Lean file as a deliberate under-approximation of the host's unconditional damage. Smoke step-name shift and the Block width check in `vim_smoke.odin` are left untouched to preserve the coordinator's harness. | |
