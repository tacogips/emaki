# Native Terminal Independent Review

**Verdict: REJECTED (Changes Required)**

Independent source audit and foreground verification against the parent contract ([odin/terminal/design.md](file://odin/terminal/design.md)), the native design ([odin/terminal/native_notes/design.md](file://odin/terminal/native_notes/design.md)), the core `emaki_terminal` package, Gekko APIs, and reference sources ([term.rs](file://.raven/terminal-reference/crates/emaki-core/src/term.rs), [term_view.rs](file://.raven/terminal-reference/crates/emaki-gpui/src/term_view.rs)).

No code, proof, model, `mise.toml`, or core file was edited by this review; no GUI window (`--smoke`) or real user shell was launched.

---

## Executive Summary

All four scoped Odin packages (`process`, `view`, `app`, `native_notes/replay`) now compile with `-vet` and pass their existing unit tests and source dependency checks, and `Lifetime.lean` proves with exit 0. However, the submission cannot be accepted due to:

1. **Critical runtime/functional defects** that break Japanese IME commits (including `--smoke` Stage `.Edit`), corrupt/drop Vim `/` search prompts, risk GPU use-after-free on sprite retirement overflow/OOM, risk AppKit use-after-zero if `host_close` runs with a pending detach, overwrite the user clipboard on protected `Cmd+X`, and can strand the session in `.Cancelling` after a rejected start.
2. **Failed formal verification gates**: `quint run native.qnt --invariant=safe` and `.raven/raven quint test` fail with a real invariant violation (`mint` followed by `close` breaks `authority`), and 6 of 11 named ITF traces fail replay because `step_hold` repeats `op`.
3. **Proof/model correspondence errors**: both `Lifetime.lean` and `native.qnt` invert `retire` to require `keyApplied` instead of modelling `apply` (`.Running`, not stopped) and `retire` (`.Cancelling`, stopped) as mutually exclusive outcomes; `Lifetime.lean` `close` also diverges from `ledger_shutdown` and `native.qnt`.
4. **Major acceptance-matrix test gaps**: offscreen Metal 1×/2× tests (`view/gpu_test.odin`), live-session View/IME/Hop tests, and most App host/callback matrix tests are absent.

---

## Verification Evidence

All commands were executed in the foreground from `~/gits/tacogips/emaki` with complete logs preserved under `.raven/terminal-review.bHwSYa4o/`.

| Gate | Command | Exit | Result | Complete Log |
| --- | --- | ---: | --- | --- |
| Core regression | `mise exec -- odin test odin/terminal -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/core-none"` | 0 | PASS (53/53) | [odin-test-core.log](file://.raven/terminal-review.bHwSYa4o/odin-test-core.log) |
| Deps: core | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal --forbid vendor/gekko --forbid odin/terminal/process --forbid odin/terminal/view` | 0 | PASS | [deps-core.log](file://.raven/terminal-review.bHwSYa4o/deps-core.log) |
| Deps: process | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/process --forbid vendor/gekko` | 0 | PASS | [deps-process-2.log](file://.raven/terminal-review.bHwSYa4o/deps-process-2.log) |
| Deps: view | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/view --forbid odin/terminal/process` | 0 | PASS | [deps-view.log](file://.raven/terminal-review.bHwSYa4o/deps-view.log) |
| Deps: app | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/app --require odin/terminal/view --require odin/terminal/process` | 0 | PASS | [deps-app-2.log](file://.raven/terminal-review.bHwSYa4o/deps-app-2.log) |
| `process` tests (`-o:none`) | `mise exec -- odin test odin/terminal/process -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-none"` | 0 | PASS (27/27) | [odin-test-process-none-2.log](file://.raven/terminal-review.bHwSYa4o/odin-test-process-none-2.log) |
| `process` tests (`-o:speed`) | `mise exec -- odin test odin/terminal/process -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-speed"` | 0 | PASS (27/27) | [odin-test-process-speed-2.log](file://.raven/terminal-review.bHwSYa4o/odin-test-process-speed-2.log) |
| `process` fixtures | `mise exec -- odin test odin/terminal/process -vet -define:TERMINAL_FIXTURES=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-fixtures"` | 0 | PASS (28/28) | [odin-test-process-fixtures-2.log](file://.raven/terminal-review.bHwSYa4o/odin-test-process-fixtures-2.log) |
| `view` tests (`-o:none`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/view -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/view-none"` | 0 | PASS (7/7) | [odin-test-view-none.log](file://.raven/terminal-review.bHwSYa4o/odin-test-view-none.log) |
| `view` tests (`-o:speed`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/view -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/view-speed"` | 0 | PASS (7/7) | [odin-test-view-speed.log](file://.raven/terminal-review.bHwSYa4o/odin-test-view-speed.log) |
| `app` tests (`-o:none`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/app -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/app-none"` | 0 | PASS (5/5) | [odin-test-app-none.log](file://.raven/terminal-review.bHwSYa4o/odin-test-app-none.log) |
| `app` tests (`-o:speed`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/app -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/app-speed"` | 0 | PASS (5/5) | [odin-test-app-speed.log](file://.raven/terminal-review.bHwSYa4o/odin-test-app-speed.log) |
| `app` binary build | `mise exec -- odin build odin/terminal/app -vet -out:"$work/terminal"` | 0 | PASS | [odin-build-app-2.log](file://.raven/terminal-review.bHwSYa4o/odin-build-app-2.log) |
| `app --bogus` CLI check | `"$work/terminal" --bogus` | 2 | PASS (exit 2 before native init) | [app-bogus-2.log](file://.raven/terminal-review.bHwSYa4o/app-bogus-2.log) |
| Lean proof | `mise exec -- .raven/raven lean prove odin/terminal/native_notes/Lifetime.lean` | 0 | PASS (with correspondence defects below) | [lean.log](file://.raven/terminal-review.bHwSYa4o/lean.log) |
| Quint check | `mise exec -- .raven/raven quint check odin/terminal/native_notes/native.qnt` | 0 | PASS | [quint-check.log](file://.raven/terminal-review.bHwSYa4o/quint-check.log) |
| Quint named tests | `mise exec -- quint test odin/terminal/native_notes/native.qnt --match 'Test$' --backend typescript --seed=12345 --out-itf "$work/{test}.itf.json"` | 0 | PASS (11/11) | [quint-test.log](file://.raven/terminal-review.bHwSYa4o/quint-test.log) |
| Quint invariant run | `mise exec -- quint run odin/terminal/native_notes/native.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | **1** | **FAIL** (`safe` violated, seed `0x447f`) | [quint-run.log](file://.raven/terminal-review.bHwSYa4o/quint-run.log) |
| Replay driver build | `mise exec -- odin build odin/terminal/native_notes/replay -vet -vet-packages:main -out:"$work/native-replay"` | 0 | PASS | [odin-build-replay-2.log](file://.raven/terminal-review.bHwSYa4o/odin-build-replay-2.log) |
| Replay named ITFs | `"$work/native-replay" "$work"/*Test.itf.json` (and per-trace loop) | **1** | **FAIL** (5/11 pass, 6/11 mismatch) | [replay-each.log](file://.raven/terminal-review.bHwSYa4o/replay-each.log) |
| Replay mutation check | `"$work/native-replay" "$work/mutated-apply-first.itf.json"` (`released: 999`) | 1 | PASS (detects step 11, field `released`) | [replay-mutated-apply-first.log](file://.raven/terminal-review.bHwSYa4o/replay-mutated-apply-first.log) |
| Raven Quint test | `env RAVEN_RUNNER=odin/terminal/native_notes/replay mise exec -- .raven/raven quint test odin/terminal/native_notes/native.qnt safe 100 60 12345` | **1** | **FAIL** (`safe` violated) | [raven-quint-test.log](file://.raven/terminal-review.bHwSYa4o/raven-quint-test.log) |
| Coordinator `--smoke` | Not run (GUI launch prohibited in review; coordinator only) | N/A | **NOT RUN** (known to fail at Stage `.Edit` due to F1) | — |

Scope hygiene verified via read-only `git status --short -- odin/terminal mise.toml`: zero edits to core `odin/terminal/*.odin` files or terminal tasks in `mise.toml`. Note: `adapter_test.odin` and `host_test.odin` on disk are slightly newer than the "not compiled, not run" note in `tests.md` and `implementation.md`.

---

## Actionable Findings

### Critical Findings (Must Fix Before Acceptance)

#### F1. Japanese IME Commit and Unmark Always Fail (or Corrupt Tail) Because `ime.session_saved` Is Already Cleared
- **Location:** [ime_view.odin](file://odin/terminal/view/ime_view.odin#L238-L256) vs [vendor/gekko/ime/session.odin](file://vendor/gekko/ime/session.odin#L517-L520) and [vendor/gekko/ime/session.odin](file://vendor/gekko/ime/session.odin#L552-L555)
- **Cause:** Inside `ime.insert_text_inner` (`.Commit`) and `ime.unmark_inner` (`.Unmark`), Gekko clears `s.has_saved = false; s.saved = {}` **before** invoking `notify(s, ..., old_view)`. Therefore, in `proj_changed`, `ime.session_saved(&p.sess)` always returns `false`, so `base` falls back to `old` (which contains the provisional marked text rather than the core document's editable tail). `text_diff(base.text, new.text)` then produces byte offsets against the marked string instead of the core tail.
- **Impact:**
  - At end-of-line (including [smoke.odin](file://odin/terminal/app/smoke.odin#L152-L157): `"echo "` -> mark `"にほん"` -> commit `"日本"`), `start_off + uint(be)` exceeds `document_len(doc)` (`P+14 > P+5`), so `term.session_replace` returns `.Rejected_Range`. Every Japanese IME conversion at EOL fails, and `--smoke` is guaranteed to fail in Stage `.Edit`.
  - When composing before existing tail text, `start_off + uint(be)` can fall inside `[P, N]` and silently delete/corrupt trailing bytes of the user's input line.
- **Fix:** Diff against the core's actual pre-edit tail `term.session_input(s)` (or a snapshot saved in `Projection` when entering `.Composing`) instead of relying on `ime.session_saved(&p.sess)` after commit/unmark. Add live-session IME commit, unmark, cancel, and mid-tail conversion tests in `view/`.

#### F2. GPU Sprite Use-After-Free When `v.retired` Is Saturated or OOM
- **Location:** [rowcache.odin](file://odin/terminal/view/rowcache.odin#L49-L70), [rowcache.odin](file://odin/terminal/view/rowcache.odin#L169-L173), [rowcache.odin](file://odin/terminal/view/rowcache.odin#L236-L269)
- **Cause:** `retire_sprite` comments *"the image stays pinned in place until the host drains; it is destroyed with the entry at close"* when `len(v.retired) >= MAX_RETIRED` or `append` fails, leaving `sp^` non-zero. Immediately afterward, `entry_destroy` (lines 69–70), `entry_ensure_sprites` (lines 171–172), and `view_drop_labels` (line 264) unconditionally call `text.sprite_destroy(&...)`.
- **Impact:** Violates Invariant 5 ("No release beneath a callback or frame"): an in-flight Metal command buffer can still reference a texture that was just released on saturation or allocation failure (reachable from `view_resize` or `view_row_entry` even outside `view_draw`'s backpressure check).
- **Fix:** Return `bool` from `retire_sprite`; refuse to destroy/replace an entry or drop a label whose sprite could not be retired (leave it pinned until `view_collect` frees space, or fail the frame/resize safely without calling `sprite_destroy`).

#### F3. `host_close` + `view_destroy` Can Zero a Live Bound `ime.Session` During an Active Callback
- **Location:** [hooks.odin](file://odin/terminal/app/hooks.odin#L189-L238) and [view.odin](file://odin/terminal/view/view.odin#L184-L195)
- **Cause:** If `host_close` runs while `h.in_key || h.in_native > 0 || h.view.proj.in_hook > 0`, `host_detach_text(h)` returns `false` and sets `h.detach_pending = true`, leaving AppKit bound to `&h.view.proj.sess`. `host_close` ignores the `false` return and immediately calls `tv.view_destroy(&h.view)`. Inside `view_destroy`, `view_proj_destroy` sees `ime.session_destroy` return `.Busy` and leaves `p.sess` alive, and then `view_destroy_partial` executes `v^ = {}`, wiping `v.proj` and leaking `p.live` while AppKit still holds a raw pointer to `&h.view.proj.sess`. (Also `view_destroy`'s doc comment claims it asserts no sprite is pinned, but no assertion exists.)
- **Impact:** Use-after-zero / memory corruption if close is ever triggered synchronously inside a key/IME callback, plus a memory leak on failed detach.
- **Fix:** Check the return value of `host_detach_text(h)` in `host_close`; if detach is deferred, do not destroy `h.view` until `host_unwind` completes the detach (or in `host_teardown` after `window.run` returns). In `view_destroy`, never zero `v.proj` if `ime.session_destroy` failed, and assert `len(v.retired) == 0` after GPU drain.

#### F4. `quint run` Violates `safe` (`authority` Broken by `mint` -> `close`)
- **Location:** [native.qnt](file://odin/terminal/native_notes/native.qnt#L360-L370) and [native.qnt](file://odin/terminal/native_notes/native.qnt#L412)
- **Evidence:** `quint run` and `.raven/raven quint test` both exit 1 (seed 12345 / counterexample seed `0x447f`, State 35 -> State 36 in [quint-run.log](file://.raven/terminal-review.bHwSYa4o/quint-run.log)).
- **Cause:** `action close` sets `credit' = 0` without accounting for withdrawn/cancelled credits, while `val authority = started + credit == minted and credit <= 1` requires strict equality. Minting a credit (`minted = 1, credit = 1, started = 0`) and closing (`credit' = 0`) leaves `0 + 0 != 1`.
- **Fix:** Either track withdrawn credits (`started + credit + withdrawn == minted`) or state `started + credit <= minted and credit <= 1` with `started <= minted`, and keep `Lifetime.lean` and `native.qnt` aligned on `close` semantics.

#### F5. 6 of 11 Named Quint ITF Traces Fail Replay Because `step_hold` Repeats `op`
- **Location:** [native.qnt](file://odin/terminal/native_notes/native.qnt#L450-L554) and [replay/main.odin](file://odin/terminal/native_notes/replay/main.odin#L198-L334)
- **Evidence:** [replay-each.log](file://.raven/terminal-review.bHwSYa4o/replay-each.log) — `capture_cap_Test`, `owner_exclusion_Test`, `publish_first_Test`, `retry_then_cancel_Test`, `stale_identity_across_generations_Test`, and `stop_before_spawn_Test` all exit 1 with `STATE_MISMATCH`.
- **Cause:** `step_hold` leaves `op' = op` and `ok' = ok`. Every `.then(all { assert(...), step_hold })` emits a second ITF state row carrying the previous `op` (e.g., `"capture"`, `"release"`, `"start"`). The replay driver executes that action a second time, doubling `dropped` (`expected 5 actual 8`) or failing a second `release`/`start` (`expected true actual false`).
- **Fix:** Replace `.then(all { assert(...), step_hold })` with Quint's `.expect(...)` (which asserts on the current state without appending a synthetic transition row).

#### F6. Proof and Model Correspondence Error: `retire` Requires `keyApplied` (Inverted Semantics)
- **Location:** [Lifetime.lean](file://odin/terminal/native_notes/Lifetime.lean#L84-L87), [Lifetime.lean](file://odin/terminal/native_notes/Lifetime.lean#L118-L120), [native.qnt](file://odin/terminal/native_notes/native.qnt#L240-L251), [native.qnt](file://odin/terminal/native_notes/native.qnt#L416-L417), [replay/main.odin](file://odin/terminal/native_notes/replay/main.odin#L271-L276)
- **Cause:** In both `Lifetime.lean` and `native.qnt`, `retire` is guarded by `keyApplied ∧ ¬keyRetired`, and the invariant asserts `keyRetired → keyApplied`. In the design ([native_notes/design.md](file://odin/terminal/native_notes/design.md#L97-L104)) and production ([host.odin](file://odin/terminal/app/host.odin#L407-L428), [submit.odin](file://odin/terminal/submit.odin#L332-L435)), `apply` (`session_complete` in `.Running`) and `retire` (`session_retire` in `.Cancelling`) are **mutually exclusive**: a cancelled job retires without applying, and a normally completed job applies without retiring.
- **Additional proof/model divergences:**
  - `Lifetime.lean` `close` (line 96) does not revoke `credit` or record `stopped := true` on a live job, diverging from `ledger_shutdown` and `native.qnt`.
  - In [replay/main.odin](file://odin/terminal/native_notes/replay/main.odin#L272), `retire` checks `s.l.key` (which `ledger_release` clears on Idle), whereas `native.qnt` keeps `key_gen`/`key_serial`/`key_kind` after `release`, creating a divergence if `retire` fires after `release`.
  - `native.qnt` `signals_need_child` (line 419) only checks `signals == 0 or started > 0` instead of checking `child == 1` on `op == "signal" and ok`.
  - Neither `Lifetime.lean` nor `native.qnt` models `Held` / application retry (`session_complete` returning `.Failed`) or rejected `Runner.start` (`has_rejected`); `retry_then_cancel_Test` tests `fail_spawn` followed by a second cancelled job, not retry-then-cancel, and `duplicate_return_Test` tests a second fresh `mint` while busy rather than duplicate native event delivery.
  - `replay/main.odin` only drives `tp.Ledger` as production code; all host, child, capture, callback, GPU, owner, and apply/retire transitions are driver-local mirrors.
- **Fix:** Align `Lifetime.lean` and `native.qnt` so `apply` (non-stopped, `.Running`) and `retire` (stopped/cancelling) are mutually exclusive (`¬(keyApplied ∧ keyRetired)` and `applied + retired ≤ started`), model `Held`/retry and `close` consistently across Lean, Quint, and `replay/main.odin`, strengthen `signals_need_child` (and include `transition_safe` in `safe`), and drive `Fake_Runner` + `term.Session` / `Host` decisions in replay where feasible.

---

### High Findings (Functional / Invariant Bugs)

#### F7. `host_key_input` Swallows Return During Vim Prompts and Normal Mode
- **Location:** [host.odin](file://odin/terminal/app/host.odin#L564-L567)
- **Cause:** `host_key_input` intercepts `KEY_RETURN` / `KEY_ENTER` unconditionally before checking `snap.has_prompt` or `snap.mode`, calls `host_return` (which rejects because `has_prompt` or `mode != .Insert`), and returns `.Consumed`.
- **Impact:** Violates [odin/terminal/design.md](file://odin/terminal/design.md#L93) ("A pending Vim prompt owns Return too") and breaks Vim `/` search execution (`/pattern<Enter>`). Note that [key.odin](file://odin/terminal/key.odin#L59) already refuses `"enter"` in Insert mode so forwarding `"enter"` to `host_core_key` when `snap.has_prompt || snap.mode != .Insert` cannot submit a command.
- **Fix:** Only route Return to `host_return` when `snap.mode == .Insert && !snap.has_prompt`; otherwise forward `"enter"` to `host_core_key(h, "enter", ctrl)`. Add a host test for `/pattern<Enter>` and Normal-mode Return (verifying zero dispatches and working search).

#### F8. `host_command(.Cut)` Overwrites Clipboard Before Validating Editable Selection
- **Location:** [host.odin](file://odin/terminal/app/host.odin#L645-L665)
- **Cause:** `.Cut` clones `session_selected_text` and calls `h.clip.write` without first checking `document.selection_from(selection) >= term.session_prompt_start(s)` (only `term.session_cut` checks it afterward).
- **Impact:** Violates [odin/terminal/design.md](file://odin/terminal/design.md#L102-L103) and [native_notes/design.md](file://odin/terminal/native_notes/design.md#L145-L146): pressing `Cmd+X` over protected transcript or a crossing selection clobbers the user's clipboard even though the cut is refused.
- **Fix:** Check `document.selection_from(selection) >= term.session_prompt_start(s)` (and `Ready` + non-empty) before calling `h.clip.write`, and keep the post-write revision/selection recheck. Add host tests for protected cut, crossing cut, failed write, and reentrant mutation during cut/paste.

#### F9. Rejected `Runner.start` + Ctrl-C Strands Session Permanently in `.Cancelling`
- **Location:** [host.odin](file://odin/terminal/app/host.odin#L362-L371)
- **Cause:** If `Runner.start` refuses a request, `host_dispatch` stores a synthetic diagnostic in `h.rejected` and sets `h.has_rejected = true`. If `term.session_complete` fails (e.g. OOM) so `h.has_rejected` remains pending for retry, and the user then cancels (`Ctrl-C` moves phase to `.Cancelling`), the next `host_service` calls `term.session_complete(s, h.rejected)`, which returns `.Wrong_Phase` (`!= .Failed`). `host_service` clears `h.has_rejected = false` without calling `term.session_retire`. Because the runner rejected `start`, no worker envelope will ever arrive.
- **Impact:** Session is permanently wedged in `.Cancelling` and refuses all future submissions.
- **Fix:** When `h.has_rejected` is true and `term.session_phase(s) == .Cancelling`, call `term.session_retire(s, h.rejected.generation, h.rejected.serial)` (retaining `h.has_rejected` on `.Failed`) just like `host_apply_envelope` does for a held envelope.

#### F10. Caret Geometry During IME Composition Indexes Core `Document` With Preedit Offsets
- **Location:** [paint.odin](file://odin/terminal/view/paint.odin#L96-L101) and [paint.odin](file://odin/terminal/view/paint.odin#L169-L178)
- **Cause:** While `composing` is true, `head` is `prompt + uint(v.proj.live_sel[1])`, which refers to `v.proj.live` (spliced into `e.src`), NOT the core `doc`. Line 101 computes `head_row := document.document_line_at_offset(doc, head)` and line 174 calls `document.document_next_char_boundary(doc, head)` when `head < row_end`.
- **Impact:** During preedit when the caret is not at the very end of `v.proj.live`, `document_next_char_boundary` reads bytes from the unedited `doc` (or clamps past EOF) instead of `e.src`, computing an incorrect block/underline caret width `cw` (and risking a mid-scalar index into `doc`).
- **Fix:** When `composing`, set `head_row = prompt_row` directly and advance `nx` using `utf8.decode_rune_in_string(e.src[local:])` instead of querying `doc`.

---

### Medium Findings (Parity, Edge Cases, and Resource Accounting)

#### F11. `resolve_dir` Uses `opendir` Instead of `stat` + `access(X_OK)`
- **Location:** [darwin.odin](file://odin/terminal/process/darwin.odin#L606-L620)
- **Cause:** `c_opendir` requires read permission (`R_OK`), whereas POSIX `cd` into a directory only requires directory type (`S_ISDIR`) and search permission (`X_OK`).
- **Impact:** Valid `0111` (execute-only) directories fail `cd` with `Permission denied`.
- **Fix:** Use `stat` to verify `S_ISDIR` plus `access(rc, X_OK) == 0`.

#### F12. `adapter_release` Increments `stats.envelopes_freed` Even When `ledger_release` Fails
- **Location:** [adapter.odin](file://odin/terminal/process/adapter.odin#L230-L241)
- **Cause:** `stat_add(&a.stats.envelopes_freed)` runs unconditionally before checking the `bool` result of `ledger_release(&a.ledger, k)`.
- **Impact:** A stale or mismatched release call corrupts `stats_outstanding` (causing unsigned underflow wrap in `stats_outstanding`).
- **Fix:** Only increment `envelopes_freed` when `ledger_release` returns `true` (or only when `env` came from a valid slot).

#### F13. `host_fresh_event` Accepts `NaN` Timestamps
- **Location:** [host.odin](file://odin/terminal/app/host.odin#L270-L276)
- **Cause:** IEEE 754 `NaN < h.last_ts` and `NaN == h.last_ts` are both `false`, so a `NaN` timestamp bypasses freshness rejection repeatedly.
- **Fix:** Reject `!tv.finite(ev.timestamp)`.

#### F14. Visual & Presentation Parity Gaps Against `term_view.rs` and `design.md`
- **Italic rendering missing:** [style.odin](file://odin/terminal/view/style.odin#L38) tracks `italic: bool` but renders upright ink; both [odin/terminal/design.md](file://odin/terminal/design.md#L204-L205) and [native_notes/design.md](file://odin/terminal/native_notes/design.md#L176) require slant/italic rendering.
- **Header overlap and badge parity:** In [paint.odin](file://odin/terminal/view/paint.odin#L255-L291), `hint_clip` clips at `bx - 8` rather than leaving space for the `"Hop N targets"` / `"running…"` status drawn at `bx - l.w - 10`, so `HINT_TEXT` and the Hop target count overlap on narrower widths. Also differs from [term_view.rs](file://.raven/terminal-reference/crates/emaki-gpui/src/term_view.rs#L120-L157) (missing `"TERM: "` filled mode badge, Hop-active hint replacement, `#ebcb8b` Hop button color, and accent color for prompt row text).
- **Worker join has no timeout:** [adapter.odin](file://odin/terminal/process/adapter.odin#L136) blocks indefinitely on `thread.join` if a kernel call stalls (acknowledged in `implementation.md`).
- **Minor leak at exit:** [main.odin](file://odin/terminal/app/main.odin#L101-L104) allocates `cwd` and `home` in `start_dirs()` and never frees them.

---

## Acceptance Matrix Coverage Assessment

| Acceptance Gate | Status | Independent Assessment |
| --- | --- | --- |
| Imports & CLI boundary | **PASS** | All four `deps.py` checks pass (exit 0); `app --bogus` exits 2 before native init; core untouched and 53/53 core tests pass. |
| Authority (no auto-exec) | **PASS (with F7/F13 fixes needed)** | Default `/bin/sh -c <cmd>` is reachable only via `host_use_real` -> `host_return` -> `session_submit` -> `host_dispatch`. No shell is invoked in tests, smoke, paste, history, Hop, IME, or selectors. |
| Process adapter & fixtures | **PARTIAL PASS** | 27/27 unit + differential (11⁵) tests pass (`-o:none` and `-o:speed`, 0 leaks); 28/28 fixture tests pass with real `/bin/pwd` and `/usr/bin/printf` (Darwin ABI constants verified against macOS SDK). Missing: real-process parent-cwd-unchanged assertion, `cd` two-session integration, and F11/F12 fixes. |
| Lifetime proofs & Quint replay | **FAIL** | `Lifetime.lean` proves (exit 0) but has F6 correspondence errors; `quint run` fails `safe` (F4); 6/11 named ITFs fail replay (F5); replay mirrors non-ledger state. |
| View, IME & Hop integration | **FAIL / MISSING** | Only 7 portable geometry/layout tests exist. Zero live-session tests for `Projection` (missed F1), `Hop`, `view_pointer`, `view_scroll`, `view_sync`, or `Row_Entry` sprite retirement (missed F2). |
| Offscreen Metal (1× & 2×) | **MISSING** | `view/gpu_test.odin` is **not written**. Zero BGRA readback, clip sentinel, ink mask, Japanese/preedit/ANSI/selection/caret/blur/Hop pixel, shaped-row count, or zero-size/scale-change verification exists. |
| App host / callback matrix | **INCOMPLETE** | Only 5 tests in `host_test.odin`. Missing paste, multiline/NUL rejection, history recall, Vim prompt Return (missed F7), Ex, Hop Return, protected/failed cut (missed F8), stale K, apply-first/cancel-first, retry-then-cancel (missed F9), close during callback (missed F3), and allocation-failure injection. |
| Coordinator `--smoke` | **NOT RUN (BLOCKED BY F1)** | Must only be run by coordinator after F1 is fixed (otherwise guaranteed to fail at Stage `.Edit`). |

---

## Recommended Fix Order

1. Fix **F1** (`ime_view.odin` diff base), **F2** (`rowcache.odin` sprite retirement), **F3** (`host_close` / `view_destroy` detach safety), and **F7–F10** (`host.odin` Return/Cut/`has_rejected` and `paint.odin` composing caret).
2. Fix **F4, F5, F6** in `Lifetime.lean`, `native.qnt`, and `replay/main.odin`, then re-run `lean prove`, `quint check`, `quint test`, `quint run --invariant=safe`, `native-replay` on all named ITFs, and `.raven/raven quint test`.
3. Address **F11–F14** (`resolve_dir` `stat`, `adapter_release` stats, `NaN` timestamp guard, header overlap/italic parity).
4. Write the missing tests from the acceptance matrix: `view/gpu_test.odin` (1×/2× Metal readback), live-session IME/Hop/view tests, and full `host_test.odin` callback/interleaving/OOM matrix.
5. Re-run all verification gates in foreground with complete logs under `.raven/`, then hand off to coordinator for `--smoke` and `mise run test`.
