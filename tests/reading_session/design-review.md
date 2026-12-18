# Design Review: Finite Reading Sessions on Darwin

## Verdict

**Approved (`true`)**.

`tests/reading_session/design.md` and `tests/reading_session/Session.lean` satisfy the requirements in `.riela/workflows/reading-session/README.md`, align accurately with `odin/rich_editor` and `vendor/gekko/window`, fail closed on unsafe or incomplete evidence, and define a concrete, testable verification plan.

## Independent Verification Evidence

| Check | Command | Exit | Complete Log | Result |
| --- | --- | ---: | --- | --- |
| Root Raven Lean proof + axiom audit | `.raven/raven lean prove tests/reading_session/Session.lean` | 0 | reviewer-local command log | `axiom audit ok: tests/reading_session/Session.lean (144 declarations, 47 theorems, only propext/Classical.choice/Quot.sound)` |

The design agent's own proof log (`tests/reading_session/.raven/prove-final.log`, exit 0, 144 declarations, 47 theorems) proved the exact same `tests/reading_session/Session.lean` (via symlink), and direct execution from the repository root with `.raven/raven` reproduced the exact passing audit result.

## Review of `tests/reading_session/Session.lean`

- **Scope and relevance**: Models the exact owner decision boundary (`Ticket`, `State`, `Sample`, `eligible`, `Event`, `spend`, `step`, `Inv`) with no `sorry`, `admit`, or custom axioms.
- **Proof strength**: Non-trivial inductive and relational theorems directly match the protocol contract:
  - `fresh`: extracts eligibility obligations (ticket equality, epoch/generation match, strict sequence fence `lastSeq < seq == submitted == finished == completed`, zero errors).
  - `preserves` and `trace_bound`: proves `Inv` over arbitrary event traces (`cursor <= n`, `cursor <= credits <= cursor + 1`, `credits <= lastSeq`, `cursor <= epoch`, `closed -> cursor = n /\ credits = n + 1`, live-unclosed `credits = cursor`).
  - `stale`: proves any of the 7 staleness/mismatch conditions leaves `credits`, `cursor`, and `closed` unchanged.
  - `progress`: proves a valid eligible non-fatal sample advances once (including the `n = 0` empty-plan close path) and immediately renders the same sample ineligible (`eligible r x = false`).
  - `failure_sticks`: proves failure is permanently absorbing over arbitrary subsequent traces.
  - `close_requires_final`: proves close intent can only be entered at `cursor = n` via an eligible non-fatal observation with matching `lastSeq` update.
  - `rejected_handler`: proves handler rejection consumes its prerequisite credit without incrementing `cursor` or setting `closed`, and latches failure.
  - `fence_monotone` and `no_replay`: proves `lastSeq` is monotone across arbitrary intervening traces and once-consumed sequences stay permanently ineligible.
- **Honest boundaries**: `design.md` accurately states that `Session.lean` proves conditional safety and single-step progress over natural numbers assuming honest native classification and checked arithmetic, leaving fixed-width overflow, adapter wiring, Quint interleavings, and native Metal settlement to Odin/Quint/Darwin verification.

## Independent Audit of `design.md` Against Source and Requirements

- **Public API & package boundaries**: Adds only `Reading_Session_Status`, `Reading_Session_Result`, and `run_reading_session` in `odin/rich_editor/reading_session.odin` (`#+build darwin`), exposing no Metal/GPU/mutable `Host` internals and keeping document/chapter/CLI/file policy outside Emaki. Required imports (`core:time`, `core:sys/darwin/Foundation`, `vendor/gekko/window`) are already present in `odin/rich_editor/window.odin`.
- **Ordinary reader preservation**: Sharing a private `run_window` implementation with an optional session pointer and extracting a shared private decoded-key handler helper from `host_read_key` preserves `run_reader`, `run_window`, `reading_key`, and nil-session timer/input behavior.
- **Production settlement & lifecycle accuracy**:
  - Correctly distinguishes `SLOT_COUNT = 2` slot states, `frames_confirm` before `frames_complete` (completion before reconciliation), abandoned sequence reuse with distinct `inc`, and reversed completions where an older retirement cannot erase a newer candidate while any real GPU error in the batch wins.
  - Correctly addresses real safety gaps in current `odin/rich_editor/window.odin`: checking `gm.on_complete`, `rp.abort`, `frame_finished`, and `rp.painter_destroy` (verified in `odin/rich_paint/painter.odin:177` to return `.Pinned` when `!ledger_idle`), guarding `reconcile_now` when `w.in_draw || w.depth > 0`, and keeping `p.adapters` pinned while resetting `p.reading = false` (so `destroy`, `run_*`, `load_document`, and `replace_reading` all refuse with `.Busy`) and clearing `Host -> session` before returning on quarantine.
  - Correctly reflects Gekko's `vendor/gekko/window/session.odin` contract: `window_frame_cycle` deferral (`Frame_Deferral.Waiting` requires a recovery `request_display`), `window_stop` single gate, `window_drain_blocking` 5 s `Drain_Timeout` that keeps waiting, and reading pinned `Window` fields only inside the adapter while cross-checking `window.current_metrics`.
- **Verification & acceptance plan**: Covers all required stages (`lean`, `vectors`, `quint`, `replay`, `debug`, `speed`, `consumer`, `native`, `mutations`), `--backend rust`, targeted epoch-check mutation control, Japanese `replace_reading` (`第一章 -> 第二章`), no-op key with distinct sequence, resize, empty plan, second window, failure/cleanup, ordinary key mapping, bounded child watchdog, `READING_SESSION_EVIDENCE/manifest.json` contract, and separate regression tasks.

## Non-Blocking Carry-Forward Notes for Implementation

1. **`encode_frame` `.Busy` deferral recovery**: In `odin/rich_editor/window.odin:522`, existing `host_draw` calls `window.defer_frame(w)` on `err == .Busy` without setting `h.frames.deferred = true`. For finite sessions (especially on no-op keys where `p.dirty == false`), ensure transient `.Busy` with `frames_occupied(&h.frames) > 0` preserves pending demand / sets `h.frames.deferred = true` so `drain_slots` wakes Gekko out of `Frame_Deferral.Waiting`, and fail closed when `frames_occupied(&h.frames) == 0` (no recovery source).
2. **`Device` vs `Unsafe` status boundary**: Keep clean pre-submission device failures (e.g., `Failure.Renderer` or pre-commit `Failure.Command_Buffer` with zero submitted frames and proven cleanup) mapped to `status = .Device, safe = true`, while runtime GPU execution errors (`SLOT_ERR`, `Failure.Gpu`, `Drain_Timeout`) conservatively map to `safe = false, status = .Unsafe` with `err = .GPU`.
3. **Native test harness & memory tracking**:
   - Drive the passing native resize scenario from outside `Reading_Handler` (e.g., a main-runloop timer resizing the open window) since resize inside `Reading_Handler` intentionally latches interruption; separately test in-handler resize/focus interruption if covered.
   - Pass `-define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` explicitly for both debug and speed runs in `check.py`, and run the intentional quarantine (`Unsafe`) refusal test with an isolated non-tracking allocator so quarantined `Host` memory does not trigger a false tracking-allocator failure.
4. **Workspace hygiene & optional proof polish**: Clean up the design-time `tests/reading_session/.raven/project` mirror during implementation/verification and run Raven commands from the repository root using `.raven/raven` and `$ODIN_BUILD_ROOT` / `READING_SESSION_EVIDENCE`. Optionally extend `Session.lean`'s `stale` disjunction to also list `x.retired.inc = 0` and the boolean gates (`stable`, `drained`, `clean`, `active`) alongside the 7 staleness conditions already proved there.
