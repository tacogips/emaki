# Editable lasso · implementation notes

This records what was written after design approval and what no run has yet
confirmed. Nothing here was executed by the author. The coordinator owns
`git diff --check HEAD` and `mise run --jobs 1 verify:editable-lasso`.

## What exists

* `odin/editable_lasso/editable_lasso.odin` is the portable adapter. It imports
  headless lasso, `base:runtime` and `core:sync` only. It owns the attachment
  lifetime, epoch, a checked monotone surface revision, copied publication
  storage with the 65,536 target and 16 MiB limits, the single settlement owner
  around `lasso.Controller`, one armed next-frame request per stroke and the
  scalar `guard`.
* `odin/editable_lasso/editable_lasso_test.odin` holds unit tests for Unicode
  selection, edit between down and up, two-tick timeout, repeated publication
  notices, a retired request against a reattached lifetime, a missing touched
  block, revocation without revival, escape, blur, duplicate down, invalid
  polygons, reentrancy from the sink, limits and allocation faults.
* `odin/editable_lasso/proofs/Verified.lean` defines an independent `Accepts`
  predicate and proves the exported `guard` equals one exactly when it holds.
  It also derives rejection for each single differing component and non-revival
  under a checked epoch advance. It proves the guard only.
* `odin/editable_lasso/editable.qnt` models attachment, publication, notice,
  revocation, edits and callback delivery. `replay/main.odin` drives the real
  public operations from decoded inputs and compares presence, live frame, block
  text, stamp, phase, token, ticks, pending request, wakes, tried stamp,
  deliveries, the terminal event and per-token history after every action.
  `replay/mutate.py` builds isolated copies that omit the revision check, omit
  the lifetime check, count a publication as a tick and duplicate delivery. Each
  must fail at its named first field and an unmutated copy must replay green.
* `odin/workspace_host/lasso.odin` attaches a Code pane (`attach_lasso`),
  samples live inputs, projects the real `code_draw` slices through Gekko
  shaped cluster stops, routes pointer, Escape and blur through the existing
  pane callbacks and paints the overlay inside the body clip after the content.
  Small hooks went into `pane.odin`, `code.odin` and `events.odin`.
* `tests/editable_lasso/consumer_test.odin` is a public-API consumer with real
  shaped stops and hand-written UTF-8 expectations.
* `mise.toml` has the new `verify:editable-lasso` task. No existing task changed.

## Known gaps

* Rich panes attach through `lasso_project_rich`. It clips the current
  rich_layout rows and media to the text clip, converts them with
  `lasso/layout.convert` and takes block text per logical line of the layout
  text. It was written after the last observed run and has not been executed.
  The layout generation, scroll, style and viewport are the Rich inputs. Media
  targets are only exercised if the Rich seed in the workspace consumer holds a
  media element, and it does not, so media rectangles are still untested here.
* `tests/editable_lasso/workspace` drives a Code and a Rich pane on real
  offscreen Gekko surfaces at 1x and 2x and reads pixels back (hit fill, stroke
  width, no closing edge, edit between press and release, retry, revocation,
  teardown, Document refusal). It was written without being run. Expected
  values for the Code pane assume the plain row is one shaped slice, so a
  tokenizer split would change the target bytes. It does not run the two tick
  timeout through a pane or the disabled overlay mode. The stroke is drawn as 2
  point square dots because the canvas has rectangle fills only.
* The replay owner is a counter. Real pane edits, scroll and wrapping are not
  part of the replay.
* Only visible rows have block text. Offscreen reads through the live line index
  are not implemented. Bidi secondary stops are ignored.
* The pass serial and layout generation are not inputs. Bounds, clip, extents,
  scale, scroll, heightmap revision, font size and engine revision are compared
  exactly on every read instead.
* Revocation runs on detach and through `lasso_revoke`. Suspension and metrics
  changes rely on the exact input comparison and do not advance the epoch yet.
* A pending request is consumed by the next successful draw. `lasso_finish`
  now asks the host for one more frame while a request is still armed. The
  pointer release already damages the pane. Projection also runs with the
  overlay off, whenever no live publication exists.
* The task runs `raven lean bindings` into a private directory and checks that
  `raven_editable_guard` is generated. No native call was compared with
  `editable_lasso.guard` and the shared `lean-odin/lean.odin` is untouched.
* `MAX_POINTS` is enforced in `move` and `up` and covered by a unit test.
* Preview hit boxes are recomputed per draw and not cached by publication.
* No allocation counting through real draw calls and no aborted draw test.
* Tests could not be run by the author, so compile and runtime failures are
  possible in every new file.

## Next integration notes

1. Add `verify:editable-lasso` to the aggregate once it passes with logs.
2. Fix whatever the first run of the workspace consumer and Rich projection shows.
3. Add a Rich seed with media and a pane level two tick timeout case.
4. Compare native guard calls against the generated bindings.
5. Review evidence before changing the two ODIN-PARITY.md rows.
