# diagram_watch tests

Run `python3 -B odin/diagram_watch/check.py` (or `mise exec -- python -B ...`) for every focused
check; logs are `.raven/diagram-watch-<step>.log` and the summary is
`.raven/diagram-watch-summary.log`. The replay must match every exported trace (the 50 random
ones plus the deterministic `*_run` witnesses), then reject each intentional perturbation
(`publication`, `epoch`, `authority`, `parses`, `quota`) with the corresponding field diagnostic.

The separate window replay checks all named scenarios exported from
`window.qnt`, the minimized `odin/diagram_window/tests/reload-empty-undo.itf.json`
and 100 random traces. The regression must preserve descriptor and demand
at 2 after a reload and an empty undo. Removing controller rebinding makes
both counters reach 3. The watch replay checks 50 random traces and six
directed scenarios. All replay checks require zero leaks and bad frees.

Run `mise run smoke:diagram-watch` to exercise native Metal presentation,
atomic replacement and shutdown in a real window.

| Area | File | Covers |
| --- | --- | --- |
| Arithmetic, quota | `admission_test.odin` | boundaries of `within`, `size_admit`, `succ`, `elapsed_due`, `charge_for`; alloc/free/resize, peak, fail-at |
| Watcher scenarios | `watch_test.odin` | Rust sequence (initial, edit, invalid, restore), same-size different bytes, multi-source, duplicates, builtin collision, read faults, Pass-2 race, semantic vs transient, one proposal, polling clock, limits, diagnostics escaping/UTF-8 cut, alloc fail-at sweep, repeated cycles |
| Real files | `file_test.odin` | exact bytes, empty, limit, symlink, FIFO, directory, descriptor balance, atomic rename, delete, restore |
| Adapter faults | `fault_test.odin` | `Fs_Hook` seam over real files: pre-read replacement, early EOF, EINTR, hard error, short chunks, growth, truncation, same-size mutation, read budget |
| Window lifecycle | `odin/diagram_window/watch_lifecycle_test.odin` | label-slot matrix and missing adjustment at startup, final bind failure rollback, queued redraw wakes once, older GPU completion after reload, timer-start failure, close inside a reload, close with a pending frame pins and never polls (built and passing as of Loop 7) |
| Lean boundary vectors | `odin/diagram_watch/vectors_test.odin`, `check.py lean-vectors` | the `Watch.lean` tables compared token for token and asserted against production (Loop 8, passed) |
| Window reload faults | `odin/diagram_window/watch_more_test.odin` | startup refusal, staging allocation sweep, overlay_rev boundary, both presenter slots, queued zero resize and blur in the guard, read-only commits in every display state, no draw-path reads, stop during reload (no commit, no Pass 2 read), save failure title, smoke options/escaping |
| Catalog merge | `odin/diagram_catalog/merge_test.odin` | `merge_catalogs`: order, headers, duplicate ordinals, argument checks, misaligned meta, fail-at rollback |
| Cache lifetime | `watch_test.odin` | `dup_key`/`cmp_key` released on vector change, generation change and `Unchanged` |
| Compatibility | `odin/diagram_edit/compat_test.odin` | removed port/shape, undo/redo revisions, label slots, stage tokens; `compat_more_test.odin` adds `Missing_Adjustment`, `Missing_Element`, `.Allocation`, history label slots, `catalog_validate_doc` (`Stale_Port` only by classification: defensive branch) |
| Window | `odin/diagram_window/watch_test.odin` | CLI, default no watcher, startup, compatible reload preserving state, one wake, read-only, incompatible cached and retried, failure unwinds, fake-clock gates, busy/stopping, leak check, lifecycle rule, smoke protocol |
| Proofs | `Watch.lean` | arithmetic, quota invariant, owner and reload rules |
| Model | `watch.qnt` | invariants `safe`; runs `commit_once_run`, `one_bad_blocks_all_run`, `stage_retry_run`, `rate_limit_run`, `backward_and_late_run`, `restore_identical_run`; random 1000 samples, 60 steps, seed 12345 |
| Replay | `replay/` | ITF traces on a real headless Host; negative controls `publication`, `epoch`, `authority`, `parses`, `quota` must fail |
| Boundaries | `check.py deps-*` | diagram_watch must not import vendor/gekko; the CLI requires diagram_watch and vendor/gekko/metal |

Regression: any minimized failing trace goes under `tests/` per AGENTS.md.
