# Review Round 2: `odin/protocol` (Headless Command Protocol)

- **Baseline:** `6937479` (`.raven/protocol-reference/crates/emaki-core/src/protocol.rs`, `protocol/wire.rs`, `protocol/tests.rs`)
- **Prior review preserved:** `odin/protocol/review.md` (Round 1 verdict: `REQUEST CHANGES`, 1 Medium blocking + 4 Low findings)
- **Targets audited in Round 2:** `odin/protocol/{proofs/Protocol.lean,engine.odin,protocol.qnt,replay/main.odin,matrix_test.odin,oracle_test.odin,tests.md,implementation.md}`; cross-checked against `odin/protocol/{types.odin,codec.odin,design.md,review.md}`, `odin/stream/stream.odin`, and `mise.toml`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `quint 0.35.0`, `.raven/raven` (Mach-O 64-bit arm64)
- **Verdict:** **APPROVE** — All Round 1 findings (Medium #1 and Low #1–#4) are resolved completely within `odin/protocol/` with zero edits to code outside the target. Although the Round 2 test agent could not run `odin`, `quint`, or `raven` due to approval prompts, this independent review executed every verification gate in the foreground with complete logs captured under `.raven/protocol-r2/`. Every gate passed on the first run: **42/42** native tests across `-debug`, `-o:speed`, and `-o:speed -disable-assert` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees), **130** Rust baseline snapshots + **120** EMP/1 encodings, headless consumer linking only `/usr/lib/libSystem.B.dylib`, Raven Lean audit (`343` declarations, `164` theorems, standard axioms only, zero `sorry`/`admit`), Raven Quint check, **10/10** directed `*_run` witnesses covering **20/20** canonical tags (`202` steps, max depth `44`), **100** randomized ITF traces (`6,000` steps, max depth `16`, `leaks=0 bad_frees=0`), **1,000** Quint invariant samples (`60` steps, `[ok] No violation found`), complete `direct == coded` public snapshot agreement on every replay step, and both tamper injections (`PROTOCOL_TAMPER=id|patch`) caught with exit `1` and `kind STATE_MISMATCH` on both `direct` and `coded`.

---

## Run provenance (distinguished clearly)

1. **Coordinator runs on pre-Round-2 code:** `mise run test:protocol` and `mise run verify:protocol` passed previously (35 native tests, 85 Lean theorems, 7 named Quint traces, 100 generated traces).
2. **Round 2 test-agent status:** Zero commands executed by the test agent due to shell approval prompts; `tests.md` and `implementation.md` accurately recorded Round 2 as unverified by its author.
3. **Independent Round 2 review runs (below):** Executed directly in the foreground from the repo root using private `mktemp -d "${ODIN_BUILD_ROOT:-$HOME/.builds/odin/emaki}/tmp/run.XXXXXXXX"` scratch (`TMPDIR`/`TMP`/`TEMP` cleaned up on exit) and complete logs saved under `.raven/protocol-r2/`. No code, tests, proofs, models, `review.md`, or `mise.toml` were edited.

---

## Independent verification results (Round 2)

| Check | Command | Exit | Result & Complete Log |
| --- | --- | --- | --- |
| Package check (`-vet`) | `odin check odin/protocol -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/protocol-r2/check-vet.log`) |
| Rust parity oracle (`parity:protocol`) | `mise exec -- python -B tests/protocol_oracle/check.py` | `0` | `Matched 130 Rust snapshots and 120 independent EMP/1 encodings and rejected every truncated prefix` (`.raven/protocol-r2/parity-protocol.log`) |
| Native tests (`-debug -vet`, strict mem) | `odin test odin/protocol -vet -debug -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-r2/debug` | `0` | **42/42 passed** in `1.733973s`, 0 leaks, 0 bad frees (`.raven/protocol-r2/debug.log`) |
| Native tests (`-o:speed -vet`, strict mem) | `odin test odin/protocol -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-r2/speed` | `0` | **42/42 passed** in `174.749ms`, 0 leaks, 0 bad frees (`.raven/protocol-r2/speed.log`) |
| Native tests (`-o:speed -vet -disable-assert`, strict mem) | `odin test odin/protocol -vet -o:speed -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-r2/speed-noassert` | `0` | **42/42 passed** in `314.219ms`, 0 leaks, 0 bad frees (`.raven/protocol-r2/speed-noassert.log`) |
| Consumer build (`-vet`) | `odin build odin/protocol/consumer -vet -out:.raven/protocol-r2/consumer` | `0` | Clean build (`.raven/protocol-r2/consumer-build.log`) |
| Consumer run | `.raven/protocol-r2/consumer` | `0` | `protocol consumer ok: text 8 bytes, revision 1` (`.raven/protocol-r2/consumer-run.log`) |
| Consumer linked libs | `otool -L .raven/protocol-r2/consumer` | `0` | `/usr/lib/libSystem.B.dylib` only — no Metal/AppKit/GPU (`.raven/protocol-r2/consumer-otool.log`) |
| Consumer transitive deps | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/protocol/consumer --require odin/protocol --forbid vendor/gekko` | `0` | 14 headless Odin packages, 0 `vendor/gekko` imports (`.raven/protocol-r2/consumer-deps.log`) |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/protocol/proofs/Protocol.lean` | `0` | `axiom audit ok: odin/protocol/proofs/Protocol.lean (343 declarations, 164 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/protocol-r2/lean.log`) |
| Raven Quint check | `.raven/raven quint check odin/protocol/protocol.qnt` | `0` | Clean (`.raven/protocol-r2/quint-check.log`) |
| Quint directed `_run` witnesses | `quint test odin/protocol/protocol.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/protocol-r2/traces/{test}.itf.json'` | `0` | **10/10 passing** (`identical_run`, `branch_run`, `reversed_run`, `stacked_run`, `stream_run`, `canvas_run`, `selection_run`, `scroll_run`, `lasso_run`, `all_tags_run`) (`.raven/protocol-r2/witness-gen.log`) |
| Replay runner build (`-o:speed -vet`) | `odin build odin/protocol/replay -o:speed -vet -vet-packages:main -out:.raven/protocol-r2/replay` | `0` | Clean build (`.raven/protocol-r2/replay-build.log`) |
| Directed witness ITF replay | `.raven/protocol-r2/replay .raven/protocol-r2/traces/*_run.itf.json` | `0` | `Replayed 10 traces (emaki_protocol) leaks=0 bad_frees=0`; `202` steps, max history depth `44`, **tags with a real effect: 20 of 20** (`.raven/protocol-r2/witness-replay.log`) |
| Tamper check (`PROTOCOL_TAMPER=id`) | `PROTOCOL_TAMPER=id .raven/protocol-r2/replay .raven/protocol-r2/traces/branch_run.itf.json` | `1` (expected fail) | `kind STATE_MISMATCH` at `branch_run` step 2 (`elem`): `field res.direct.rid: expected 2 actual 1`, `field res.coded.rid: expected 2 actual 1` (`.raven/protocol-r2/tamper-id.log`) |
| Tamper check (`PROTOCOL_TAMPER=patch`) | `PROTOCOL_TAMPER=patch .raven/protocol-r2/replay .raven/protocol-r2/traces/branch_run.itf.json` | `1` (expected fail) | `kind STATE_MISMATCH` at `branch_run` step 1 (`ins`): `field res.direct.groups: expected [0, 1, 7] actual [0, 1]`, `field res.coded.groups: expected [0, 1, 7] actual [0, 1]` (`.raven/protocol-r2/tamper-patch.log`) |
| Quint invariant simulation (1,000 samples) | `quint run odin/protocol/protocol.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` (`16149ms`, `max=61, min=61, average=61.00`) (`.raven/protocol-r2/quint-run-1000.log`) |
| Randomized Quint ITF replay | `RAVEN_RUNNER=odin/protocol/replay .raven/raven quint test odin/protocol/protocol.qnt safe 100 60 12345` | `0` | `[ok] No violation found`; `Replayed 100 traces (emaki_protocol) leaks=0 bad_frees=0` in `.raven/traces.2457639318`; `6,000` steps, max depth `16`, **19 of 20** tags changed (`scroll` exercised in directed witnesses `scroll_run`/`all_tags_run`) (`.raven/protocol-r2/quint-test.log`) |

---

## Resolution audit of Round 1 findings

### Medium #1 (blocking) — Lean proof correspondence (`odin/protocol/proofs/Protocol.lean`) — **RESOLVED**
- **Guarded `seek` & stale undo/seek/redo:** `def seek` (`Protocol.lean:145-146`) is now guarded by `if id ∈ s.cur.ids then { s with seeks := (id, t) :: s.seeks } else s`, matching `engine.odin:657-667`, `protocol.qnt:230-234`, and `design.md:218,224-225`. `seek_live` (`:156`) and `seek_absent` (`:162`) use `ite_eq_left`/`ite_eq_right`. `inv_seek`, `pos_seek`, and `pos_seek_other` are preserved at full strength, and new theorems `seek_absent_pos` (`:371`), `stale_seek_noop` (`:378`), `stale_seek_keeps_restored` (`:384`), and `stale_seek_scenario` (`:885`) prove that a stale seek between `undo` and `redo` leaves the state and patch unchanged (`noPatch`) and preserves the pre-undo seek position `some t` after `redo`.
- **Connected projection, patch replay & per-transition exact effects:** `Proj` / `proj` (`:703-712`), `Patch` / `noPatch` / `patchOf` / `replay` (`:714-730`) project actual model state (`doc = (rev, undo.length, redo.length)`, `sel = cur.sel`, `rich = (cur.ids.map (i, look seeks i), next)`, `ent = z`). `replay_patchOf` (`:733`), `transition_replay` (`:773`), and `patchOf_empty_iff` (`:740`) establish patch reconstruction and exact emptiness over modeled transitions. Explicit transition effect theorems cover no-ops, misses, and hits: `noop_patch`, `cut_patch_doc`, `undo_empty_patch`, `redo_empty_patch`, `undo_patch_doc`, `redo_patch_doc`, `insElem_patch`, `seek_absent_patch`, `seek_repeat_patch`, `seek_hit_patch` (exact `{Rich}`), `stale_seek_scenario`, `append_empty_patch`, `append_miss_patch`, `append_hit_patch` (exact `{Entries}`), `finish_miss_patch`, `finish_hit_patch` (exact `{Entries}`), and `finish_repeat_patch`. The abstraction boundary (Lean models `look` as `Option Nat` without video duration clamping, and `sel` as offset pair) is honestly disclosed in `implementation.md:32-37`.
- **Explicit stream idempotence & base/inductive invariants:** `finish_idempotent` (`:610`), `append_miss` (`:500`), `finish_miss` (`:515`), `append_ne` (`:556`), `finish_ne` (`:589`), `inv_init` (`:680`), `sinv_init` (`:618`), `sinv_append` (`:626`), and `sinv_finish` (`:637`) are all explicitly proved.
- **Theorem strength & axiom audit:** All prior theorems remain intact without added assumptions; `.raven/raven lean prove` passes with `343` declarations, `164` theorems, zero `sorry`/`admit`, and only standard axioms (`propext`, `Classical.choice`, `Quot.sound`).

### Low #1 — Stream ID exhaustion error mapping (`odin/protocol/engine.odin`, `odin/protocol/matrix_test.odin`) — **RESOLVED**
- `do_submit` (`engine.odin:853-855`) checks `len(stream.stream_composer(&e.chat)) > 0 && stream.stream_next_id(&e.chat) == max(u64)` and returns `.Id_Exhausted`, keeping empty-draft `Submit{}` as a legal miss (`.None`, `{}`). `do_start` (`engine.odin:869-871`) checks `stream.stream_next_id(&e.chat) == max(u64)` and returns `.Id_Exhausted`. Cross-checked against `odin/stream/stream.odin:352-391`: stream's entry-cap `.Overflow` remains distinct.
- Verified by `test_stream_and_canvas_exhaustion_report_id_exhausted` (`matrix_test.odin:14-43`, direct + coded harness covering empty submit miss, `Start_Stream`, nonempty `Submit`, and `Canvas_Add_Rect`) and `test_stream_entry_cap_is_overflow_not_exhaustion` (`matrix_test.odin:46-61`).

### Low #2 — Quint model & replay scope (`odin/protocol/protocol.qnt`, `odin/protocol/replay/main.odin`) — **RESOLVED**
- `protocol.qnt` now models all **20/20** canonical tags, adding tag 7 (`scroll` with `LINE = 20`, `VIEW = 600`, `maxTop`, `clampTop`, and `settle(s, reveal)` matching `engine.odin`) and tag 20 (`lasso` with 7 hand-derived fixtures `FX[0..6]`, sentence expansion over LF, crop IDs, media-only hits, <3-point/miss clears, and `fx 5` `Missing_Block` atomic failure `res.fail`).
- All 7 original named runs (`identical_run`, `branch_run`, `reversed_run`, `stacked_run`, `stream_run`, `canvas_run`, `selection_run`) are preserved verbatim; 3 new runs (`scroll_run`, `lasso_run`, `all_tags_run`) are added (`nl5`/`nl10`/`nl40` are helper sequences not matching `_run$`). Note: `mise.toml:1265` already expects all 10 names.
- `replay/main.odin` decodes all new fields (`top`, `fx`, `scroll`, `lz`, `fail`), drives both `direct` and `coded` engines through the public API only, verifies `full_dump(&st.direct) == full_dump(&st.coded)` (`replay/main.odin:422-438,785`) covering every single field of `protocol.Snapshot` and every `snapshot_entry`, verifies `direct == coded` results (`:789`), and preserves both `PROTOCOL_TAMPER=id` and `PROTOCOL_TAMPER=patch` detections.

### Low #3 — Native test-matrix gaps & `oracle_test.odin` fixes (`matrix_test.odin`, `oracle_test.odin`) — **RESOLVED**
- `matrix_test.odin` adds 7 strict-memory tests (bringing the suite from 35 to **42**): stream/canvas `.Id_Exhausted` vs `.Overflow`, direct-vs-coded `Harness` scroll patches (including `max(i64)`/`min(i64)`, clamped repeats, shrink re-clamp to `20`, and short-document miss), full media edge-case & field inventory (`Image.alt`, `Video.poster` `Some("")` vs absent, `playing`, `Custom.{kind,payload}`, `duration_ms == 0`, `max(u64)`, oversized initial `position_ms` preserved on insert and clamped on seek, seek on image/custom/missing IDs), live media & lasso view aliasing, lasso same-text-different-crop (`selection_equal` crop branch), and zero-allocation refusal (`g.calls == 0`) on every strict prefix and trailing byte of every fixture.
- `oracle_test.odin` fixes the dead empty-chunk branch in `test_canvas_and_stream_oracle` (`:171-181`), adds `rich.Video` (`src` and `poster`) to `test_binary_delimiters_and_unicode_through_every_text_command` (`:233`), and corrects the `327,680` length comment (`:308-310,322`).

### Low #4 — Documentation accuracy (`odin/protocol/tests.md`, `odin/protocol/implementation.md`) — **RESOLVED**
- Stale `27` test count, `87` theorem count, and contradictory `"Not machine-checked."` line are removed. Both documents cleanly separate earlier coordinator results on pre-Round-2 code from Round 2 work, explicitly list the new Quint run names (`scroll_run`, `lasso_run`, `all_tags_run`) and expected counts for the coordinator, and document remaining limitations honestly (e.g., core byte-budget history eviction).

---

## Findings

### High (blocking)

None.

### Medium (blocking)

None.

### Low / Informational (non-blocking, optional polish)

1. **`replay/main.odin:766-774` omits `inp.top` and `inp.fx` in `compare`'s input-echo check:** `decode_in` validates both fields with `require_exact_fields(rec, IN_FIELDS)`, `command_for` consumes both, and `compare_obs` checks their resulting `scroll` and `lz` observations on both `direct` and `coded`, so soundness is unaffected; adding `inp.top` and `inp.fx` checks would complete the symmetry with lines `767-773`.
2. **Cosmetic tactic fallbacks in `odin/protocol/proofs/Protocol.lean`:** A few proofs retain `first | ... | ...` combinators written before the checker ran (e.g., identical fallback arms at lines `507-509` and `522-524`), and `startS` has no dedicated `start_patch` companion alongside `append_*_patch`/`finish_*_patch`. All 164 theorems pass `.raven/raven lean prove` cleanly with standard axioms only.
3. **Post-coordinator status note in `tests.md` / `implementation.md`:** Once the coordinator completes `mise run test:protocol verify:protocol` on Round 2, the "unverified by its author" caveats can be updated with the verified Round 2 figures (`42` native tests, `164` Lean theorems, `10` named Quint runs).

---

## Coordinator handoff notes

- **Named Quint runs (10 total):** Existing 7 preserved (`identical_run`, `branch_run`, `reversed_run`, `stacked_run`, `stream_run`, `canvas_run`, `selection_run`) + 3 new (`scroll_run`, `lasso_run`, `all_tags_run`). `mise.toml:1265` already checks all 10 names in `verify:protocol`.
- **Verified Round 2 counts:** `42` native tests (`-debug`, `-o:speed`, `-o:speed -disable-assert`), `130` Rust parity snapshots / `120` EMP/1 frames, `164` Lean theorems (`343` declarations), `10` named witness traces (`20/20` tags with real effects), `100` random ITF traces (`6,000` steps).
