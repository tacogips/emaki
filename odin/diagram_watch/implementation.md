# Diagram library reload

Design: `design.md` (approved, five review findings resolved). Findings: `design-review.md`.

## Files

| File | Role |
| --- | --- |
| `admission.odin` | limits and checked arithmetic: `within`, `size_admit`, `succ`, `elapsed_due`, `charge_for` |
| `quota.odin` | 128 MiB quota allocator with a 16-byte header, peak admission, fail-at injection |
| `reader.odin`, `reader_darwin.odin` | `Reader` seam; real reads: lstat, `O_NOFOLLOW`, fstat identity, bounded loop, EOF probe, exactly one close |
| `watcher.odin` | two-pass observe, byte-identity records, dup/compat caches, proposal, verify, accept, retire, bounded diagnostics |
| `Watch.lean` | proofs: arithmetic, quota invariant, owner lifecycle, reload lifecycle rule |
| `watch.qnt` | Quint model: two sources, versions, bad/missing, due time, busy, stage failure, counts |
| `replay/main.odin` | replays Quint ITF traces on a real headless Host; negative controls via `DIAGRAM_WATCH_NEGATIVE` |
| `check.py` | every focused check, logs under `.raven/diagram-watch-<step>.log` |
| `*_test.odin` | admission/quota, scripted-reader scenarios, real-file tests (darwin) |

Outside the package (narrow, required by ownership):

- `odin/diagram_catalog/merge.odin`: `merge_catalogs`, k-way merge, cross-part duplicate rejection.
- `odin/diagram_edit/compat.odin` (+ `compat_test.odin`): `catalog_validate` over current, undo and redo
  revisions; `catalog_stage` / `restore` / `commit` token.
- `odin/diagram_window/watch.odin`: reload transaction, service tick hook, lifecycle rule
  `lc_catalog_reloaded`. Edits in `host.odin`, `draw.odin`, `run.odin` (`--library`), `smoke.odin`
  (reload smoke protocol), `integration_test.odin`; new `watch_test.odin`.

## Behaviour

- Default: builtin catalog only, no watcher, no timer demand. `--library PATH` is repeatable
  (max 16), order is the merge order, errors are reported before any I/O.
- Polling: only from the retained service timer (`host_tick`), gated to 250 ms on a monotonic
  clock; a backward clock is never due; never from a GPU callback; skipped while busy,
  stopping or failed.
- A poll reads every path (Pass 1). Identical bytes (exact comparison, not mtime) are
  `Unchanged`: no parse, no merge, no damage. Changed bytes parse once; duplicate and
  incompatibility outcomes are memoised by the byte vector (compatibility also by session
  generation).
- Reload transaction: compat validate, preflight, stage plus spare presenter, Pass 2 verify,
  bind, commit. Any failure unwinds to the previous catalog; the next due tick retries.
  Semantic conflicts are cached, transient ones are not.
- Commit preserves document, dirty state, baseline, camera, selection, undo/redo; advances
  generation, descriptor and catalog epoch; clears tool, capture, swallow, token; one wake.
- Teardown: `host_watch_stop` first, then timer invalidation, then owners; the watcher is
  destroyed before the builtin catalog.
- Smoke: `--smoke --library ...` prints `smoke-loaded`, `smoke-ready`, `smoke-reloaded`,
  and requires 5 verified frames.

## Intended differences from the Rust LibraryWatcher

1. Startup and reload are transactional: a bad library at startup fails the open instead of
   yielding a partial initial catalog.
2. Content identity is exact bytes, not a hash or mtime.
3. Duplicate shape IDs across sources (and against the builtin) reject the whole snapshot.
4. One failing source blocks the whole new snapshot; the old one stays.
5. Stricter compatibility checks than Rust (ports, adjustments, label slots on every undo/redo
   revision).

## Review-retry changes (second implementation pass)

- `reader_darwin.odin`: the pre-read check compares the whole `Ident` (dev, ino, size, mtime,
  ctime) of `fstat` with `lstat`, not only dev/ino.
- `watcher.odin`: `dup_key`/`cmp_key` are released on `Unchanged`, on a changed vector and (the
  compatibility key) on a session generation change, so a stale key never pins records in the
  quota. The unused `save_diag` slot was removed.
- `host.odin`: save failures live in a separate `save_fail` slot (`set_save_failure`), shown in
  the title and never overwritten by "libraries reloaded" or any other status. A verified save
  clears it.
- `host.odin`: `host_request_close` called while `busy` (reload transaction, smoke failure, draw
  failure) only records `close_pending`; AppKit's `request_close` runs in `host_leave`.
- `odin/diagram_catalog/merge.odin`: misaligned `meta` is `Invalid_Argument`; new
  `merge_test.odin` (order, headers, duplicates with ordinals, argument checks, fail-at sweep).
- `odin/diagram_window/Window.lean`, `window.qnt`, `replay/main.odin`: a reload step
  (`reloadReq`/`reloadWait`, `reloadR`, op `reload`) for live editable and read-only windows,
  refined `gen_authorized` (an edit, a fresh open, or exactly one reload), `read_only_gen`,
  `reload_preserves_document`, `reload_stales_prepare`, `reload_available`; Quint witnesses
  `reload_read_only_run`, `reload_preserves_dirty_run`; the replay stages, admits and commits a
  reload through `edit.catalog_stage*` and `lc_catalog_reloaded` on the real headless host.
- `watch.qnt`/`replay/main.odin`: actions `back` (backward clock) and `late` (service tick after
  stop), `timer_needed` is compared, and the negative controls `publication`, `authority`, and
  the new `quota` fire at the commit transition, not at step 0. A `quota` check compares
  `watch.within` against 128-bit arithmetic on boundary vectors.
- `check.py`: `.raven/raven quint check` for both models, `Window.lean`, window witnesses,
  window random run, window replay, and the watch witness traces are exported (`--out-itf`) and
  replayed with the random traces.
- Tests: conflict-cache lifetime (watcher), failed second initial file, save-failure slot,
  overlay headroom with a removed Insert tool (window). `file_test.odin` fixtures are under
  `TMPDIR`.

## Deviations from design.md

- The service timer still ticks at 20 ms; only the poll is gated to 250 ms.

## Loop 4 status

Verified by the previous pass's `.raven/diagram-watch-check.log` (all 27 `check.py` steps exit 0,
`test-edit` 49/49): the pre-session `catalog_validate_doc`, the shared `Compat_Scratch` with
`region_reset`, and `diagram_edit/compat_more_test.odin`. Those items are no longer unverified.

## Loop 6 changes

- Stop during an in-flight reload (review finding 1): `watch.observe` returns `.Busy` and clears
  the candidate when `watcher_stop` ran during Pass 1; `watch.verify` and `watch.accept` refuse a
  stopped watcher; `host_reload_stage` rechecks `h.stopping || w.stopped` before Pass 2 and before
  the bind; `host_watch_tick` issues no display request once `h.stopping`. The test
  `a_stop_inside_the_reload_leaves_a_consistent_host_and_frees_everything` now asserts the tick
  is not `.Committed`, no commit or catalog change, and exactly one read (Pass 1 only).
- `diagram_window/draw.odin`/`host.odin`: test seam `Host.timer_fault` makes the headless
  `timer_start` fail.
- `diagram_window/watch_lifecycle_test.odin` (new, review finding 5): the startup label-slot
  matrix (text_rect alone, declared slots with and without `main`, neither) and a missing stored
  adjustment with `--library`; an injected final `controller_bind` failure (the controller holds a
  newer catalog epoch) that changes nothing and whose retry commits; a draw queued inside the
  reload guard wakes exactly once across `host_leave`; a GPU completion that predates a reload
  through the real lifecycle slots acknowledges only its own serial with zero reads; timer-start
  failure at `host_init`; a close requested inside a reload waits for the unwind; close with a
  pending frame times out, pins storage, stops the watcher and never polls again.
- `diagram_window/replay/main.odin`: stale comment above `apply_reload` replaced.

### Not done in Loop 6 (reviewer findings 2, 3 and 4 remain open)

Rewriting `Window.lean`, `window.qnt`, `Watch.lean`, `watch.qnt` and the two replays needs the
Lean, Quint and Odin toolchains to check each step; without them every change would risk
breaking the currently passing proof and replay steps. They are listed under "Open items".

### Loop 5 edits (verified by the previous verify run)

- `diagram_watch/reader_darwin.odin`: a test seam, `Fs_Hook` (field `hook` of `Fs_Counters`, nil
  in production) called at `Pre_Open` (after the path `lstat`), before every data or EOF-probe
  `read` (it may take over the call and return a count or `-1` with an errno) and at
  `Pre_Fstat_After` (before the closing identity comparison).
- `diagram_watch/fault_test.odin` (new, real files under `TMPDIR`): pre-read replacement
  (`Changed`, zero reads), early EOF (`Short`), `EINTR` retries counted in the read budget, a hard
  read error, three-byte short reads, growth (`Grew`), truncation (`Short`), same-size in-place
  rewrite (`Changed`), `MAX_READS_PER_FILE` exhaustion by one-byte reads and by endless `EINTR`
  (`Budget`). Each checks descriptor balance and zero leaks.
- `diagram_window/smoke.odin`: `write_json_string` (a builder form) backs `print_json_string`.
- `diagram_window/watch_test.odin`: `Lib_Fake` gained `on_read_at`/`on_read`/`on_data`, a callback
  run inside the Nth library read, i.e. inside `host_enter..host_leave`.
- `diagram_window/watch_more_test.odin` (new): startup refusal with `--library` for a missing port
  and a missing shape; an allocation fault sweep through presenter staging (every failed attempt
  leaves `state_equal` and the retry commits, zero leaks); `overlay_rev == max(u64)` refusal with
  exactly one bump left committing; frames through `compose_prepare` from both presenter slots
  with strictly newer revisions; a zero-extent resize and focus loss queued inside the reload
  guard applied by `host_leave`, then the resume wake; read-only commits while suspended, deferred
  and requested; `host_draw`/`drain_slots`/`reconcile_now` never read libraries; a stop issued
  inside a reload; a real failed `host_save` plus `build_title` across a reload; `--smoke`
  option order and JSON escaping.
- `diagram_window/replay/main.odin`: the `reload` action now runs the production
  `host_watch_tick` on a headless host that was opened with a library (a scripted reader of two
  alternating compatible definitions and a fake clock). It no longer stages the unchanged
  catalog by hand.

Earlier unbuilt-then-verified item, kept for the record: review finding 5 (design deviations):

- `diagram_edit/region.odin`: new `region_reset` (keeps the newest chunk, zeroes the used part).
- `diagram_edit/compat.odin`: `rev_compat` now takes a shared `Compat_Scratch` (Region + evaluator
  scratch) that `catalog_validate` creates once and resets between current, undo and redo
  revisions; new `catalog_validate_doc(doc, catalog, allocator, rep)` checks a parsed document
  before any session exists (a structurally invalid document passes and is left to
  `session_init`; `rep.id` is cleared).
- `diagram_window/host.odin`: `host_open_document` validates the parsed document with
  `catalog_validate_doc` before `edit.session_init`; the old post-init `catalog_validate` call
  is removed. The diagnostic text is unchanged.
- `diagram_edit/compat_more_test.odin` (new): `Missing_Adjustment`, `Missing_Element`, history
  label slots in undo/redo, `catalog_validate_doc`, an allocation fault sweep for
  `catalog_validate` (`.Allocation`, no leaks, retry succeeds) and `region_reset`.
  `Stale_Port` is a defensive branch behind the earlier lookups (the router warns only for what
  they already refuse), so only its `compat_is_semantic` classification is tested.
- `.raven/diagram-watch-check.log` predates the Loop 5 edits above and is stale for them.

## Loop 8 changes

- `Watch.lean` (review finding 2): `size_admit_iff`; `alignOk` (power of two up to 4096) with
  `align_bit_trick` (the Odin `a != 0 && a & (a - 1) == 0` test, for every alignment up to 4096);
  `chargeFor` with `chargeFor_spec`, `chargeFor_complete`, `chargeFor_worst_case`
  (`header + (align - 1) + size <= max(int)` implies the charge exists and is the exact padding
  plus size) and `chargeFor_pad` (header-capable, at least the alignment, a power of two);
  `reloadW` (generation, descriptor and demand each need room below `2^64 - 1`) with
  `reloadW_bounded` and `reloadW_refuses_at_max`; quota with explicit reservations `R`/`RStep`
  (reserve, commit, rollback, free, refuse) with `rinv_reach`, `alloc_failure_rollback`,
  `resize_peak_held` (both blocks held at the peak, old charge released once) and
  `resize_failure_preserves`; ownership with `P`/`PStep` (stage flag, observed record aliasing the
  active or proposed record, timer reachability, destroy) with `pinv_reach`,
  `timer_precludes_free`, `active_never_freed`, `observe_aliases_active`.
- Lean-vs-Odin boundary vectors: the tables between the `VECTORS` markers of `Watch.lean`
  (each value proved by `decide`) and of `vectors_test.odin` (asserted against production
  `within`, `elapsed_due`, `succ`, `size_admit`, `charge_for`). `check.py` step `lean-vectors`
  requires the two tables to be token-for-token identical.
- `watch.qnt` (finding 3) was rewritten: exact retained-record accounting (active record,
  retained observation, parsed flag, stop at the first malformed record), duplicate-conflict
  cache with Unchanged invalidation, Pass-2 instability (poll `a = 2`), edit/undo/redo with a
  read-only flag, history depths and generation = commits + edits, destroy and reopen, and
  eleven deterministic runs. Version 3 of a scripted file keeps the builtin shape id (a merge
  duplicate). The compatibility conflict cache needs a document that references a library shape
  and stays covered by native tests only.
- `replay/main.odin`: compares seen/parsed/duplicate cache/last/pending/history/read-only/edits
  from the real watcher and host, and the parse count exactly (the `+ 2 * bad` relaxation is
  gone). Edits go through the production key hook (the init selects all like the window replay).
  The negative controls now fire at their intended transitions: `parses` on an admitted poll,
  `authority` on an edit of a read-only document, `quota` on a commit against a real
  `watch.Quota` exact-fit probe (84 + 16 = 100). Known remaining weakness: `apply_poll` still
  writes `h.lc.req`/`ack` to start every poll from an idle window.
- `diagram_window/window.qnt` and `replay/main.odin` (finding 1): prior-state ghosts `pphase`,
  `pw`, `pundo`, `predo`, `pclean`, `pbaseline` are in `S`, set by `post` from the pre-step state,
  decoded and compared against the real host snapshot taken before every step (also for rejected
  steps on a destroyed host); `safe` requires, for `op == "reload"`, unchanged document, history,
  clean and baseline, and a live prior phase with generation + 1 exactly when it took effect;
  witness `reload_pending_frame_run` reloads with a submitted frame in flight and completes the
  older frame afterwards (`ack < demand`, request retained).

## Verification result

The Loop 8 run of `python -B odin/diagram_watch/check.py` passed, including the Lean boundary vectors, Quint replays and negative controls. See `review-loop.md` for the review scope.

## Open items

- The compatibility-conflict cache is not in `watch.qnt` (see above); `apply_poll` writes the
  lifecycle damage serial to start from an idle window.

## Scope of verification

- The window proof constrains the natural-number representations of
  deferred and suspended flags to 0 or 1. The reload transition preserves
  those bounds, increments the generation, and invalidates the old prepare.
- Rebinding the input controller during reload prevents a second descriptor
  and demand bump on the next event. The three-state regression fails at
  undo when that bind is removed. The replay also admits sequence 4 for
  the directed post-close rejection probe.
- `watch.qnt` parse counts are exact (retained-record model); the replay compares them with
  equality.
- The builtin asset must match the SHA-256 of the original Rust asset at
  revision 6937479. The smoke harness checks the exported IDs separately.
- The native run drives the retained timer and observes a same-ID size
  change, successful reload and orderly exit. Other failure paths use
  deterministic headless fixtures.
