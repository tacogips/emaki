# Review: `odin/rich_commands` (Headless Rich Commands Controller)

- **Baseline:** `6937479572a8e8fa83aecd514469fa73a44d409d` (`crates/emaki-gpui/src/kit/rich_editor/{commands,history_tests,stack_rules}.rs`, `crates/emaki-gpui/src/kit/rich_editor.rs`, and `crates/emaki-gpui/src/kit/input.rs`, inspected via `git show` under `.raven/rich-commands-review/rust_*.rs`)
- **Targets reviewed:** `odin/rich_commands/{design.md,implementation.md,tests.md,commands.odin,ime.odin,persist.odin,stack.odin,commands_test.odin,independent_test.odin,proofs/Commands.lean,commands.qnt,replay/main.odin,replay/replay_test.odin}`; cross-checked against `odin/document/history.odin`, `odin/editor/editor.odin`, `odin/rich/rich.odin`, `odin/rich_codec/{codec.odin,decode.odin}`, `mise.toml`, and `tests/rich_commands_oracle/{check.py,reference.rs,main.odin}`
- **Toolchain:** `odin version dev-2026-12-nightly:709b1cf`, `Lean 4.36.0`, `quint 0.35.0` (macOS 64-bit)
- **Verdict:** **APPROVE** — No High or Medium blocking defects were found. Every verification gate was executed independently in the foreground from the repository root and passed cleanly: `odin check -no-entry-point -vet`, **55/55** Odin tests across `-debug -vet`, `-o:speed -vet`, and `-o:speed -vet -disable-assert` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees), **3/3** replay adapter tests, compiled-Rust differential parity (`4,608/4,608` rich edits, selections, marked ranges, history depths, and JSON bytes matched in both `-o:none` and `-o:speed`), Raven Lean proof & axiom audit (`281` declarations, `171` theorems, standard axioms only), Quint typecheck, `500x60` `safe` invariant simulation (`30,500` states), `5/5` directed `*_run` witnesses replayed in both debug and speed (`leaks=0 bad_frees=0`), and `100x60` random replay (`6,000` steps with positive coverage across edit/format/mark/commit/undo/redo/stale_core_redo, `leaks=0 bad_frees=0`). Four non-blocking Low follow-up items (test matrix polish and doc status updates) are recorded below.

---

## Independent verification results

Although `implementation.md` and `tests.md` reported the package as uncompiled/unrun because earlier turns lacked shell approval, every gate was executed in the foreground during this review with complete logs retained under `.raven/rich-commands-review/`. No source files, `mise.toml`, or files outside `odin/rich_commands/review.md` were edited.

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`rich_commands`, `-vet`) | `odin check odin/rich_commands -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/rich-commands-review/odin-check-vet.log`) |
| Odin tests (`-debug -vet`, strict mem) | `odin test odin/rich_commands -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-review/debug-test` | `0` | **55/55 passed** in 107.35ms, 0 leaks, 0 bad frees (`.raven/rich-commands-review/odin-test-debug.log`) |
| Odin tests (`-o:speed -vet`, strict mem) | `odin test odin/rich_commands -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-review/speed-test` | `0` | **55/55 passed** in 27.067ms, 0 leaks, 0 bad frees (`.raven/rich-commands-review/odin-test-speed.log`) |
| Odin tests (`-o:speed -vet -disable-assert`) | `odin test odin/rich_commands -o:speed -vet -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-review/speed-noassert` | `0` | **55/55 passed** in 11.887ms, 0 leaks, 0 bad frees (`.raven/rich-commands-review/odin-test-speed-noassert.log`) |
| Replay adapter tests (`-vet`, strict mem) | `odin test odin/rich_commands/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-review/replay-tests` | `0` | **3/3 passed** in 13.036ms, 0 leaks, 0 bad frees (`.raven/rich-commands-review/odin-test-replay.log`) |
| Compiled Rust differential parity | `python -B tests/rich_commands_oracle/check.py` | `0` | Matched **4,608** Rust rich edits, selections, marked ranges, history depths, and JSON bytes in both `-o:none` and `-o:speed` (`.raven/rich-commands-review/parity-oracle.log`) |
| Lean proofs & axiom audit | `.raven/raven lean prove odin/rich_commands/proofs/Commands.lean` | `0` | `axiom audit ok: odin/rich_commands/proofs/Commands.lean (281 declarations, 171 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/rich-commands-review/lean-prove.log`) |
| Quint typecheck | `.raven/raven quint check odin/rich_commands/commands.qnt` | `0` | Clean (`.raven/rich-commands-review/quint-check.log`) |
| Quint invariant simulation | `quint run odin/rich_commands/commands.qnt --invariant=safe --max-samples=500 --max-steps=60 --seed=12345` | `0` | `[ok] No violation found` across `500x60` traces (`max=61, min=61, average=61.00`) (`.raven/rich-commands-review/quint-run-500.log`) |
| Quint directed `_run` witnesses | `quint test odin/rich_commands/commands.qnt --match '_run$' --backend typescript --seed=12345 --out-itf '.raven/rich-commands-review/traces.woqPtE2K/{test}.itf.json'` | `0` | **5/5 passing** (`mixed_format_branch_run`, `ime_supplementary_run`, `anchor_movement_run`, `empty_edit_run`, `no_history_run`) in 131ms (`.raven/rich-commands-review/quint-runs.log`) |
| Replay build (speed `-vet-packages:main`) | `odin build odin/rich_commands/replay -o:speed -vet -vet-packages:main -out:.raven/rich-commands-review/rich-commands-replay` | `0` | Clean build (`.raven/rich-commands-review/replay-build.log`) |
| Replay build (debug `-vet-packages:main,rich_commands`) | `odin build odin/rich_commands/replay -debug -vet -vet-packages:main,rich_commands -out:.raven/rich-commands-review/replay-debug` | `0` | Clean build (`.raven/rich-commands-review/replay-build-debug-both.log`) |
| Directed witness ITF replay (speed & debug) | `.raven/rich-commands-review/{rich-commands-replay,replay-debug} .raven/rich-commands-review/traces.woqPtE2K/*_run.itf.json` | `0` | `Replayed 5 traces (rich_commands) leaks=0 bad_frees=0` (`steps=47 edit=12 format=4 mark=3 commit=1 undo=11 redo=7`) in both builds (`.raven/rich-commands-review/replay-runs.log`, `.raven/rich-commands-review/replay-runs-debug.log`) |
| Quint random replay (`safe`) | `RAVEN_RUNNER=odin/rich_commands/replay .raven/raven quint test odin/rich_commands/commands.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (rich_commands) leaks=0 bad_frees=0`; `coverage: traces=100 steps=6000 edit=1522 format=909 mark=331 commit=329 undo=714 redo=128 stale_core_redo=332` (`.raven/traces.8697842182`, `.raven/rich-commands-review/raven-quint-test.log`) |

---

## Independent audit summary

### 1. Frozen public API, imports & functional parity (`commands.odin`, `ime.odin`, `persist.odin`, `stack.odin`)
- **Public surface & dependencies:** Every constant, enum (and enum order), struct field, and procedure signature in `commands.odin`, `ime.odin`, `persist.odin`, and `stack.odin` matches `design.md:11-85` verbatim, with zero extra exported symbols (all internal types and helpers carry `@(private)`). Production files import only `base:runtime`, `core:unicode/utf8`, `core:math`, `../document`, `../rich`, `../rich_codec`, and `../drawing` (no UI, no I/O, and `../editor` is confined to `commands_test.odin`).
- **Document, store & paired history (`commands.odin`):**
  - `init` / `init_with_budget` validates a supplied non-nil `Rich_Store` against `text` via `rich.store_restore` into a temporary probe and then deep-clones via `rich.store_clone`, preserving `next_id` and runtime playback state.
  - `edit` mirrors `editor.engine_apply_edit` (revision overflow check first, staged `document_clone` + `document_apply_edit`, char-boundary clamping of `next`, `range_map_through` on raw `c.mark`), skips store cloning and core history when `edit_pushes_history` is false (valid empty edits still advance `revision` and update `selection`/`mark`), and commits infallibly via `publish_text`.
  - `insert_element` reproduces Rust's two-step store mapping (`map_through_edit` for deletion, then `rich.insert_element` at `from` with `.Block` and `rich.clamp_metrics(320, 200, 200)`) while mapping `c.mark` through the direct `U+FFFC` replacement and publishing one core entry with cursor `from + 3`.
  - `toggle_style` rejects empty selections without touching redo, scans `rich.spans` in reverse storage order for the first whole-covering span with the requested flag present (including explicit `false`), and appends a noninclusive span setting only the negated flag. `set_block_align` reads `c.selection.head`'s line, updates only `align`, delegates clamping to `rich.set_block`, and records a `Format` entry even on repeated alignment.
  - Paired history maintains one opposite-image `Rich_Store` per entry (`before` on `undos`, `after` on `redos`) and swaps on undo/redo. `push_rich` clears `redos`, appends, and caps to `RICH_HISTORY_MAX_ENTRIES` (`1000`); `reconcile` trims front entries (including leading formats) per side until `text_count <= core_depth`; `transition` checks missing core partner without modifying either stack, length-clamps restored selections, preserves raw composition, and calls `reconcile` after every transition.
- **UTF-16 & IME (`ime.odin`):**
  - `utf16_to_byte`, `byte_to_utf16`, range converters, `text_for_range`, `selected_text_range`, `marked_text_range`, `replace_ime`, and `unmark_text` match `kit/input.rs` and `commands.rs:replace_ime` identically, including surrogate-pair flooring, independent endpoint direction preservation, stale raw mark flooring/clamping, explicit-then-mark-then-selection target resolution, precomputation of relative selection before retiring aliased input, `.Commit` clearing composition and ignoring `relative`, and `.Mark` setting/clearing composition and applying relative directed selection while leaving the core redo cursor at `start + n`.
- **Persistence & canvas pool (`persist.odin`):**
  - `append_canvas` deep-restores via `drawing.canvas_restore` before reserving `c.pool` (safe even when aliasing `&canvases(c)[i]`), preserving insertion order and repeated IDs without recording command history or ever purging the pool.
  - `load_json` stages decode, fresh `Document`, `codec.restore_store`, deep-restored drawings (all decoded canvases, including unreferenced ones), and fresh `History` (preserving budget), then swaps atomically and resets selection, composition, revision, and both rich stacks. Codec errors pass through verbatim; post-decode validation/exhaustion maps to `.Invalid_Data` with offset `0` and static `codec.MSG_*`.
  - `to_json` borrows headers of pool rows referenced by any live `rich.Canvas` element (once per pool row, in pool order) into a temporary array freed via `defer` and delegates to `codec.encode` with `doc_format = "rich"` and absent `language`.
- **Paragraph stack (`stack.odin`):**
  - `stack_init`, `stack_y`, `stack_height`, `push_text`, and `push_block` match `stack_rules.rs` identically. `sat_i32` handles NaN (`0`), `>= 2^31` (`max(i32)`), and `<= -2^31` (`min(i32)`) before `i32(x)` (no UB; `2147483648.0` and `-2147483648.0` are exact in binary32), and `push_block` applies Rust `f32::max` semantics (`!(whole > 1) => whole = 1`, so `NaN` yields `1`).

### 2. Ownership, transactional safety & cost
- Every fallible operation (`document_clone`, `document_init`, `store_clone`, `map_through_edit`, `rich.insert_element`, `add_span`, `set_block`, `reserve`, `entry_init`, `history_push`, `history_undo`/`history_redo`, `codec.decode`, `codec.restore_store`, `restore_canvas`, `codec.encode`) executes before the infallible commit swap/move, with `defer` cleaning up temporaries and retired owners.
- Confirmed zero per-edit JSON encoding, zero canvas pool copies on edits, and zero history-wide store clones; `test_edit_cost_is_independent_of_drawing_payload` confirms identical allocation count and byte totals between a 1-byte and a 1 MiB drawing title.
- Confirmed zero memory leaks and zero bad frees across all 55 native tests (debug, speed, and `-disable-assert`), 3 replay tests, and 105 Quint replay traces.

### 3. Lean proof correspondence (`proofs/Commands.lean`)
- Verified via `.raven/raven lean prove`: `281` declarations, `171` theorems, zero `sorry`/`admit`, standard axioms only (`propext`, `Classical.choice`, `Quot.sound`).
- Definitions align directly with the Odin code: `u16ToByte`/`byteToU16` (`ime.odin:28-57`), `findCover`/`current`/`toggled` (`commands.odin:625-659`), `mapCore`/`mapAfter`/`mapBefore`/`keepSpan`/`keepSpanIncl` (`odin/rich/rich.odin:245-289`), `trim`/`capFront`/`Paired`/`formatStep`/`textStep`/`pushes` (`commands.odin:368-418, 603-612, 712-777`).
- Covers prefix flooring, monotonicity, clamping, boundary round trips, surrogate/multibyte interiors, relative offsets, reversed end handling, whole-cover toggle lookup/inversion, bounded span survivors with collapse removal, and paired stack invariants under format push, text push with arbitrary core eviction, cap, front trim, and undo/redo exchange. Unproved native boundaries (UTF-8 decoding, f32, allocator, JSON) are honestly documented in `Commands.lean:35-38`.

### 4. Quint model & replay (`commands.qnt`, `replay/main.odin`, `replay/replay_test.odin`)
- `commands.qnt` independently models scalar-token text (including BMP Japanese, 4-byte supplementary `😀`, `\n`, and `U+FFFC` anchors), directed selection, raw mark + derived UTF-16 range, bold spans, 6-line block alignment, anchors, and Rust-style two-snapshot rich stacks alongside core stacks, with all inputs recorded in each post-state starting from `op = "init"`.
- `replay/main.odin` dispatches strictly decoded action inputs through the public `rc.*` API, derives every expected comparison from public queries (`text`, `selection`, `marked_text_range`, `spans`, `elements`, `next_id`, `block`, `revision`, `history`), rejects malformed actions, detects tampered expectations (`replay_test.odin`), and enforces nonvacuous coverage on multi-trace runs (100 random traces exercised all 7 required categories including `stale_core_redo=332`).

### 5. Native tests (`commands_test.odin`, `independent_test.odin`) & Rust oracle
- `50` core tests (`commands_test.odin`) + `5` hand-computed independent tests (`independent_test.odin`) = `55` passing tests across debug, speed, and `-disable-assert` builds, plus `4,608` compiled-Rust parity steps (`tests/rich_commands_oracle/check.py`) and `3,600` seeded differential steps against `editor.Engine`.

---

## Actionable findings

### High (blocking)

None.

### Medium (blocking)

None.

### Low (non-blocking)

1. **Ownership & failing-allocator sweep gaps vs `design.md:145` (`odin/rich_commands/commands_test.odin:1110-1320`)**
   - **Detail:**
     - `test_inject_canvas_and_json` (`commands_test.odin:1310-1316`) sweeps `to_json` only over a zeroed `f.enc` (and returns `false` when `f.enc.ready`), so it never verifies saving over a *live* `codec.Encoded` destination or that prior destination bytes/pointer survive allocation failure.
     - `test_inject_undo_and_redo` (`commands_test.odin:1285-1289`) uses `fixture_make(..., false)`, whose newest undo entry is `set_block_align` (a `Format` entry), so the `"undo"` OOM sweep never exercises a **Text** undo (`document_init` / `history_undo` failure injection). Likewise, `insert`, `edit`, `insert_element`, `toggle`, `align`, and `ime` OOM sweeps all pass `with_undo = false` (empty redo stack, so branching over non-empty redo is not swept), `init` (nil and supplied store) is not OOM-swept, and `sweep` does not exercise subsequent `undo`/`redo` after recovery.
     - `test_canvas_append_and_load_do_not_borrow` (`commands_test.odin:1110-1128`) frees external buffers after the call rather than self-aliasing `&canvases(&c)[0]` in `append_canvas` or `text(&c)` in `load_json`.
     - Neither duplicate canvas shape ID (via `load_json`) nor exhausted IDs (`Id_Exhausted` on `insert_element`/`init`/`load_json`, `revision == max(u64)`) is explicitly tested in `commands_test.odin`.
   - **Action:** Pre-populate `f.enc` in a live-destination `to_json` OOM sweep (checking destination bytes/pointer across failure and replacement on retry), add OOM sweeps for `init`, Text `undo`, and branching (`with_undo = true`) plus post-recovery undo/redo, add self-aliased `append_canvas`/`load_json` cases, and add unit tests for duplicate shape ID in `load_json` and `Id_Exhausted` / revision overflow.

2. **Minor acceptance-matrix test gaps (`odin/rich_commands/commands_test.odin:604-689, 918-970`)**
   - **Detail:**
     - `test_load_resets_state_and_keeps_unreferenced_drawings` (`commands_test.odin:918-970`) saves `src` (which filters out unreferenced canvas `99`) and reloads the saved output, so it checks save filtering rather than asserting that loading JSON containing an unreferenced canvas keeps that canvas in `canvases(&dst)` (`persist.odin:117-123` implements this correctly).
     - Formatting tests (`commands_test.odin:604-689`) do not test an `inclusive = true` span (imported via `init` or `load_json`) expanding on insertion at its end, nor assert that `toggle_style` preserves existing `color`/`highlight`/`font_size` spans and `set_block_align` preserves non-align `Block_Layout` fields (`indent`, `space_before`, `space_after`, `heading_level`, `background`).
   - **Action:** Add a direct `load_json` assertion for an unreferenced canvas in the JSON payload, an `inclusive = true` span edit test, and field-preservation assertions for non-flag span attributes and non-align block fields.

3. **Stale "unverified" status & resolved open points in docs (`odin/rich_commands/{implementation.md,tests.md}`)**
   - **Detail:**
     - `implementation.md:5-26, 79-80` and `tests.md:3-8, 23-26, 42-46` still state that nothing has been compiled or run.
     - Open point #2 ("repeated canvas IDs may be rejected by the codec") is resolved: `test_repeated_canvas_ids_keep_insertion_order` passes, confirming `odin/rich_codec` accepts repeated canvas IDs in insertion order.
     - Open point #1 (NaN handling in `stack.odin:52-60` vs `design.md:118`): `stack.odin` matches Rust `f32::max` (`ceil(NaN).max(1.0) == 1.0`) and saturating `as i32` (`floor(NaN) as i32 == 0`), which is consistent with `design.md:118` ("NaN converts to zero after any max operation", i.e. the cast runs after `max`).
   - **Action:** Update `implementation.md` and `tests.md` with the passed verification status and logs, close the repeated-canvas-ID open point, and clarify the NaN note.

4. **Optional Quint `safe` strengthening for saved rich snapshots (`odin/rich_commands/commands.qnt:432-436`)**
   - **Detail:** `safe` checks `core_ok` on every `cu`/`cr` entry and `paired(ru, cu)`/`paired(rr, cr)`, but does not check `store_ok` on the saved `before`/`after` snapshots stored inside `ru`/`rr` against their paired `cu`/`cr` texts (restored snapshots are checked live during undo/redo and replay).
   - **Action:** Optionally check `store_ok` for each saved `Rich` entry's `before`/`after` store against its paired text snapshot in `safe`.

---

## Round 2 disposition (appended; earlier evidence above is unchanged)

Scope: Low #1 and Low #2. Change: new `ownership_test.odin` and a Round 2 section
in `tests.md`. No implementation, `mise.toml` or other file was edited.

**Status: tests written, NOT compiled or run.** The shell denied approval for
`odin` and for `mise x rust` in this round, so there is no gate result and no
log. Nothing below should be read as a pass. Exact commands are in `tests.md`.

| Item | Disposition |
| --- | --- |
| Low #1: `to_json` over a live destination | Added `test_own_to_json_destination_survives_every_failure` (pointer, bytes, retry replacement, zero destination). Not run. |
| Low #1: Text undo, branch and `init` sweeps and recovery | Added undo/redo (Format and Text), seven branch sweeps with non-empty redo, supplied and nil store `init` sweeps. Recovery is checked by comparing a full undo/redo digest walk against a pristine twin. Not run. |
| Low #1: aliased `append_canvas` and `load_json` | Added self-aliased pool append with growth, `load_json` fed its own text, a failing aliased load and a live store row, plus aliased OOM sweeps. Not run. |
| Low #1: duplicate shape ID, exhausted IDs, revision ceiling | Added atomic rejection of duplicate shape and element IDs and max IDs, `.Id_Exhausted` from `insert_element`, and the revision ceiling for every text command. Not run. |
| Low #2: unreferenced canvas on load | Added a direct `load_json` assertion (pool order, camera, save filtering, no purge). Not run. |
| Low #2: inclusive span, toggle and align field preservation | Added all three. Expected values read from the Rust baseline sources, not executed. Not run. |
| IME cases | Aliased mark with relative selection over mixed Japanese and supplementary text, stale raw mark after undo, and IME in the branch sweeps. Not run. |
| Low #3 (stale doc status) | Partly addressed: `tests.md` now states this round's real status. `implementation.md` is untouched and still carries the stale text. |
| Low #4 (Quint `store_ok`) | Not addressed; optional and out of this round's scope. |

Open before this round can be called closed: compile `ownership_test.odin`, run the
three Odin test configurations, and record the exact codec codes for the max
element and max shape documents.

---

## Round 2 independent verification & verdict (appended; earlier evidence above is unchanged)

- **Scope verified:** `odin/rich_commands/ownership_test.odin` (17 new `@(test)` procedures; 72 total tests in `odin/rich_commands`), `odin/rich_commands/tests.md` Round 2 section, and compiled-Rust parity for all Round 2 scenarios against `6937479572a8e8fa83aecd514469fa73a44d409d` (`libemaki_core.rlib`, `commands.rs`, `history.rs`, `input.rs`). Confirmed via `git diff --stat odin/rich_commands/` that zero production files, earlier test files, Lean proofs, Quint specs, replay sources, `mise.toml`, or earlier review evidence were altered.
- **Verdict:** **APPROVE** — **Low #1 and Low #2 are closed and independently verified.** Every Odin check, all **72/72** Odin tests across `-debug -vet`, `-o:speed -vet`, and `-o:speed -vet -disable-assert` (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`, zero leaks/bad frees), **3/3** replay adapter tests, compiled-Rust differential parity (`4,608/4,608`), compiled-Rust Round 2 probes (scenarios A–H), Lean proof/axiom audit (`281` declarations, `171` theorems), and Quint typecheck passed cleanly in the foreground with complete logs under `.raven/rich-commands-review-r2/`. No High or Medium findings.

### Round 2 independent verification results

| Check | Command | Exit | Result & Log |
| --- | --- | --- | --- |
| Odin check (`rich_commands`, `-vet`) | `odin check odin/rich_commands -no-entry-point -vet` | `0` | Clean, 0 warnings/errors (`.raven/rich-commands-review-r2/odin-check-vet.log`) |
| Odin tests (`-debug -vet`, strict mem) | `odin test odin/rich_commands -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-review-r2/debug-test` | `0` | **72/72 passed** (50 `commands_test` + 5 `independent_test` + 17 `ownership_test`) in 242.68ms, 0 leaks, 0 bad frees (`.raven/rich-commands-review-r2/odin-test-debug.log`) |
| Odin tests (`-o:speed -vet`, strict mem) | `odin test odin/rich_commands -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-review-r2/speed-test` | `0` | **72/72 passed** in 41.01ms, 0 leaks, 0 bad frees (`.raven/rich-commands-review-r2/odin-test-speed.log`) |
| Odin tests (`-o:speed -vet -disable-assert`) | `odin test odin/rich_commands -o:speed -vet -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-review-r2/speed-noassert` | `0` | **72/72 passed** in 51.879ms, 0 leaks, 0 bad frees (`.raven/rich-commands-review-r2/odin-test-speed-noassert.log`) |
| Replay adapter tests (`-vet`, strict mem) | `odin test odin/rich_commands/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-review-r2/replay-tests` | `0` | **3/3 passed** in 173µs, 0 leaks, 0 bad frees (`.raven/rich-commands-review-r2/odin-test-replay.log`) |
| Compiled Rust differential parity | `python -B tests/rich_commands_oracle/check.py` | `0` | Matched **4,608** Rust rich edits, selections, marked ranges, history depths, and JSON bytes in both `-o:none` and `-o:speed` (`.raven/rich-commands-review-r2/parity-oracle.log`) |
| Compiled Rust Round 2 probe (A–E) | `mise x rust@1.100.1 -- rustc --edition=2024 -Adead_code .raven/rich-commands-review-r2/probe.rs --extern emaki_core=.raven/rich-commands-review-r2/libemaki_core.rlib -o .raven/rich-commands-review-r2/probe && .raven/rich-commands-review-r2/probe` | `0` | All 5 scenarios (inclusive/exclusive spans, toggle preservation, align preservation, unreferenced canvas load/save, duplicate/max IDs + Rust overflow panic on `insert_element` at `u64::MAX`) match `ownership_test.odin` assertions verbatim (`.raven/rich-commands-review-r2/rust-probe-build.log`, `.raven/rich-commands-review-r2/rust-probe-run.log`) |
| Compiled Rust Round 2 extra probe (F–H) | `mise x rust@1.100.1 -- rustc --edition=2024 -Adead_code .raven/rich-commands-review-r2/probe_extra.rs --extern emaki_core=.raven/rich-commands-review-r2/libemaki_core.rlib -o .raven/rich-commands-review-r2/probe_extra && .raven/rich-commands-review-r2/probe_extra` | `0` | Confirmed hand-computed UTF-16 IME alias/stale-mark (`"bc日c日😀"`, `0..3`, `{1,2}`, undo `"abc日😀"` / `0..3`), inclusive/exclusive IME commit end growth (`2..8` vs `2..4`), and undo/redo text strings (`"xyabc日"` / `"xymabc日"`) match compiled Rust identically (`.raven/rich-commands-review-r2/rust-probe-extra-build.log`, `.raven/rich-commands-review-r2/rust-probe-extra-run.log`) |
| Lean proofs & axiom audit | `.raven/raven lean prove odin/rich_commands/proofs/Commands.lean` | `0` | `axiom audit ok: odin/rich_commands/proofs/Commands.lean (281 declarations, 171 theorems, only propext/Classical.choice/Quot.sound)` (`.raven/rich-commands-review-r2/lean-prove.log`) |
| Quint typecheck | `.raven/raven quint check odin/rich_commands/commands.qnt` | `0` | Clean (`.raven/rich-commands-review-r2/quint-check.log`) |

### Round 2 closure disposition

| Item | Final status | Verification evidence |
| --- | --- | --- |
| Low #1: `to_json` over live & zero destinations | **CLOSED** | `test_own_to_json_destination_survives_every_failure` (`ownership_test.odin:408-467`) passed across all 3 builds; sweeps `picked` + `codec.encode` allocations, verifies live `old_ptr`/`old_bytes` preservation, zero destination untouched, retry replacement, and survival past `destroy(&f.c)`. |
| Low #1: `init`, Text `undo`/`redo`, Format `undo`/`redo`, 7 branch sweeps, and full undo/redo recovery | **CLOSED** | `test_own_init_sweeps_leave_zero_destination_and_recover`, `test_own_text_and_format_undo_redo_sweeps`, `test_own_branch_sweeps_over_nonempty_redo`, `test_own_branch_success_discards_redo_and_core_redo_stays_stale_for_format`, and `test_own_canvas_append_and_load_sweeps_recover_fully` all passed across all 3 builds with `failures > 0`, non-vacuous pristine-twin undo-all/redo-all digest walks after both failure and retry, and zero memory leaks/bad frees. |
| Low #1: aliased `append_canvas`, `load_json`, `insert_element`, `replace_ime` | **CLOSED** | `test_own_append_canvas_self_alias_and_growth`, `test_own_load_json_aliases_live_text_and_media`, `test_own_load_json_aliased_input_survives_every_failure`, and `test_own_insert_element_and_ime_alias_live_text` all passed; IME outputs cross-checked against compiled Rust (`probe_extra`). |
| Low #1: duplicate shape/element IDs, exhausted IDs, revision ceiling | **CLOSED** | `test_own_load_rejects_duplicate_and_exhausted_ids_atomically`, `test_own_exhausted_element_ids_reject_insert_element_without_change`, and `test_own_revision_ceiling_rejects_text_commands_and_keeps_state` all passed. Exact codec codes recorded from `odin/rich_codec/decode.odin:761-765,1126-1136` and confirmed against compiled Rust (`probe.rs` scenario E): `MAX_ELEMENT_DOC` returns `Persist_Error{code = .Schema, message = "element id space exhausted"}`, and `MAX_SHAPE_DOC` returns `Persist_Error{code = .Schema, message = codec.EXHAUSTED_MESSAGE}` (`"invalid canvas: IdSpaceExhausted"`). |
| Low #2: unreferenced canvas on `load_json` | **CLOSED** | `test_own_load_keeps_unreferenced_canvases_and_save_filters_them` passed and matches compiled Rust (`probe.rs` scenario D). |
| Low #2: inclusive span growth, `toggle_style` & `set_block_align` field preservation | **CLOSED** | `test_own_inclusive_span_grows_at_end_only`, `test_own_toggle_style_preserves_other_spans_and_attributes`, and `test_own_set_block_align_preserves_other_block_fields` all passed and match compiled Rust (`probe.rs` scenarios A–C and `probe_extra.rs` scenario G). |
| Low #3 (doc status in `implementation.md` / `tests.md`) | Open (Low, out of Round 2 scope) | `implementation.md` and `tests.md` still carry pre-verification "not run" headers from stages lacking shell approval; coordinator can refresh if desired. |
| Low #4 (optional Quint `store_ok`) | Open (Low, optional, out of Round 2 scope) | Unchanged. |

### Minor non-blocking polish notes from Round 2 audit

1. `odin/rich_commands/ownership_test.odin:436`: inside `if pe.code != .None`, `testing.expectf(t, pe.code != .None, ...)` is tautological; tightening it to `pe.code == .Out_Of_Memory` would pin the exact error code on injected allocation failures.
2. `odin/rich_commands/ownership_test.odin:626,629`: `MAX_ELEMENT_DOC` and `MAX_SHAPE_DOC` currently assert `pe.code != .None`; as recorded above, both specifically return `pe.code == .Schema` (`message == "element id space exhausted"` and `message == codec.EXHAUSTED_MESSAGE`), which can be pinned if tightened later.
3. `.raven/rich-commands-ownership/main.rs` (scratch file outside the package) had two compile issues (`RichStore` re-imported alongside `history.rs` and private `c.store.blocks()` field); both were fixed in `.raven/rich-commands-review-r2/probe.rs` during independent verification.

### Parity mapping for `rich_editor.rs` and `history_tests.rs`

Recorded by the implementer for the next reviewer and not a verdict. The Rust `push_detection_and_ordered_history` maps to `test_push_detection` and `test_ordered_history_text_then_format`. The Rust `same_cost_eviction_keeps_latest_snapshot_even_when_depth_is_unchanged` maps to `test_same_cost_eviction_keeps_latest_snapshot` with the 160 byte budget, one core undo and 144 bytes. The Rust `formatting_clears_rich_redo_without_replaying_core_redo` maps to `test_formatting_clears_rich_redo_without_replaying_core_redo`. The Rust `rich_history_caps_format_entries` maps to `test_rich_history_caps_format_entries_and_evicts_oldest`. The debug assertion for a missing core partner maps to `test_missing_core_partner_leaves_both_sides_intact`. Both rows ride on the 4,608 step Rust oracle. The `RichEditorEvent`, `RichEditorPart` and block host parts of the Rust module are not covered by this controller and stay on the `blocks.rs` and `view.rs` rows.
