# Emaki: a safer run of the Typst compiler

Slice `emaki-typst-guard`, base `69a548ae`, work order B4. It repairs four weak points around the
confined compiler of [the full slice](emaki-typeset-full.md). The sandbox profile, the private
root, the offline rule and "no run without confinement" stay exactly as they are.

## 1. Verified gap

| # | Today | Place |
|---|---|---|
| 1 | Pages are named `page-{p}.png`. `collect_pages` accepts every set 1..highest, so a missing last page is published. The test says so in a comment | [run.odin:575](../../odin/typeset/run.odin), `:844-874`; [process_test.odin:817](../../odin/typeset/process_test.odin) |
| 2 | `proc_kill_reap` signals only the group, ignores the answer and calls `waitpid` without a bound. A child that does not end blocks the caller for ever | [sys_darwin.odin:671-690](../../odin/typeset/sys_darwin.odin) |
| 2 | A lost wait is counted in `Flight.lost`, but neither `Detail` nor `Stats` shows it | [model.odin:96](../../odin/typeset/model.odin), [stats.odin](../../odin/typeset/stats.odin) |
| 3 | Time, memory and output limits exist only while the parent polls. If the program crashes, the compiler runs on without any limit | `run.odin:683-759` |
| 4 | Time, memory and output stops end as `Temporary`, which `markup_cache` never keeps. The same source runs to its limit at every render | [typeset.odin:223](../../odin/typeset/typeset.odin), [cache.odin:26](../../odin/markup_cache/cache.odin) |
| 4 | Each request has its own 10 s. A document of 64 requests can use more than 10 minutes | `run.odin:425-428` |
| 4 | The compiler path is only resolved. Type, mode, size and content are not checked | `run.odin:550-555` |

Corrections to the research notes, found while checking them:

- A wait double that answers "still running" to the blocking wait does **not** hang today: the loop
  takes 0 as an error and gives up. Only a double that really blocks shows the defect (section 7, T3).
- Naming pages up to 33 is not needed to refuse 33 pages: `--pages 1-32` writes `page-32-of-33.png`.
- The CPU limit does not end a program that ignores SIGXCPU: one still ran after 8 s. The kill by the
  parent and the lifeline of section 4.3 use SIGKILL and do not depend on it.

## 2. User journey

- A document whose output is incomplete shows its source and "the compiler wrote 2 of 3 pages". It
  never shows a document that silently lacks its end.
- A document with an endless loop stops after at most 10 s. Drawing the view again answers at once
  with the same reason. After an edit, or when the user asks again, it runs again.
- Closing or crashing the program also ends its compiler.
- A cancelled run (typing, closing a pane) leaves no trace and can run again.

## 3. Invariants

- **G1** Pages are published only if their names declare one total `t`, `1 <= t <= 32`, and are
  exactly the pages 1..t.
- **G2** After a stop the caller waits at most `REAP_WAIT_MS` (2 s). A child not confirmed gone is
  reported, and later reaped or still counted. A PID that was reaped is never signalled.
- **G3** Every compiler starts with a CPU and a file size limit. If they or the profile cannot be
  set, nothing runs.
- **G4** When the parent is gone, the whole process group is killed.
- **G5** A source stopped at a limit does not run again with the same compiler, unless the user asks
  or it gets more than twice the time. A cancelled run is never remembered.
- **G6** The time allowed to the requests of one document, one after another, is at most 20 s.
- **G7** With a pin, only a regular executable file of the pinned size and SHA-256 is started.
- C1, C2, C4 of the full slice stay. C3 gains "also when the parent dies".

## 4. Design

### 4.1 Complete page set

`PAGE_RANGE` becomes `"1-32"`, the pattern `page-{p}-of-{t}.png`. Checked with Typst 0.15.1: three
pages give `page-1-of-3` to `page-3-of-3`; 33 pages give 32 files, the last `page-32-of-33`.

`page_name(name) -> (page, total: u64, ok: bool)` accepts only `page-<n>-of-<n>.png`, each number
1 to 9 digits without a leading zero. `page_set(pages, totals: []u64) -> (total: u64, ok: bool)` in
`limits.odin` is pure: equal totals, 1..32, count equal to the total, every page in range, none
twice. The collector decides in this order:

1. a failed listing: as today, temporary;
2. a name that does not parse, or an overfull listing: `Bad_Output`, "the compiler wrote an unexpected file";
3. a total above 32: `Too_Many_Pages`;
4. otherwise not a complete set: `Bad_Output`, "the compiler wrote N of T pages".

`Action.n` of `.Validate` carries the declared total. `flight_step` gives `.Pages` only if it equals
`totals.pages`, and stores it in the new field `Flight.total`. So the state machine itself refuses
an incomplete set, whatever the collector does. The verdict stays `Invalid`, cached as today.

### 4.2 Stopping the compiler

`proc_kill_reap` sends SIGKILL to the PID, then to the group, then waits with `WNOHANG` in steps of
1 ms (20 times), then 5 ms, for at most `REAP_WAIT_MS :: 2000` by a monotonic clock. No blocking
wait remains in the package. Results: confirmed; ECHILD (ownership lost); still there.

A child that is still there goes into a private table of 16 PIDs under a mutex. An unreaped child
keeps its PID, so the number cannot belong to another process. Each run first tries every entry once
with `WNOHANG`: reaped ones leave and count in `Stats.reaped`; ECHILD leaves and is not counted. With
4 or more entries left, no new compiler starts: `Compiler_Failed`, "earlier compilers could not be
stopped". If the table is full (only with many renders at once) the PID is dropped and stays counted
in `Stats.lost`.

Both kinds of loss set `Detail.unresolved` and count in `Stats.lost`. The reason stays the first one,
for example `Timed_Out`. The flight model already has this outcome (`REAP_LOST`).

### 4.3 Limits and lifeline in the child

`posix_spawn` cannot set resource limits, and setting them in the program would limit the program.
Forking is not safe in a program with threads. So the child starts as the system shell `/bin/dash`
with a constant text. It sets the limits and replaces itself by `sandbox-exec`: same PID, same group.

```sh
ulimit -t "$1" && ulimit -f "$2" || exit 71
shift 2
( exec 0<&3 3<&-; read -r line; kill -9 -$$ ) >/dev/null 2>&1 &
exec 3<&-
exec "$@"
```

- Arguments: `/bin/dash -c TEXT typeset CPU BLOCKS /usr/bin/sandbox-exec ...` as today. Paths and
  document data are never part of the text; the shell only passes them on as arguments.
- `CPU = ceil(deadline_ms / 1000) + 2` seconds. `BLOCKS = MAX_PNG_TOTAL / 512` (64 MiB per file).
- **Lifeline.** Descriptor 3 is the read end of a pipe whose write end only the parent holds. When
  the parent ends for any reason, the kernel closes it, `read` returns, and the group is killed. The
  watcher is a subshell of the same shell and needs no program of ours. It runs outside the profile,
  but it handles only this constant text. The compiler does not get descriptor 3.
- The parent closes the write end after the child has ended, or when it gives up on it. The watcher
  then kills its group, in which only it is left. The group number cannot be reused while the
  watcher is a member.
- `/bin/dash` is on the sealed system volume. `/bin/sh` is not used because an administrator can
  redirect it, and the unit of `ulimit -f` depends on the shell.
- Exit 71 is already `EXIT_CANNOT_START`. 2, 126 and 127 (shell errors) join it: `No_Confinement`,
  temporary. If `/bin/dash` is missing, nothing runs.
- Death by SIGXCPU (24) becomes `Timed_Out`, by SIGXFSZ (25) `Output`.

Measured here with harmless programs: both limits survive `sandbox-exec`; a loop with 1 s of CPU
ended after 1.08 s; a writer stopped at its limit; descriptor 3 was closed in the program; PID and
group were equal; after SIGKILL of the parent the group was empty within 0.3 s; nothing was left after
a normal end. One start costs about 25 ms more (median of 12, on a busy machine). **Trap:** with
`kill -9 -- -$$` dash prints an error and kills nothing. Test T5 must see the group end.

Not covered: memory has no hard limit. It is bounded by the poll and, without a parent, by the
lifeline. If the program is only suspended, the CPU limit still holds but no memory limit does.

### 4.4 Memory of stopped sources

New file `guard.odin`. The host owns a `Stops` for its session and passes it in `Config`.

- **Key:** SHA-256 over a version word, `Config.generation`, the pin, the identity of the compiler
  file (device, inode, size, modification and change time), the chosen font paths, and the complete
  generated input. Every variable part is preceded by its length. A replaced compiler is a new key.
- **Value:** the milliseconds that the stopped run was allowed, or `FOREVER`.
- **Recorded as time:** the deadline, SIGXCPU. **As `FOREVER`:** memory above the limit, too much
  output, SIGXFSZ. **Never:** cancellation, a failed wait, unreadable memory use, other signals,
  launch and scratch failures. If the cancel flag is set when the run ends, nothing is recorded.
- A stop at a limit is recorded also when the killed child was not confirmed gone or the scratch
  directory could not be removed. The limit was reached all the same, and a source whose compiler
  cannot be stopped must least of all start another one.
- **Admission:** no entry, or `2 * recorded < allowed now`, or `Config.again`. The factor matters:
  Bukko passes the time that is left (9,990 ms, then 9,995 ms), and a run cut short by a small rest
  must not condemn its source. By the theorem `reruns_cost` all runs of one source together are
  allowed less than twice the longest deadline.
- **Refusal:** before any directory or process. Disposition `Temporary`, the reason of the first stop,
  `Detail.remembered = true`, message "not run again: this source was stopped before".
- A run whose compiler exits with 0 or 1 removes the entry. `again` removes it before the run.
- 64 entries in a fixed array, the oldest is dropped. No allocation. One mutex, never held during a run.

`markup_cache` does not change: `Temporary` still reaches the provider at each call, and the provider
now answers without a process.

### 4.5 Time per document

`Document_Time` holds the time spent. Before a run the deadline becomes
`min(deadline, limit - spent)`; with nothing left the request is refused with `Timed_Out`, "the time
for this document is used up", without a launch. After the run the elapsed time, at least 1 ms, is
added atomically. The limit is 20 s; a smaller one can be given, a larger one is cut. Renders that
share it at the same moment each see the same rest, so hosts share it only between renders that
follow one another.

### 4.6 Identity of the compiler

`compiler_admit` resolves the path, opens the result with `O_NOFOLLOW|O_NONBLOCK|O_CLOEXEC` and
requires a regular file that its owner may execute. With a pin it compares the size, then the
SHA-256, reading 1 MiB at a time and watching the cancel flag, and finally that `fstat` did not change.
This is Bukko's rule (`typst_compiler/find.odin:98-142`). A verdict is kept for the process by file
identity and pin (4 entries, mutex). Hashing the 45 MB file takes 0.3 s without optimization, once.

A refusal is `No_Compiler` with "the compiler is not the expected program". An empty pin means that
the host has not pinned the file: type and mode are checked, content is not. This keeps today's
callers and development installs working, and is a stated gap, not a proof of identity. Between the
check and the start the file can be replaced by someone who can already write to it, as in Bukko.

## 5. Public API

Only additions, no new enum value, so Bukko's complete `switch d.reason` still compiles.

```odin
Compiler_Pin :: struct {
	sha256: string, // 64 lower case hexadecimal digits, borrowed; empty: not pinned
	size:   i64,
}
// Typst 0.15.1 for this architecture. Empty where no file was recorded.
COMPILER_PIN :: Compiler_Pin{...} // arm64: 7c4a136b377f3689400afe37b4f0fe3528d50faaa55cbb1106ac8a128f86ba1a, 45029488

// Sources stopped at a limit in this session. The zero value is ready.
Stops :: struct { /* fields are private by convention: mutex, [64]Stop, count */ }
stops_clear :: proc(s: ^Stops)

DOCUMENT_MS :: 20_000
Document_Time :: struct {
	limit_ms: i64, // 0 or more than DOCUMENT_MS means DOCUMENT_MS
	spent_ms: i64, // atomic
}

Config   += pin: Compiler_Pin, stops: ^Stops, again: bool, document: ^Document_Time // at the end
Detail   += remembered, unresolved: bool
Stats    += lost, remembered: u64
Flight   += total: u64
```

`stops` and `document` may be nil: then nothing is remembered or added up. A wrong pin (length not
64 or 0, or a size without a hash) refuses the run. `stats_balanced` is unchanged and therefore false
while a child is unresolved, which is the truth.

## 6. Ownership and failure

| Thing | Owner | End |
|---|---|---|
| `Stops`, `Document_Time` | the host, at a fixed address, longer than every render that uses it | host |
| write end of the lifeline | `Child.life` | closed once: at the confirmed end, at a lost wait, or when the bound is reached |
| read end | `proc_spawn_with` | closed on every path after the launch |
| unresolved PID | the private table | reaped by a later run |
| compiler descriptor | `compiler_admit` | closed on every path |

- The pipe is made before the launch. Both ends get `FD_CLOEXEC`. The read end is moved with
  `F_DUPFD_CLOEXEC` to 10 or above, so that `adddup2(read, 3)` never copies a descriptor onto itself.
  Another process started by the program between `pipe` and `fcntl` could inherit the write end; the
  lifeline then waits for that process too, and the CPU limit still holds.
- A failed pipe, `fcntl` or file action refuses the launch. Nothing starts without a lifeline.
- `settle_detail` can replace the whole `Detail`. `final_detail` therefore sets `unresolved` after it,
  from the frame.

## 7. Tests

New file `odin/typeset/guard_test.odin`. Each of T1 to T7 fails on the base; record that run first.
Stand-ins only, no hostile document.

| Test | Expectation, and where it comes from | On the base |
|---|---|---|
| T1 `a_missing_last_page_is_refused` | `pagebreak.typ` has 2 pages by its text; `before_collect` removes the second. `Invalid_Result`, no page, "the compiler wrote 1 of 2 pages" | 1 page is published |
| T2 `page_sets_must_be_complete` | table for `page_name` and `page_set`: hole, double, two totals, total 0, 33, `01`, 10 digits, other file; sets of 1 and 32 pass | no such procedure |
| T3 `a_child_that_ignores_the_kill_does_not_block` | The double answers "running" to every `WNOHANG`, and to a blocking wait only after 5 s. Returns in under 4 s, `lost == 1`, `unresolved`, reason `Timed_Out`. With the same `Stops` the next render reaps the real child, is refused as `remembered` and starts nothing; totals balance | takes over 5 s |
| T4 `a_loop_ends_without_polling` | stand-in `stall:spin`, hook `cpu_seconds = 1`; `after_launch` sleeps 3 s. Ends by signal 24: `Timed_Out`, `killed` unchanged | `killed` rises by 1 |
| T5 `closing_the_lifeline_ends_the_compiler` | sleeping stand-in (30 s); `after_launch` closes `child.life`. Ends by signal 9 within 5 s, `killed` unchanged | the deadline ends it |
| T6 `a_stopped_source_runs_once` | sleeping stand-in, `deadline_ms = 50`, same `Stops`: 2 renders, **1** launch, `remembered`; with 100 ms refused, with 101 ms run; `again` runs; another source runs; a copy of the stand-in runs. The same through `render_cached` | 2 launches |
| T7 `document_time_is_shared` | sleeping stand-in, limit 1,000 ms. A run with `deadline_ms = 50` raises `spent_ms` to at least 50. With `spent_ms` set to 990 and `deadline_ms = 10000` another source is stopped after at most 10 ms of its own time (`spent_ms` at least 1,000, elapsed under 5 s). A third source is not launched | every run has its full deadline |
| T8 `a_cancelled_run_is_not_remembered` | cancel flag set in `after_launch`, then cleared: the second render launches. A direct call that records a stop while the flag is set stores nothing | - |
| T9 `memory_and_output_stops_are_final` | `memory_limit = 1` with the stand-in; `file_blocks = 1` with the real compiler (the page of `x` has 1,038 bytes, measured: it ends by signal 25, which gives `Output`). Not run again even with the full deadline | - |
| T10 `the_compiler_is_checked` | directory, file without the execute bit, wrong size, right size with wrong hash (a copy with one byte changed), malformed pin: no scratch directory, no launch. The real compiler with `COMPILER_PIN` draws (arm64) | - |
| T11 `stops_are_bounded` | 65 keys: the first is gone, the 2nd to 65th are there; concurrent use by 4 threads keeps the count at most 64 | - |

**Orphan stage** in `check.py`. The new program `tests/orphan` renders the sleeping stand-in through
the public API. Python waits for the stand-in, kills the parent with SIGKILL and requires an empty
process group within 3 s. On the base the stand-in is still alive then. The stage always removes its
own group and scratch tree.

Existing tests that change, because behaviour does:

- `core_test.odin`: `.Validate` needs `n` = number of pages; the exhaustive walk gets `n` 1 and 2.
- `process_test.odin`: file names; `{kind = "missing", page = 2}` joins the refused cases and the
  comment above it goes. `support_test.odin`: `Io_Faults.list_after` becomes a name prefix
  (`page-1-of-`). `Wait_Script` tells the wait after the kill from the poll by
  `stats_snapshot().killed`, as `options` is now always `WNOHANG`.
- `spawn_test.odin`, `confine_test.odin`: only if the signature of `proc_spawn_with` needs it.

### Fault controls (only with `ODIN_CHECK_CONTROLS=1`)

| Control | Change | Detector |
|---|---|---|
| `incomplete-set` | `page_set` does not compare the count | T2 |
| `undeclared-total` | `flight_step` does not compare the total | replay of `missingLastPageTest`, field `verdict` |
| `silent-kill` | `kill -9 -$$` becomes `kill -9 -- -$$` | T5 |
| `no-cpu-limit` | `ulimit -t "$1" && ` removed | T4 |
| `forgotten-stop` | a stop is not recorded | T6 |
| `remembered-cancel` | the cancel flag is not asked | T8 |
| `any-compiler` | the hash comparison is always true | T10 |

In `tests/typeset_full/check.py` the control `pages-32` loses its meaning. Replace it by
`many-pages`: the comparison of the total with 32 is removed, detector
`page_and_pixel_limits_decide_long_documents` (33 pages then give `Bad_Output`).

## 8. Lean and Quint

Written and run for this design; the files are in the `design` directory of the notes of this slice.

- **`typeset.qnt`**: field `total`, `validate` takes the declared total in `an`, `publication` gains
  `total == pages` for verdict 1, new run `missingLastPageTest`. 18 directed runs pass. Without the
  comparison the invariant is violated. It simulates as fast as the base model (25 against 26 traces
  per second on a machine with load 39).
- **`guard.qnt`** (new): entries, request, five ways to finish. Invariants: bounded, unique, a refused
  request starts nothing, a remembered source starts only when asked or with more than twice the time,
  a limit is final, at most four stops for the four times 1, 100, 201 and 9,990. 5 directed runs and
  20,000 samples of 30 steps pass, 4 witnesses are reached. With the time rule removed it is violated.
  A first version counted launches instead of stops and was refuted: cancelled runs may repeat.
- **`Verified.lean`**: `pageSet_complete` (accepted means every page (i, t), 1 <= i <= t, is there),
  `pageSet_missing` (any missing page refuses the set), `reruns_cost`, `allowance_fits`. Proved with
  the pinned Lean, no `sorry`. The oracle gets the families `pageset`, `rerun` and `allow`, at least 10
  vectors each, including 0, 32, 33 and the largest `u64`. Odin must compare without overflow.

Shell, signals and hashing are covered by tests, not by a model.

## 9. Files

| File | Change |
|---|---|
| `odin/typeset/collect.odin` | new: `page_name`, `collect_pages` moved from `run.odin` (it would pass 1,000 lines) |
| `odin/typeset/guard.odin` | new: `Stops`, key, admission, `Document_Time` |
| `odin/typeset/compiler_darwin.odin` | new: `compiler_admit`, memo |
| `odin/typeset/run.odin`, `confine.odin`, `limits.odin`, `model.odin`, `typeset.odin`, `diagnostic.odin`, `stats.odin`, `sys_darwin.odin`, `sys_other.odin` | as above |
| `odin/typeset/typeset.qnt`, `guard.qnt`, `proofs/Verified.lean`, `proofs/Oracle.lean`, `replay/main.odin`, `tests/oracle/oracle_test.odin` | section 8 |
| `odin/typeset/tests/guard/guard_replay_test.odin` | new: replays `guard.qnt`, staged like `tests/grammar` |
| `odin/typeset/tests/stall/main.odin`, `tests/orphan/main.odin` | `stall:spin`; new program |
| `odin/typeset/guard_test.odin` and the tests of section 7 | tests |
| `odin/typeset/check.py`, `tests/typeset_full/check.py` | names, stages, controls |
| `tests/typeset/traces/prepare.itf.json`, `prepare-altered-phase.itf.json` | field `total` |
| `tests/typeset/traces/missing-last-page.itf.json` | new: minimized valid trace of `missingLastPageTest` |
| `raven.json`, `scripts/formal_parts.json`, `mise.toml` | the new model; the new trace under `traces`, replayed by `odin/typeset/replay`; description of the task |
| `odin/typeset/design.md`, `ODIN-PACKAGES.md`, `docs/migration/emaki-typeset-full.md` (5.2, 5.4, C3) | text. `ODIN-PACKAGES.md:277` still says that there is no sandbox |

Package boundaries do not change: `typeset` imports `base`, `core`, `markup`, `markup_cache` and
`spawn_attrs`. The Darwin hash uses CommonCrypto through libSystem. Odin core SHA-256 pulls in Foundation through CPU feature detection on the pinned toolchain, so the test uses it as an independent digest source.

### Task

`verify:typeset` exists and is in `[tasks.test]`. Only its description changes:

```toml
[tasks."verify:typeset"]
description = "Run every typeset package check (proofs, oracle, model replays, complete page sets, stopped and orphaned compilers, consumer and real compiler tests) with the separately pinned Typst compiler"
depends = ["builds:prepare", "build:port-raven"]
run = '''
set -eu
root=$(python3 -B scripts/odin_paths.py)
ODIN_BUILD_ROOT=$(dirname "$root")
export ODIN_BUILD_ROOT
mise exec typst@0.15.1 -- bin/raven builds run -- python -B odin/typeset/check.py
'''
```

## 10. Implementation steps

1. Add T1, T3, T4, T5, T6 and T7 as far as the base compiles them, and the orphan stage. Run them on the
   base and keep the log. For T4 to T7 it is enough to show the base numbers of section 7 with today's
   hooks and API.
2. Copy `typeset.qnt` and `guard.qnt` from the notes. Add `guard.qnt` to `raven.json`
   (`[{}, {"seed": 194, "samples": 3000}]`) and `scripts/formal_parts.json` (samples 3000, seed 194,
   steps 40, as for `typeset.qnt`). Move the definitions and theorems of `Rules.lean` into
   `Verified.lean` (`maxPages` exists there) and add the oracle families.
3. `limits.odin`: `page_set`, `rerun_admitted(old, new: u64)`, `allowance(deadline, limit, spent: u64)`.
   Write `rerun_admitted` as `new > 0 && old <= (new - 1) / 2`, which cannot overflow.
4. `model.odin`: `Flight.total`; `.Validate` compares `a.n`. A failed cleanup and `.Retry` clear it.
   Replay: field `total`; `an` is allowed for `validate`. Change the two stored traces by hand.
5. `collect.odin`: move and change the collector (4.1). The path of a page is built from page and
   total. Pass the total to `.Validate`. `PAGE_RANGE :: "1-32"` and the pattern.
6. `sys_darwin.odin`: `Child.life: i32` (-1 when none; set it in every constructor of a `Child`),
   pipe, `fcntl` (`#c_vararg`, needed on arm64), `adddup2`, `kill`; the optional parameter
   `lifeline := false` of `proc_spawn` and `proc_spawn_with`; the bounded `proc_kill_reap`; the table
   with `unresolved_add` and `unresolved_sweep() -> int`. Count the two pipe ends in `fds_opened` and
   `fds_closed`. Close `life` also in `proc_poll` when the child has ended or is lost. Same names in
   `sys_other.odin`, failing.
7. `confine.odin`: `LAUNCHER :: "/bin/dash"`, `LAUNCH_TEXT` exactly as in 4.3, `EXIT_SHELL_ERROR :: 2`,
   126, 127. `start_compiler` checks `LAUNCHER` like `SANDBOX_EXEC` and puts the six arguments in
   front; make `argv` 64 long. New hooks `cpu_seconds` and `file_blocks`, 0 means the real value.
8. `compiler_darwin.odin`: 4.6. Call it in `run_flight` before the scratch directory. A refusal counts
   in `launch_fails`, as a missing compiler does today. Hand the resolved path to `start_compiler`.
9. `guard.odin`: pure `stops_admit(items, key, ms, asked)` and `stops_record` over a slice, so that the
   replay can use a capacity of 2; the locked wrappers; the key; `Document_Time`. In `run_flight`, in
   this order: path checks, `unresolved_sweep`, compiler, allowance, `Stops`, scratch directory.
   `wait_for_child` sets `f.stop` to `None`, `Time` or `Limit` where section 4.4 says so.
10. `typeset.odin`, `diagnostic.odin`, `stats.odin`: the fields of section 5. Update the package comment.
11. `tests/stall`: read `main.typ` in the working directory; if it contains `stall:spin`, loop, else
    sleep as today. Finish `guard_test.odin`, the changed tests and the guard replay.
12. `check.py`: `TESTS_PER_FILE`, `REQUIRED_FILES`, `REQUIRED_THEOREMS`, `FAMILIES`, stages `guard_replay`
    and `orphan`, controls and their anchors. The ban on `/bin/sh`, `popen` and `execve` stays. Add: the
    text `"/bin/` occurs once in production files, in `confine.odin`, and `LAUNCH_TEXT` equals a copy in
    `check.py`. The private probes gain `compiler_admit`; public ones `Stops` and `COMPILER_PIN`.
13. `tests/typeset_full/check.py`: the arguments of the direct compile and the control. Then the texts.
14. Run the type check after every edit. At the end: `verify:typeset` with `ODIN_CHECK_CONTROLS=1`, the
    safety checker, `verify:packages`, `verify:check-modes`, and once `verify:typeset-full`,
    `verify:typeset-latex` and the task that runs `tests/last_markup/check.py`, because they start the
    compiler through this package.

## 11. Bukko

**Through Emaki automatically:** complete page sets, the bounded stop, the CPU and
file limits, the lifeline. This holds for `typeset_run/run.odin`, `typeset_run/figures.odin` and
`library_app/cmd/book_figures.odin`. It compiles unchanged.

**Bukko must change to get the rest:**

1. Own one `Stops` per session, outside `Run` and `Figure_Service`, which are made again with each
   pane, and pass it in all three `Config`s.
2. Set `again` for one run when the user asks to try again. Neither path has such a command today.
3. Give each `figures` call and each answer in `book_figures.odin` one `Document_Time`. Both already
   have a common deadline, so this only adds the limit of 20 s.
4. Pass `pin` for the compiler beside the program. A development install has no pin and stays
   unpinned. When Emaki checks the pin, `typst_compiler/find.odin` need not hash too.
5. `figure_compiler_verify` runs `typst --version` without confinement and waits without a bound after
   its kill (`book_figures.odin:209-226`). With a pin the call is unnecessary. Remove it there.
6. Show `Detail.remembered` ("Typesetting was stopped before. Edit the text or try again.") and use the
   message of `Bad_Output`; today it becomes "The preview failed".

## 12. Gekko gaps

- A small launch owner would serve `typeset`, `ffmpeg_source/sys_darwin.odin:331`,
  `terminal/process/darwin.odin:522` and Bukko's `figure_compiler_verify`: spawn with limits and a
  lifeline, kill PID and group, bounded wait, table of unresolved children. Wanted API:
  `launch(config) -> (Child, Error)`, `poll`, `stop(child, wait_ms) -> Confirmed | Lost | Running`.
  Until then the code stays private here, beside the launch it already has. No new framework binding.
- Seen twice: the check of the compiler file, here and in Bukko's `typst_compiler`.

## 13. Left open

1. A hard memory limit. `taskpolicy -m` exists on macOS but was not examined.
2. Scratch directories of a program that crashed. The compiler ends, its directory stays.
3. The memory of stops ends with the program.
4. The bounded stop in `ffmpeg_source` and `terminal/process`.
5. Bidirectional format characters in compiler messages (W6 of the research), and moving
   `Hooks.profile` out of production builds (W7).
6. A compiler that ignores SIGXCPU while the parent is only suspended.

## 14. Implementation notes

- Darwin file identity uses the SDK's 64-bit-inode `stat` layout. The compiler check and scratch file checks share that layout, with compile-time assertions for size and relevant offsets.
- T4 waits for a child exit with a bounded test observer while Emaki's normal watchdog is paused. The observer passes the kernel's exit status back to Emaki's wait seam. The observer gives a loaded scheduler time to deliver one CPU second and returns early when a mutant consumes two CPU seconds. The test requires SIGXCPU and no watchdog kill.
- The two-page reachability witness and the aggregate-pixel mutation use directed model runs. The randomized simulation and native trace replays also run.
