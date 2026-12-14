# Live Window JSON Command Dispatch Review (`odin/window_commands`)

## Round 2 verdict: **APPROVED (with minor non-blocking follow-ups and residual limitations)**

Independent foreground verification against the live workspace confirms that Round 2 resolves the Round 1 blocking defect (`win.host_enter` / `win.host_leave` unwind in `dispatch.odin`), expands real-host acceptance coverage from **38** to **46** tests, strengthens `replay/main.odin` and `commands.qnt`, isolates test code with `#+test`, tightens `Commands.lean` with conjunctive permission-bit theorems, hardens `parse_args`, `reply_line(nil)`, and CLI `EINTR` handling, and passes every check cleanly with zero memory leaks or bad frees:

- **Static check (`-vet`)**: clean (`0` errors, `0` warnings).
- **Native tests (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, `-vet`)**: **46/46** pass in default multi-threaded mode, single-threaded mode (`ODIN_TEST_THREADS=1`), and `-o:speed` (`0B` leaked, `0` bad frees). All 8 new `acceptance_test.odin` tests passed without needing adjustment.
- **Standalone CLI (`.raven/window-commands`)**: builds `-vet`-clean with zero test symbols linked (`#+test` verified via `nm`), passes the coordinator's Japanese-fixture CLI oracle (`tests/diagram_edit_oracle/window_commands.py`, 20 replies checked, source unchanged), and passes independent process-level verification (usage exit `2` including trailing `--read-only`/`--`, missing file exit `1`, mixed read-only/editable streams with CRLF/blank/malformed/duplicate-key/real `\u0063md` & `\u0075ndo` escaped keys/unterminated final line, broken stdout pipe exit `1`, exact SHA-256 and directory preservation).
- **Lean proof & axiom audit (`Commands.lean`)**: **278** declarations, **113** theorems, standard axioms only (`propext`, `Classical.choice`, `Quot.sound`), zero `sorry`/admits.
- **Quint model & ITF replay (`commands.qnt`, `replay/main.odin`)**: typechecks cleanly, passes **8/8** deterministic `_run` witnesses, **1,000-sample** invariant check (`safe`), `-vet -vet-packages:main` replay build, camera regression trace (`tests/regression/window-command-camera.itf.json`), and the **100 × 60** seed `12345` Raven ITF replay (**6,100** states = `100` init + `6,000` transitions; all 17 ops exercised; committing native `up` increased from `3` to `10`; `payload`, `capture_sync`, `single_authority`, and `lc_invariants` all pass; `leaks=0 bad_frees=0`).

No code, test, proof, Quint, sibling package, or `mise.toml` files were modified during this review; only `odin/window_commands/review.md` and verification artifacts/logs under `.raven/` were written. No GUI window or coordinator-owned full suite (`mise run test`) was launched.

---

## Round 2 Independent Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` through terminal exit, with complete stdout/stderr captured under `.raven/`:

| Check | Command | Exit | Result | Complete Log |
| --- | --- | --- | --- | --- |
| Package static check (`-vet`) | `mise exec -- odin check odin/window_commands -no-entry-point -vet` | `0` | **PASS** — clean (0 errors, 0 warnings) | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-check.log` |
| Native tests (strict memory) | `mise exec -- odin test odin/window_commands -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/window-commands-tests` | `0` | **PASS** — `Finished 46 tests in 2.438928s. All tests were successful.` (`0B` leaked, `0` bad frees) | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-tests.log` |
| Native tests (`THREADS=1`, strict) | `mise exec -- odin test odin/window_commands -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -vet -out:.raven/window-commands-tests-1t` | `0` | **PASS** — `Finished 46 tests in 2.192495s. All tests were successful.` | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-tests-1t.log` |
| Native tests (`-o:speed`, strict) | `mise exec -- odin test odin/window_commands -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -o:speed -out:.raven/window-commands-tests-speed` | `0` | **PASS** — `Finished 46 tests in 64.246ms. All tests were successful.` | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-tests-speed.log` |
| CLI executable build (`-vet`) | `mise exec -- odin build odin/window_commands/cli -vet -out:.raven/window-commands` | `0` | **PASS** — `.raven/window-commands` built cleanly; `nm` confirms no test symbols linked | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-cli.log` |
| Coordinator CLI oracle check | `mise exec -- python3 tests/diagram_edit_oracle/window_commands.py .raven/window-commands` | `0` | **PASS** — `Window JSONL: 20 replies checked, source unchanged in both modes` | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-oracle-cli.log` |
| CLI process-level smoke (headless) | Python driver invoking `.raven/window-commands` on `.raven/wc-cli-verify-r2/sample.jsonl` (usage exit 2 incl. trailing `--read-only`/`--`, missing file exit 1, read-only & editable mixed streams, CRLF/blank/malformed/dup/real `\uXXXX`-escaped/unterminated lines, broken pipe exit 1, SHA-256 & dir check) | `0` | **PASS** — `CLI_PROCESS_TESTS_R2:OK` | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-cli-verify.log` |
| Lean proof & axiom audit | `.raven/raven lean prove odin/window_commands/Commands.lean` | `0` | **PASS** — `axiom audit ok: odin/window_commands/Commands.lean (278 declarations, 113 theorems, only propext/Classical.choice/Quot.sound)` | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-lean.log` |
| Quint typecheck | `.raven/raven quint check odin/window_commands/commands.qnt` | `0` | **PASS** — clean | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-quint.log` |
| Quint deterministic witnesses | `mise exec -- quint test odin/window_commands/commands.qnt --main commands --match '_run$'` | `0` | **PASS** — `8 passing (2723ms)` (`writer_order_run`, `json_first_run`, `branch_after_undo_run`, `duplicate_key_run`, `camera_interrupt_run`, `close_during_capture_run`, `read_only_run`, `detach_run`) | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-witness.log` |
| Quint 1,000-sample invariant run | `mise exec -- quint run odin/window_commands/commands.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | **PASS** — `Checked invariants: safe`, `max=61, min=61, average=61.00` | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-quint-1000.log` |
| Replay build (`-vet-packages:main`) | `mise exec -- odin build odin/window_commands/replay -vet -vet-packages:main -out:.raven/window-commands-replay` | `0` | **PASS** — `replay/main.odin` is `-vet`-clean (pinned Raven vendor vet fix handled upstream separately) | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-build-replay.log` |
| Camera regression trace replay | `.raven/window-commands-replay tests/regression/window-command-camera.itf.json` | `0` | **PASS** — `Replayed 1 traces (window_commands) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-regression-replay.log` |
| Quint 100×60 ITF replay (seed `12345`) | `RAVEN_RUNNER=odin/window_commands/replay .raven/raven quint test odin/window_commands/commands.qnt safe 100 60 12345` | `0` | **PASS** — `ITF directory .raven/traces.2681893301 (seed 12345)`, `[ok] No violation found`, `Replayed 100 traces (window_commands) leaks=0 bad_frees=0` (`6,100` states = `100` init + `6,000` transitions; `3,693` live; all 17 ops; `commit_ups=10`, `orphan_ups=102`, `down=111`, `drag=47`, `up=112`) | `/Users/taco/gits/tacogips/emaki/.raven/window-commands-replay.log` |
| Native smoke & full suite | `mise run test`, native smoke | `N/A` | **Pending coordinator** (out of scope for this workflow step) | — |

---

## Resolution of Round 1 Findings

| Round 1 Finding | Status | Verification Notes |
| --- | --- | --- |
| **1. [High — Blocking]** `dispatch.odin` cleared `h.busy` directly instead of `win.host_leave(h)` | **Resolved** | `dispatch.odin:270-287` checks pure `admission(h)` first (so busy calls never increment `nested_dropped`), enters via `win.host_enter(h)`, and unwinds via `defer { win.host_leave(h); ... }`, surfacing any post-publication unwind failure as `Fault.Lifecycle_Failed` without touching reply bytes. Verified by `test_unwind_flushes_coalesced_host_work` (`acceptance_test.odin:26-59`). |
| **2. [Medium]** No-op escaped-key test and missing `design.md` acceptance-matrix tests | **Mostly resolved** (1 minor slip below) | Removed duplicate line in `dispatch_test.odin:351-352`. Added 8 passing real-host tests in `acceptance_test.odin` covering unwind flushing, demand exhaustion (`Fault.Lifecycle_Failed`), label draft preservation & cancellation on write/camera, read-only with populated stacks + `REDO`/empty batch/`zoom_at`/`fit_to_content`/nested decoy, export during drag preview, stale gesture token (`input.Status.Stale`), suspended/deferred damage retention, and `reply_line(nil)`. **Slip:** `independent_test.odin:156, 183-185` still contains plain ASCII strings without `\u` escapes (see Non-Blocking Finding #1 below). |
| **3. [Medium]** Replay payload verification, capture sync, sparse committing `up`, `-vet-packages:main` | **Resolved** | `replay/main.odin:447-481` (`payload_matches`) verifies disposition/body/fault, `Decode_Error` on `jbad`, `"changed"` vs `r.published` on `jundo`/`jredo`/`jdup`, and `BOX` on `jread`/`jexport`. `replay/main.odin:581-586` asserts `h.capture == (h.ctrl.drag.kind != .None)` and `win.host_single_authority(s.h)` on every live bound state (0 divergences across 6,100 states). `commands.qnt:239-244` doubles native gesture weights (`commit_ups` rose from `3` to `10`). `valid_inputs` accepts `jmove` `1..5` matching witnesses, and `commands.qnt:370-371` comment is fixed. Replay build passes cleanly with `-vet -vet-packages:main`. |
| **4. [Low]** Packaging (`#+test`), Lean 3-bit proofs, `parse_args`, `reply_line(nil)`, CLI `EINTR`, docs | **Mostly resolved** | `#+test` added to all 3 test files (CLI binary verified free of test symbols); `Commands.lean:171-185` adds `writeBits`, `write_bits_conjunctive`, `each_bit_denies`, `each_bit_excludes_writers`; `render.odin:82-84, 169` guards `reply_line(nil)` and rejects operands after `PATH`; `cli/main.odin:45-47, 81-83` retries `EINTR` on both `read` and `write`. Minor doc drift and scratch tracker check remain (see Non-Blocking Findings #2–#4). |

---

## Non-Blocking Findings (Round 2 Follow-Ups)

1. **[Low — Test-only] `independent_test.odin:156, 183-185` still contains plain unescaped ASCII instead of `\uXXXX` JSON escapes**
   - **Evidence**: Raw bytes on disk are:
     ```odin
     esc_kind := `{"cmd":"export_jsonl"}`
     ...
     expect_refused(t, ro, `{"cmd":"undo"}`, .Denied_Read_Only)
     expect_refused(t, ro, `{"cmd":"export_jsonl","cmd":"undo"}`, .Denied_Read_Only)
     expect_refused(t, ro, `{"cmd":"export_jsonl","cmd":"undo"}`, .Denied_Read_Only)
     ```
     (Lines 184 and 185 are identical duplicates; the JSON unicode escapes intended in Round 2 were decoded to literal ASCII before writing.)
   - **Impact**: No production defect — process-level verification against `.raven/window-commands` (`.raven/window-commands-cli-verify.log`) explicitly confirmed `{"\u0063md":"\u0075ndo"}` returns `denied_read_only` and `{"\u0063md":"export_\u006as\u006fnl"}` returns `ok:true`. However, `test_boundary_hostile_request_text` still gives false unit-test coverage for escaped keys/values until written with literal backslash-`u` characters (e.g. raw backtick literals `` `{"\u0063md":"\u0075ndo"}` ``).

2. **[Low — Docs] Stale Round 1 / pre-verification statements in `implementation.md` and `tests.md`**
   - `implementation.md:142-145` still lists forced demand exhaustion and label drafts under *"Not yet covered by a test"*, even though `acceptance_test.odin` now tests both.
   - `implementation.md:184` still states *"EINTR on a write is treated as a failed write"*, contradicting `cli/main.odin:45-47` which now retries `EINTR` on both `read` and `write`.
   - `implementation.md:201` says `test_unwind_flushes_coalesced_host_work` covers bridge failure, whereas both invalid entries in `acceptance_test.odin:27` (`{"cmd":` and bogus op) fail at decode (`Decode_Error`) rather than bridge `Command_Error` (they share the identical `defer win.host_leave(h)` exit path).
   - `implementation.md:196-197, 202` and `tests.md:5-16, 82` still carry pre-verification *"not yet compiled or run"* banners, repeat the false escaped-key unit-test claim, and omit `-vet-packages:main` in the `tests.md:82` command table.

3. **[Low — Replay] Unused `h` parameter and structural-only value check in `replay/main.odin:447-481`**
   - `payload_matches(a, r, h)` does not use `h` and verifies structural payload facts (`BOX` presence, `changed` vs `r.published`, `Decode_Error`, non-empty body) rather than asserting the exact numeric `x` in `jread`/`jexport` or `panX` in `jcam` against `h`.

4. **[Low — Test] Scratch tracking assertion in `independent_test.odin:283, 309`**
   - `test_allocation_result_allocator_is_balanced` and `test_allocation_scratch_is_not_retained` do not assert `len(scr.track.allocation_map) == 0` locally before `tracking_allocator_destroy` (leaks are still caught globally by `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`).

---

## Residual Limitations

The following items from `design.md` remain outside current unit-test / proof scope and are accepted as documented residual limitations for coordinator awareness:

- **Forced canonical-comparison failure after commit** (`h.lc.clean == false` conservative dirty fallback when `canon_equal` serialization fails in `host_after`).
- **Request-text aliasing the outgoing revision's strings** (production code clones into scratch at `dispatch.odin:290`, but no unit test passes a slice pointing into the outgoing revision).
- **History depth capacity refusal** (`undo_len == max(int)` / `redo_len == max(int)`).
- **`Partial_Host` (`phase == .Live` with a missing `h.up` bit)** and **mismatched catalog pointer** admission rejections (checked purely in `dispatch.odin:198-206`, not individually unit-tested).
- **Public-path `reply_line` OOM fallback** returning `STATIC_ERROR_LINE, owned == false` under a failing allocator.
- **Connector survival in selection** after element move/delete, and **`REDO` / empty `apply_ops` per individual `lc.editable` / `ctrl.editable` bit** (covered for `read_only`, and `MOVE_5`/`UNDO` per bit).
- **Noncanonical `host_open_path` baseline preservation** and **independent SVG fixture byte comparison** (SVG is compared against the bare bridge and pre-drag committed state, not an external golden SVG).
- **Native undo/redo in `Commands.lean` `Act`** (Lean models `nativeCommit` only; native undo/redo interleaving is covered by `commands.qnt` and the 100×60 ITF replay).
- **Coordinator-owned verification**: `mise run test` and live native GUI smoke remain with the coordinator.

---

## Summary of Audited Areas

- **Boundary, identity & ownership (`dispatch.odin`)**: **Verified.** Main-thread gate (`NS.Thread.isMainThreadStatic()`) matches `vendor/gekko/window/backend.odin:37` and executes before reading `h`. `out == nil` returns without work; zero `Disposition` is `.Rejected`. `admission(h)` performs a pure, non-repairing check of phase, failure flags, busy/saving, owners (`Catalog`, `Session`, `Controller`, `Presenter`), `win.host_accepting`, `win.host_single_authority`, controller `ready`/`bound`, exact binding pointer + nonzero epoch equality, `h.sess.current`, `input.check_binding`, and exact nonzero generation equality (`live.snap.generation == ctrl.gen_seen == lc.gen`). Calls `cmd.execute_json_borrowed(&h.sess, &staged, &h.catalog_res.catalog, frozen, ...)` directly on the fixed-address session and catalog with no copy, rebind, or retained adapter.
- **Policy & parser parity (`dispatch.odin:27-115, 289-324`)**: **Verified.** Clones request text into scratch, decodes once with `cmd.decode_command`, classifies via exhaustive union switch (`kind_of`/`class_of`), enforces conjunctive authority (`!h.read_only && h.lc.editable && h.ctrl.editable`), destroys `out.decoded` on `.Ok` while retaining decode diagnostics on error, and passes identical frozen bytes to `cmd.execute_json_borrowed` (sharing `decode_text` so last-duplicate-wins and `\uXXXX` escapes agree).
- **Reconciliation, unwind & display accounting (`dispatch.odin:274-287, 349-393`)**: **Verified.** Enters via `win.host_enter(h)` and unwinds via `defer win.host_leave(h)`, flushing postponed title, coalesced resize, blur, Space release, and abandoned redraws on every admitted exit and surfacing any post-publication unwind failure as `Fault.Lifecycle_Failed` without altering reply bytes. `overlay_blocked` preflights `overlay_rev == max(u64)` for writes and interrupting navigation while keeping reads/exports available; `gen_changed` runs `input.controller_sync` and clears pointer state; `cam_changed` cancels active drag/draft via direct `input.handle_event(Escape)` (preserving selection and `space_held`), clears pointer state, and installs `staged` via `input.controller_set_camera` even on cancellation fault; `win.host_after(h, before)` runs once; post-publication faults call `win.fail` and report `Reply.fault` while preserving valid reply bytes.
- **Headless JSONL CLI (`cli/main.odin`, `driver.odin`, `render.odin`)**: **Verified.** Enforces strict `window-commands [--read-only] [--] PATH` (rejecting trailing options/operands), uses `win.host_make(opts.read_only)` → `win.host_open_path` → `win.host_resize(HEADLESS_METRICS)` with `defer win.host_free`, never enters `window.run`, Metal, or `host_save`, ignores `SIGPIPE`, retries `EINTR` on both `read` and `write`, flushes one compact JSON line per request including unterminated final lines, guards `reply_line(nil)` and OOM with `STATIC_ERROR_LINE`, never replays on write failure, links no test code (`#+test`), and preserves disk bytes and directory contents.
- **Formal proofs & Quint replay (`Commands.lean`, `commands.qnt`, `replay/main.odin`)**: **Verified.** `Commands.lean` proves all stated authorization, three-bit conjunctive permission, inertness, exact-successor, bounded-generation, fault-independence, and composition theorems with zero `sorry`/custom axioms (`113` theorems). `commands.qnt` passes typecheck, `8/8` witnesses, `1,000`-sample invariant check, camera regression replay, and `100 × 60` seed `12345` ITF replay with payload, `capture_sync`, `single_authority`, and `lc_invariants` checks (`leaks=0 bad_frees=0`).
