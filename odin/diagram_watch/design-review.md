# Design Review: `odin/diagram_watch`

**Verdict:** **APPROVED** (`approved: true`)

## Scope and independent verification

Independently inspected the revised `odin/diagram_watch/design.md` against:
- Reference sources for `6937479572a8e8fa83aecd514469fa73a44d409d` in `.raven/diagram-watch-reference/crates/` (`watcher.rs`, `mod.rs`, `flowchart.shapes.jsonl`).
- Production packages: `odin/diagram_window/` (`lifecycle.odin`, `host.odin`, `draw.odin`, `run.odin`, `smoke.odin`, `Window.lean`, `window.qnt`, `replay/main.odin`, `integration_test.odin`), `odin/diagram_catalog/` (`load.odin`, `types.odin`, `assets/flowchart.shapes.jsonl`), `odin/diagram_edit/` (`session.odin`, `model.odin`), `odin/diagram_input/` (`controller.odin`), `odin/diagram_presenter/` (`presenter.odin`), `odin/diagram/` (`eval.odin`), `vendor/gekko/window/session.odin`, and `mise.toml` (`test:diagram-window`).
- Prior design review findings (1–5) and design-stage logs (`.raven/watch-design.nlIoNv5P/check.log` exit `0`, `.raven/watch-design.sB6ZeGgi/check.log` exit `0`, `.raven/watch-design-retry.iuSVhC8v/check.log` exit `1` as reported, `.raven/watch-design-retry.dJ6OcsBz/check.log` exit `0`).
- Independent review verification run: exit `0`, complete log at `.raven/watch-design-review.tRUXBL2l/check.log`, confirming Odin `dev-2026-12-nightly:709b1cf`, standalone Quint `0.35.0`, executable `.raven/raven`, and byte-identical `flowchart.shapes.jsonl` (11 unique shapes).

---

## Resolution of Prior Findings

1. **`diagram_window` lifecycle contract & post-`host_leave` display dispatch — Resolved.**
   - `lc_catalog_reloaded(lc, gen_now) -> (accepted, want)` specifies exact preconditions (`phase == .Live`, `!failed`, `gen < max(u64)`, `gen_now == gen + 1`, `dsc < max(u64)`, `demand < max(u64)`), byte-for-byte unchanged rejection without latching failure or violation, shared preflight predicate, and newly-outstanding `want` semantics.
   - `Window.lean` (reload request/wait constructors, `clean` projection, refined `gen_authorized`, damage coverage, `read_only_baseline`), `window.qnt` (reload action, prior-state ghost, updated `safe`, deterministic cases), and `diagram_window/replay` (real headless host reload with alternating compatible fixtures) are explicitly kept in sync with `lifecycle.odin` and `test:diagram-window` without modifying `mise.toml`.
   - `host_enter`/`host_leave` explicitly serializes Pass 1 through commit/rollback with no AppKit calls inside the guard, snapshotting `h.display_requests` before `host_leave` and gating post-leave `host_request_display` on `want && h.lc.phase == .Live && !h.lc.failed && h.lc.req && !h.lc.susp && !h.lc.deferred` with unchanged `h.display_requests`.

2. **Poll transaction ordering & deterministic compatibility caching — Resolved.**
   - The pipeline is now single-order and matches the diagnostic phase order `(read, parse, merge, compatibility, preflight, staging, final verification, bind)`: Pass 1 read -> exact byte comparison (early return with 0 parses, 0 merges, 0 Pass 2 reads, 0 damage when equal to active) -> uncached per-source parse -> pre-allocation duplicate and `(full vector, session_generation)` incompatibility cache checks -> strict merge -> Steps 1–3 compatibility/preflight/editor rollback-token/staged presenter -> Pass 2 verification right before Step 4 `controller_bind` -> infallible commit.
   - Deterministic semantic conflicts (duplicates, missing referenced shape/port/adjustment/label slot) are separated from transient failures (I/O, races, quota/allocation, staging, counter exhaustion, bind rejection), which are never cached and retry on later due ticks.

3. **Quint replay boundary & `odin/diagram_watch` package isolation — Resolved.**
   - `odin/diagram_watch` stays headless and free of `diagram_window` and `vendor/gekko` imports (`deps.py` verified).
   - Replay lives in a separate executable package `odin/diagram_watch/replay` importing both `diagram_watch` and `diagram_window` and driving a real headless `Host` + watcher with zero mocked observables, single guarded poll actions (no borrowed proposals suspended across trace rows), and epoch freshness/equality relations allowing gaps.

4. **Lean quota proofs, `ctrl.exhausted`, label-slot semantics, and `Host.prs` coupling — Resolved.**
   - `Watch.lean` covers positive power-of-two header-capable alignment, checked additions for `header + (align - 1) + size`, resize peak admission (`used <= limit && new_charged <= limit - used` while `old_charged` remains live), reservation accounting, rollback/refund conservation without underflow, ownership/ref-counting/aliasing/timer reachability, and Odin boundary comparison vectors.
   - Step 2 preflight requires `!h.ctrl.exhausted` and `h.ctrl.overlay_rev <= max(u64) - 2` when resetting a removed Insert tool (verified `edit.cl_str(a, "")` allocates nothing, so reset to `.Select` is allocation-free), or `<= max(u64) - 1` otherwise.
   - Step 1 label-slot validation matches `odin/diagram/eval.odin:520-533` verbatim and runs identically on startup documents with `--library`.
   - Dual presenter slots route both production code and `odin/diagram_window/integration_test.odin:194` through `active_presenter(h)`.

5. **Coordinator-ready `--smoke --library` protocol — Resolved.**
   - Allows one `--smoke` anywhere among 1–16 repeatable `--library PATH` pairs while rejecting document paths, `--`, duplicate `--smoke`, and `--read-only` with exit `2` before I/O; plain `--smoke` remains at four frames.
   - Removes fixture-specific external shape IDs from `smoke.odin`, defines the `smoke-loaded`, `smoke-ready`, and `smoke-reloaded` JSON stdout markers, verifies a 5th nonempty GPU completion stamped with the target `(generation, catalog_epoch)`, keeps `h.io_calls == 0` for document operations, and covers option permutations and completion stamps in headless tests.

---

## Remaining Actionable Issues

None. All acceptance criteria for the design stage are met, resource and lifetime bounds are complete and consistent, proof and replay coverage align with production ownership boundaries, and verification evidence is logged. Implementation, Lean proofs, Quint models/replay, fault/memory tests, and coordinator smoke verification are ready to proceed.
