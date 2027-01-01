# Native file editor implementation

Status: written to the approved design.md. Authoring happened without permission to run the compiler, Lean, Quint or the gate, so no compile, test, proof or replay result exists yet. The coordinator runs `git diff --check HEAD` and `mise run --jobs 1 verify:file-editor`. Treat every claim below as intended behavior until that log exists. Record its complete path, exit status, test counts and seed here after the run.

## Layout

* `session.odin` holds the public types, the pure decisions, Session, begin_save, finish_save, dispatch and destroy.
* `commands.odin` holds Vim key routing, prompt paste and the Ex mapping, including the private bang split.
* `files_darwin.odin` owns the confined Darwin path walk and probes. It calls `odin/document_file` to guard, stage, rename and verify. The session keeps its error mapping and the checks of the named parent before rename and after directory sync.
* `tests/file_editor` holds the test package, `fixture` (synthetic host and temporary filesystem), `proofs` (Lean), `file_editor.qnt`, `replay` (ITF driver) and `check.py`.
* `examples/file_editor` is the standalone public consumer.
* `mise.toml` gains only `verify:file-editor`. The test aggregate is untouched.

The package changes nothing in editor, vim, document, highlight, mac or any other host. It reuses `editor.Engine` for the document, history, selection, baseline, Vim and language. There is no second document model. Open builds a fresh engine and swaps a heap pointer, so history never crosses files.

## Behavior against the pinned Rust

| Original | Native |
| --- | --- |
| CLI path, first non-dash argument after argv[0], absolutized | same rule in session_init, grant is that exact open, failure leaves untitled and sets startup_error |
| one unbounded granted set shared by reads and writes | root confinement, one binding plus one transient candidate, per operation |
| read_text_file UTF-8 check, not found, read failed | Invalid_Utf8, Not_Found, Read and further typed errors |
| write_text_file direct write | shared `document_file` transaction with a staged sibling, sync, guarded rename, verification and parent sync |
| pick_open_path, pick_save_path granting any pick | callbacks, cancel and failure are distinct, picks are bound to identity on return |
| confirm_open_path with the full path | confirm_open_path callback receives the absolute path, only for named opens |
| confirm_discard | confirm_discard callback, consulted before every picker or path confirmation |
| main.ts save snapshot, newer edits stay dirty | begin_save captures bytes, finish_save installs the snapshot as baseline |
| write error keeps edits | every failure leaves path, language, baseline, edits and history alone |
| title, position, status strings | session_title, session_position, Outcome.status with the same literals |
| Vim :w :wq :x :q :q! :e and aliases | commands.odin, bang handled privately |

## Deliberate differences

* Save As to an existing file needs explicit overwrite consent, and a supplied destination needs its own save approval. The original relied on the platform dialog.
* The original had no revision rule beyond text equality with the last snapshot. This keeps byte inequality with the captured snapshot, as the completed Vim p04 work specified.
* BOM, NUL, CRLF and the final newline are preserved. The original frontend normalized line endings.
* Saves to a file with extra hard links, ACLs, protected attributes, setuid bits or a foreign owner are refused because replacement would lose them. Opening such files is allowed.
* Staging, sync and verification after rename make a write more expensive than the original `fs::write`.

## Known gaps and limits

* Custom Vim keymap loading, remapping, keymap reset, persistence of the keymap and of the Vim preference have no API and are untested. The frontend offered them.
* The language picker, browser storage, CSP, window creation, dialogs and the Tauri event loop are not provided. The native caller never opens a dialog.
* Language coverage is the highlight package registry. The original registry option count check is not reproduced. Incremental versus cold token parity is covered by the highlight package, not re-exercised here.
* A concurrent writer that bypasses coordination can still win the window between the final check and the rename. Coordinated writers are required for that guarantee.
* Windows and Linux are not supported. files_darwin.odin is Darwin only and the package does not build elsewhere.
* The heightmap traps on allocation failure. Allocation sweeps use a separate map allocator, so heightmap traps are not exercised.
* After a failed verification following rename the write may have reached disk. The binding blocks further saves until the file is reopened.
* A Save As whose verification allocation fails after rename reports Post_Publish and does not rebind. The new file may exist on disk.
* An uncertain publish to an unbound or different Save As target does not block the current binding.
* Observed property only. Synthetic callbacks and a private temporary directory establish nothing about native dialogs, focus, IME, rendering or title delivery.

## What an actual native app must provide

* A trusted absolute root directory, a working directory and argv.
* Synchronous callbacks for open and save pickers, open, save and overwrite confirmation, and discard confirmation. Cancel and failure must be reported honestly. A missing callback vetoes.
* Serialization of every call on one owner thread. No call from inside a callback.
* A vetoable window close hook that dispatches Cmd_Close and tears the window down only when `Outcome.close == .Approved`.
* Marked IME input settled before destructive commands, Vim key and paste delivery, text editing through the borrowed engine followed by session_sync.
* Rendering, title delivery through set_title, preferences, and reacquisition of engine views after every dispatch or finish_save.

## Native build outcome mapping

Historical p05 recorded a debug no-bundle build, production asset checks and eight seconds of process survival without GUI observation. The native equivalent is a clean compile of the package, the test package, the example and the replay driver in checked and speed modes, a link that depends only on libSystem, deterministic execution and exit. It carries no embedded frontend or CSP. It does not establish GUI launch, focus, platform dialogs, browser storage, visual controls, the full language registry, plugin or diff parity. Those stay separate migration checks.

## Verification scope and deviations from the design text

* The Lean file and the Quint model live under `tests/file_editor` because only that tree and `odin/file_editor` may be edited. The design named `proofs/Verified.lean`.
* The Lean proofs cover the four pure decisions and the completion step over abstract byte lists. They make no filesystem, allocator or compiler claim.
* The Quint model covers one file, the open document, baseline, disk, a pending save with ticket, external rewrites that always change identity, the discard guard, close approval and restart. Save As, pickers, confinement, Vim routing and allocation are covered only by the native tests, not by a model or replay.
* The mutation set is three production mutants. Separate expected grant, veto and baseline controls alter the ITF expectations instead. A mutant of path confinement is not provided.
* The design asked for a `darwin_imports.py` check. No such script exists in the checkout, so the gate audits foreign imports in check.py instead.
* Lean, Quint and compile steps could not be run while writing. Syntax of Lean, Quint and Odin sources was reviewed by reading only.

## Gate contents

check.py runs Lean proofs with an axiom audit and Oracle vectors, the test package in both modes with the vectors compared to the public decisions, the example in both modes with otool, a compile rejection of private helpers, dependency closures, Quint typecheck, directed and seeded traces, the replay driver in both modes with altered expectation controls, three production mutants (identity comparison, discard guard, baseline on completion) each restored and rerun, and the allocation sweeps inside the suites.
