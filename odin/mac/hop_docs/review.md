# Hop in the Native macOS Editor: Independent Review

- **Reviewed against:**
  - `odin/mac/hop_docs/{design,implementation,tests}.md`
  - Approved library contracts: `odin/hop/{design.md,review-r2.md,controller.odin,overlay.odin,session.odin,scan.odin}`
  - Host & Vim contracts: `odin/mac/vim_docs/{design.md,review.md}`, `odin/metalview/frame.odin`, `odin/mac/sync/sync.odin`, `vendor/gekko/{ime,window}/appkit.odin`
  - Reference baseline: git `6937479` (`crates/emaki-gpui/src/kit/{code_editor.rs,document_view/interaction.rs}`)
- **Audited deliverables (all strictly under `odin/mac`):**
  - New: `odin/mac/hop_route/{route.odin,route_test.odin}`, `odin/mac/hop_host.odin`, `odin/mac/hop_smoke.odin`, `odin/mac/hop_native_test.odin`, `odin/mac/hop_cli_test.odin`, `odin/mac/hop_route.qnt`, `odin/mac/hop_replay/main.odin`, `odin/mac/proofs/Hop.lean`
  - Host integration edits: `odin/mac/{host.odin,native.odin,vim_native.odin,commands.odin,frames.odin,main.odin,smoke.odin}`
- **Scope & package boundaries:** Confirmed clean. All Hop changes live under `odin/mac`; `odin/hop`, `odin/metalview`, `odin/editor`, `odin/vim`, `vendor/gekko`, and `mise.toml` are untouched. `deps.py` confirms no duplicated scanner, scene, or render loop: `odin/mac/hop_route` depends cleanly on `odin/hop` (no `vendor/gekko/window` or `vendor/gekko/ime`), `odin/mac/hop_replay` imports `odin/mac/hop_route` + `odin/hop` without importing the host executable, and `odin/mac` composes `hop_route` and `hop.Controller` inside the single existing Metal frame.

## Verdict: REQUEST CHANGES

Every existing headless gate — Odin `-vet` checks, `-o:none` and `-o:speed` tests with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `MTL_DEBUG_LAYER=1`, app and replay builds, Lean 4 proof & axiom audit (`79` theorems), Quint typecheck, 12 named runs, 1000×60 invariant simulation, all 10 `never_*` reachability witnesses, 12 named + 100×60 random real-engine/Metal ITF replays (0 leaks, 0 bad frees), negative tampered-ITF rejection, and existing `vim_route`/`sync`/`hop` suites — **compiled and passed independently** (the earlier implement/test steps were blocked by shell approval, so this review ran and logged the full headless verification suite directly).

However, independent source and invariant audit found **6 Medium (blocking) defects** violating `design.md` invariants I1, I4, I6, ownership/teardown safety, and acceptance-matrix coverage, plus **7 Low (non-blocking)** items. Code must be fixed and re-verified before approval and coordinator window-smoke integration.

---

## Independent Verification Evidence

All headless checks ran in the foreground from `/Users/taco/gits/tacogips/emaki` (offline, no code edits, no `mise.toml` edits, no git writes, no GUI launches). Complete stdout/stderr logs and generated binaries/traces are preserved under `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/`.

| Check | Command | Exit | Observed Result | Complete Log |
| --- | --- | --- | --- | --- |
| `odin/mac` vet check | `mise exec -- odin check odin/mac -vet` | `0` | Clean, 0 warnings/errors | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/01-odin-check-mac.log` |
| `odin/mac/hop_route` vet check | `mise exec -- odin check odin/mac/hop_route -vet -no-entry-point` | `0` | Clean, 0 warnings/errors | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/02-odin-check-hop-route.log` |
| `odin/mac/hop_route` tests (`-o:none`) | `mise exec -- odin test odin/mac/hop_route -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/mac-hop-review/route-tests` | `0` | **9/9 passed** (574.8ms), 0 leaks/bad frees (includes 1×/2× offscreen Metal pixel readback) | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/03-odin-test-hop-route.log` |
| `odin/mac` tests (`-o:none`, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 mise exec -- odin test odin/mac -vet -define:ODIN_TEST_THREADS=1 -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/mac-hop-review/mac-tests` | `0` | **36/36 passed** (278.1ms), `Metal API Validation Enabled`, 0 leaks/bad frees | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/04-odin-test-mac.log` |
| `odin/mac/hop_route` & `odin/mac` tests (`-o:speed`, `MTL_DEBUG_LAYER=1`) | `odin test odin/mac/hop_route -vet -o:speed ...` and `MTL_DEBUG_LAYER=1 odin test odin/mac -vet -o:speed ...` | `0` | **9/9** (397.8ms) and **36/36** (258.0ms) passed, 0 leaks/bad frees | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/16-odin-tests-speed.log` |
| Lean 4 proof & axiom audit | `mise exec -- .raven/raven lean prove odin/mac/proofs/Hop.lean` | `0` | `axiom audit ok: odin/mac/proofs/Hop.lean (209 declarations, 79 theorems, only propext/Classical.choice/Quot.sound)` | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/05-lean-prove.log` |
| Quint check (post-latest mtime) | `mise exec -- .raven/raven quint check odin/mac/hop_route.qnt` | `0` | Clean | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/13-quint-check-fresh.log` |
| Quint 12 named runs + ITF export | `mise exec -- quint test odin/mac/hop_route.qnt --backend typescript --seed=12345 --out-itf '.raven/mac-hop-review/route-{test}.itf.json'` | `0` | **12/12 passing** (671ms), 12 fresh ITF traces written | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/07-quint-test.log` |
| Quint invariant simulation (1000×60) | `mise exec -- quint run odin/mac/hop_route.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across 1000 traces × 61 states | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/19-quint-run-1000.log` |
| Quint reachability witnesses (`never_*`) | `quint run odin/mac/hop_route.qnt --invariant=<w>` (`200×40` for 8 witnesses; `2000×60` for `never_row_empty`, `never_stale_feed`) | `1` per witness | **10/10 witnesses violated** (every modeled scenario is reachable) | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/14-quint-witnesses.log` & `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/18-quint-witnesses-deep.log` |
| Replay build (`-vet-packages:main`) | `mise exec -- odin build odin/mac/hop_replay -vet -vet-packages:main -out:.raven/mac-hop-review/replay` | `0` | Clean build | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/08-build-replay.log` |
| Replay of 12 named ITFs | `.raven/mac-hop-review/replay .raven/mac-hop-review/route-*.itf.json` | `0` | `Replayed 12 traces (hop_route) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/10-replay-named.log` |
| Negative replay check (corrupted `st.sel`) | `.raven/mac-hop-review/replay .raven/mac-hop-review/corrupt-wordJumpTest.itf.json` | `1` | Expected rejection at step 2 (`key:k1/rep=0/nest=0`): `STATE_MISMATCH` on `field st.sel: expected 2 actual 4` | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/15-replay-negative.log` |
| Random 100×60 Quint + real replay | `RAVEN_RUNNER=odin/mac/hop_replay mise exec -- .raven/raven quint test odin/mac/hop_route.qnt safe 100 60 12345` | `0` | `[ok] No violation found`, `Replayed 100 traces (hop_route) leaks=0 bad_frees=0` | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/11-raven-quint-test.log` |
| Native app build | `mise exec -- odin build odin/mac -vet -out:.raven/mac-hop-review/emaki` | `0` | Clean build (only standard duplicate `-lobjc` linker warning) | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/09-build-mac.log` |
| Package dependency check (`deps.py`) | `deps.py` on `odin/mac/hop_route`, `odin/mac`, `odin/mac/hop_replay` | `0` | Clean boundaries confirmed | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/12-deps.log` |
| Existing subpackages (`hop_replay` check, `vim_route`, `sync`, `odin/hop`) | `odin check odin/mac/hop_replay -vet -vet-packages:main`; `odin test` on `vim_route`, `sync`, `odin/hop` | `0` | `vim_route` **19/19**, `sync` **24/24**, `odin/hop` **52/52** passed, 0 leaks/bad frees | `/Users/taco/gits/tacogips/emaki/.raven/mac-hop-review/17-existing-mac-subpackages.log` |

**Not executed (excluded by GUI / coordinator policy):**
- Window smoke binaries: `.raven/mac-hop-review/emaki --smoke`, `--smoke-vim`, `--smoke-hop`.
- Aggregate `mise run test` and `mise.toml` task registration (coordinator-owned).

---

## Actionable Findings

### Medium (Blocking)

#### 1. `host_draw` publishes counters and slot metadata before completion-block creation (`odin/mac/frames.odin:297-326`)
- **Contract violated:** `design.md:69` (I6.4) — *"If underline encoding or block creation fails, call `controller_frame_complete(..., false)` once, roll back reservations and reject. Publish counters only with a ready slot."*
- **Issue:** `host_draw` increments `h.frames_encoded += 1`, increments `h.pending_frames += 1`, overwrites `h.last_seq = f.sequence`, and populates `slot.meta` at lines 297–318 **before** `NS.Block_createLocalWithParam(slot, slot_complete)` at line 319. When `blk == nil`, lines 321–325 roll back `h.pending_frames` and `slot.tok`, but leave `h.frames_encoded` inflated, `h.last_seq` mutated, and `slot.meta` dirty — breaking `frames_ok + abandoned == frames_encoded` accounting.
- **Fix:** Create `blk := NS.Block_createLocalWithParam(slot, slot_complete)` before incrementing `h.frames_encoded`, `h.pending_frames`, `h.last_seq`, and populating `slot` (on `blk == nil`, call `token_complete(h, tok, false)`, `fail(...)`, and return `false`), or roll back every mutated counter and `slot.meta = {}` on failure.

#### 2. Scale/font churn retirement storage is unbounded while frames remain in flight (`odin/mac/frames.odin:228-257`)
- **Contract violated:** `design.md:70` (I6.5) — *"When scale or font churn leaves retired glyphs, let outstanding frames drain to zero before another cache rebuild to bound retirement storage."*
- **Issue:** `odin/hop/overlay.odin:123-136` moves cached sprites into `c.retired` on scale/font/size change and only frees `c.retired` when `c.outstanding == 0`. `host_draw` only defers when `h.pending_frames >= pending_limit(h)` (3) and never checks `h.hop.retired` or an imminent cache rebuild. With 1–2 frames continuously in flight under scale or font churn, `controller_encode` keeps retiring new glyph sets without `outstanding` ever reaching 0, growing `h.hop.retired` without bound.
- **Fix:** Pre-encode in `host_draw` (after `drain_slots` and `ensure_prepared`, before `controller_encode`), when `h.pending_frames > 0` and either `len(h.hop.retired) > 0` or a Choosing overlay would trigger a cache rebuild (`h.hop.cache_set` with scale/font/size mismatch), defer via `return retain_damage(h) && window.defer_frame(w)` so in-flight frames drain to zero and free retired sprites before rebuilding. Add a unit test covering scale churn + retired-glyph drain.

#### 3. `host_close` destroys `h.view` and `h.scene` after a GPU drain timeout (`odin/mac/host.odin:463-471`)
- **Contract violated:** `design.md:71` (I6.6) — *"On timeout pin the host and referenced resources, skipping destructive cleanup for outstanding work. Never manufacture completion or free callback storage."*
- **Issue:** When `drain_for_close(h)` times out (`frames.odin:144-149`), it sets `h.leaked = true`. `hop_destroy(h)` (`hop_host.odin:71-73`) skips `hop.controller_destroy(&h.hop)` when `h.leaked` is true, and `main.odin:231-234` skips destroying `h.eng` and freeing `h`. However, `host_close` (`host.odin:464-471`) unconditionally calls `metalview.destroy(&h.view)` and `ui.window_close(&h.scene)` even when `h.leaked == true`, destroying Metal resources still referenced by the uncompleted GPU submission and the pinned `h.hop` controller.
- **Fix:** Guard `metalview.destroy(&h.view)` and `ui.window_close(&h.scene)` (and clearing `.View`/`.Scene`) with `if !h.leaked` in `host_close`, matching `hop_destroy` and `main.odin:231`.

#### 4. `own_begin` mutates `h.hop_own` before availability/focus/nested/busy checks (`odin/mac/hop_host.odin:242`, `odin/mac/hop_route.qnt:169,391`, `odin/mac/hop_replay/main.odin:548`)
- **Contract violated:** `design.md:42` (I1) — *"Detached, nil, failed, dead, nested or busy: No Hop mutation or dispatch."*
- **Issue:** `hop_route_event` calls `hr.own_begin(&h.hop_own, ev)` at line 242 unconditionally — clearing `h.hop_own.valid = false` on any non-repeat event **before** `hr.decide(f)` evaluates `alive`, `nested`, `busy`, and `focused`. The same premature mutation appears in `hop_route.qnt:169` (`val s0 = if (rp) s else { ...s, own: "" }` prior to `if (not(avail))`) and `hop_replay/main.odin:548`, while `inv_unavailable` (`hop_route.qnt:391`) omits `st.own == pre.own`. A nested, busy, failed, or unfocused delivery (or `performKeyEquivalent:` probe) can therefore clear the consumed-key repeat guard when Hop was supposed to perform zero mutation.
- **Fix:** Check availability first (or pass a read-only `owned_repeat` check into `Facts`, and mutate `h.hop_own` only when `avail` holds — and never on non-Command `performKeyEquivalent:` probes that pass). Update `hop_route.qnt` (`go` and `inv_unavailable` adding `st.own == pre.own`) and `hop_replay/main.odin` in lockstep.

#### 5. Checked conversion failure on a potential shortcut silently falls through instead of failing closed (`odin/mac/hop_host.odin:214-226`, `odin/mac/native.odin:240`)
- **Contract violated:** `design.md:36, 48` — *"Use explicit lengths and checked conversion."* / *"A conversion failure on a potential shortcut must never leak text."*
- **Issue:** `hop_read_event` (`hop_host.odin:214-219`) discards errors from `ime.ns_to_utf8(c, ...)` and leaves `ev.chars = ""`. If `ev.command` is set (a potential shortcut/Hop chord) and `charactersIgnoringModifiers` fails conversion (e.g., allocation failure or unpaired surrogate), `classify(ev)` returns `.None`, an idle host returns `.Pass`, and with Vim off `host_key_down` forwards the event directly into `saved.key_down` (`interpretKeyEvents:`). Separately, `shortcut_request` (`native.odin:240`) still decodes `charactersIgnoringModifiers` via unchecked `chars->odinString()` instead of explicit-length `ime.ns_to_utf8`.
- **Fix:** Return `chars_err` / `typed_err` from `hop_read_event`; when `ev.command` is set and `charactersIgnoringModifiers` fails conversion, fail closed (consume/cancel without falling through to Gekko). Use checked `ime.ns_to_utf8` (with `defer delete`) in `shortcut_request` as well.

#### 6. Acceptance-matrix test gaps and a masked `repeat` bit in `test_decide_exhaustive_ownership` (`odin/mac/hop_route/route_test.odin:201-205`, `odin/mac/hop_native_test.odin`)
- **Contract violated:** `design.md:81-91` (Acceptance Matrix) and `proofs/Hop.lean:27-28`.
- **Issues:**
  1. **Masked exhaustive test (`route_test.odin:201, 205`):** `test_decide_exhaustive_ownership` sets both `f.owned_repeat = bools(n, 11)` and `f.repeat = bools(n, 11)` from the same bit, so `repeat != owned_repeat` (e.g., held chord when `owned_repeat == false`, or `owned_repeat == true` with `repeat == false`) is never exercised. Expand to `1 << 13` with distinct bits and assert exact equivalence against the full decision table (including `.Consume` and `.Cancel` branches).
  2. **1×/2× narrowed-suffix pixel gap (`route_test.odin:379-476`):** `FIXTURE` has only 9 words (label depth 1), so `route_test.odin` never renders or reads back a **narrowed suffix** (depth ≥ 2, >26 targets) or reverse-selection collapse/restore in pixels at 1× and 2×.
  3. **Native integration matrix gaps (`hop_native_test.odin`):** Missing tests for:
     - reverse selection (`anchor > head`) preserved on cancel and collapsed on jump with projected native UTF-16 `selectedRange` verification;
     - idle typing insertion after Hop ends, `Ctrl-[` natively, Vim counts/`g`/Visual_Line/Replace/prompts, read-only Hop navigation + read-only command refusal;
     - Command arrows + Shift extension, Command-A/C/X/V/Z/Shift-Z, responder actions (`copy:`, `cut:`, `paste:`, `undo:`, `redo:`, `save:`) cancelling Hop first, and held Command-S suppression natively;
     - IME mark over emoji (`a😀b`), marked Escape, commit, rollback, unsolicited `setMarkedText:`/`unmarkText`/`doCommandBySelector:` and `flush_pending` blocking, invalid inputs in `.Choosing` (not only `.Await_Query`), and mid-session permission loss (including draw-time `hop_present_in_draw`);
     - detached host, busy (`in_command`/`in_native`/`in_hook`), true recursive `keyDown:` from `interpretKeyEvents:`, `nil` event with Vim off, two-host isolation, gutter click, drag, equal-text replacement, undo/redo cancellation.
  4. **Pressure, failure, and teardown gaps (`design.md:90`):** No Odin test under `odin/mac` exercises `host_draw`/`drain_slots`/`drain_for_close` backpressure capacity holding, frame abandonment and retry, completion ordering vs `hop_gen`, scale churn, `h.leaked` timeout pinning, or failing-allocator injection for `hop_init`, scan, overlay, block creation, and `after_engine_change` sync failure with tracking allocators.

---

### Low (Non-Blocking)

1. **Model/replay vs host mismatch for unknown direct `keyDown:` Command keys (`odin/mac/hop_route.qnt:193-197`, `odin/mac/hop_replay/main.odin:529-539,556` vs `odin/mac/hop_host.odin:298-302`):** `hop_replay` passes `equivalent = false` to `hr.decide`, yet `command_after_cancel` reports `oe = 1, cons = false` for `cmd-y`/`cmd-oj` (matching `performKeyEquivalent:` falling through to `super`), whereas `hop_host.odin:302` swallows unknown direct `keyDown:` Command events (`oe = 0`, `.Consumed`). Explicitly modeling `equivalent` (or documenting the distinction) removes the semantic discrepancy.
2. **`h.hop_in` window during `.Cancel_Command` (`odin/mac/hop_host.odin:275,284-287`):** `h.hop_in` is `false` for `.Cancel_Command` while `hop_cancel(h)` runs `update_title` (ObjC `setTitle:`). Setting `h.hop_in = true` across `hop_cancel(h)` and clearing it before `run_command` closes any reentrant text-callback window during cancellation.
3. **`eerr == .Suspended` starts the service timer (`odin/mac/frames.odin:260-262`):** Unlike line 236 (`ensure_prepared` `.Suspended` returns `window.defer_frame(w)` without `retain_damage`), line 260 bundles `.Suspended` with `.Stale_Target`/`.Too_Many_Pending` and calls `retain_damage(h)`. Separate `.Suspended` to return `window.defer_frame(w)` directly.
4. **Reset `h.hop_own` on detach (`odin/mac/host.odin:445-451`):** `design.md:48` specifies resetting the consumed-key guard on detach; clear `h.hop_own = {}` when detaching in `host_close`.
5. **Allocator consistency in `hop_read_event` (`odin/mac/hop_host.odin:215,221`):** Pass `h.allocator` rather than `context.allocator` to `ime.ns_to_utf8` (and `delete(b1, h.allocator)`/`delete(b2, h.allocator)`).
6. **`hop_smoke_key` counter side effect (`odin/mac/hop_smoke.odin:89-92`):** `hop_smoke_key` delegates to `vim_smoke_key`, which also increments `h.vsmoke.keys` (harmless when `!h.smoke_vim`; using a shared helper without mutating `vsmoke` is cleaner).
7. **Stale documentation & Quint witness sample count (`odin/mac/hop_docs/{implementation,tests}.md`):** Refresh the "never compiled or run" banners after fixes and new tests land, and document that `never_row_empty` and `never_stale_feed` require `--max-samples=2000 --max-steps=60` (200×40 did not hit those two rare paths, whereas 2000×60 violated both cleanly).

---

## Verification Layer Summary

- **Functional parity (`git 6937479` & `design.md`):** Command-J (Word), Command-Shift-J (Line), Command-Control-J (Char), and Command-Control-Shift-J (Char cursor-row) decode cleanly without colliding with A/C/X/V/S/Z, Shift-Z, Command arrows, or plain Vim bindings; Vim Normal/Insert/Replace eligibility and Visual/Visual_Line/Operator_Pending/prompt/pending refusals match `design.md`; pending Char state is rendered in the reserved leading title segment without splitting UTF-8 scalars; `--smoke-hop` CLI parsing and rejections are clean and isolated from `--smoke`/`--smoke-vim`.
- **Formal proof (`odin/mac/proofs/Hop.lean`):** Machine-checked by Lean (`209 declarations, 79 theorems`, zero `sorry`, standard axioms only). `inner`/`route` match `hop_route.decide` branch-for-branch, proving single ownership, no ordinary fallback while active on direct keys, start eligibility, refused-start consumption, repeat suppression, no feed/jump on stale or permission-lost states, selection movement only on fresh jumps, and idempotent cancellation. *Not covered by Lean:* `NSEvent` decoding/conversion errors, `own_begin`/`own_end` mutation ordering (Finding 4), `equivalent = true ∧ command = true` theorem statement, AppKit callback order, allocation failures, and GPU lifetimes.
- **Bounded model (`odin/mac/hop_route.qnt`):** Verified across 12 named runs, 1000×60 random simulation (`safe` holds), and all 10 `never_*` reachability witnesses (all 10 violated). Excludes head byte matching `odin/hop/scan.odin:215`. *Gaps:* `inv_unavailable` omits `st.own == pre.own` (Finding 4), `equivalent` probes are not modeled (Low 1), and label depth is bounded to 1.
- **Real-implementation replay (`odin/mac/hop_replay/main.odin`):** Drives production `hop_route` + `editor.Engine` + `metalview.View` + `hop.Controller` + real offscreen Metal encoding across 12 named ITFs and 100×60 random traces with `leaks=0 bad_frees=0`, and catches corrupted expectations at the exact step and field.
- **Native & Metal tests (`hop_route/route_test.odin`, `hop_native_test.odin`, `hop_cli_test.odin`):** 9/9 `hop_route` tests and 36/36 `odin/mac` tests pass at `-o:none` and `-o:speed` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `MTL_DEBUG_LAYER=1` (0 leaks, 0 bad frees), but require expansion to cover Findings 1–6 above.

---

## Coordinator Gates (After Round 2 Fixes Pass Review)

1. Re-run all headless commands from `odin/mac/hop_docs/tests.md` plus `quint run --invariant=safe --max-samples=1000` and `never_*` witnesses.
2. Run GUI window smoke checks with authorization:
   - `.raven/mac-hop-review/emaki --smoke` (or freshly built binary)
   - `.raven/mac-hop-review/emaki --smoke-vim`
   - `.raven/mac-hop-review/emaki --smoke-hop`
3. Integrate Hop checks into `mise.toml` and run `mise run test`.
