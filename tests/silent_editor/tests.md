# Silent editor tests

`mise run verify:silent-editor` runs `check.py`, which writes one log per stage under
`.raven/silent-editor/` and prints each log path relative to the checkout.

| Stage | What it does |
| --- | --- |
| policy | `odin test odin/silent_policy` |
| lean | `raven lean prove Silent.lean` |
| quint | `raven quint check`, named traces via `quint test --out-itf`, witness runs that must violate `witness_no_delivery` and `witness_no_wake` |
| replay | builds `replay/`, replays every named trace through the production decisions, runs `replay_controls.py` (tampered delivery, wake and denial decisions must be rejected at that step) and random traces through the Raven runner |
| editors | three windowless `rich_editor` tests: rejection before setup, scoped grant, driver ownership |
| native | builds `native/` and runs `edit`, `stop`, `range`, `reject` as separate bounded children with stdin closed |

Native modes:

- `edit`: after a completed frame, `insertText:replacementRange:` replaces 東京 by 京都
  in 東京です on the borrowed view. The probe requires exactly 京都です, a client
  notification, a later completed frame, balanced GPU counts, an inert process and
  window at every delivery, an unchanged forbidden-operation count, and after
  teardown a refused late insertion with unchanged bytes and generation.
- `stop`: the callback requests close at once; no edit, no second callback.
- `range`: an out-of-range replacement is refused and changes nothing.
- `reject`: conflicting flags are refused before setup; no callback, no pin.

Every probe has a finite turn budget that fails on exhaustion, uses local state only
and never enumerates windows, posts events, touches the clipboard or runs
interactively.

The hidden viewer migration is `mise run test:document-viewer`.

Pending a run on a machine with Metal: nothing in this directory has been executed by
its author in a restricted sandbox; the verifier owns the first execution.
