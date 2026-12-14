# Review: `odin/rich` (Rich Store & Slot-Authoritative Video Playback)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`.raven/emaki-baseline/crates/emaki-core/src/rich.rs`, `.raven/emaki-baseline/crates/emaki-core/src/rich/playback.rs`, `.raven/emaki-baseline/crates/emaki-core/src/rich/persist.rs`, `.raven/emaki-baseline/crates/emaki-core/tests/lean_oracle.rs`, `.raven/emaki-baseline/proofs/Emaki/Rich.lean`, `.raven/emaki-baseline/proofs/Main.lean`)
- **Targets reviewed:** `odin/rich/rich.odin`, `odin/rich/playback.odin`, `odin/rich/rich_test.odin`, `odin/rich/independent_test.odin`, `odin/rich/round2_test.odin`, `odin/rich/proofs/Rich.lean`, `odin/rich/rich.qnt`, `odin/rich/replay/main.odin`, `odin/rich/design.md`, `odin/rich/implementation.md`, `odin/rich/tests.md`; cross-checked against `odin/document/document.odin`, `odin/rich_codec`, and `tests/rich_oracle/{check.py,reference.rs,main.odin}`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `quint 0.35.0` (macOS 64-bit)
- **Verdict (Round 2):** **APPROVE** — All three Round 1 blocking Medium findings (plus Low #2 and the `k = 3` Lean corollaries from Low #4) are verified resolved in source and by full foreground re-execution of every gate: `odin check odin/rich -no-entry-point -vet`, `odin check odin/rich/replay -vet -vet-packages:main,rich`, `odin check odin/rich_codec -no-entry-point` (frozen API compatibility), **34/34** Odin tests across `-vet`, `-vet -o:speed`, `-disable-assert`, and `-vet -o:speed -disable-assert` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, 0 leaks / 0 bad frees), compiled-Rust differential parity (`4,704` spans, `784` anchors, `729` f32 metrics, `1,080` playback steps in both `-o:none` and `-o:speed`), Raven Lean proof & axiom audit (`138` declarations, `96` theorems, standard axioms only), Quint typecheck, `500x60` invariant simulation, all `5/5` directed `*_run` witnesses + real Odin replay (`leaks=0 bad_frees=0`), and `100x60` random replay (`6,100` states, `leaks=0 bad_frees=0`). Zero High or Medium findings remain; only non-blocking Low items remain open (see Round 2 section below).
- **Prior Verdict (Round 1, retained):** **REQUEST CHANGES** — Every automated verification gate was executed independently in the foreground and passed cleanly: `odin check -vet`, `31/31` Odin unit/independent tests across `-vet`, `-o:speed`, and `-disable-assert` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees), compiled-Rust differential parity (`4,704` spans, `784` anchors, `729` f32 metrics, `1,080` playback steps in both `-o:none` and `-o:speed`), Raven Lean proof & axiom audit (`103` declarations, `83` theorems, standard axioms only), Quint typecheck, `500x60` invariant simulation, all `5/5` directed `*_run` witnesses + real Odin replay (`leaks=0 bad_frees=0`), and `100x60` random replay (`6,100` states, `leaks=0 bad_frees=0`). However, three concrete Medium findings remained before approval:
  1. `resolve_opt_bool` and `store_restore` (for `Block_Entry.layout.background`) failed to canonicalize absent `Opt` inputs to zero, violating `design.md:25-26` and contradicting `implementation.md:68-69`. *(Resolved in Round 2.)*
  2. The required `204`-case `lean_oracle.rs::rich` (`runRich`, seed `0x0123456789abcdef`) acceptance test (`design.md:404`) was missing from both native tests and `tests/rich_oracle`. *(Resolved in Round 2.)*
  3. The allocation-injection sweep (`rich_test.odin:861-952`) ran `"set_block"` with `0` allocations and never triggered `stage_room` growth or grown-stage rollback for `s.elements` or `s.playbacks` inside `prepare_registration`. *(Resolved in Round 2.)*

---

## Independent verification results

Although `implementation.md` and `tests.md` recorded the package as uncompiled/unrun due to command-approval refusals in those earlier turns, every gate was executed directly in the foreground during this review from the repository root with complete logs saved under `.raven/`. No code files, `mise.toml`, or files outside `odin/rich/review.md` were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`rich`, `-vet`) | `odin check odin/rich -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/rich-review-check.log`) |
| Odin check (`replay`, scoped `-vet`) | `odin check odin/rich/replay -vet -vet-packages:main,rich` | `0` | Clean, 0 warnings/errors (`.raven/rich-review-replay-check.log`) |
| Odin check (`replay`, unscoped `-vet`) | `odin check odin/rich/replay -vet` | `1` | 0 diagnostics in `odin/rich/replay` or `odin/rich`; fails only on 4 pre-existing `-vet` diagnostics in `vendor/raven/quint-odin/{replay,contract,itf}.odin` (`.raven/rich-review-replay-check-all.log`) |
| Odin tests (`-vet`, strict mem) | `odin test odin/rich -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-review-tests` | `0` | **31/31 passed** in 27.462ms, 0 leaks, 0 bad frees (`.raven/rich-review-test.log`) |
| Odin tests (`-vet -o:speed`) | `odin test odin/rich -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-review-tests-speed` | `0` | **31/31 passed** in 14.207ms, 0 leaks, 0 bad frees (`.raven/rich-review-test-speed.log`) |
| Odin tests (`-disable-assert`) | `odin test odin/rich -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-review-tests-noassert` | `0` | **31/31 passed** in 16.481ms, 0 leaks, 0 bad frees (`.raven/rich-review-test-noassert.log`) |
| Rust differential parity | `python3 -B tests/rich_oracle/check.py` | `0` | Matched `4,704` spans, `784` anchors, `729` f32 metrics (bit-exact), and `1,080` playback steps against compiled Rust baseline in both `-o:none` and `-o:speed` (`.raven/rich-review-parity.log`) |
| Lean proofs & axiom audit | `RAVEN_LEAN_SRC=odin/rich/proofs .raven/raven lean prove odin/rich/proofs/Rich.lean` | `0` | `axiom audit ok: odin/rich/proofs/Rich.lean (103 declarations, 83 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/rich-review-lean.log`) |
| Quint typecheck | `.raven/raven quint check odin/rich/rich.qnt` | `0` | Clean (`.raven/rich-review-quint-check.log`) |
| Quint invariant simulation | `quint run odin/rich/rich.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across `500x60` traces (`max=61, min=61, avg=61.00`) (`.raven/rich-review-quint-run.log`) |
| Quint directed witnesses | `quint test odin/rich/rich.qnt --main rich --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/rich-review-{test}.itf.json'` | `0` | **5/5 passing** (`anchors_run`, `prefix_run`, `styles_run`, `playback_run`, `failure_resume_run`) in 922ms (`.raven/rich-review-quint-test.log`) |
| Replay build (scoped `-vet`) | `odin build odin/rich/replay -vet -vet-packages:main,rich -out:.raven/rich-review-replay` | `0` | Clean build (`.raven/rich-review-replay-build.log`) |
| Directed witness ITF replay | `.raven/rich-review-replay .raven/rich-review-*_run.itf.json` | `0` | `Replayed 5 traces (emaki_rich) leaks=0 bad_frees=0` (`.raven/rich-review-witness-replay.log`) |
| Quint random replay (`safe`) | `RAVEN_RUNNER=odin/rich/replay .raven/raven quint test odin/rich/rich.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (emaki_rich) leaks=0 bad_frees=0` across `6,100` states (`.raven/traces.4488601526`, `.raven/rich-review-replay.log`, `.raven/rich-review-trace-stats.log`) |

---

## Independent audit summary

### 1. Frozen public API & functional parity (`rich.odin`, `playback.odin`, `design.md`)
- **Public surface:** All 2 constants (`OBJECT_REPLACEMENT_CHAR` = `'\xef\xbf\xbc'`, `PLACEHOLDER` = `"\xef\xbf\xbc"`), 20 public types (exact field order, enum order, and `Media_Kind` union alternatives), and all 47 frozen procedures match `design.md:30-138` verbatim. All internal helpers, types, and constants are `@(private)`.
- **Store & styles:** `store_init` (`next_id = 1`) and `store_init_default` (`next_id = 0`) match Rust `RichStore::new` and `Default` with zero initial allocations. `add_span` enforces `from < to <= doc_len`, preserves overlaps/duplicates/order, and clamps present `font_size` to `[1, 400]`. `set_block` keeps sparse blocks sorted by ascending `uint` line, last write wins, clamps `indent`/`space_before`/`space_after` to `[0, 4000]` and `heading_level` to `0..=6`, preserves explicit zero layouts, and is unaffected by edits.
- **Clamps & f32 semantics:** `clamp_f32` matches Rust `f32::clamp` (ordered comparisons, infinities clamped to endpoints, signed zero preserved on equality, NaN passed through); `clamp_metrics` implements the documented total extension for NaN height (`rich.odin:173-180`), and bit-exact parity for finite lanes is verified across `729` Rust cases.
- **Edit mapping & transactions:** `map_pos_k` matches `document.edit_map_pos` branch-for-branch (verified exhaustively over a boundary + near-`max(uint)` grid). `map_span`, `map_element`, `map_through_edit`, `apply_edit`, `insert_element`, and `append_element` match Rust semantics (`rich.rs:84-101, 158-167, 232-310`), including `Assoc::After` for span start and anchors, `Assoc::After`/`Before` for inclusive/exclusive span ends, dropping anchors in `[from, to)` even on identical-byte replacement, flooring `insert_element` via `document_clamp_char_boundary`, and `fixed_prefix` scanning on `append_element` without cloning or moving prior payload allocations.
- **Playback lifecycle & arithmetic (`playback.odin`):** All 7 `Playback_State` tags and 15 procedures match `rich/playback.rs` identically: `u128` arithmetic with saturation at `max(u64)`, zero-rate guard, `loaded` preserving stale position and resume state, `play` resetting position on `Ended`, `seek` working while controls are disabled and transitioning only `Ended -> Paused`, `begin_loading` moving the reason without allocating and ignoring repeated calls while already `Loading`, `presented` copying `resume_reason` before mutating `position_slot`, `stream_ended(Some/None)`, `failed` supporting self-borrows, and legacy `toggle_video_playback`/`seek_video` remaining independent of the side table.
- **Baseline defects & intentional corrections:** Documented clearly in `implementation.md:71-81`: `.Id_Exhausted` at `max(u64)` (issuing up to `max(u64) - 1`), total NaN-height clamp, checked unsigned mapping (`.Overflow`), atomic fallible operations, UTF-8 validation on all retained strings + nil-media rejection, and checked `store_restore` / `replace_elements` replacing unsafe `elements_mut()`.
- **Discrepancy found:** See **Medium #1** below (`resolve_opt_bool` and `store_restore` blocks do not canonicalize absent `Opt` payloads).

### 2. Ownership, OOM atomicity, overflow & UTF-8 safety
- **Deep ownership & lifetimes:** `store_destroy`, `buffer_destroy`, and `playback_destroy` release children before containers, zero the owner, and are safe on zero values. `store_init`, `store_init_default`, `playback_init`, and `buffer_init(..., "")` allocate nothing. `store_clone` and `playback_clone` deep-copy all arrays, media strings, posters, and both reasons into a fresh destination with rollback leaving `dst` zeroed.
- **Staged atomicity:** `insert_element`, `append_element`, `apply_edit`, `buffer_append`, `store_restore`, `replace_elements`, `presented`, `failed`, and `stream_ended(None)` perform all validation and allocations before committing. `replace_elements` validates uniqueness, live/fresh ID rules (`!live && id < next_id -> .Invalid_Data`), and placeholder bytes, clones new media while borrowing moved playbacks until commit, destroys only unmoved playbacks on commit, and leaves the original store intact on rollback. `apply_edit` caches `Map_Spec{f, t, k}` before calling `document_apply_edit` so `edit.insert` is never re-read after document storage is freed.
- **UTF-8 & bounds:** All retained strings (including `Video.poster` when present, `Custom`, `Image`, `Canvas`, `Edit.insert`, `Text_Buffer`, `failed` reasons) are checked with `utf8.valid_string`; embedded NUL and U+FFFD are accepted. `document.MAX_TEXT_LEN` is enforced on paired text and buffers; `validate_items` checks `item.pos <= n && n - item.pos >= 3` before slicing `text` for `EF BF BC` (which in valid UTF-8 can only start on a scalar boundary). `playbacks` stays strictly ascending by ID across all 6 mutating paths (`init`, `insert`/`append`, `commit_map`, `restore`, `replace`, `clone`) because `all pb.id < next_id` is preserved inductively.

### 3. Lean proof correspondence (`proofs/Rich.lean`)
- Pure self-contained core Lean (`103` declarations, `83` theorems, zero `sorry`/`admit`/`partial`/`unsafe`/custom axioms; verified by `.raven/raven lean prove`).
- Covers every theorem family specified in `design.md:336-350`:
  - Clamps & overrides: `clampMetrics_wf`, `clampFontSize_bounds`, `clampBlock_wf`, `resolveOptBool_explicit_false`, `resolveOptBool_absent`.
  - Position map & spans: `mapPosGen_spec`, `mapAfter_le`/`mapBefore_le`, `mapSpan_wf` (strengthened to strict order `lo' < hi' ∧ hi' ≤ n - (t - f) + k`), `mapSpan_append_grow`, `mapSpan_append_keep`, `closed_after_append`, `closed_span_append`.
  - Elements, anchors & IDs: `mapElem_wf`, `mapElem_outside`, `mapElem_injective`, `mapElem_append`, `anchor_preserved_before`, `anchor_preserved_after`, `register_fresh`, `register_bound`.
  - Playback arithmetic: `last_slot_identity`, `last_slot_zero`, `last_slot_le_max`, `last_slot_saturates`, `last_slot_unsaturated`, `seek_bound`, `position_le_max`, `position_zero_rate`, `product_plus_round_fits`, `slot_times_thousand_fits`.
- Scope boundaries (f32 lanes, machine overflow, memory safety, allocator atomicity, compaction loop stability) are stated transparently in `Rich.lean:32-37`.

### 4. Quint model & replay (`rich.qnt`, `replay/main.odin`)
- `rich.qnt` independently re-derives UTF-8 byte boundary checks, edit mapping, clamps, append prefix scanning, and every playback transition, with `safe` verifying both structural invariants (`st_wf(st)`, `st_wf(pre)`) and transition witnesses (`trans_ok`, including append-vs-full-map equivalence, stable survivor order, rejection no-op, fresh IDs, playback retention, and `floor((P-1)/1000)` last-slot cross-check).
- `replay/main.odin` decodes only `op` and `inp` in `decode_action` (strict exact-field adapters, fail-closed narrowing), drives production `rich` + `document` + `Text_Buffer` calls without copying expected values into state, and checks `op`, `inp`, `res`, `st`, `pre`, independently recomputed `document_line_range` line indices, and playback membership/`controls_enabled`/`position_ms` across IDs `0..=100`, with `leaks=0 bad_frees=0`.
- All 5 directed runs (`anchors_run`, `prefix_run`, `styles_run`, `playback_run`, `failure_resume_run`) pass `quint test` and replay cleanly. Across the `100x60` random replay (`6,100` states), every op in `OPS` is exercised (`add`: 357 [83 ok / 274 reject], `append`: 324, `block`: 328, `edit`: 374 [63 ok / 311 reject], `insert`: 331, `tail`: 364, `toggle`: 353, `seek_video`: 329, `reset`: 401, and 337–373 calls per `pb_*` op with 19–33 hits each). See **Low #3** regarding `Paused` state reachability in random traces.

### 5. Native tests (`rich_test.odin`, `independent_test.odin`)
- All 5 baseline Rust unit tests (`rich.rs` and `playback.rs`) are reproduced faithfully (`rich_test.odin:128-288`).
- `rich_test.odin` + `independent_test.odin` provide strong native coverage: local-vs-`document` mapping grid, branch/drop/tie/identical-replacement tests, malformed/unaligned/reversed/past-EOF edits, clamps (fractions, infinities, signed zero, NaN extension), ID exhaustion near `max(u64)`, all 4 media variants, deep clone, restore/replace validation, full `7 x 9` playback state-event matrix, `5,000`-case randomized playback arithmetic oracle + saturation boundaries, `100 x 40` random-history differential against an independent reference model, integration session, and allocation-failure sweeps.
- Two test gaps remain: **Medium #2** (missing `204`-case `runRich` oracle) and **Medium #3** (allocation-injection sweep not forcing growth on `blocks`, `elements`, or `playbacks`).

---

## Actionable findings

### High (blocking)

None.

### Medium (blocking)

1. **Uncanonicalized absent `Opt` values in `resolve_opt_bool` and `store_restore` (`odin/rich/rich.odin:199-204, 1161-1171`)**
   - **Detail:** `design.md:25-26` specifies: *"Options use named fields, with zero meaning absent. Ignore absent input values and canonicalize them to zero."* `implementation.md:68-69` also claims absent `Opt` values are canonicalized to zero for span lanes, block background, and poster. However:
     - `resolve_opt_bool` (`rich.odin:199-204`) returns `inherited` directly when `!override_value.present`; passing `inherited = Opt(bool){present = false, value = true}` returns `{false, true}` instead of `{}`.
     - `store_restore` (`rich.odin:1161`) copies `layouts` verbatim (`append(&tmp.blocks, ..layouts)`) without canonicalizing `entry.layout.background` via `canon_opt`, unlike `rows` (`canon_span`) and `items` (`media_clone` canonicalizing `Video.poster`). Restoring a `Block_Entry` with `background = Opt(Rgba){present = false, value = {1, 2, 3, 4}}` persists the non-zero payload and breaks direct struct equality with `Block_Layout{}`.
   - **Action:**
     - Change `rich.odin:203` from `return inherited` to `return canon_opt(inherited)`.
     - In `store_restore` (`rich.odin:1161`), loop over `layouts`, set `entry.layout.background = canon_opt(entry.layout.background)` (leaving numeric lanes unclamped per `design.md:314-315`), and append `entry` to `tmp.blocks`.
     - Add unit assertions in `rich_test.odin` checking both `resolve_opt_bool(Opt(bool){false, true}, Opt(bool){false, true}) == {}` and `store_restore` canonicalizing an absent non-zero `Block_Layout.background`.

2. **Missing required `204`-case `lean_oracle.rs::rich` (`runRich`) acceptance test (`odin/rich/design.md:404`, `odin/rich/rich_test.odin`, `odin/rich/independent_test.odin`)**
   - **Detail:** `design.md:404` (`Acceptance matrix -> Oracle and clamps`) explicitly requires reproducing all `204` `runRich` rows with seed `0x0123456789abcdef` and the first all-zero row per `.raven/emaki-baseline/crates/emaki-core/tests/lean_oracle.rs:216-281` and `proofs/Main.lean:273-284` (matching the pattern used across `odin/diff`, `odin/document`, `odin/heightmap`, `odin/page`, and `odin/stream`). Both `implementation.md:180` and `tests.md:60` left this unimplemented, and `tests/rich_oracle/reference.rs` does not cover `clamp_block` or the `204` `runRich` rows either.
   - **Action:** Add a native test (e.g., `test_lean_oracle_run_rich_204`) in `odin/rich/rich_test.odin` generating the exact `204` xorshift64 cases from seed `0x0123_4567_89ab_cdef` (all-zero row `0`; shifted mod `15000`/`6000`/`20` for rows `1..203`) and checking `clamp_metrics`, `clamp_block`, and `map_span` against an independent integer `runRich` reference.

3. **Allocation-injection sweep performs `0` allocations for `set_block` and never triggers `s.elements`/`s.playbacks` growth OOM (`odin/rich/rich_test.odin:861-952`)**
   - **Detail:** `design.md:407` requires failing every allocation ordinal through first success *"including growth"*. `fixture_init` (`rich_test.odin:102-117`) leaves spare capacity in `f.s.blocks` (`len=1, cap=4`), `f.s.elements` (`len=2, cap=4`), and `f.s.playbacks` (`len=1, cap=4`). Because `inject` only pre-fills `f.s.spans` for `"add_span"` (`rich_test.odin:872-877`):
     - `"set_block"` (`rich_test.odin:946-948`) performs **0 allocations** and exits immediately at ordinal `1` without exercising `stage_room(&s.blocks, 1)` failure.
     - `"insert"` (`rich_test.odin:913-918`) and `"append"` / `"append video"` (`rich_test.odin:921-930`) never hit `el_grown == true` or `pb_grown == true` in `prepare_registration`, leaving `abort_room(r.el_stage, r.el_grown)` (on `pb_stage` OOM) and `abort_registration` cleanup of grown stages (on `document_apply_edit` or `text.data` OOM) untested under fault injection.
   - **Action:**
     - Pre-fill `f.s.blocks` to capacity before the `"set_block"` sweep, and add growth-forced injection cases where `len(f.s.elements) == cap(f.s.elements)` and `len(f.s.playbacks) == cap(f.s.playbacks)` before `"insert"` (video) and `"append video"`.
     - Assert inside `inject` that at least one failure ordinal actually fired (`failed_ordinals > 0`) so zero-allocation operations cannot silently pass an injection test.

### Low (non-blocking)

1. **Stale "not compiled / not run" status in docs (`odin/rich/implementation.md:3-9, 142-182`, `odin/rich/tests.md:3-11, 58-67`)**
   - **Detail:** Both docs still state that nothing has been compiled or run. All gates compile and pass cleanly as logged above (with `-vet-packages:main,rich` clean for replay and unscoped `-vet` hitting only the 4 pre-existing diagnostics in `vendor/raven/quint-odin`).
   - **Action:** Refresh the verification status and log references in `implementation.md` and `tests.md` after applying the Medium fixes.

2. **Theoretical premature `.Overflow` in `stage_room` capacity doubling (`odin/rich/rich.odin:475-482`)**
   - **Detail:** `stage_room` doubles `cap(arr^)` whenever `cap(arr^) <= max(int) / 2` and then checks `newcap > max(int) / size_of(T)`. For `size_of(T) > 2`, if `want <= max(int) / size_of(T) < cap(arr^) * 2`, doubling reports `.Overflow` even though `want` still fits.
   - **Action:** Compute `max_elems := max(int) / size_of(T)`, reject `want > max_elems` with `.Overflow`, and clamp `newcap = min(newcap, max_elems)`.

3. **`Playback_State.Paused` unreached in `100x60` random Quint traces (`odin/rich/rich.qnt:346-376`)**
   - **Detail:** Across the `6,100` states of the `100x60` random replay (`.raven/rich-review-trace-stats.log`), `Playback_State.Paused` (`4`) occurred `0` times (`Unloaded`: 1,195, `Loading`: 234, `Ready`: 184, `Playing`: 22, `Ended`: 75, `Unavailable`: 197), because `step` picks uniformly among 17 ops and includes `0, 100` in `tids` alongside frequent resets. (`Paused` is still covered by `playback_run`, `test_playback_state_event_matrix`, and `tests/rich_oracle`.)
   - **Action:** Optionally reduce miss/reset weight or prefer live IDs in `rich.qnt:step` so multi-step playback sequences (`loaded -> play -> pause` and `ended -> seek`) are also exercised in random traces.

4. **Minor proof, test, and coordinator-oracle polish (`odin/rich/proofs/Rich.lean:212-309`, `odin/rich/rich_test.odin`, `tests/rich_oracle/reference.rs`)**
   - **Detail:**
     - `Rich.lean` proves the append laws for arbitrary `k : Nat`, which implies `k = 3`, without an explicit `k = 3` corollary theorem (`design.md:345`).
     - `rich_test.odin` does not yet include a dedicated test for `apply_edit` self-borrowing `edit.insert` from `doc` or from a deleted element's string, nor reverse destruction order (`document_destroy` before `store_destroy`).
     - Note for coordinator (outside `odin/rich`): `tests/rich_oracle/reference.rs` currently checks `map_span`, `map_element`, `clamp_metrics`, and `MediaPlayback`; extending it to `clamp_block`, `clamp_font_size`, `resolve_opt_bool`, and stateful `RichStore` operations would complete end-to-end Rust differential parity.
   - **Action:** Add the small `k = 3` corollary in `Rich.lean` and the self-borrow / reverse-destroy assertions in `rich_test.odin` alongside the Medium fixes; coordinator may optionally expand `tests/rich_oracle`.

---

## Round 2 resolution & independent reverification (Round 1 evidence above is retained)

Status: **independently reverified in the foreground — APPROVE.** Although the Round 2 implementation and test turns could not execute `odin`/`python3`/`raven` due to command-approval refusals, every gate was executed directly in the foreground during this review from the repository root with terminal exit codes verified and complete logs saved under `.raven/`. No code files, `mise.toml`, or files outside `odin/rich/review.md` were edited.

### Round 2 independent verification results

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`rich`, `-vet`) | `odin check odin/rich -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/rich-r2-review-check.log`) |
| Odin check (`replay`, scoped `-vet`) | `odin check odin/rich/replay -vet -vet-packages:main,rich` | `0` | Clean, 0 warnings/errors (`.raven/rich-r2-review-replay-check.log`) |
| Odin check (`rich_codec`, API compat) | `odin check odin/rich_codec -no-entry-point` | `0` | Clean, frozen public API verified compatible with existing codec consumer (`.raven/rich-r2-review-codec-check.log`) |
| Odin tests (`-vet`, strict mem) | `odin test odin/rich -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-r2-review-tests` | `0` | **34/34 passed** in 8.959ms, 0 leaks, 0 bad frees (`.raven/rich-r2-review-test.log`) |
| Odin tests (`-vet -o:speed`) | `odin test odin/rich -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-r2-review-tests-speed` | `0` | **34/34 passed** in 4.021ms, 0 leaks, 0 bad frees (`.raven/rich-r2-review-test-speed.log`) |
| Odin tests (`-disable-assert`) | `odin test odin/rich -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-r2-review-tests-noassert` | `0` | **34/34 passed** in 15.309ms, 0 leaks, 0 bad frees (`.raven/rich-r2-review-test-noassert.log`) |
| Odin tests (`-vet -o:speed -disable-assert`) | `odin test odin/rich -vet -o:speed -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-r2-review-tests-speed-noassert` | `0` | **34/34 passed** in 4.808ms, 0 leaks, 0 bad frees (`.raven/rich-r2-review-test-speed-noassert.log`) |
| Rust differential parity | `python3 -B tests/rich_oracle/check.py` | `0` | Matched `4,704` spans, `784` anchors, `729` f32 metrics (bit-exact), and `1,080` playback steps against compiled Rust baseline in both `-o:none` and `-o:speed` (`.raven/rich-r2-review-parity.log`) |
| Lean proofs & axiom audit | `RAVEN_LEAN_SRC=odin/rich/proofs .raven/raven lean prove odin/rich/proofs/Rich.lean` | `0` | `axiom audit ok: odin/rich/proofs/Rich.lean (138 declarations, 96 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/rich-r2-review-lean.log`) |
| Quint typecheck | `.raven/raven quint check odin/rich/rich.qnt` | `0` | Clean (`.raven/rich-r2-review-quint-check.log`) |
| Quint invariant simulation | `quint run odin/rich/rich.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across `500x60` traces (`max=61, min=61, average=61.00`) (`.raven/rich-r2-review-quint-run.log`) |
| Quint directed witnesses | `quint test odin/rich/rich.qnt --main rich --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/rich-r2-review-{test}.itf.json'` | `0` | **5/5 passing** (`anchors_run`, `prefix_run`, `styles_run`, `playback_run`, `failure_resume_run`) in 140ms (`.raven/rich-r2-review-quint-test.log`) |
| Replay build (scoped `-vet`) | `odin build odin/rich/replay -vet -vet-packages:main,rich -out:.raven/rich-r2-review-replay` | `0` | Clean build (`.raven/rich-r2-review-replay-build.log`) |
| Directed witness ITF replay | `.raven/rich-r2-review-replay .raven/rich-r2-review-*_run.itf.json` | `0` | `Replayed 5 traces (emaki_rich) leaks=0 bad_frees=0` (`.raven/rich-r2-review-witness-replay.log`) |
| Quint random replay (`safe`) | `RAVEN_RUNNER=odin/rich/replay .raven/raven quint test odin/rich/rich.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (emaki_rich) leaks=0 bad_frees=0` across `6,100` states (`100` traces, `min_len=61, max_len=61`; `.raven/traces.3224061980`, `.raven/rich-r2-review-replay.log`, `.raven/rich-r2-review-trace-stats.log`) |

### Round 2 findings resolution audit

| Finding | Status | Independent Verification |
| --- | --- | --- |
| **Medium 1** (Canonical absence) | **RESOLVED** | `rich.odin:199-204` (`resolve_opt_bool`) now returns `canon_opt(inherited)` when `!override_value.present`; `rich.odin:1163-1167` (`store_restore`) now canonicalizes every `Block_Entry.layout.background` with `canon_opt` while leaving numeric lanes raw and preserving last-row-wins deduplication. Audited every other `Opt` path (`Rich_Span` 7 lanes via `canon_span`, `clamp_block`/`set_block` via `canon_opt`, `Video.poster` via `media_check`/`media_clone`, `stream_ended(Opt(u64))` ignoring absent values; `map_element` transports borrowed media unchanged per `design.md:195-196, 287`). Verified natively by `round2_test.odin:test_absent_options_canonicalize_to_zero` and formally in `proofs/Rich.lean:86-120` (`OptB`, `canonOpt`, `resolveOpt`, 5 theorems proved & audited). `rich.qnt` represents absent options as single sentinel values (`-1`/`0`) and `replay/main.odin` emits only canonical `Opt` values, so ghost absent payloads cannot be represented there. |
| **Medium 2** (`204`-case `runRich` oracle) | **RESOLVED** | Verified line-by-line against `.raven/emaki-baseline/crates/emaki-core/tests/lean_oracle.rs:216-281` and `proofs/Main.lean:273-284`: `round2_test.odin:test_lean_oracle_run_rich_204` reproduces the exact xorshift64 sequence from seed `0x0123_4567_89ab_cdef`, all-zero row `0`, exact shifts (`0, 9, 18, 27, 36, 44, 52`) and moduli (`15000, 15000, 15000, 6000, 6000, 6000, 20`), and checks `clamp_metrics`, `clamp_block`, and `map_span` with `Edit{ef, et, "x"}` against an independent integer `ref_map_pos` reference across all 204 rows. Passes in all 4 test build modes. |
| **Medium 3** (Allocation growth & `set_block` OOM sweep) | **RESOLVED** | Verified `rich_test.odin:861-1042`: `grow_fill` fills `f.s.blocks` to capacity (`4/4`) before `"set_block"` (inserting missing line `0`, forcing `stage_room(&s.blocks, 1)` growth), and fills both `f.s.playbacks` (`4/4`) and `f.s.elements` (`8/8`) plus exact-cap `f.b` before `"insert grown"`, `"append video grown"`, and `"append image grown"`, exercising `el_grown == true`, `pb_grown == true`, `abort_room(r.el_stage, true)` on `pb_stage` OOM, and `abort_registration` cleanup on `document_apply_edit`/`text.data` OOM. `inject` asserts `failures > 0` (`rich_test.odin:948`), and all injection sweeps (in both `rich_test.odin` and `independent_test.odin`, including `"presented restore"`) pass with 0 leaks and 0 bad frees. |
| **Low 2** (`stage_room` capacity bound) | **RESOLVED** | `rich.odin:476-484` computes `max_elems := max(int) / size_of(T)`, rejects `want > max_elems` with `.Overflow`, and clamps `newcap = min(newcap, max_elems)`. Verified by `round2_test.odin:test_stage_room_bounds`. |
| **Low 4** (`k = 3` Lean corollaries) | **PARTIALLY RESOLVED** | `proofs/Rich.lean:299-306` adds `mapSpan_append_grow_three` and `mapSpan_append_keep_three`, both audited clean. Self-borrow (`apply_edit` inserting from `doc` or a deleted element's string) and reverse-destroy (`document_destroy` before `store_destroy`) native tests remain optional non-blocking follow-ups. |
| **Preservation checks** | **VERIFIED** | Frozen public API signatures are unchanged (`odin/rich_codec` checks cleanly); bounded-generator reset fallback (`rich.qnt:375`) and reset pre-state replay fix (`replay/main.odin:567-575`) are preserved verbatim. |

### Remaining non-blocking findings (Low)

1. **Low 1 (Docs wording):** `odin/rich/implementation.md` and `odin/rich/tests.md` still carry "not compiled / not run" notices from earlier approval-restricted turns; `review.md` records the authoritative independent foreground verification logs above.
2. **Low 3 (Quint `Paused` random reachability):** `Playback_State.Paused` (`4`) remains unreached in `100x60` random Quint traces (`{0: 1195, 1: 234, 2: 184, 3: 22, 5: 75, 6: 197}` in `.raven/rich-r2-review-trace-stats.log`), while still covered by `playback_run`, `test_playback_state_event_matrix`, and `tests/rich_oracle`.
3. **Low 4 (Optional test/oracle polish):** Dedicated native tests for `apply_edit` self-borrowing from `doc` or a deleted element's string and reverse destruction order (`document_destroy` before `store_destroy`), plus optional coordinator expansion of `tests/rich_oracle/reference.rs` to `clamp_block`, `clamp_font_size`, `resolve_opt_bool`, and stateful `RichStore` calls.
