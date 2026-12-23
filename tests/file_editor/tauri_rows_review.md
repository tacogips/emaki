# Tauri editor rows mapping

This file maps the three Rust rows at 6937479572a8e8fa83aecd514469fa73a44d409d to the native file editor. It records evidence and gaps. It is not a reviewer verdict. No test result is recorded here because the authoring pass could not run the gate. The coordinator log from `mise run --jobs 1 verify:file-editor` is the only source of a pass.

## build.rs and main.rs

| Rust behavior | Native counterpart | Status |
| --- | --- | --- |
| `build.rs` calls `tauri_build::build()` | The package, tests, example and replay driver compile in checked and speed modes under the gate. | Documented platform replacement. A build script and bundle have no native equivalent. |
| `main.rs` selects the Windows release subsystem and calls `run()` | `examples/file_editor/main.odin` is the macOS entry. It starts a session, edits, saves and exits with a status. | Documented platform replacement. Windows is out of scope. |
| Process survival for eight seconds without GUI observation | Deterministic execution and exit of the example with leak counts. | Differs. No window, focus or dialog is exercised. |

## lib.rs commands

| Command | Native counterpart | Tests |
| --- | --- | --- |
| `initial_path` and CLI parsing | `session_init`, `session_initial_path`, `session_startup_error` | `initial_selection_follows_the_original_cli_rules` |
| `read_text_file` | exact binding read with UTF-8 check | `bytes_survive_open_edit_and_save_exactly`, `picked_non_utf8_open_after_discard_consent_keeps_the_dirty_document` |
| `write_text_file` | `Cmd_Save` through staged guarded publication | `cli_grant_covers_exactly_one_path_for_reads_and_writes`, save_test.odin cases |
| `pick_open_path` | `Cmd_Open` with `pick_open_path` | `picker_cancel_failure_and_missing_callbacks_do_nothing`, `confinement_rejects_every_alias_and_special_file` |
| `pick_save_path` | `Cmd_Save_As` with suggested basename | `save_as_needs_its_own_consent_and_never_uses_open_authority`, `cli_grant_covers_exactly_one_path_for_reads_and_writes` |
| `confirm_open_path` | `Cmd_Open_Named` with full path confirmation | `named_open_resolves_confirms_and_rejects_untrusted_names`, `dirty_guard_precedes_pickers_and_path_confirmation` |
| `confirm_discard` | discard guard before New, Open, Open_Named and Close | `dirty_guard_precedes_pickers_and_path_confirmation`, vim_test.odin quit and edit order |

## Rust unit tests

| Rust test | Native test |
| --- | --- |
| `absolutize_relative` | relative named open in `named_open_resolves_confirms_and_rejects_untrusted_names` |
| `absolutize_absolute` | absolute named open in the same test |
| `round_trip` | `bytes_survive_open_edit_and_save_exactly` |
| `missing_file` | `initial_selection_follows_the_original_cli_rules` and the named missing case |
| `utf8_round_trip` | `bytes_survive_open_edit_and_save_exactly` japanese case |
| `invalid_utf8` | startup, named and picked cases for FF FE 41 |
| `grants` | `cli_grant_covers_exactly_one_path_for_reads_and_writes` and the a versus b startup case |
| `cli_arguments` | `initial_selection_follows_the_original_cli_rules` |

## Observable differences

* Grants are one binding plus one candidate per operation. Rust kept an unbounded set for the whole run.
* Save As needs its own approval and an overwrite consent. Rust relied on the platform dialog.
* Paths are confined below a trusted root. Rust accepted any absolute path that was granted.
* Writes are staged, verified and refused when the target changed. Rust used `fs::write`.
* Relaunch shows disk bytes. Unsaved text is discarded and covered by `relaunch_shows_disk_bytes_and_never_restores_unsaved_edits`.
* Not covered. Real dialogs, window creation, the Windows subsystem, focus and the embedded frontend.

## Open gaps

* No gate log exists for the new tests in this pass, so no row is ticked.
* The design records that the focused gate has not run in the integrated suite.
* The frontend discard guard and shortcuts live in main.ts and belong to other rows.

## Native file window

This section was added with `odin/file_window`. It records what the new sources are written to exercise and is not a result or a verdict. The [design](../../odin/file_window/design.md) defines the boundary. The only source of a pass is the log from `mise run --jobs 1 verify:file-window`.

| Rust behavior | Window counterpart | Exercised by |
| --- | --- | --- |
| Startup and CLI file | `window_open` with the launch directory as root and the session's initial selection | acceptance journey, bad and outside-root arguments |
| Pickers and confirmations | NSOpenPanel, NSSavePanel and NSAlert behind `Choices` | injected choices only, real panels are not exercised |
| Named open | `application:openFile:` to `Cmd_Open_Named` with confirmation | refused and accepted delegate message |
| Discard guard | New, Open, close button, Command W and quit share the session guard | refusals, consent, callback failure |
| Frontend title and shortcuts | native window title and menu key equivalents | title text and item metadata, not physical keys |
| `tauri_build` | Odin compile and AppKit link | debug and speed example builds |
| Windows release subsystem | none on macOS | retired, Windows untested |

## Window gaps

* Visible launch, focus, physical shortcuts, real panel interaction and the system input method are unverified.
* The window has no Undo menu. Control undo is disabled and engine undo is not routed.
* The delegate's deallocation is observed. Deallocation of the NSWindow and NSTextView inside AppKit is not asserted.
* There is no bundle, so Finder document association and dock drops are not available to a user. Only the delegate message is exercised.
* One file window exists per process.
