# Opt-in Vim for the macOS Metal editor

Design review against the current checkout, Odin dev-2026-12. This phase writes only this file. The invariants below are proposed acceptance criteria checked against source contracts. Implementation, proof, replay and native verification remain pending.

## Scope and ownership

* `odin/mac` owns CLI policy, the local Objective-C wrapper, focus, text-client synchronization, shortcut and Ex execution, visible status, damage and smoke orchestration. Put the routing decision and engine dispatch in an importable `odin/mac/vim_route` package with value inputs and explicit results. Both the application and replay must call it. Keep AppKit, filesystem, pasteboard and GPU effects in the host.
* `odin/metalview` owns caret geometry, paint and freshness. Keep the existing scene adapter, measured rows, syntax cache and frame completion protocol. The engine remains the sole owner of document, directed selection, history, composition metadata and Vim controller. Gekko owns event interpretation, native ranges and provisional session storage. Existing mac/sync owns projection and rollback.
* Leave editor, vim, Gekko, other workflows, current reports, dependencies and mise.toml untouched. Later reports belong only alongside this file as implementation.md, tests.md and review.md. The coordinator owns task registration, full-suite execution and window runs. No runtime toggle UI, second key interpreter, separate undo stack, formatter or new file commands.

## Behavioral reference and contract gaps

Under `.raven/emaki-baseline/crates`, emaki-gpui/src/kit/code_editor.rs (`key_down_command`), input.rs (`map_keystroke`), code_editor/dispatch.rs and vim_tests.rs establish Command priority, non-Command Escape and Ctrl-[, marked Escape deferral, live engine permission on both text callbacks and single ownership of printable input. Modal dispatch stops propagation even if the reducer reports false. vim_status.rs and text_element.rs supply prompt precedence and empty-selection cursor geometry. Compare emaki-core/src/editor.rs with odin/editor/editor.odin, vim_design.md and odin/vim/vim.odin at integration time.

| Current contract | Host consequence |
| --- | --- |
| Config.vim_enabled defaults false. engine_vim_enabled, engine_allows_text_input, engine_vim_snapshot, engine_cursor_shape and engine_on_blur exist. | Query live state for each decision. Insert and Replace allow text only while writable and outside a prompt. Replace has a shape and permission contract. Do not invent a binding to enter it. |
| engine_handle_vim_key returns consumed, ex, has_ex, err after applying the effect. There is no public preview or effect tag. | Never replay an edit. Compare revision and the matching document transition for restore. Borrowed Ex and snapshot strings expire on mutation. Classify immediately and copy anything retained. |
| The engine permits history restore while read-only. Even a byte-identical Replace can advance revision. | Enforce stronger host protection before dispatch. Recheck the protected key set against each controller revision. An upstream effect authorization hook would remove this coupling. |
| A modal transition may change neither revision nor selection. The scene adapter emits a fixed bar. Frame_Stamp lacks shape. | Explicitly dirty modal presentation and track shape. Requesting a draw alone can reuse stale geometry. |
| Gekko ime.install supplies keyDown: and pins only its own interpretation. The mac wrappers currently interpose text mutations and selectors. | Add local interception and an independent host dispatch guard. A changed hook is too late to veto a session mutation. |
| GPUI handles format. The native host has do_save and no formatter. | Support argument-free :w and :write through the existing save path. Report all other returned Ex commands or arguments explicitly. |

## Reviewed routing invariants

**One owner per delivery.** Define the route from pre-event facts. The outcome is ignore, host shortcut, saved Gekko keyDown, or engine key. At most one of the last three executes. A returned Ex is a continuation of the engine call. Consumption, errors, nil native strings and unrecognized modal keys never trigger a second route. A repeat is another delivery except for the existing held-save suppression.

Parse `emaki [--vim] [[--] PATH]` with the existing scratch default and literal path escape. Set cfg.vim_enabled before either file or scratch initialization. Keep standalone --smoke unchanged. Standalone --smoke-vim uses the same .Smoke mode with Vim enabled and a distinct script. Reject duplicate flags, mixed smoke forms, empty or extra paths and unknown switches before opening anything.

In native.odin install the typed C keyDown: (v@:@) wrapper after ime.install on the fresh Text_Client subclass. Save the local original IMP, verify successful installation and leave superclasses untouched. Publish a complete set of saved methods only on success. Respect the current single installed class assumption or scope saved IMPs by class if tests install multiple classes. Resolve each receiver through host_of and restore its Odin context. Keep host, engine, sync, session and view at stable addresses through dispatch. Detach only after unwinding, before destruction.

| Priority | Action |
| --- | --- |
| Detached, nil event, dead/failed, nested key, busy native hook or command | Return inertly. No queued replay. An inactive or unfocused editor cannot receive document typing or modal keys. Preserve the existing menu/responder chain. |
| Command modifier | Keep performKeyEquivalent: and req_of_shortcut authoritative, including Shift-Z, arrows and Save repeat policy. Returning true ends AppKit delivery. Use the same mapping for direct keyDown: when no equivalent handled it. Unknown combinations stay with AppKit, never Vim or synthesized text. Do not post or redispatch the event. |
| Live mark with permission | Forward once to the saved IMP, including Escape and Ctrl-[. Let the input method own cancellation or commit. A marked escape never changes Vim mode in that delivery. |
| Enabled, idle, Escape or Ctrl-[ | Send ("escape", false) once, including Insert and prompts. Use the resulting selection, including the controller's Insert exit adjustment. |
| Disabled or engine allows text | Delegate ordinary input once to Gekko, preserving Option, dead keys, control bindings, movement and selector-driven newline/tab. Apply read-only checks below. Never insert NSEvent characters directly. |
| Enabled with text forbidden | Route normalized keys to the engine once subject to read-only policy. Prompt text is Vim input. No AppKit fallback even for unconsumed Ctrl combinations or read-only Insert. |

Decode only when needed. Use native modifier flags and charactersIgnoringModifiers for Control letters and brackets so control bytes cannot replace the logical key. Preserve Shift case and punctuation for G, O, V, colon, slash and question mark. Map Escape, Return/keypad Enter and backward delete to escape, enter and backspace. Distinguish forward delete, arrows and function keys from printable scalars. Reject empty, malformed or ambiguous multi-scalar modal input without truncation. Use explicit-length UTF-8 conversion, release owned buffers and check widths before narrowing. Do not fold ordinary uppercase commands. Pass ctrl=true for Ctrl-r. In writable Insert leave it to platform interpretation.

**No reentrant mutation.** Guard the whole key delivery per host with deferred cleanup. Keep this guard separate from in_command, sync.in_native, sync.in_hook and Gekko busy. Never hold a mutation transaction across saved keyDown:. Permit its synchronous text and command callbacks, each with one begin_native/end_native pair. Record at most one pending selector per transaction, flush only after successful unwind, clear on failure and reject nested actions from hooks. A distinct later selector can be legitimate. Reject recursive keyDown even when the outer route bypassed Gekko. Defer focus cleanup and teardown until idle if invoked synchronously.

**Permission at every entry.** Gate wrap_mark and wrap_insert before calling the saved IMP, including unsolicited, late and replacement-range messages. Recheck focus, session health and engine_allows_text_input. Require permission for text selectors such as newline, tab and deletion. Explicit mapped menu/Command actions keep their writable shortcut semantics across modes. Check read-only centrally for cut, paste, delete, insert, undo, redo and save across actions, equivalents and queued selectors, before clipboard or disk effects. Allow copy, selection, navigation and prompt editing.

For read-only modal dispatch, use a conservative allowlist of reviewed nonediting paths. Permit Escape, prompt input, motions, counts, visual navigation, search and yanks. Deny ordinary u, Ctrl-r, x, p, o/O, d/c and visual changes before reduction. Restrict an existing operator-pending state to escape or proven safe cancellation unless the completion is known to be a yank. Include unusual pending digits and visual fallthrough to ordinary u. Fail closed on new commands. A prompt letter u is text, not undo. Denial preserves bytes, baseline, revision and both stacks. Test with populated history. Never simulate denial by applying and undoing an edit.

**Composition has one lifetime.** At stable boundaries session mark, sync rollback and engine composition agree. Use the existing single-line projection and exact UTF-16 validation. Keep native cancel rollback distinct from unmark, which retains visible bytes. Finish a mark before movement, pointer relocation, history or permission loss. A save that can run commits the mark and places the caret behind it before writing. On window deactivation and scene focus loss including gutter clicks, finish once, call engine_on_blur, cancel capture and redraw. Blur clears count/prefix and Operator_Pending while preserving prompt, visual anchor and Insert. Clear the native input context's discarded mark under a callback guard after host-forced endings. Reject late callbacks while unfocused or disallowed. Never resync over a live mark. If permission has already disappeared, use metadata-only unmark and reject text changes. On disagreement stop dispatch and repair through sync or fail closed. AppKit provides no composition ID for distinguishing arbitrary delayed commits once input is permitted again.

## Applying and presenting a result

1. Capture revision, directed selection and scroll by value. Cancel stale drag capture before modal action. Dispatch once. On engine error preserve engine state, show the error and suppress fallback. On success classify Ex before any further mutation. Numeric addresses, :noh, :nohlsearch and searches are controller effects. Empty submission returns no command. For unknown names, forced writes, path arguments, :q, :wq and :format show a bounded UTF-8 diagnostic with no IO or quit. For accepted writes reuse do_save, including scratch, smoke, clean, conflict and failed baseline handling. Its boolean means handled, not saved.
2. For a revision change with matching old/new revisions and Reset use msync.after_restore while idle. For ordinary edits or selection changes use msync.resync through the existing host bookkeeping. Do not infer restore from a stale transition or call undo twice. Use engine reveal and viewport clamp. Refresh dirty state, invalidate candidate coordinates and request damage for movement, scroll, edits and restores. Treat failed postcommit synchronization as fatal if repair fails. Never retry a committed key.
3. Refresh status after every modal dispatch and blur, including unchanged revisions. Compose a visible window-title segment from prompt_prefix plus prompt_text when present, otherwise -- LABEL --, followed by nonempty pending and message. Retain file identity, dirty marker and separate host save/error feedback. Reserve room for prompt and errors, truncate at scalar boundaries, keep the active prompt tail visible and clear obsolete feedback on new input. Build from fresh snapshots, never cache borrowed slices. Disabled title and layout stay unchanged.
4. Include engine_cursor_shape in Metal freshness. For a visible, focused collapsed caret use one paint source. Keep the ordinary disabled bar. Suppress the scene bar for custom shapes in metalview and emit one clipped caret using the same prepared head position and row band as hit testing. Target GPUI's 2-point Bar, 0.6 font-size Block and bottom 2-point Underline, clamped to the band. Preserve glyph legibility, selection and marked underline. Do not change candidate geometry. Invalidate on shape-only transitions, focus and scroll, retain damage through pending frames and prevent old completions from clearing newer damage. Preserve syntax refinement and existing frame-token ownership.

## Verification design

In `odin/mac/proofs/VimRoute.lean` state a pure ordered decision over independent permission, modifier, focus, mark, busy and key facts. Prove exclusive ownership, Command exclusion from Vim, marked Escape deferral, idle enabled Escape capture, text callback permission, read-only exclusion of classified writes/history, and Ex save eligibility by cases. Prove shape changes require refresh independently of revision. No admits, sorry or new axioms. Classification completeness, native delivery, storage lifetimes and GPU output require separate tests.

In `odin/mac/vim_route.qnt` define invariant `safe` from pre-state witnesses and observable deltas independently of the implementation. Start with op = "init". Record op and all inputs in every post-state. Bound a small scalar document, history, prefix and prompt. Exercise enabled/disabled fixtures, focus, writable state, nested delivery, mark/commit/cancel, Escape, Ctrl-[, i, d, h/l, x, u, Ctrl-r, Command-Z, :w and rejected Ex. Check exclusive call counts, forbidden text and history identity, mark coherence, prompt/shape, selection bounds, save intent, blur and damage even at equal revision. Guard generation at bounds.

In `odin/mac/vim_replay/main.odin` use the vendored Quint Driver and fresh real engine, sync and IME fixtures. Decode actions only, call the same routing and engine procedures as the host, drive native outcomes via sync and record IO intents with a spy. Compare every modeled field including prior witnesses, counters, text, selection, revision, history, permission, snapshot and damage at init and each step. Reject unknown or malformed rows and deliberately corrupt an expectation to check divergence location. Copy retained trace values and destroy owners on all exits. Record reached cases separately from trace count. Preserve seed and complete failing ITF under .raven, shrink and replay before and after correction. Coordinate any later minimized regression fixture within the allowed target.

## Acceptance matrix

| Layer and stimulus | Required observation |
| --- | --- |
| CLI and disabled regression | Scratch, path, -- -file and --vim variants initialize correctly. Invalid combinations fail before IO. Existing --smoke, ordinary typing, Escape, shortcuts and Japanese input retain behavior. |
| Windowless native host | Main thread, autorelease pool, private NSView subclass with production installer, real attached Host/sync/session. Override only interpretKeyEvents: for scripted callbacks. Send synthetic NSEvent via typed keyDown: and performKeyEquivalent: directly. Verify singleton identity, two-instance isolation, nil/detached safety, no event posting, application activation or window. |
| Key ownership | Normal i gives Bar with zero interpretations. Next printable gives one interpretation and one insertion. Idle Escape and Ctrl-[ return Block. Exercise shifted punctuation, Ctrl-r, unknown Ctrl, Option/dead keys, repeats, Command arrows, A/C/X/V/S/Z/Shift-Z and unknown Command. Count commands and saved IMP calls. |
| IME and reentry | Select emoji in a😀b, mark に then にほん, commit 日本 once, verify a日本b and byte 7/unit 3. Separately cancel, unmark, marked Escape then idle Escape, blur, stale insert/mark, split surrogate, recursive key and nested selector. Compare projection, rollback, hook counts and next valid key. |
| Authority and history | Populate undo and redo, test x/u/Ctrl-r and Command history, branching and empty history. Repeat read-only including visual u, pending operator, empty-row cc, direct text selectors, menu actions and :w. Assert byte, baseline, stack and revision identity on denial and no IO. |
| Modal UI and focus | d shows Underline, blur clears it. Counts, g, visual selection, : / ? prompts, Unicode backspace and failed search update without edits. Test gutter and window blur separately, preserved prompt/Insert, long status and UTF-8 truncation. |
| Save and errors | Use isolated filesystem fixtures under .raven. Verify :w and :write save once, clean baseline, scratch/conflict/failure messages, arguments and unsupported commands rejected. Numeric jump and :noh cause no save. Inject engine allocation failure and sync failure, check guard recovery and zero leaks. |
| Metal and viewport | Same-head i/Escape and d change paint at constant revision. Check one caret, no duplicate bar, focus, nonempty selection, EOL, clipping and scale. G/gg across a one-row viewport, undo/redo and delayed completions must leave hit tests, candidate rect, scroll, syntax and displayed frame current. |
| Coordinator window smoke | --smoke-vim runs a fixed in-memory multiline fixture via real wrapped keyDown: for i, Escape, d, x, u, Ctrl-r, prompt and G/gg. Inject deterministic Japanese marked/commit selectors without depending on keyboard layout. Check :w smoke refusal, zero file/pasteboard calls, expected text, history, shape, status and scroll after corresponding completed frames. Tag modal steps independently of revision. Bound waits, fail on timeout or mismatch, drain slots and close with explicit verdict. |

Keep smoke nonactivating. Wait for host initialization, scene focus and valid metrics before direct delivery. Use smoke_acted and smoke_ready to require a newly encoded frame, no pending frames and no deferred damage. Match last_completed to the action sequence and observed shape. Require smoke_verdict to see Done, requested close, zero IO and frame errors, and completed plus abandoned equal encoded. Missing focus or a missing frame must time out with failure.

## Planned checks and evidence

No executable verification in this design-only phase. New proof, model, runner and smoke mode are prospective. Run the following from the checkout root after implementation, offline and in the foreground. The final three commands are coordinator-only. Store generated outputs under .raven. For each check retain the exact command, final exit status and absolute complete stdout/stderr log path. Poll yielded sessions through termination. Missing completion or truncated logs cannot establish a pass.

```sh
mise exec -- odin check odin/mac
mise run test:mac
mise run test:metalview
mise exec -- .raven/raven lean prove odin/mac/proofs/VimRoute.lean
mise exec -- .raven/raven quint check odin/mac/vim_route.qnt
mise exec -- odin check odin/mac/vim_replay
RAVEN_RUNNER=odin/mac/vim_replay mise exec -- .raven/raven quint test odin/mac/vim_route.qnt safe 100 60 12345
mise run build:mac
mise run test
.raven/emaki --smoke
.raven/emaki --smoke-vim
```
