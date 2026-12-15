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

- Startup compatibility validation runs after `session_init`, not before.
- The service timer still ticks at 20 ms; only the poll is gated to 250 ms.
- `catalog_validate` still allocates scratch per revision (bounded, freed each time).

## Open items (not done in this pass)

- No Lean `charge_for` alignment proof, no quota reservation/rollback steps or record aliasing in
  `Watch.lean`, no Lean-vs-Odin exported boundary vectors (only the replay's independent
  `within` check and the hand-written `admission_test.odin` boundaries).
- `watch.qnt` has no edit/undo/redo, Pass-2 instability or destroy/reopen actions; those are
  covered by native tests only. Parse counts remain a bound (`model <= real <= model + 2*bad`).
- Missing tests: `compat_test.odin` cases for `Missing_Adjustment`, `Missing_Element`,
  `Stale_Port`, `.Allocation` and history label slots; window tests for staging and bind
  failure rollback, both presenter slots, queued input across `host_leave`, older GPU
  completion, read-only commit while suspended/deferred/requested, timer-start failure,
  drain-timeout pinning, `--smoke --library` permutations; adapter-level short read/EINTR/growth
  faults; a test for the pre-read identity mismatch (needs a seam between lstat and fstat).

## Scope of verification

- The window proof constrains the natural-number representations of
  deferred and suspended flags to 0 or 1. The reload transition preserves
  those bounds, increments the generation, and invalidates the old prepare.
- Rebinding the input controller during reload prevents a second descriptor
  and demand bump on the next event. The three-state regression fails at
  undo when that bind is removed. The replay also admits sequence 4 for
  the directed post-close rejection probe.
- `watch.qnt` parse counts are exact only for identical bytes; the replay checks the real count
  as `model <= real <= model + 2 * bad`.
- The builtin asset must match the SHA-256 of the original Rust asset at
  revision 6937479. The smoke harness checks the exported IDs separately.
- The native run drives the retained timer and observes a same-ID size
  change, successful reload and orderly exit. Other failure paths use
  deterministic headless fixtures.
