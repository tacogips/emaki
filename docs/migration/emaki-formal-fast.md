# Faster formal verification

## What the measurements show

A maintainer edits table layout and runs `mise run verify:formal`. Unchanged results should be
reused, while changing a real dependency must still exercise the affected native code.
An editor user must still be able to edit A, decline an overwrite of B, save, veto a dirty
close, then close, release and reopen a fresh window on the actual bytes.

The following are task measurements from earlier whole logs, not green whole suites.

* Table words, whole.log lines 1115, 1236, 1244, 2127 and 11502–11512. Raven reused the
  file-window model, built its runner in 1.2 s and spent 119.3 s replaying. Of 522 passes,
  439 were reused. The 83 executions were 36 builds, 45 replays, one proof and setup.
  Slot wait was 563.0 s over parts during 585.29 s elapsed. Waits overlap and cannot be
  subtracted from elapsed time. Pipe tables lines 2949–2956 recorded 89.2 s for the same
  replay and 96.02 s total with 56 parts run. Measure idle and contended runs separately.
* Only 15 replay parts in 14 directories were explicitly refused reuse. Their builds
  accounted for 11 more executions. Protocol, scan_reader and page_images reused builds.
  The other 30 replays and 25 builds need key comparisons, not blanket declarations.
  Even d8d1e8d9 changed document_host/native, typography, rich_layout and text_cache.
  The integration also changed document_file, file_editor and the Gekko pin since 1a05adba.
  For example `odin/file_editor/files_darwin.odin:13–15` imports document_file and libc.
  A history comparison cannot identify the exact prior cache entry of each job.
* `scripts/formal_part.py:34–38` defaults to 1000 samples, 100 saved traces, depth 60,
  seed 12345. `tests/file_window/file_window.qnt:143–189` has seven directed runs and
  4×3×4×2 choices. Every phase enables a branch for every tuple. There is no terminal
  retry product here. Hand6 whole.log:9195 timed the model at 13.5 s.
* `tests/file_window/replay/main.odin:157–190,239–299,320–375` opens a hidden NSWindow
  on init and every restart. Commands pump with false (distantPast at
  `odin/file_window/drive_darwin.odin:32–36`). Each step reopens the directory three
  times for inode checks and separately opens files for existence and contents.
  `odin/file_window/host_darwin.odin:121–160,272–347` launches once but creates fresh
  backing, controls, delegates and menus each time. The log alone cannot apportion
  native construction, file publication, observation and teardown.
* Hand6 lines 7421, 8848, 19585–19606 timed PDF embed at 65.8 and 250.4 s and workspace
  at 462.4 s (276.358 CPU seconds, Raven classified it as waiting). In
  `odin/pdf_embed/embed.qnt:356–455` every branch refuses destroyed, after ten choices
  with at least 2×3×3×3×2×4×3×2×2×1 = 5184 tuples. In contrast,
  `odin/workspace_host/workspace.qnt:178–253,266–310` assigns a result even for ignored
  events. Large domains alone do not prove retries. Editor styles, Hop and typeset
  already choose branches first (styles.qnt:513, session.qnt:340, typeset.qnt:161).

## Boundaries and invariants

Keep the public API unchanged. Use `window_open :: proc(w: ^File_Window, opts: Options,
allocator := context.allocator) -> Open_Error` and
`window_destroy :: proc(w: ^File_Window) -> Destroy_Error`. Emaki owns hidden launch
policy, editor commands and file identity. The host already passes a defer argument at
`host_darwin.odin:284`. Trial passing `w.hidden` there instead of the constant false
to defer unused backing only for never-shown windows. This selects an existing option
on the existing constructor. Add no native calls. Require measured improvement and
unchanged real attachment, input, menu, title, focus, close and delegate release.
If backing is forced anyway, keep eager creation and instead remove redundant work in
the observation path. In `drive_darwin.odin:183–210` factor the existing native reads
into private borrowed helpers and add only in this fallback
`window_matches :: proc(w: ^File_Window, text, title: string) -> (text_ok, title_ok: bool)`.
Compare both actual UTF-8 values within one existing autorelease scope without cloning.
Nil or failed conversion fails comparison. Preserve existing owning getters for diagnostics
and other callers. Pass expected values only in compare, never into transitions.
Keep only a measured optimization, report an unresolved native cost if neither helps.

The driver owns one address-stable State and private fixture root per trace. Borrow decoded
rows for one step only. Keep the main thread, prohibited activation, injected decisions,
no visible windows, clipboard, sound or network. Never pool windows or bypass real saves.
On every exit detach and destroy before freeing the root. Check handles, allocations,
read errors and close failures. Preserve independent inode and byte observations even
for unchanged files. Never turn an observation error into a missing file or a match.

Quint must preserve exactly the live successor relation, terminal deadlock, every witness,
seed, bound and invariant. For PDF, wrap the unchanged choice block in
`all { not(st.destroyed), { ... } }`. Keep the individual guards for directed calls.
On live states the added guard is true. On destroyed states all prior branches were false.
No stutter, retry setting change or reduction in trace count. File-window safe still
requires dirty iff live differs from baseline, release iff released and at most once,
dirty live veto with discard prompt and matching baseline for a current stamp.
Lean lifecycle semantics are unchanged. Retain the six theorems and axiom audit in
`tests/file_window/check.py:123–161`, including absorption and release at most once,
plus all oracle vectors. No new arithmetic theorem or product state machine.

## Replay inputs

At `raven.json:44–165` merge only entries under `replays` below. Keep models, flags,
trace mappings and skips. Inputs are extra runtime reads. Check the pinned Raven walker
for source, transitive imports and literal loads. Never list a whole source tree.
Paths below start under odin unless prefixed tests.

| Runner | Evidence and declaration |
| --- | --- |
| tests/file_window/replay | file_editor/fixture creates A and B under private TMPDIR, C initially absent. Use `inputs: []`. |
| page_images/replay, scan_reader/replay | Runners create private fixture directories below the selected scratch root. The test-only overrides select the parent. Use empty lists. |
| pdf_source/replay, tests/document_pdf/replay | fixture generates bytes, support writes private PDFs. Use empty lists. Preserve emaki collection. |
| mac/hop_replay, metalview/style_replay | metalview, gputest and ui use supplied text and surfaces. x.rs is a syntax label. Empty lists for both. |
| rich_editor/replay, space_editor/replay | rich_commands, typography and editor state. IME JSON loads are test-only. Empty lists. |
| terminal/emphasis/replay | terminal/view and gputest use generated rows. Empty list, retain TERMINAL_TRACK_IMAGES. |
| workspace_host/canvas_replay | main.odin:61 loads workspace_host/consumer/flowchart.json at compile time. Verify key coverage, declare that exact path if needed. |
| workspace_host/clipboard_replay | main.odin:44,70 injects an in-memory board. Empty list. |
| diagram_watch/replay, protocol/replay | main.odin:270 and :755 read DIAGRAM_WATCH_NEGATIVE and PROTOCOL_TAMPER. Keep live unless Raven keys their values or the controls are isolated from the normal executable. Never certify an ambient input as empty. |

Recheck imported code and generated/embedded assets with populated pins before declaring
each entry. Leave any unkeyed external dependency live and explain it. Existing empty
lists such as caret_follow at line 46 cannot fix a changed imported source.

## Acceptance and execution order

Run the owner prebuild after every edit, before any compilation.

1. Record base and pin identities, `bin/raven verify --list`, cache diagnostics and exact
   names of all parts. Use the prepared checkout. The design checkout lacks bin/raven
   and populated submodules. Do not change pins. Keep binaries and ITFs under Raven home,
   complete foreground logs, commands, exit codes and elapsed times in workflow evidence.
2. Before edits capture an idle `bin/raven verify` warm pass after priming and another
   with only a reversible comment in `odin/markup_view/columns.odin`. Restore exactly.
   Repeat after implementation with a distinct comment. Compare names and reasons for
   every miss including build versus replay. Require unchanged plan and coverage, real
   consumers invalidated, file_window reused and both final timings below 300 s with
   margin. Record actual `mise run verify:formal` elapsed including preparation. Report
   cold cost and slot waits separately. Never claim a hit timed the native work.
3. Apply the PDF guard before Odin work, simulate and check with Raven, then replay
   the first configuration as Raven does today. Time both configured simulations. Preserve all directed runs and
   separate seeded PDF checks. Record simulation versus bounded verdict explicitly.
   Use `bin/raven verify odin/pdf_embed` and `mise run verify:pdf-embed`.
   Compare destroyed and live cases, including pending frames blocking destroy. Avoid
   repeating unrelated models. Merge audited inputs and check source and fixture
   invalidation with isolated byte changes. No custom cache, scheduler or worker increase.
4. Retain identical ITFs for before/after via Raven's managed run. Time the full runner
   on those paths once per version. Use `bin/raven verify tests/file_window` for the
   focused baseline and changed runner, recording executed versus reused parts. Count init plus restart, steps, saves and releases.
   Time open, dispatch, disk checks, compare and cleanup separately with temporary
   counters. Check totals against decoded operations. Compile once per flag set after
   prebuild. Preserve output and leak checks. Apply the host trial above. In the replay
   replace the three inode scans by one checked directory walk per snapshot, matching
   A/B/C by name. For ext refresh only the external target before counting differences.
   Keep all disk reads. Assert window_attached on each successful open and restart.
5. Run package checks, affected importer tests,
   safety, packages, check-modes, rust-free and the PDF and file-window tasks. Keep
   `tests/file_window/check.py:313–336` with its independent 20261223 seed, 60×30
   samples and directed set. Expect A edited to Japanese then saved to contain those
   bytes, one replacement and clean title. External replacement then Save must leave
   external bytes intact with Changed, zero editor writes and dirty text.
6. Run controls with ODIN_CHECK_CONTROLS=1. Require clean and restored passes and
   exact targeted failures from check.py:340–354. Bypass veto yields phase 1 instead
   of 0. Forced overwrite yields B version 3 instead of 2. Repeat release yields 2
   instead of 1. Keep malformed trace rejection on ordinary runs. Compare full replay
   timing and native counts, then perform the final measurements in step 2.

The requested task already exists at `mise.toml:2741–2744` and is in test.depends
at line 433. Retain exactly one copy and leave formal ownership at lines 427–430.

```toml
[tasks."verify:file-window"]
description = "Check the hidden native file window, its lifecycle proof, model replay and mutants in the selected build modes"
depends = ["build:port-raven"]
run = "python -B tests/file_window/check.py"
```

## Gekko gaps

No new primitive required. Keep any future hidden window backing implementation in
Gekko. No Emaki/Bukko duplication established from this checkout. Cold-suite scheduling,
vendor changes and the final pre-merge whole test remain outside this design pass.

## Implementation measurements

- The unchanged file-window replay took 52.8 s in a focused run and 91.1 s during cold formal verification. On identical 107-trace input, the profiled eager and deferred runners took 71.95 s and 58.67 s under load. Time inside 652 opens fell from 14.72 s to 11.26 s. Dispatch was the largest bucket and included 1,268 save or save-as attempts over 6,024 steps. Both runs released all 652 windows. The replay also takes one inode snapshot per step and still reads A, B and C independently.
- The two PDF simulations took 79.06 s and 23.33 s before the guard and 17.45 s and 4.24 s after it. All eight directed runs and the Odin replay passed. The separate Veil attempt reached its 180 s limit, so the bounded verdict is open.
- The file-window task passed with and without fault controls. All three implementation mutants failed at the expected field, then passed after restoration. The standalone PDF embed task passed with controls. Repository-wide pre-merge testing remains open.
- With exact pinned sources in verification scratch, the warm mise task with preparation fell from 40.71 s to 12.08 s (16 to 3 parts executed). A reversible markup-only edit went from 47.75 s to 22.33 s (19 to 9 executed). All 522 parts passed in each run. The file-window replay was reused after the markup edit. A file-window host edit and a byte change in the embedded canvas fixture each invalidated the corresponding build and replay.
- The final runner replayed the same 107 original ITFs in 29.84 s with zero leaks or bad frees. Cold baseline verification took 647.16 s with 98.9 s summed slot wait. Bringing the changed code into that cache took 42.79 s. A new cold run of the final tree remains unmeasured.
