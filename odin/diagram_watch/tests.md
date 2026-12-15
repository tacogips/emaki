# diagram_watch tests

Use `mise run verify:diagram-watch` for the headless tests and proofs.
The replay must match 50 traces, then reject four intentional perturbations
with the corresponding field diagnostic. The independent Lean check audited
61 theorems. `mise run smoke:diagram-window` exercises the four-frame baseline.
`mise run smoke:diagram-watch` drives a real Metal window, waits for the fourth
completion before atomically replacing one of two libraries and verifies all
13 merged IDs. The observed generation advanced from 1 to 5, catalog epoch
from 2 to 3 and session epoch stayed at 1. Five frames passed verification.

| Area | File | Covers |
| --- | --- | --- |
| Arithmetic, quota | `admission_test.odin` | boundaries of `within`, `size_admit`, `succ`, `elapsed_due`, `charge_for`; alloc/free/resize, peak, fail-at |
| Watcher scenarios | `watch_test.odin` | Rust sequence (initial, edit, invalid, restore), same-size different bytes, multi-source, duplicates, builtin collision, read faults, Pass-2 race, semantic vs transient, one proposal, polling clock, limits, diagnostics escaping/UTF-8 cut, alloc fail-at sweep, repeated cycles |
| Real files | `file_test.odin` | exact bytes, empty, limit, symlink, FIFO, directory, descriptor balance, atomic rename, delete, restore |
| Catalog merge | `odin/diagram_catalog` tests | `merge_catalogs` |
| Compatibility | `odin/diagram_edit/compat_test.odin` | removed port/shape, undo/redo revisions, label slots, stage tokens |
| Window | `odin/diagram_window/watch_test.odin` | CLI, default no watcher, startup, compatible reload preserving state, one wake, read-only, incompatible cached and retried, failure unwinds, fake-clock gates, busy/stopping, leak check, lifecycle rule, smoke protocol |
| Proofs | `Watch.lean` | arithmetic, quota invariant, owner and reload rules |
| Model | `watch.qnt` | invariants `safe`; runs `commit_once_run`, `one_bad_blocks_all_run`, `stage_retry_run`, `rate_limit_run`, `restore_identical_run`; random 1000 samples, 60 steps, seed 12345 |
| Replay | `replay/` | ITF traces on a real headless Host; negative controls `publication`, `epoch`, `authority`, `parses` must fail |
| Boundaries | `check.py deps-*` | diagram_watch must not import vendor/gekko; the CLI requires diagram_watch and vendor/gekko/metal |

Regression: any minimized failing trace goes under `tests/` per AGENTS.md.
