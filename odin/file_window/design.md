# A single macOS file window

Approved at design review. The implementation awaits the coordinator gate and an independent implementation review.

## Implementation notes

The host is in `host_darwin.odin`, panels in `dialogs_darwin.odin`, in-process input and observation in `drive_darwin.odin`, the pure decisions in `lifecycle.odin` and `text.odin`, and the incremental sync state in `utf16_index.odin`. The text storage delegate records the edited UTF-16 range, and `sync_text` converts and compares only that span against a checkpointed UTF-16 to UTF-8 index. A missing or inconsistent range converts the whole control. A leading U+FEFF stays outside the control and is restored on every edit. If the control cannot read back the exact projected bytes it becomes read-only. AppKit's treatment of command line arguments as files to open is disabled in process so only the session selects the initial file. Teardown observes deallocation of the delegate. It does not assert when AppKit deallocates the window or text view.

The package and AppKit callbacks keep the File_Window address, so the caller keeps that storage alive until destroy returns .None. The example keeps its window in a package variable. The acceptance run keeps its windows, injected decisions and failing allocator state in one static owner, and closes any window left open by a failed check before it reports. The weak delegate reference that the Objective-C runtime tracks is package storage.

## Scope at 6937479572a8e8fa83aecd514469fa73a44d409d

Under `examples/tauri-editor/src-tauri` only three rows are in scope.

| Source | Historical responsibility | Required native evidence |
| --- | --- | --- |
| `build.rs` | Calls `tauri_build::build()` | Compile and link the actual Darwin example in both modes. Retire Tauri build machinery. No bundle or asset claim. |
| `src/lib.rs` | Registers dialogs, managed grants and seven commands | Retain the [session cases](../../tests/file_editor/tauri_rows_review.md) for initial path, guarded read and write, both pickers, named open confirmation and discard. Exercise the window callbacks and disk effects below. |
| `src/main.rs` | Calls library startup and selects the Windows GUI subsystem outside debug | Run the example through shared native startup, event delivery, close and exit. Retire the Windows release attribute on macOS. Windows execution remains untested. |

The frontend supplied shortcuts, titles and close prevention. Use these as interaction requirements without claiming frontend parity. Keep the command example, [session contract](../file_editor/design.md), engine, vendor and prior verdicts intact.

## Ownership and authority

`examples/file_window` calls a Darwin host in `odin/file_window`. Use AppKit for a resizable NSWindow, scrolling plain NSTextView, status and File menu. Keep native handles private in Darwin files. A pure lifecycle decision takes values only. The host imports file_editor and editor. Neither gains a window dependency.

One main-thread owner holds a stable Session, callback context, delegate, targets, window and view. Install title delivery before session initialization. Use the physical launch working directory as the trusted root and cwd, independently of argv. Show the restriction to the user. Pass the original arguments to Session for first non-option selection. A bad initial file reports the error and leaves a usable Untitled. Never derive a root from a filename, retry outside it or grant siblings.

Only the decision callbacks of `file_editor.Host` may present panels or alerts. Human launch uses single-file NSOpenPanel, NSSavePanel with the supplied suggestion and explicit confirmations showing full targets where applicable. Copy exact local paths into owner storage valid until the next callback. Distinguish cancellation from failure. Missing decisions never approve. Hidden launch injects only choices, with no native dialog fallback.

Route New, Open, Save and Save As through the same menu targets and session shortcuts for Command N, O, S and Shift S. Dispatch named opens through Cmd_Open_Named with separate confirmation. Dirty New and Open ask before selection. Consent alone never clears edits. Cancellation or failed loading preserves the current document. Save without a binding uses Save As. Keep all IO inside Session. Its current binding and transient candidate replace Rust's cumulative grants. Preserve separate supplied-path approval, existing-target overwrite consent, identity and baseline checks, exclusive creation and staged replacement. Report conflicts without retry or rebinding. Surface uncertain publication and respect blocked saves.

## Editing and lifetime

The session Engine owns document bytes and clean baseline. Apply committed control edits to that engine, checking UTF-16 ranges against scalar boundaries and using length-aware UTF-8 conversion. Reject overflow before narrowing to fixed-width ABI values. Suppress feedback during projection, disable independent control undo and restore the engine projection on rejected edits. Keep provisional marked text local and veto file actions and close while unresolved. Call session_sync after edits. Reacquire borrowed views after mutation. At rest control text equals live bytes and the native title is basename or Untitled, then “ •” iff dirty, then “ — emaki”. Report presentation errors separately.

Serialize callbacks including modal reentry. Close button, Command W and application quit share the delegate guard. Dispatch ordinary Cmd_Close without force. Veto termination on refusal. Only approval permits native close. Observe will-close once, stop the loop and release after callbacks unwind. Detach targets and delegates before destroying Session and releasing owned objects. Unwind partial initialization in reverse order. Pair explicit allocator ownership with destruction, drain autorelease pools and make repeated teardown inert. Reopen with a fresh owner and no inherited grant.

## Checked lifecycle contract

In `tests/file_window/proofs/Verified.lean` define an executable step over live, closing and released phases, busy and marked flags, live and baseline byte lists, request, discard answer and session permission. Prove for all inputs that a close request advances from live to closing exactly when idle, unmarked, approved and either byte-clean or explicitly consenting. Every veto preserves phase, binding and bytes and emits no close or release. Only completion of an approved close releases a live instance's resources, exactly once over any event sequence. Released is absorbing. Failed construction cleans up separately. Check Raven Lean without holes or new axioms and compare executable boundary vectors with production decisions. The theorem assumes faithful inputs and covers no AppKit or filesystem behavior.

Model independently in Quint with finite paths, bytes, external replacement, edits, New, Open, Save, Save As, close and restart. Record op and inputs in each post-state starting at init. Track binding, baseline, dirty, disk, title, ordered prompts, write effects, veto, phase and release count. Require directed branch witnesses and seeded ITF runs. An external Odin driver feeds only decoded inputs through production events and fixture changes. Compare every observable at init and after every action using actual callbacks, native state and independent disk reads. Reject malformed traces. Require mismatches at the intended step for changed expectations and separately compiled isolated mutants that bypass veto, overwrite without consent or release twice. Replay identical witnesses on the original. Retain seeds and shrink genuine failures into regression fixtures.

## Acceptance after approval

1. Run the real example in a bounded hidden mode on the main thread. Share creation, event pump, target actions, text delegate and native close path. Set prohibited activation before startup, keep the window ordered out throughout and fail on visibility, key status or activation. Never present panels, post system input, use the pasteboard or bring the app forward. Require a real window with attached text view. Drive target actions, control insertion and native close requests in process. Inspect control string, window title, delegate notifications and lifetime independently of Session.
2. In a private directory launch a CLI file, insert “日本語 ✓ 🎉” and check literal bytes and dirty title. Veto dirty New and Open before any picker. Consent then cancel Open, cancel Save As and refuse dirty close. Check unchanged control, binding, disk and usable window. Save, externally replace the file, edit and require conflict with external bytes intact. Decline then approve overwrite of a different Save As target. Check exact prompt order, suggestion, untouched sibling and new clean title. Exercise successful New, untitled Save to a new path, picked Open, named refusal and acceptance, dirty discard approval, clean close without prompt and fresh reopen from disk.
3. Check nested actions, marked-input veto, callback errors, partial construction, allocation failure and repeated close. Count actual teardown, released native ownership, descriptors, staging residue and tracked Odin allocations across cycles. Require zero outstanding owned resources. Separate process-wide AppKit state from per-window ownership.
4. Add only `verify:file-window` and its aggregate test dependency in mise.toml. Check Darwin imports, compiler closure, private API rejection and linked frameworks. Require file_window, file_editor and editor in the example and exclude tests, replay and the mac application. Run checked external consumers and replay with `-vet` in debug and speed. Keep generated evidence under a unique `.raven` run and isolate temporary files per AGENTS.md.

The coordinator owns inventory and diff checks and `mise run --jobs 1 verify:file-window ::: verify:file-editor`. Require complete log paths, exit statuses, counts and seeds. Neon reviews executable paths, independent expectations and readability. Check a row only with production, executable test and reviewed design links on that line. Otherwise state its missing witness there. Hidden execution leaves visible launch, focus, physical shortcuts, real panel interaction and system IME unverified. No results are claimed here.
