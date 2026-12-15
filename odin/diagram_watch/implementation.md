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

## Deviations from design.md

- Startup compatibility validation runs after `session_init`, not before.
- The service timer still ticks at 20 ms; only the poll is gated to 250 ms.

## Scope of verification

- `watch.qnt` parse counts are exact only for identical bytes; the replay checks the real count
  as `model <= real <= model + 2 * bad`.
- No `Window.lean` / `window.qnt` extension for reload; the lifecycle rule is proved in
  `Watch.lean` only.
- The builtin asset must match the SHA-256 of the original Rust asset at
  revision 6937479. The smoke harness checks the exported IDs separately.
- The native run drives the retained timer and observes a same-ID size
  change, successful reload and orderly exit. Other failure paths use
  deterministic headless fixtures.
